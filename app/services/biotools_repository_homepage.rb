class BiotoolsRepositoryHomepage
  COOLDOWN_KEY = "science:#{Rails.env}:biotools-homepage"
  class LookupError < StandardError; end
  class RateLimited < LookupError
    attr_reader :retry_at

    def initialize(retry_at)
      @retry_at = retry_at
      super("GitHub homepage requests deferred until #{retry_at.iso8601}")
    end
  end

  def self.check_cooldown!(until_time: nil)
    timestamp = Sidekiq.redis do |redis|
      # Concurrent throttles can extend the deadline.
      redis.call("ZADD", COOLDOWN_KEY, "GT", until_time.to_f, "retry_at") if until_time
      redis.call("ZSCORE", COOLDOWN_KEY, "retry_at")
    end
    raise RateLimited, Time.at(timestamp.to_f).utc if timestamp && timestamp.to_f > Time.current.to_f
  end

  def self.retry_time(value)
    delay = value.to_s.strip
    deadline = delay.match?(/\A[0-9]+\z/) ? Time.current + delay.to_i : Time.httpdate(delay)
    [deadline, 1.second.from_now].max
  rescue ArgumentError
    1.hour.from_now
  end

  def self.from(entity)
    return if Array(entity["link"]).any? { |link| link.is_a?(Hash) && Array(link["type"]).include?("Repository") }
    url = entity["homepage"]
    root = repository_root(url)
    new(url, root) if root
  end

  def self.repository_root(url)
    return unless url.is_a?(String) && url.length.between?(1, 2000)
    uri = URI.parse(url)
    return unless %w[http https].include?(uri.scheme) && uri.port == uri.default_port && uri.userinfo.nil?
    return unless %w[github.com www.github.com].include?(uri.host.to_s.downcase)
    return unless uri.path.match?(%r{\A/[a-z0-9-]+/[a-z0-9_.-]+/?\z}i)
    root = MetadataRepositoryImporter.normalize_github_url(uri)
    root if root && !%w[. ..].include?(root.split("/").last)
  rescue URI::Error
    nil
  end

  attr_reader :url, :root

  def initialize(url, root)
    @url = url
    @root = root
  end

  def resolve
    current = root
    seen = []
    while current && !seen.include?(current) && seen.size < 5
      seen << current
      self.class.check_cooldown!
      response = Faraday.head(current)
      retry_after = response.headers["retry-after"]
      if response.status == 429 || ([403, 503].include?(response.status) && retry_after.present?)
        self.class.check_cooldown!(until_time: self.class.retry_time(retry_after))
      end
      return current if response.status == 200
      return if [404, 410, 451].include?(response.status)
      unless [301, 302, 303, 307, 308].include?(response.status)
        raise LookupError, "GitHub repository lookup returned HTTP #{response.status}"
      end
      location = response.headers["location"].presence
      return unless location
      current = self.class.repository_root(URI.join(current, location).to_s)
    end
    nil
  rescue URI::Error
    nil
  end
end
