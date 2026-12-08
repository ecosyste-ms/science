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

  def initialize(record)
    @record = record
  end

  def evidence
    case @record.source
    when "swmath" then { source_field: "id", identifier: @record.identifier }
    when "wikidata" then self.class.wikidata_evidence(@record.metadata)
    end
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
    wikidata_ids = SoftwareRegistryReferences.matching_keys(SoftwareRegistryReferences.available.where(source: "wikidata"), [key]).limit(2).pluck(:id)
    return [@record.id] if wikidata_ids.many?

    swmath = ExternalSoftwareRecord.where(source: "swmath", identifier: proof.fetch(:identifier)).pick(:id)
    [@record.id, swmath, *wikidata_ids].compact.uniq
  end

  def resolve
    proof = evidence
    return unless proof
    fields = attributes
    return unless fields["name"].is_a?(String) && fields["name"].present? && @record.record_url

    ids = identity_record_ids(proof)
    anchored = Project.where(registry_record_id: ids)
    linked = ProjectExternalSoftwareRecord.confirmed_identifier_matches
      .where(external_software_record_id: ids - [@record.id], relationship: "source_code_repository")
    projects = anchored.or(Project.where(id: linked.select(:project_id))).limit(2).to_a
    return if projects.many?
    project = projects.first || Project.new(registry_record: @record, science_score: 0)
    return if project.hidden_owner?
    if project.registry_record_id == @record.id && project.url.nil?
      project.assign_attributes(fields.merge(last_synced_at: @record.retrieved_at))
      project.save! if project.changed?
    end
    project
  end

  def repository_project
    proof = evidence
    return unless proof
    projects = Project.where(registry_record_id: identity_record_ids(proof), url: nil).limit(2).to_a
    projects.first if projects.one?
  end
end
