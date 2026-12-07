require "uri"

class OpenAlexApiClient
  BASE_URL = "https://api.openalex.org"
  PER_PAGE = 100
  DOIS_PER_REQUEST = 100
  DOI_PATTERN = /\A10\.\d{4,9}\/\S+\z/i
  DOI_IMAGE_URL_PATTERN = %r{
    \Ahttps?://(?:www\.|dx\.)?doi\.org/\S+\.(?:gif|jpe?g|png|svg|webp)(?:[?#]\S*)?\z
  }ix
  DOI_IMAGE_SUFFIX_PATTERN = /\.(?:gif|jpe?g|png|svg|webp)\z/i
  RETRY_STATUSES = [429, 500, 502, 503, 504].freeze
  MAX_RETRY_INTERVAL = 5

  class RequestError < StandardError
    attr_reader :status, :retry_at, :reason

    def initialize(message, status: nil, retry_at: nil, reason: nil)
      @status = status
      @retry_at = retry_at
      @reason = reason
      super(message)
    end

    def terminal?
      [400, 401, 403].include?(status) || reason == "Plan upgrade required"
    end
  end

  attr_reader :api_key, :connection

  def initialize(api_key: ENV["OPENALEX_API_KEY"], connection: nil)
    raise ArgumentError, "OPENALEX_API_KEY is required" if api_key.blank?

    @api_key = api_key
    @connection = connection || build_connection
  end

  def each_topic_page
    return enum_for(:each_topic_page) unless block_given?

    cursor = "*"
    loop do
      page = get("topics", cursor: cursor, per_page: PER_PAGE)
      yield page.fetch("results")
      cursor = page.dig("meta", "next_cursor")
      break if cursor.blank?
    end
  end

  TOPIC_FIELDS = "id,doi,display_name,type,primary_topic,topics"

  def works_by_dois(dois, select: TOPIC_FIELDS)
    works_by_normalized_dois(dois.filter_map { |doi| normalize_doi(doi) }, select: select)
  end

  def works_by_normalized_dois(dois, select: TOPIC_FIELDS, include_xpac: nil)
    dois.uniq.each_slice(DOIS_PER_REQUEST).flat_map do |batch|
      works_for_doi_batch(batch, select: select, include_xpac: include_xpac)
    end
  end

  def works_for_doi_batch(batch, **options)
    get(
      "works",
      { filter: "doi:#{batch.join('|').gsub(',', '%2C')}", per_page: PER_PAGE, **options }.compact
    ).fetch("results")
  rescue RequestError => error
    raise unless error.status == 400

    if batch.one?
      warn "Skipping OpenAlex DOI #{batch.first.inspect}: #{error.message}"
      return []
    end

    warn "OpenAlex rejected a batch of #{batch.length} DOIs; splitting the batch"
    midpoint = batch.length / 2
    works_for_doi_batch(batch.first(midpoint), **options) +
      works_for_doi_batch(batch.drop(midpoint), **options)
  end

  def get(path, params = {})
    response = connection.get(path, params.merge(api_key: api_key))
    unless response.success?
      Rails.logger.warn("OpenAlex request failed: status=#{response.status}")
      reason, diagnostic = error_details(response)
      detail = ": #{diagnostic}" if diagnostic.present?
      raise RequestError.new(
        "OpenAlex request failed with HTTP #{response.status}#{detail}",
        status: response.status, retry_at: retry_at(response), reason: reason
      )
    end

    JSON.parse(response.body)
  rescue JSON::ParserError
    raise RequestError, "OpenAlex returned invalid JSON"
  rescue Faraday::Error => error
    raise RequestError, "OpenAlex request failed: #{error.class}"
  end

  def error_details(response)
    body = JSON.parse(response.body)
    return [nil, nil] unless body.is_a?(Hash)
    reason = body["error"] if body["error"].is_a?(String)
    diagnostic = [reason, body["message"]].grep(String).reject(&:blank?).uniq.join(": ")
    [api_key, URI.encode_www_form_component(api_key)].uniq.each do |secret|
      reason = reason&.gsub(secret, "[REDACTED]")
      diagnostic = diagnostic.gsub(secret, "[REDACTED]")
    end
    [reason, diagnostic.gsub(/[[:cntrl:]]/, " ").squish.truncate(200)]
  rescue JSON::ParserError, TypeError
    [nil, nil]
  end

  def retry_at(response)
    value = response.headers["retry-after"].to_s.strip
    retry_after = if value.match?(/\A[0-9]{1,9}\z/)
      Time.current + value.to_i
    elsif value.present?
      Time.httpdate(value) rescue nil
    end
    reset = response.headers["x-ratelimit-reset"].to_s
    if response.status == 429 && response.headers["x-ratelimit-remaining"].to_s == "0" && reset.match?(/\A[0-9]{1,9}\z/)
      [retry_after, Time.current + reset.to_i].compact.max
    else
      retry_after
    end
  end

  def normalize_doi(value)
    normalized = value.to_s.strip
    return if normalized.match?(DOI_IMAGE_URL_PATTERN)

    normalized = normalized.downcase
      .sub(%r{\Ahttps?://(?:dx\.)?doi\.org/}, "")
      .sub(/\Adoi:\s*/, "")
      .sub(/[.,;:]+\z/, "")
    normalized = URI::DEFAULT_PARSER.unescape(normalized)
    normalized = strip_unmatched_closing_delimiters(normalized)
    return if normalized.match?(DOI_IMAGE_SUFFIX_PATTERN)
    normalized if normalized.match?(DOI_PATTERN)
  end

  def strip_unmatched_closing_delimiters(value)
    {
      ")" => "(",
      "]" => "[",
      "}" => "{",
    }.each do |closing, opening|
      value = value.chop while value.end_with?(closing) && value.count(closing) > value.count(opening)
    end
    value
  end

  def build_connection
    Faraday.new(url: BASE_URL) do |faraday|
      faraday.headers["User-Agent"] = "science.ecosyste.ms"
      faraday.request :instrumentation
      faraday.request :retry,
        max: 2,
        max_interval: MAX_RETRY_INTERVAL,
        interval: 0.5,
        interval_randomness: 0.5,
        backoff_factor: 2,
        retry_statuses: RETRY_STATUSES,
        retry_block: ->(env:, will_retry_in:, **) {
          Rails.logger.warn("OpenAlex retry: status=#{env.status.inspect} delay_seconds=#{will_retry_in.round(3)}")
        }
      faraday.response :follow_redirects
      faraday.adapter Faraday.default_adapter
    end
  end
end
