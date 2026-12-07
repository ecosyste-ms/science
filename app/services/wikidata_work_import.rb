class WikidataWorkImport
  def self.run(client: OpenAlexApiClient.new)
    importer = OpenAlexSoftwareImporter.new
    count = 0
    scope = SoftwareRegistryReferences.available.where(source: "wikidata").where("jsonb_exists(metadata -> 'claims', 'P356')")
    scope.in_batches do |batch|
      statements = batch.pluck(Arel.sql("metadata -> 'claims' -> 'P356'"))
      dois = statements.flat_map { |claims| SoftwareRegistryReferences.references("P356", claims).pluck(:identifier) }.uniq
      next if dois.empty?
      started_at = Time.current
      works = client.works_by_normalized_dois(dois, select: OpenAlexSoftwareClient::FIELDS, include_xpac: true).select do |work|
        dois.include?(SoftwareRegistryReferences.normalized("doi", work["doi"]))
      end
      importer.sync_page(works, started_at: started_at)
      works.pluck("id").uniq.each_slice(OpenAlexSoftwareImporter::HYDRATION_BATCH_SIZE) { |ids| importer.sync(ids) }
      count += works.size
    end
    count
  end
end
