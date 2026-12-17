class RepositoryTopics
  # Selected from the tags of 80 JOSS papers published most recently on 2026-12-17.
  TOPICS = %w[
    astronomy neuroimaging computational-chemistry spatial-analysis power-systems
    neuroscience bioinformatics eye-tracking combinatorial-optimization tensor-decomposition
    computational-pathology digital-pathology experimental-design bayesian-inference simulation-based-inference
    genomics immunotherapy materials-science biomedical-imaging room-acoustics
    oceanography movement-ecology population-genetics remote-sensing biodiversity
    hydrogeology geochemistry pangenomics comparative-genomics geophysics
    uncertainty-quantification earth-observation exoplanets atomistics survival-analysis
    scientific-visualization photovoltaics chemometrics spectroscopy dynamical-systems
    astrophysics gravitational-lensing computational-geometry scientific-workflows molecular-dynamics
    tomography epidemiology industrial-ecology electroencephalography electrophysiology
  ].freeze

  def self.url(topic)
    "https://repos.ecosyste.ms/api/v1/topics/#{URI.encode_uri_component(topic)}?per_page=100&sort=created_at&order=desc&fork=false&archived=false"
  end

  def self.batch(time)
    offset = (time.to_i / 3600 * 2) % TOPICS.size
    TOPICS.rotate(offset).first(2)
  end

  def self.import(time: Time.current)
    topics = batch(time)
    discovery = ExternalRepositoryDiscovery.new
    stats = { topics: topics, created: 0, failed_topics: [] }
    topics.each do |topic|
      response = Project.ecosystem_http_get(url(topic), timeout: 30)
      raise ArgumentError, "HTTP #{response.status}" unless response.success?
      page = JSON.parse(response.body)
      raise ArgumentError, "invalid topic response" unless page.is_a?(Hash)

      repositories = page.fetch("repositories")
      raise ArgumentError, "invalid page" unless repositories.is_a?(Array) && repositories.size <= 100

      urls = repositories.filter_map do |repo|
        next unless repo.is_a?(Hash) && !repo["fork"] && !repo["archived"]
        discovery.candidate_url(repo["html_url"])
      rescue ArgumentError, ActiveRecord::ActiveRecordError => error
        stats[:failed_topics] << topic
        warn "Topic #{topic} candidate: #{error.message}"
        nil
      end.uniq
      new_urls(urls).each do |url|
        stats[:created] += 1 if create_project(url)
      rescue ArgumentError, ActiveRecord::ActiveRecordError => error
        stats[:failed_topics] << topic
        warn "Topic #{topic} repository #{url}: #{error.message}"
      end
    rescue Faraday::Error, JSON::ParserError, KeyError, ArgumentError, ActiveRecord::ActiveRecordError => error
      stats[:failed_topics] << topic
      warn "Topic #{topic}: #{error.message}"
    end
    stats[:failed_topics].uniq!
    stats
  end

  def self.new_urls(urls)
    variants = urls.flat_map { |url| Project.repository_url_variants(url) }
    existing = Project.where(url: variants).pluck(:url)
    existing.concat(ProjectRepositoryAlias.where(url: variants).pluck(:url))
    urls - existing.map { |url| RepositoryUrlNormalizer.normalize(url) }
  end

  def self.create_project(url)
    return if Project.new(url: url).hidden_owner?
    Project.transaction(requires_new: true) do
      project = Project.create_or_find_by!(url: url)
      next unless project.previously_new_record?
      ExternalProjectSync.request(project.id)
      true
    end
  end
end
