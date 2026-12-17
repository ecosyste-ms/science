require "digest"

class ExternalRepositoryDiscovery
  IMPORTERS = { "wikidata" => WikidataImporter, "biotools" => BiotoolsImporter,
    "ascl" => AsclImporter, "mloss" => MlossImporter, "jors" => JorsImporter, "jss" => JssImporter, "swmath" => SwmathImporter, "rrid" => RridImporter, "openalex" => OpenAlexSoftwareImporter }.freeze

  def self.due
    ExternalSoftwareRecord.where(source: IMPORTERS.keys, status: "ok")
      .where("next_discovery_at <= ?", Time.current).order(:next_discovery_at, :id)
  end

  def run(limit: 100)
    raise ArgumentError, "limit must be between 1 and 100" unless limit.is_a?(Integer) && limit.between?(1, 100)
    results = { processed: 0, failed: 0, sources: {} }
    batch = self.class.due.limit(limit).pluck(:id, :source, :updated_at)
    batch.each do |id, source, updated_at|
      pending = self.class.due.reorder(nil).where(id: id, updated_at: updated_at)
      homepage = nil
      if source == "biotools"
        metadata = pending.pick(:metadata)
        next unless metadata
        homepage = BiotoolsRepositoryHomepage.from(metadata)
      end
      resolved = homepage&.resolve
      result = ExternalSoftwareRecord.transaction do
        record = pending.lock("FOR UPDATE SKIP LOCKED").first
        discover(record, homepage: homepage, resolved: resolved) if record
      end
      next unless result
      results[:processed] += 1
      counts = results[:sources][source] ||= Hash.new(0)
      result.fetch("repositories").each { |candidate| counts[candidate.fetch("status")] += 1 }
    rescue StandardError => error
      retry_at = error.is_a?(BiotoolsRepositoryHomepage::RateLimited) ? error.retry_at : 1.hour.from_now
      updated = pending.update_all(next_discovery_at: retry_at, discovery_error: "#{error.class}: #{error.message}".truncate(1000))
      results[:failed] += updated
    end
    results
  end

  def discover(record, homepage:, resolved:)
    importer = IMPORTERS.fetch(record.source).new
    importer = RridImporter.new(collection_url: record.collection_url) if record.source == "rrid"
    statements = importer.repository_statements(record.metadata)
    raise ArgumentError, "source record exceeds 1000 repository links" if statements.size > 1000
    matches = importer.repository_matches([record.metadata])
    fingerprint = evidence_fingerprint(record)
    changed = record.discovery_result["fingerprint"] != fingerprint
    created_ids = Array(record.discovery_result["created_project_ids"])
    repositories = matches.values.group_by { |entry| entry[:normalized_url] }
    candidates = repositories.map do |url, entries|
      discover_repository(url, entries, record, changed, created_ids, single_repository: repositories.one?)
    end
    if homepage
      candidate = if resolved
        urls = [homepage.root, resolved].uniq
        discover_repository(resolved, ProjectRepositoryLookup.call(urls), record, changed, created_ids)
      else
        { "url" => homepage.root, "project_ids" => [], "status" => "unsupported" }
      end
      candidates << candidate.merge("source_field" => "homepage", "source_url" => homepage.url)
    end
    # Resolve again after inserts so every original statement retains its provenance.
    refreshed_matches = importer.repository_matches([record.metadata])
    if RegistryProject::SOURCES.include?(record.source) && candidates.any? && candidates.all? { |candidate| candidate["status"] == "unsupported" }
      importer.persist_links(record, record.metadata, refreshed_matches, unsupported_repositories: true)
    else
      importer.persist_links(record, record.metadata, refreshed_matches)
    end
    result = { "fingerprint" => fingerprint, "repositories" => candidates,
      "created_project_ids" => created_ids.uniq }
    unresolved = candidates.any? { |candidate| %w[unsupported ambiguous hidden].include?(candidate["status"]) }
    record.update!(discovery_result: result, discovered_at: Time.current,
      next_discovery_at: unresolved ? 30.days.from_now : nil, discovery_error: nil)
    result
  end

  def discover_repository(url, entries, record, changed, created_ids, single_repository: false)
    projects = entries.flat_map { |entry| entry[:matches] }.pluck(:project).uniq { |project| project.fetch("id") }
    result = { "url" => url, "project_ids" => projects.pluck("id") }
    if projects.size > 1
      result["status"] = "ambiguous"
    elsif projects.one?
      result["status"] = "existing"
      project = projects.first
      confirmed = Array(record.discovery_result["repositories"]).any? do |previous|
        %w[created existing].include?(previous["status"]) && previous["project_ids"].include?(project.fetch("id"))
      end
      if (changed || !confirmed) && (project["last_synced_at"].nil? || project["science_score"].to_f <= 0)
        ExternalProjectSync.request(project.fetch("id"))
      end
    elsif entries.pluck(:normalized_url).uniq.any? { |candidate_url| excluded_match?(candidate_url) }
      result["status"] = "hidden"
    elsif !supported_repository?(url) || entries.all? { |entry| unsupported_port?(entry[:input_url]) }
      result["status"] = "unsupported"
    else
      project = Project.new(url: url)
      if project.hidden_owner? || hidden_namespace?(url)
        result["status"] = "hidden"
      else
        registry_project = RegistryProject.for(record)&.repository_project if single_repository
        project = if registry_project
          registry_project.update!(url: url)
          registry_project
        else
          Project.create_or_find_by!(url: url)
        end
        result["status"] = project.previously_new_record? ? "created" : "existing"
        result["project_ids"] = [project.id]
        created_ids << project.id if result["status"] == "created"
        ExternalProjectSync.request(project.id) if project.last_synced_at.nil? || project.science_score.to_f <= 0
      end
    end
    result
  end

  def excluded_match?(url)
    Project.where(url: url).exists? || ProjectRepositoryAlias.where(url: url).exists?
  end

  def candidate_url(value)
    return unless value.is_a?(String) && value.length.between?(1, 2000)
    uri = RepositoryUrlNormalizer.parse(value)
    url = RepositoryUrlNormalizer.normalize(value)
    return unless uri && uri.userinfo.nil? && url && !unsupported_port?(value)
    return unless supported_repository?(url) && !hidden_namespace?(url)
    url
  end

  def supported_repository?(url)
    uri = URI.parse(url)
    return false unless uri.port == 443
    segments = uri.path.split("/").reject(&:blank?)
    return false unless segments.all? { |segment| segment.match?(/\A[a-z0-9_.-]+\z/i) && !%w[. ..].include?(segment) }
    if uri.host == "github.com"
      segments.size == 2 && MetadataRepositoryImporter.valid_github_owner?(segments.first) &&
        !MetadataRepositoryImporter::GITHUB_RESERVED_OWNERS.include?(segments.first)
    elsif gitlab_hosts.include?(uri.host)
      segments.size >= 2 && !MetadataRepositoryImporter::GITLAB_RESERVED_ROOTS.include?(segments.first)
    else
      false
    end
  end

  def unsupported_port?(url)
    uri = RepositoryUrlNormalizer.parse(url)
    uri && uri.port && ![80, 443, 22, 9418].include?(uri.port)
  end

  def hidden_namespace?(url)
    uri = URI.parse(url)
    host, = Project.owner_details_from_url(url)
    host_ids = gitlab_host_ids.fetch(uri.host, []) | [host&.id].compact
    return false if host_ids.empty?
    segments = uri.path.split("/").reject(&:blank?)[0...-1]
    namespaces = (1..segments.size).map { |length| segments.first(length).join("/") }
    Owner.hidden.where(host_id: host_ids).where("lower(login) IN (?)", namespaces).exists?
  end

  def gitlab_hosts
    @gitlab_hosts ||= ["gitlab.com"] | gitlab_host_ids.keys
  end

  def gitlab_host_ids
    @gitlab_host_ids ||= Host.where("lower(kind) = 'gitlab'").pluck(:id, :url, :name).each_with_object({}) do |(id, url, name), ids|
      [url, name].each do |value|
        hostname = MetadataRepositoryImporter.normalized_host(value)
        (ids[hostname] ||= []) << id if hostname&.include?(".")
      end
    end
  end

  def evidence_fingerprint(record)
    metadata = case record.source
    when "wikidata"
      record.metadata.slice("labels", "descriptions", "claims")
    when "ascl"
      record.metadata.except("views", "time_updated")
    when "swmath"
      record.metadata.except("articles_count")
    when "rrid"
      record.metadata.slice("item", "rrid", "recordValid", "distributions", "graph", "supportingAwards", "organization", "legal")
    when "openalex"
      OpenAlexSoftwareImporter.new.repository_statements(record.metadata)
    else
      record.metadata.except("additionDate", "lastUpdate")
    end
    Digest::SHA256.hexdigest(JSON.generate(canonical_value(metadata)))
  end

  def canonical_value(value)
    case value
    when Hash then value.keys.sort.to_h { |key| [key, canonical_value(value[key])] }
    when Array then value.map { |entry| canonical_value(entry) }.sort_by { |entry| JSON.generate(entry) }
    else value
    end
  end
end
