require "active_support"
require "active_support/core_ext/object/blank"
require "faraday"
require "json"
require_relative "../app/services/science_score_calculator"
require_relative "../app/services/repository_topics"

class RepositoryTopicSurvey
  Repository = Data.define(:repository, :url, :description)

  def run(topics = RepositoryTopics::TOPICS, output: $stdout)
    topics.each do |topic|
      response = Faraday.get(RepositoryTopics.url(topic))
      repositories = parse(response).fetch("repositories")
      urls = repositories.map { |repo| repo.fetch("html_url") }
      next if urls.empty?

      lookup = Faraday.post("https://science.ecosyste.ms/api/v1/projects/bulk_lookup",
        JSON.generate(repository_urls: urls), "Content-Type" => "application/json")
      entries = parse(lookup)
      raise "Unexpected lookup results for #{topic}" unless entries.map { |row| row.fetch("input_url") } == urls

      repositories.zip(entries).each do |repo, entry|
        url = entry.fetch("normalized_url")
        files = repo.dig("metadata", "files") || {}
        indicators = ScienceScoreCalculator.new(Repository.new(repo, url, repo["description"])).check_negative_indicators
        output.puts JSON.generate(topic: topic, url: url, matched: entry.fetch("matches").any?,
          created_at: repo["created_at"], language: repo["language"], description: repo["description"],
          files: %w[citation codemeta zenodo].select { |key| files[key].present? }, negative: indicators[:details])
      end
    end
  end

  def parse(response)
    raise "#{response.env.url} returned #{response.status}" unless response.success?
    JSON.parse(response.body)
  end
end

RepositoryTopicSurvey.new.run(ARGV.empty? ? RepositoryTopics::TOPICS : ARGV) if $PROGRAM_NAME == __FILE__
