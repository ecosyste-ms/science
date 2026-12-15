namespace :external_software do
  desc "Report latest repository outcomes and distinct projects created by source (optional SOURCE)"
  task discovery_report: :environment do
    puts JSON.pretty_generate(ExternalDiscoveryReport.new(source: ENV["SOURCE"]).call)
  end

  desc "Compare stored Science Score signals with external matches (MIN_SCORE inclusive, MAX_SCORE exclusive, LIMIT=20, AFTER=0)"
  task score_review: :environment do
    report = ExternalScoreReview.new(
      min_score: ENV.fetch("MIN_SCORE", Project::SCIENCE_SCORE_THRESHOLD - 5),
      max_score: ENV.fetch("MAX_SCORE", Project::SCIENCE_SCORE_THRESHOLD),
      limit: ENV.fetch("LIMIT", 20), after: ENV.fetch("AFTER", 0)
    )
    puts JSON.pretty_generate(report.call)
  end

  desc "Catalogue stored Wikidata and swMATH software projects"
  task catalogue_projects: :environment do
    importers = { "wikidata" => WikidataImporter.new, "swmath" => SwmathImporter.new }
    SoftwareRegistryReferences.available.where(source: importers.keys).find_each do |record|
      record.with_lock do
        next unless %w[ok error].include?(record.status) && record.retrieved_at
        importer = importers.fetch(record.source)
        unsupported, others = record.discovery_result.fetch("repositories", []).partition { |candidate| candidate["status"] == "unsupported" }
        if importer.repository_statements(record.metadata).empty?
          importer.persist_links(record, record.metadata, {})
        elsif unsupported.any? && record.status == "ok"
          record.update!(next_discovery_at: Time.current)
        elsif unsupported.any? && others.empty?
          # Discovery only runs for records whose last refresh succeeded.
          matches = importer.repository_matches([record.metadata])
          importer.persist_links(record, record.metadata, matches, unsupported_repositories: true)
        end
      end
    end
  end

  desc "Queue cached repository discovery (LIMIT=100, maximum 100)"
  task discover: :environment do
    limit = Integer(ENV.fetch("LIMIT", "100"), 10)
    raise ArgumentError, "limit must be between 1 and 100" unless limit.between?(1, 100)
    jid = DiscoverExternalRepositoriesWorker.perform_async(limit)
    puts JSON.generate(queued: jid.present?, limit: limit)
  end

  desc "Queue pending project syncs, reserving one fifth for retries (LIMIT=100, maximum 100)"
  task sync: :environment do
    limit = Integer(ENV.fetch("LIMIT", "100"), 10)
    puts JSON.generate(project_syncs: ExternalProjectSync.enqueue_pending(limit: limit), limit: limit)
  end

  desc "Show cached repository discovery and project sync backlog"
  task discovery_status: :environment do
    puts JSON.generate(due: ExternalRepositoryDiscovery.due.reorder(nil).group(:source).count,
      failed: ExternalSoftwareRecord.where.not(discovery_error: nil).group(:source).count,
      pending_project_syncs: ExternalProjectSync.pending.count)
  end
end
