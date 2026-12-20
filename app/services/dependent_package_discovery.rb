class DependentPackageDiscovery
  KINDS = {
    "pypi" => %w[runtime], "julia" => %w[runtime],
    "cran" => %w[imports depends], "bioconductor" => %w[imports depends]
  }.freeze
  SORTS = %w[stargazers_count latest_release_published_at].freeze
  POOL_SIZE = 100
  REGISTRIES = %w[pypi.org cran.r-project.org bioconductor.org juliahub.com].freeze

  def self.import_all(registries = REGISTRIES, time: Time.current)
    registries.map do |name|
      new(name).import(time: time)
    rescue PackagesApiClient::RequestError, ActiveRecord::RecordNotFound => error
      warn "Dependent candidates for #{name}: #{error.message}"
      { registry: name, error: error.message }
    end
  end

  def initialize(registry, client: PackagesApiClient.new(retry_requests: false))
    @registry = PackageRegistry.find_by!("lower(name) = ?", registry.downcase)
    @kinds = KINDS.fetch(@registry.ecosystem) { raise ArgumentError, "Unsupported ecosystem" }
    @client = client
  end

  def matched
    @registry.packages.where(ecosystems_sync_status: "matched").where.not(ecosystems_id: nil).where.not(purl: nil)
  end

  def pool_ids
    matched.by_publisher_science_score.merge(Project.active).limit(POOL_SIZE).pluck("packages.id")
  end

  def refresh_counts(after_id: nil)
    scope = after_id ? matched.where("packages.id > ?", Integer(after_id)) : matched.where(id: pool_ids)
    packages = scope.order(:id).limit(POOL_SIZE).to_a
    result = PackageDependentCounts.refresh(packages, @client)
    after_id ? result.merge(last_id: packages.last&.id) : result
  end

  def seeds(limit, offset: 0)
    packages = Package.ranked_by_scientific_dependents(package_ids: pool_ids)
      .except(:preload, :order)
    packages.filter_map do |package|
      scientific = package.scientific_dependents_count
      total = package.general_dependent_repositories_count
      dependents = package.metadata["dependent_packages_count"]
      next unless dependents.is_a?(Integer) && dependents.positive?
      # Independent snapshots can put the scientific count above the total.
      next unless total && scientific.between?(3, total)

      { name: package.name, publisher_id: package.published_by_project_id,
        science_score: package.repository_science_score, scientific_repositories: scientific,
        total_repositories: total, dependent_packages: dependents,
        rank: package.repository_science_score * scientific / total.to_f }
    end.sort_by { |seed| [-seed[:rank], -seed[:dependent_packages], seed[:name]] }
      .uniq { |seed| seed[:publisher_id] }.rotate(offset).first(limit)
  end

  def report(limit: 5, offset: 0)
    limit = Integer(limit)
    raise ArgumentError, "limit must be between 1 and 10" unless limit.between?(1, 10)

    selected = seeds(limit, offset: offset)
    repositories = collect_repositories(selected)
    urls = repositories.keys
    candidates = (urls - known_urls(urls) - hidden_owner_urls(urls)).map do |url|
      evidence = repositories.fetch(url).map do |(seed, name, kind), sorts|
        { seed: seed, package: name, kind: kind, sorts: sorts.uniq }
      end
      { url: url, seed_count: evidence.pluck(:seed).uniq.size, evidence: evidence }
    end
    { registry: @registry.name, seeds: selected, eligible_repositories: repositories.size,
      candidates: candidates.sort_by { |entry| [-entry[:seed_count], entry[:url]] } }
  end

  def import(limit: 2, time: Time.current)
    result = report(limit: limit, offset: time.to_i / 3600 * limit)
    discovery = ExternalRepositoryDiscovery.new
    stats = { registry: @registry.name, seeds: result[:seeds].pluck(:name),
      candidates: result[:candidates].size, created: 0, failed: [] }
    result[:candidates].pluck(:url).each do |url|
      stats[:created] += 1 if discovery.candidate_url(url) && RepositoryTopics.create_project(url)
    rescue ArgumentError, ActiveRecord::ActiveRecordError => error
      stats[:failed] << url
      warn "Dependent candidate #{url}: #{error.message}"
    end
    stats
  end

  def collect_repositories(selected)
    repositories = {}
    selected.product(@kinds, SORTS).each do |seed, kind, sort|
      rows = @client.dependent_packages(registry: @registry.name, name: seed[:name], kind: kind, sort: sort)
      rows.each do |row|
        url = candidate_url(row)
        next unless url

        evidence = (repositories[url] ||= {})
        key = [seed[:name], row["name"], kind]
        (evidence[key] ||= []) << sort
      end
    end
    repositories
  end

  def candidate_url(row)
    repo = row["repo_metadata"]
    return unless row["status"].blank? && row["name"].present? && repo.is_a?(Hash)
    return unless repo["fork"] == false && repo["archived"] == false

    urls = [row["repository_url"], repo["html_url"]].map do |value|
      return unless value.is_a?(String) && value.match?(%r{\Ahttps?://github\.com/[\w-]+/[\w.-]+/?\z}i)
      RepositoryUrlNormalizer.normalize(value)
    end
    urls.first if urls.first == urls.last
  end

  def known_urls(urls)
    variants = urls.flat_map { |url| Project.repository_url_variants(url) }
    (Project.where(url: variants).pluck(:url) + ProjectRepositoryAlias.where(url: variants).pluck(:url))
      .map { |url| RepositoryUrlNormalizer.normalize(url) }
  end

  def hidden_owner_urls(urls)
    by_login = urls.group_by { |url| URI.parse(url).path.split("/")[1] }
    hidden = Owner.hidden.on_github.where("lower(login) IN (?)", by_login.keys).pluck(:login)
    by_login.values_at(*hidden.map(&:downcase)).flatten
  end
end
