class RepositorySubmission
  attr_reader :project, :login, :owner

  def initialize(value)
    return unless value.is_a?(String) && value.bytesize.between?(1, 2000)

    uri = URI.parse(value.strip)
    return unless %w[http https].include?(uri.scheme) && uri.host && uri.port == uri.default_port && !uri.userinfo

    host = uri.host.downcase.delete_prefix("www.")
    path = uri.path.downcase.delete_suffix("/")
    if host == "github.com" && (match = path.match(%r{\A/(?:orgs/)?([a-z0-9-]+)\z}))
      name = match[1]
      return unless MetadataRepositoryImporter.valid_github_owner?(name)
      return if MetadataRepositoryImporter::GITHUB_RESERVED_OWNERS.include?(name)

      @login = name
    else
      @url = RepositoryUrlNormalizer.normalize(value)
    end
  rescue URI::InvalidURIError
    nil
  end

  def submit
    return submit_repository(verify: true) unless login

    @owner = Host.find_by_name("GitHub")&.owners&.find_by("lower(login) = ?", login)
    return false if owner && (owner.hidden? || owner.kind == "user")

    ImportSubmittedOrganizationWorker.perform_async(login)
    true
  end

  def submit_repository(verify: false)
    return false unless @url

    discovery = ExternalRepositoryDiscovery.new
    return false unless discovery.supported_repository?(@url) && !discovery.hidden_namespace?(@url)

    matches = Project.matching_repository_url(@url).limit(2).to_a
    return false if matches.many?
    return false if matches.empty? && verify && !repository_exists?

    @project = matches.first || Project.create(url: @url)
    return false unless project.persisted? && !project.canonical_project_id && !project.hidden_owner?

    project.sync_async if project.previously_new_record?
    true
  end

  def repository_exists?
    lookup = "https://repos.ecosyste.ms/api/v1/repositories/lookup?url=#{CGI.escape(@url)}"
    Project.ecosystem_http_get(lookup, timeout: 10).success?
  rescue Faraday::Error
    false
  end
end
