require "test_helper"
require_relative "../../script/analyze_repository_topics"

class AnalyzeRepositoryTopicsTest < ActiveSupport::TestCase
  test "reports alias matches, research files and negative indicators separately" do
    urls = %w[https://github.com/Team/Old https://github.com/Team/Survey]
    repositories = [
      { html_url: urls.first, topics: ["astronomy"] },
      { html_url: urls.last, topics: ["tutorial"], metadata: { files: { citation: "CITATION.cff", zenodo: nil } } }
    ]
    stub_request(:get, "https://repos.ecosyste.ms/api/v1/topics/astronomy")
      .with(query: { per_page: "100", sort: "created_at", order: "desc", fork: "false", archived: "false" })
      .to_return(body: { repositories: repositories }.to_json)
    entries = urls.map { |url| { input_url: url, normalized_url: url.downcase, matches: [] } }
    entries.first[:matches] << { source: "repository_alias", project: { id: 7 } }
    stub_request(:post, "https://science.ecosyste.ms/api/v1/projects/bulk_lookup")
      .with(body: { repository_urls: urls }.to_json).to_return(body: entries.to_json)

    output = StringIO.new
    RepositoryTopicSurvey.new.run(["astronomy"], output: output)
    existing, candidate = output.string.lines.map { |line| JSON.parse(line) }
    assert existing.fetch("matched")
    refute candidate.fetch("matched")
    assert_equal urls.last.downcase, candidate.fetch("url")
    assert_equal ["citation"], candidate.fetch("files")
    assert_equal "topic:tutorial", candidate.fetch("negative")
  end
end
