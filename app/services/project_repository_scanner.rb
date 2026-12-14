class ProjectRepositoryScanner
  attr_reader :files

  def initialize(project, force_brief: false, revision: nil)
    @project = project
    @force_brief = force_brief
    @revision = revision || (project.repository&.dig("metadata", "revision") if project.repository_from_package?)
    @files = []
  end

  def scan
    if @project.gated?
      @project.update!(brief: (@project.brief || {}).except("error").merge("status" => "gated"))
      return
    end

    @force_brief ||= @project.brief&.[]("status") == "gated"
    brief_due = (@force_brief || @project.brief_scan_due?) && @project.eligible_for_brief?
    swhid_due = scientific? && @project.swhid_scan_due?
    return unless brief_due || swhid_due

    known_large = brief_due && (@project.brief&.[]("error") == RepositoryCheckout::DISK_LIMIT_ERROR || @project.brief&.key?("partial_checkout"))
    with_checkout(brief_due: brief_due, partial: known_large) do |checkout, origin, clone_command, partial|
      @project.fetch_swhids(checkout: checkout, origin: origin, clone_command: clone_command) if swhid_due && !partial
      if brief_due
        @project.fetch_brief(checkout: checkout)
        @project.reload
        if partial && !@project.brief&.key?("error") && !@project.brief&.key?("last_error")
          @project.update_column(:brief, @project.brief.merge("partial_checkout" => partial))
        end
        if @project.brief.is_a?(Hash) && !@project.brief.key?("error") && !@project.brief.key?("last_error")
          @revision ||= RepositoryCommand.new.run(["git", "-C", checkout, "rev-parse", "HEAD"]).strip
          @files = RepositoryResources.paths(@project.brief).map { |path| read_file(checkout, path, @revision) }
          RepositoryResources.store(@project, files, revision: @revision)
          if @project.repository_from_package?
            source = PackageRepository.new(@project)
            source.refresh_metadata(source.package)
          end
        end
        @project.refresh_display_name unless @project.brief&.key?("error")
        @project.update_science_score if @project.brief.present?
        if !@project.brief&.key?("error") && (@project.readme.present? || @project.citation_file.present?) && ENV["OPENALEX_API_KEY"].present?
          ImportProjectPapersWorker.perform_async(@project.id)
        end
      end
      if !swhid_due && !partial && scientific? && @project.swhid_scan_due?
        @project.fetch_swhids(checkout: checkout, origin: origin, clone_command: clone_command)
      end
    end
  end

  def read_file(checkout, path, revision)
    base = @project.repository["html_url"].presence || @project.url
    action = @project.repository_from_package? ? "resolve" : "blob"
    url = "#{base}/#{action}/#{revision}/#{ERB::Util.url_encode(path).gsub('%2F', '/')}"
    RepositoryResources.read(checkout, path, url: url)
  end

  def refresh_readme
    path = @project.readme_file_name
    context = ProjectSearchContext.new(@project)
    return unless @project.catalogued? && !@project.gated? && RepositoryResources.safe_path?(path)
    claims = context.descriptions
    unless context.allows_readme_excerpt?(claims)
      matched_description = legacy_readme_description(claims)
      return unless matched_description
    end

    origin = @project.repository["clone_url"].presence || @project.url
    updated_at = @project.updated_at
    revision = @revision || @project.brief&.[]("revision")
    return if @project.repository_from_package? && revision.blank?
    RepositoryCheckout.new(origin, revision: revision, skip_lfs: true, partial: true).open do |checkout|
      commit = revision || RepositoryCommand.new.run(["git", "-C", checkout, "rev-parse", "HEAD"]).strip
      file = RepositoryResources.preferred_readme_paths(path).lazy.map { |name| read_file(checkout, name, commit) }
        .find { |item| item["status"] == "ok" }
      next unless file

      @project.with_lock do
        next unless @project.updated_at == updated_at

        data = @project.repository.deep_dup
        metadata = data.fetch("metadata")
        metadata.fetch("files")["readme"] = file["path"]
        source = RepositoryResources.readme_source(file, commit)
        (metadata["file_sources"] ||= {})["readme"] = source
        if matched_description && source["excerpt"].present?
          metadata["readme_matched_description_sha256"] = Digest::SHA256.hexdigest(matched_description)
        end
        @project.update!(repository: data, readme: file["content"])
      end
    end
  end

  def legacy_readme_description(claims)
    return unless claims.one? && claims.first[:source] == "repository.description"
    return if @project.repository_from_package? || !@project.brief.is_a?(Hash) || !@project.brief.key?("dependencies")

    description = claims.first[:value]
    return unless description == RepositoryMetadata.new(readme: @project.readme, brief: @project.brief).description(legacy: true)

    record = @project.load_repository
    return unless record.is_a?(Hash) && record.key?("description") && (record["description"].nil? || record["description"] == "")
    url = RepositoryUrlNormalizer.normalize(record["html_url"])
    description if url && url == RepositoryUrlNormalizer.normalize(@project.repository_url)
  end

  # Repositories over the disk limit get a Brief-only retry without large files; SWHIDs need every file.
  def with_checkout(brief_due: false, partial: false, &block)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    origin = @project.repository["clone_url"].presence || @project.url
    if @project.repository_from_package? && !@revision.to_s.match?(RepositoryCheckout::COMMIT_SHA_PATTERN)
      raise RepositoryCommand::Error, "Model checkout requires a full commit SHA"
    end
    opened = false
    options = { revision: @revision, skip_lfs: @project.repository_from_package? }
    options[:partial] = true if partial
    repository = RepositoryCheckout.new(origin, **options)
    repository.open do |checkout, _, command|
      opened = true
      details = { "blob_limit" => RepositoryCheckout::PARTIAL_BLOB_LIMIT, "skipped_paths" => repository.skipped_paths } if partial
      yield checkout, origin, command, details
    end
  rescue RepositoryCommand::Error, SystemCallError => error
    too_large = !opened && error.message == RepositoryCheckout::DISK_LIMIT_ERROR
    if too_large && !partial && brief_due && !@project.repository_from_package?
      record_swhid_error(origin, repository, error, started)
      return with_checkout(brief_due: brief_due, partial: true, &block)
    end
    message = too_large && partial ? Project::BRIEF_TOO_LARGE_ERROR : error.message
    @project.record_brief_error(message) if @force_brief || @project.brief_scan_due?
    record_swhid_error(origin, repository, error, started) unless partial
  end

  def record_swhid_error(origin, repository, error, started)
    return unless scientific? && @project.swhid_scan_due?

    @project.store_swhids("status" => "error", "origin" => origin, "clone_command" => repository&.command,
      "attempted_at" => Time.current.iso8601, "error" => error.message.to_s.scrub[0, 500],
      "duration_ms" => ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round)
  end

  def scientific?
    @project.science_score.to_f >= Project::SCIENCE_SCORE_THRESHOLD
  end
end
