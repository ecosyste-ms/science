class SyncOpenAlexSoftwareWorker
  include Sidekiq::Worker

  sidekiq_options queue: "external_metadata", retry: 3, lock: :until_executing,
    lock_prefix: "science:#{Rails.env}:openalex-software"

  sidekiq_retry_in { 1.hour.to_i + rand(1..60) }

  def perform(ids)
    OpenAlexSoftwareImporter.new.sync(ids)
  rescue SoftwareDoiClient::RateLimited => error
    self.class.perform_at(error.retry_at + rand(1..60).seconds, ids)
  rescue SoftwareDoiClient::Error
    # The importer saved the failure on each record; open_alex:software:refresh queues them again when due
    Appsignal.increment_counter("external_software_sync_failures", 1, source: "openalex")
  rescue OpenAlexApiClient::RequestError => error
    raise unless error.status == 429 && error.retry_at
    self.class.perform_at(error.retry_at + rand(1..60).seconds, ids)
  end
end
