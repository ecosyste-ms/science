class ExternalDiscoveryReport
  def initialize(source: nil)
    source = source.to_s.strip.downcase.presence
    sources = ExternalRepositoryDiscovery::IMPORTERS.keys
    raise ArgumentError, "Unknown discovery source" if source && !sources.include?(source)

    @records = ExternalSoftwareRecord.where(source: source || sources).where.not(discovered_at: nil)
  end

  def call
    candidates = @records.joins("CROSS JOIN LATERAL jsonb_array_elements(discovery_result->'repositories') AS candidate")
      .group(:source, Arel.sql("candidate->>'status'")).count
    created = created_projects

    @records.group(:source).order(:source).count.to_h do |source, count|
      outcomes = candidates.filter_map { |(name, status), total| [status, total] if name == source }.to_h
      [source, { discovered_records: count, latest_candidates: outcomes,
        created_projects: created.fetch(source, { total: 0, synced: 0, currently_scientific: 0 }) }]
    end
  end

  def created_projects
    @records.joins("CROSS JOIN LATERAL jsonb_array_elements_text(discovery_result->'created_project_ids') AS created(project_id)")
      .joins("LEFT JOIN projects ON projects.id = created.project_id::bigint")
      .group(:source)
      .pluck(:source, Arel.sql("COUNT(DISTINCT created.project_id)"),
        Arel.sql("COUNT(DISTINCT projects.id) FILTER (WHERE projects.last_synced_at IS NOT NULL)"),
        Arel.sql("COUNT(DISTINCT projects.id) FILTER (WHERE projects.science_score >= #{Project::SCIENCE_SCORE_THRESHOLD})"))
      .to_h do |source, total, synced, scientific|
        [source, { total: total, synced: synced, currently_scientific: scientific }]
      end
  end
end
