class WikidataWorkImport
  def self.run(client: OpenAlexApiClient.new)
    importer = OpenAlexSoftwareImporter.new
    count = 0
    SoftwareRegistryReferences.available.where(source: "wikidata").where("jsonb_exists(metadata -> 'claims', 'P356')").select(:id, :registry_keys).find_in_batches do |records|
      dois = records.flat_map(&:registry_keys).filter_map { |key| key.delete_prefix("doi:") if key.start_with?("doi:") }.uniq
      next if dois.empty?
      started_at = Time.current
      works = client.works_by_dois(dois, select: OpenAlexSoftwareClient::FIELDS).select do |work|
        dois.include?(SoftwareRegistryReferences.normalized("doi", work["doi"]))
      end
      importer.sync_page(works, started_at: started_at)
      works.pluck("id").uniq.each_slice(OpenAlexSoftwareImporter::HYDRATION_BATCH_SIZE) { |ids| importer.sync(ids) }
      count += works.size
    end
    count
  end
end
