class ProjectExternalSoftwareRecord < ApplicationRecord
  RESEARCH_REGISTRIES = %w[ascl biotools swmath rrid].freeze

  belongs_to :project
  belongs_to :external_software_record

  after_commit :enqueue_software_search_index

  def enqueue_software_search_index
    ([project_id] + Array(previous_changes["project_id"])).compact.uniq.each do |id|
      IndexSoftwareSearchWorker.perform_async(id)
    end
  end

  scope :confirmed_identifier_matches, -> {
    joins(:external_software_record)
      .where("LOWER(project_external_software_records.match_status) = ?", "matched")
      .where("LOWER(external_software_records.source) IN (?)", %w[wikidata biotools ascl swmath rrid doi])
      .where("LOWER(external_software_records.status) IN (?)", %w[ok error])
      .where.not(external_software_records: { retrieved_at: nil })
  }

  scope :research_registry_matches, -> {
    confirmed_identifier_matches.where("LOWER(external_software_records.source) IN (?)", RESEARCH_REGISTRIES)
  }

  def self.registry_references
    joins(:external_software_record).where(match_status: "matched")
      .where(external_software_records: { status: %w[ok error], source: %w[wikidata biotools ascl mloss jors jss swmath rrid doi openalex] })
      .where.not(external_software_records: { retrieved_at: nil })
      .order("external_software_records.source", "external_software_records.identifier")
      .pluck("external_software_records.source", "external_software_records.identifier", "external_software_records.concept_identifier",
        Arel.sql("external_software_records.metadata->>'article_url'"))
      .map { |source, identifier, concept, article_url| [source, source == "doi" ? (concept.presence || identifier) : identifier, article_url] }
      .uniq.filter_map do |source, identifier, article_url|
        url = ExternalSoftwareRecord.new(source: source, identifier: identifier, metadata: { "article_url" => article_url }).record_url
        label = source == "doi" ? (identifier.start_with?("10.5281/zenodo.") ? "Zenodo" : "DOI") : ExternalSoftwareRecord.source_name(source)
        { source: label, identifier: identifier, url: url } if url
      end
  end

  def self.scientific_source_counts
    joins(:external_software_record)
      .where(project_id: Project.visible.scientific.select(:id), match_status: "matched")
      .where(external_software_records: { status: %w[ok error] })
      .where.not(external_software_records: { retrieved_at: nil })
      .group("external_software_records.source").distinct.count(:project_id)
      .sort_by { |source, count| [-count, source] }
  end

  def as_json(*)
    record = external_software_record
    {
      id: id, scheme: record.source, identifier: record.identifier, record_url: record.record_url,
      relationship: relationship, match_status: match_status, evidence: evidence,
      source_status: record.status, retrieved_at: record.retrieved_at,
      attempted_at: record.attempted_at, next_refresh_at: record.next_refresh_at,
      last_error: record.last_error, collection_url: record.collection_url, metadata: record.metadata,
      concept_identifier: record.concept_identifier,
    }
  end
end
