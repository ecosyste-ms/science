class PackageDependentCounts
  FIELDS = %w[dependent_packages_count dependent_repos_count].freeze

  def self.refresh(packages, client)
    result = { selected: packages.size, updated: 0, unchanged: 0, skipped: [] }
    return result if packages.empty?

    records = client.bulk_lookup(packages.map(&:purl)).group_by { |record| record["id"] }
    packages.each do |package|
      matches = records.fetch(package.ecosystems_id, [])
      unless matches.one? && matches.first["purl"] == package.purl &&
          FIELDS.all? { |field| matches.first[field].is_a?(Integer) && matches.first[field] >= 0 }
        result[:skipped] << package.id
        next
      end

      counts = matches.first.slice(*FIELDS)
      total = counts.fetch("dependent_repos_count")
      if package.metadata.slice(*FIELDS) == counts && package.general_dependent_repositories_count == total
        result[:unchanged] += 1
        next
      end

      # Avoid overwriting a concurrent metadata sync or reindexing unchanged search terms.
      updated = Package.where(id: package.id, updated_at: package.updated_at, ecosystems_sync_started_at: nil)
        .update_all(["metadata = metadata || ?::jsonb, general_dependent_repositories_count = ?, updated_at = ?",
          counts.to_json, total, Time.current])
      if updated == 1
        result[:updated] += 1
      else
        result[:skipped] << package.id
      end
    end
    result
  end
end
