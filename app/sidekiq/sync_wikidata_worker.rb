class SyncWikidataWorker
  include Sidekiq::Worker

  sidekiq_options queue: "external_metadata", retry: 3, lock: :until_executing,
    lock_prefix: "science:#{Rails.env}:wikidata"

  def perform(ids)
    WikidataImporter.new.sync(ids)
  rescue WikidataClient::RateLimited => error
    self.class.perform_at(error.retry_at + rand(1..60).seconds, ids)
  rescue WikidataClient::Error
    # The importer saved the failure on each record; wikidata:refresh queues them again when due
    Appsignal.increment_counter("external_software_sync_failures", 1, source: "wikidata")
  end
end
