class RegistryProject
  STATISTICAL_PACKAGE = "Q13199995"
  SOURCES = %w[wikidata swmath].freeze

  def self.wikidata_evidence(entity)
    claims = entity.fetch("claims", {})
    ids = SoftwareRegistryReferences.references("P6830", claims["P6830"]).pluck(:identifier).uniq
    return { property: "P6830", identifier: ids.first } if ids.one?

    Array.wrap(claims["P31"]).grep(Hash).each do |statement|
      next unless %w[normal preferred].include?(statement["rank"])
      snak = statement["mainsnak"]
      next unless snak.is_a?(Hash) && snak["snaktype"] == "value"
      value = snak.dig("datavalue", "value")
      return { property: "P31", identifier: STATISTICAL_PACKAGE } if value.is_a?(Hash) && value["id"] == STATISTICAL_PACKAGE
    end
    nil
  end

  def self.for(record)
    proof = case record.source
    when "swmath" then { source_field: "id", identifier: record.identifier }
    when "wikidata" then wikidata_evidence(record.metadata)
    end
    new(record, proof) if proof
  end

  # The project's repository URL redirects to one another project already holds.
  def self.redirected(project, url)
    Project.transaction do
      project.restore_attributes
      project.update!(url: nil)
      target = Project.visible.find_by(url: url)
      registry = self.for(project.registry_record)
      next unless target && registry&.reconcile(target.id)

      link = project.project_external_software_records.find_by(external_software_record_id: project.registry_record_id)
      link&.update!(project: target) unless target.project_external_software_records.exists?(external_software_record_id: project.registry_record_id)
    end
  end

  attr_reader :evidence

  def initialize(record, proof)
    @record = record
    @evidence = proof
  end

  def ids
    @ids ||= identity_record_ids(@evidence)
  end

  def attributes
    entity = @record.metadata
    if @record.source == "swmath"
      entity.slice("name", "description")
    else
      labels = entity["labels"]
      return {} unless labels.is_a?(Hash)
      name = ([labels["en"]] + labels.values).grep(Hash).pluck("value").grep(String).find(&:present?)
      { "name" => name, "description" => entity.dig("descriptions", "en", "value") }
    end
  end

  def identity_record_ids(proof)
    return [@record.id] unless @record.source == "swmath" || proof[:property] == "P6830"

    key = "swmath:#{proof.fetch(:identifier)}"
    # Imports from different sources hold different row locks for the same swMATH ID.
    Project.connection.execute(Project.sanitize_sql_array(["SELECT pg_advisory_xact_lock(hashtextextended(?, 0))", key]))
    wikidata_ids = SoftwareRegistryReferences.matching_keys(SoftwareRegistryReferences.available.where(source: "wikidata"), [key])
      .where("NOT EXISTS (SELECT 1 FROM unnest(registry_keys) k WHERE k LIKE 'swmath:%' AND k <> ?)", key)
      .limit(2).pluck(:id)
    return [@record.id] if wikidata_ids.many?

    swmath = ExternalSoftwareRecord.where(source: "swmath", identifier: proof.fetch(:identifier)).pick(:id)
    [@record.id, swmath, *wikidata_ids].compact.uniq
  end

  def resolve
    fields = attributes
    return unless fields["name"].is_a?(String) && fields["name"].present? && @record.record_url

    linked = ProjectExternalSoftwareRecord.confirmed_identifier_matches
      .where(external_software_record_id: ids - [@record.id], relationship: "source_code_repository")
      .distinct.limit(2).pluck(:project_id)
    return if linked.many?
    if linked.one?
      repository = Project.visible.find_by(id: linked.first)
      return unless repository && !repository.hidden_owner?
      return if Project.where(id: anchored_project_ids).where.not(url: nil).where.not(id: repository.id).exists?
      return unless reconcile(repository.id)
      repository.with_lock { attach_registry_record(repository, @record.id) }
      return repository
    end

    projects = anchored_project_ids
    projects = [merge_registry_projects].compact if projects.many?
    return if projects.empty? && Project.where(registry_record_id: ids).exists?
    project = projects.empty? ? Project.new(registry_record: @record, science_score: 0) : Project.find(projects.first)
    return if project.hidden_owner?
    if project.registry_record_id == @record.id && project.url.nil?
      project.assign_attributes(fields.merge(last_synced_at: @record.retrieved_at))
      project.save! if project.changed?
    end
    project
  end

  def reconcile_repository(repository_id)
    # A newly fetched record cannot already have a registry project of its own.
    return true if @record.saved_change_to_retrieved_at?(from: nil) && ids.one?

    reconcile(repository_id)
  end

  def reconcile(repository_id)
    former_projects = Project.where(registry_record_id: ids, canonical_project_id: nil, url: nil).order(:id).lock.to_a
    return true if former_projects.empty?
    # A peer may already identify another repository for this software.
    peer_links = ProjectExternalSoftwareRecord.confirmed_identifier_matches
      .where(external_software_record_id: ids - [@record.id], relationship: "source_code_repository")
    return false if peer_links.where.not(project_id: repository_id).exists?

    repository = Project.lock.find(repository_id)
    return false if repository.url.blank? || repository.hidden_owner?
    # An unrelated registry match needs its own identity decision.
    return false if ProjectExternalSoftwareRecord.where(project: former_projects, match_status: "matched")
      .where.not(external_software_record_id: ids).exists?

    former_projects.each do |former|
      record_id = former.registry_record_id
      if repository.registry_record_id?
        former.update!(canonical_project: repository)
      else
        former.update!(canonical_project: repository, registry_record_id: nil)
        attach_registry_record(repository, record_id)
      end
      move_identity(former, repository)
    end
    true
  end

  # Two records for one product can each hold a project before a shared identifier links them.
  def merge_registry_projects
    anchors = Project.where(registry_record_id: ids).order(:id).lock.to_a
    return unless anchors.all? { |project| project.url.nil? && project.canonical_project_id.nil? }
    return if ProjectExternalSoftwareRecord.where(project: anchors, match_status: "matched")
      .where.not(external_software_record_id: ids).exists?

    kept, *former_projects = anchors
    former_projects.each do |former|
      former.update!(canonical_project: kept)
      move_identity(former, kept)
    end
    kept.id
  end

  def move_identity(former, target)
    Project.where(canonical_project_id: former.id).update_all(canonical_project_id: target.id)
    former.project_external_software_records.where(relationship: "software", external_software_record_id: ids)
      .where.not(external_software_record_id: @record.id).each do |link|
        if target.project_external_software_records.exists?(external_software_record_id: link.external_software_record_id)
          link.destroy!
        else
          link.update!(project: target)
        end
      end
  end

  def anchored_project_ids
    Project.where(registry_record_id: ids).distinct.limit(2).pluck(Arel.sql("COALESCE(canonical_project_id, id)"))
  end

  def existing_project(existing)
    anchored = anchored_project_ids
    return unless anchored.one? && existing[anchored.first]&.relationship == "software"
    Project.visible.find_by(id: anchored.first)
  end

  def attach_registry_record(repository, record_id)
    return if repository.registry_record_id?
    repository.registry_record_id = record_id
    repository.science_score ||= 0
    repository.save!
  end

  def repository_project
    projects = Project.where(registry_record_id: ids, canonical_project_id: nil, url: nil).limit(2).to_a
    projects.first if projects.one?
  end
end
