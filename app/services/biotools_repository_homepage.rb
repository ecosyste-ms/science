class BiotoolsRepositoryHomepage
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
      response = Faraday.head(current)
      return current if response.status == 200
      return if [404, 410, 451].include?(response.status)
      unless [301, 302, 303, 307, 308].include?(response.status)
        raise BiotoolsClient::Error, "GitHub repository lookup returned HTTP #{response.status}"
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
