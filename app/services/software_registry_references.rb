class SoftwareRegistryReferences
  PROPERTIES = { "P6830" => "swmath", "P9712" => "rrid", "P356" => "doi", "P10283" => "openalex" }.freeze
  SCHEMES = (%w[wikidata name] + PROPERTIES.values).freeze

  def self.identifier(scheme, value)
    raise ArgumentError, "invalid identifier" unless value.is_a?(String) && value.bytesize.between?(1, 2000) && !value.include?("\0")
    value = value.strip
    case scheme
    when "name"
      name = value.unicode_normalize(:nfc).downcase.gsub(/\p{Space}+/, " ").strip
      raise ArgumentError, "invalid name" if name.empty? || name.bytesize > 2000
      name
    when "openalex" then OpenAlexSoftwareClient.identifier(value)
    when "swmath"
      SwmathClient.identifier(value.sub(/\A0+(?=[0-9])/, ""))
    when *SCHEMES then SoftwareIdentifier.normalize(value, scheme)
    else raise ArgumentError, "unsupported registry scheme"
    end
  end

  def self.normalized(scheme, value)
    identifier(scheme, value)
  rescue ArgumentError
    nil
  end

  def self.claims(record)
    data = record.metadata["claims"]
    return [] unless data.is_a?(Hash)
    PROPERTIES.keys.flat_map do |property|
      references(property, data[property])
    end
  end

  def self.references(property, statements)
    scheme = PROPERTIES.fetch(property)
    Array.wrap(statements).filter_map do |statement|
      next unless statement.is_a?(Hash) && %w[normal preferred].include?(statement["rank"])
      snak = statement["mainsnak"]
      next unless snak.is_a?(Hash) && snak["snaktype"] == "value" && snak["datavalue"].is_a?(Hash)
      id = normalized(scheme, snak["datavalue"]["value"])
      { scheme: scheme, identifier: id, property: property, statement: statement } if id
    end
  end

  def self.names(record)
    %w[labels aliases].flat_map do |field|
      translations = record.metadata[field]
      next [] unless translations.is_a?(Hash)
      translations.values.flat_map { |entry| Array.wrap(entry) }.filter_map do |entry|
        normalized("name", entry["value"]) if entry.is_a?(Hash)
      end
    end
  end

  def self.keys(record)
    case record.source
    when "wikidata"
      identifiers = claims(record).map { |ref| "#{ref[:scheme]}:#{ref[:identifier]}" }
      (identifiers + names(record).map { |name| "name:#{name}" }).uniq.sort
    when "openalex"
      doi = normalized("doi", record.metadata.dig("openalex", "doi"))
      doi ? ["doi:#{doi}"] : []
    else []
    end
  end

  def self.available
    ExternalSoftwareRecord.where(status: %w[ok error]).where.not(retrieved_at: nil)
  end

  def self.matching_keys(scope, keys)
    return scope.none if keys.empty?
    scope.where("registry_keys && ARRAY[?]::text[]", keys)
  end

  def self.lookup(scheme:, value:, after_id: 0, limit: 10)
    id = identifier(scheme, value)
    after_id = Integer(after_id.to_s, 10, exception: false)
    limit = Integer(limit.to_s, 10, exception: false)
    raise ArgumentError, "invalid after_id" unless after_id&.between?(0, 2**63 - 1)
    raise ArgumentError, "limit must be between 1 and 25" unless limit&.between?(1, 25)
    scope = available.where(source: "wikidata").where("id > ?", after_id)
    if scheme == "wikidata"
      scope = scope.where(identifier: id)
    else
      keys = ["#{scheme}:#{id}"]
      if scheme == "openalex"
        work = available.find_by(source: "openalex", identifier: id)
        keys.concat(work.registry_keys) if work
      end
      scope = matching_keys(scope, keys)
    end
    rows = scope.order(:id).limit(limit + 1).to_a
    page = rows.first(limit)
    refs = page.to_h { |record| [record.id, claims(record)] }
    targets = linked_records(refs.values.flatten)
    products = page.map do |record|
      {
        qid: record.identifier, record_url: record.record_url, revision: record.metadata["lastrevid"],
        labels: record.metadata.fetch("labels", {}), aliases: record.metadata.fetch("aliases", {}),
        licences: record.metadata.dig("claims", "P275") || [],
        references: refs.fetch(record.id).map { |ref| ref.merge(records: targets.fetch([ref[:scheme], ref[:identifier]], [])) }
      }
    end
    { products: products, next_after_id: (page.last.id if rows.size > limit) }
  end

  def self.linked_records(references)
    targets = Hash.new { |h, k| h[k] = [] }
    references.group_by { |ref| ref[:scheme] }.each do |scheme, group|
      ids = group.pluck(:identifier).uniq
      available.where(source: scheme, identifier: ids).order(:id).each do |record|
        targets[[scheme, record.identifier]] << summary(record)
      end
      next unless scheme == "doi"
      matching_keys(available.where(source: "openalex"), ids.map { |id| "doi:#{id}" }).order(:id).each do |record|
        doi = normalized("doi", record.metadata.dig("openalex", "doi"))
        targets[[scheme, doi]] << summary(record)
      end
    end
    targets
  end

  def self.summary(record)
    result = { scheme: record.source, identifier: record.identifier, record_url: record.record_url }
    if record.source == "openalex"
      result[:work] = record.metadata.fetch("openalex").slice("display_name", "type", "doi")
    end
    result
  end
end
