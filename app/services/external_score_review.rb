class ExternalScoreReview
  RECORD_LIMIT = 20

  def initialize(min_score:, max_score:, limit:, after:)
    @min = Float(min_score)
    @max = Float(max_score)
    @limit = Integer(limit.to_s, 10)
    @after = Integer(after.to_s, 10)
    raise ArgumentError, "Expected 0 <= MIN_SCORE < MAX_SCORE <= 101" unless 0 <= @min && @min < @max && @max <= 101
    raise ArgumentError, "LIMIT must be between 1 and 100" unless @limit.between?(1, 100)
    raise ArgumentError, "Invalid AFTER project ID" unless @after.between?(0, 2**63 - 1)

    @projects = Project.visible.where(science_score: @min...@max)
    @links = ProjectExternalSoftwareRecord.joins(:external_software_record)
      .where("LOWER(external_software_records.source) IN (?)", SoftwareIdentifier::SCHEMES)
  end

  def call
    matched = ProjectExternalSoftwareRecord.confirmed_identifier_matches
    selected = { project_id: @projects.select(:id) }
    page = @projects.where(id: @links.select(:project_id)).where("projects.id > ?", @after)
      .select(:id, :url, :science_score, :science_score_breakdown).order(:id).limit(@limit + 1).to_a
    examples = page.first(@limit)
    links = example_links(examples)
    linked, ambiguous, missing, errors = @links.where(selected).pick(
      Arel.sql("COUNT(DISTINCT project_id)"),
      Arel.sql("COUNT(DISTINCT project_id) FILTER (WHERE LOWER(match_status) = 'ambiguous')"),
      Arel.sql("COUNT(DISTINCT project_id) FILTER (WHERE LOWER(external_software_records.status) = 'missing')"),
      Arel.sql("COUNT(DISTINCT project_id) FILTER (WHERE LOWER(external_software_records.status) = 'error')")
    )
    confirmed = matched.where(selected)
    with_match, without_match = signals(confirmed)
    total = with_match[:projects] + without_match[:projects]
    {
      selection: { min_score_inclusive: @min, max_score_exclusive: @max, scientific_threshold: Project::SCIENCE_SCORE_THRESHOLD },
      visible_projects: total,
      no_external_link: total - linked,
      confirmed_by_source: confirmed.group("LOWER(external_software_records.source)").distinct.count(:project_id),
      ambiguous: ambiguous, missing: missing, refresh_errors: errors,
      with_confirmed_match: with_match,
      without_confirmed_match: without_match,
      linked_projects: examples.map { |project| example(project, links.fetch(project.id, [])) },
      next_after: page.size > @limit ? examples.last.id : nil
    }
  end

  def example_links(examples)
    ranked = @links.where(project_id: examples.map(&:id)).select(<<~SQL)
      project_external_software_records.*,
      ROW_NUMBER() OVER (PARTITION BY project_id ORDER BY project_external_software_records.id) AS position
    SQL
    ProjectExternalSoftwareRecord.from(ranked, :project_external_software_records)
      .where("position <= ?", RECORD_LIMIT + 1).order(:id).preload(:external_software_record).group_by(&:project_id)
  end

  def signals(confirmed)
    projects = @projects.with(matches: confirmed.select(:project_id).distinct)
      .joins("LEFT JOIN matches ON matches.project_id = projects.id")
    matched = Arel.sql("matches.project_id IS NOT NULL")
    counts = projects.joins(<<~SQL).where("signal.value->>'present' = 'true'").group(matched, "signal.key").count
      CROSS JOIN LATERAL jsonb_each(projects.science_score_breakdown::jsonb->'breakdown') AS signal
    SQL
    totals = projects.group(matched).pluck(matched, Arel.sql("COUNT(*)"), Arel.sql("COUNT(science_score_breakdown->'breakdown')"))
    [true, false].map do |group|
      _, total, available = totals.assoc(group)
      present = counts.filter_map { |(found, key), count| [key, count] if found == group }.to_h
      { projects: total.to_i, stored_breakdowns: available.to_i, present_signals: present }
    end
  end

  def example(project, links)
    breakdown = project.science_score_breakdown&.fetch("breakdown", nil)
    signals = breakdown || {}
    identifiers = signals.dig("has_publication_identifier", "identifiers")
    local_dois = identifiers&.filter_map { |item| normalize(item["value"]) if item["kind"] == "doi" }
    truncated = links.size > RECORD_LIMIT
    links = links.first(RECORD_LIMIT)
    {
      id: project.id, url: project.url, score: project.science_score,
      present_signals: breakdown && signals.select { |_, signal| signal["present"] }.keys.sort,
      zero_bonus_signals: %w[has_research_tooling has_scientific_dependencies].select do |key|
        signals.dig(key, "present") && signals.dig(key, "score") == 0
      end,
      suppressed_signals: signals.filter_map { |key, signal| [key, signal["duplicate_of"]] if signal["duplicate_of"] }.to_h,
      records_truncated: truncated,
      records: links.map do |link|
        record = link.external_software_record
        { source: record.source, identifier: record.identifier, relationship: link.relationship,
          match_status: link.match_status, status: record.status, retrieved_at: record.retrieved_at }
      end,
      doi_evidence: doi_evidence(links, local_dois)
    }
  end

  def normalize(value)
    SoftwareRegistryReferences.normalized("doi", value)
  end

  def doi_evidence(links, local_dois)
    claims = Hash.new { |hash, doi| hash[doi] = [] }
    links.each do |link|
      record = link.external_software_record
      next unless link.match_status.casecmp?("matched") && record.retrieved_at && %w[ok error].include?(record.status.downcase)

      add = lambda do |value, field, relation|
        doi = normalize(value)
        claims[doi] << { source: record.source, identifier: record.identifier, field: field, relation: relation } if doi
      end
      case record.source.downcase
      when "biotools"
        Array.wrap(record.metadata["publication"]).grep(Hash).each { |paper| add.call(paper["doi"], "publication.doi", "publication") }
      when "wikidata"
        SoftwareRegistryReferences.claims(record).each do |ref|
          add.call(ref[:identifier], ref[:property], "identifier") if ref[:scheme] == "doi"
        end
      when "doi"
        add.call(record.identifier, "identifier", link.relationship)
        SoftwareDoiImporter.new.datacite_relationships(record.metadata).each do |item|
          next unless item["relatedIdentifierType"].casecmp?("DOI")

          add.call(item["relatedIdentifier"], "datacite.relatedIdentifiers", item["relationType"])
        end
      end
    end
    claims.sort.map do |doi, sources|
      { doi: doi, in_score_identifiers: local_dois&.include?(doi), sources: sources.uniq }
    end
  end
end
