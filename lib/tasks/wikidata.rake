namespace :wikidata do
  desc "Index existing Wikidata and OpenAlex identifiers for cross-registry lookup"
  task index_references: :environment do
    ExternalSoftwareRecord.where(source: %w[wikidata openalex]).find_each do |record|
      next if record.registry_keys == SoftwareRegistryReferences.keys(record)
      record.with_lock do
        keys = SoftwareRegistryReferences.keys(record)
        record.update_columns(registry_keys: keys) if keys != record.registry_keys
      end
    end
  end

  desc "Import OpenAlex works with a DOI explicitly recorded by a Wikidata item"
  task sync_referenced_works: :environment do
    puts JSON.generate(works: WikidataWorkImport.run)
  end

  desc "Repeat an enabled Wikidata catalogue sweep, preserving unfinished progress"
  task resweep: :environment do
    record = ExternalSoftwareImport.resweep("wikidata")
    puts JSON.generate(queued: record.present?)
  end

  desc "Start or resume a background Wikidata sweep (optional: AFTER=QID LIMIT=100 RESTART=true)"
  task sweep: :environment do
    record = ExternalSoftwareImport.start_wikidata(after: ENV["AFTER"].presence,
      page_size: ENV["LIMIT"].present? ? Integer(ENV["LIMIT"], 10) : nil, restart: ENV["RESTART"] == "true")
    record.enqueue
    puts JSON.generate(record.progress)
  end

  desc "Resume an unfinished Wikidata sweep if its next page is due"
  task resume: :environment do
    record = ExternalSoftwareImport.resumable_wikidata
    record&.enqueue
    puts JSON.generate(queued: record.present?)
  end

  desc "Show saved Wikidata sweep progress"
  task status: :environment do
    record = ExternalSoftwareImport.find_by(source: "wikidata")
    puts JSON.generate(record ? record.progress : { status: "not_started" })
  end

  desc "Queue one page of repository- or swMATH-linked Wikidata items (LIMIT=100 AFTER=QID), or IDS=QID,QID"
  task import: :environment do
    if ENV["IDS"].present?
      ids = ENV.fetch("IDS").split(",").uniq
      WikidataClient.validate_ids!(ids)
      SyncWikidataWorker.perform_async(ids)
      puts JSON.generate(queued: ids.size)
    else
      puts JSON.generate(WikidataImporter.queue_page(after: ENV["AFTER"].presence, limit: Integer(ENV.fetch("LIMIT", "100"), 10)))
    end
  end

  desc "Queue due Wikidata records (LIMIT=100, maximum 1000)"
  task refresh: :environment do
    ids = ExternalSoftwareRecord.wikidata_refresh_ids(limit: Integer(ENV.fetch("LIMIT", "100"), 10))
    ids.each_slice(WikidataClient::BATCH_SIZE) { |batch| SyncWikidataWorker.perform_async(batch) }
    puts JSON.generate(queued: ids.size)
  end
end
