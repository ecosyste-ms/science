require "test_helper"
require "rake"
require_relative "../support/biotools_pipeline"

class ExternalScoreReviewTest < ActiveSupport::TestCase
  include BiotoolsPipeline

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("external_software:score_review")
  end

  def review(**options)
    keys = %w[MIN_SCORE MAX_SCORE LIMIT AFTER]
    original = ENV.to_h.slice(*keys)
    keys.each { |key| ENV[key] = options[key.downcase.to_sym]&.to_s }
    task = Rake::Task["external_software:score_review"]
    task.reenable
    JSON.parse(capture_io { task.invoke }.first)
  ensure
    keys.each { |key| ENV[key] = original[key] }
  end

  def link(project, source, identifier, match: "matched", status: "ok", metadata: {}, retrieved: true)
    record = ExternalSoftwareRecord.create!(source: source, identifier: identifier, status: status,
      metadata: metadata, retrieved_at: retrieved ? 1.day.ago : nil, next_refresh_at: 1.week.from_now)
    project.project_external_software_records.create!(external_software_record: record, match_status: match,
      relationship: source == "doi" ? "software" : "source_code_repository")
  end

  test "compares stored signals around the threshold and retains evidence after a failed refresh" do
    project = Project.create!(url: "https://github.com/scverse/scanpy",
      repository: { "metadata" => { "files" => { "citation" => "CITATION.cff" } } })
    project.update_science_score
    assert_equal 16, project.reload.science_score
    payload = @biotools.fetch("scanpy").merge("link" => [{ "type" => ["Repository"], "url" => project.url }])
    biotools_record("scanpy", payload: payload)
    SyncBiotoolsWorker.new.perform(["scanpy"])
    record = project.external_software_records.sole
    record.update!(next_refresh_at: 1.minute.ago)
    biotools_record("scanpy", status: 500)
    assert_raises(BiotoolsClient::Error) { SyncBiotoolsWorker.new.perform(["scanpy"]) }
    assert_equal "error", record.reload.status
    link(project, "ascl", "1010.083")
    link(project, "ascl", "1010.084")
    Project.create!(url: "https://github.com/lab/unlinked", science_score: 15)
    Project.create!(url: "https://github.com/lab/included", science_score: 20)
    Project.create!(url: "https://github.com/lab/below", science_score: 14.99)
    WebMock.reset!
    previous = project.reload.attributes
    jobs = Sidekiq::Worker.jobs.deep_dup
    result = review
    assert_equal 2, result["visible_projects"]
    assert_equal 1, result["no_external_link"]
    assert_equal 1, result["refresh_errors"]
    assert_equal({ "biotools" => 1, "ascl" => 1 }, result["confirmed_by_source"])
    assert_equal 1, result.dig("with_confirmed_match", "projects")
    assert_equal({ "has_citation_file" => 1 }, result.dig("with_confirmed_match", "present_signals"))
    assert_equal 0, result.dig("without_confirmed_match", "stored_breakdowns")
    assert_includes result["linked_projects"].sole["doi_evidence"].pluck("doi"), "10.1186/s13059-017-1382-0"
    assert_equal previous, project.reload.attributes
    assert_equal jobs, Sidekiq::Worker.jobs
    assert_not_requested :any, /.*/
  end

  test "merges repeated DOI evidence without treating software identity as a publication" do
    project = Project.create!(url: "https://github.com/lab/tool", readme: "Paper https://doi.org/10.1234/Method",
      packages: [{ "ecosystem" => "cran", "name" => "tool" }],
      brief: { "tools" => { "notebook" => [{ "name" => "Jupyter" }] } })
    project.update_science_score
    link(project, "biotools", "tool", metadata: { publication: [{ doi: "doi:10.1234/METHOD" }] })
    link(project, "doi", "10.1234/software", metadata: { datacite: { attributes: { relatedIdentifiers: [
      { relatedIdentifierType: "DOI", relatedIdentifier: "10.1234/method", relationType: "IsDescribedBy" }
    ] } } })
    result = review(min_score: 20, max_score: 101)
    example = result["linked_projects"].sole
    assert_includes example["present_signals"], "has_scientific_registry"
    assert_equal "has_publication_identifier", example.dig("suppressed_signals", "has_doi_in_readme")
    assert_equal %w[has_research_tooling], example["zero_bonus_signals"]
    method, software = example.fetch("doi_evidence")
    assert_equal "10.1234/method", method["doi"]
    assert method["in_score_identifiers"]
    assert_equal %w[publication IsDescribedBy], method["sources"].pluck("relation")
    refute software["in_score_identifiers"]
    assert_equal "software", software["sources"].sole["relation"]
  end

  test "limits detailed evidence per project while counting every source" do
    project = Project.create!(url: "https://github.com/lab/many", science_score: 18)
    20.times { |i| link(project, "doi", "10.1234/tool#{i}") }
    link(project, "ascl", "1010.085")
    result = review
    assert_equal({ "doi" => 1, "ascl" => 1 }, result["confirmed_by_source"])
    example = result["linked_projects"].sole
    assert example["records_truncated"]
    assert_equal 20, example["records"].size
    assert_nil example["doi_evidence"].first["in_score_identifiers"]
  end

  test "pagination preserves population counts and excludes hidden and unconfirmed evidence" do
    first = Project.create!(url: "https://github.com/lab/first", science_score: 17)
    second = Project.create!(url: "https://github.com/lab/second", science_score: 18)
    owner = Owner.create!(host: Host.create!(name: "GitHub"), login: "hidden")
    hidden = Project.create!(url: "https://github.com/hidden/tool", owner_record: owner, science_score: 19)
    link(hidden, "doi", "10.1234/hidden")
    owner.hide!
    link(first, "doi", "10.1234/uncertain", match: "ambiguous")
    link(first, "doi", "10.1234/gone", status: "missing")
    link(second, "doi", "10.1234/failed", status: "error", retrieved: false)
    page = review(limit: 1)
    assert_equal first.id, page["next_after"]
    assert_equal 1, page["ambiguous"]
    assert_equal 1, page["missing"]
    assert_equal 1, page["refresh_errors"]
    assert_empty page["confirmed_by_source"]
    assert_empty page["linked_projects"].sole["doi_evidence"]
    following = review(limit: 1, after: page["next_after"])
    assert_equal second.id, following["linked_projects"].sole["id"]
    assert_nil following["next_after"]
    assert_equal 2, following.dig("without_confirmed_match", "projects")
    assert_raises(ArgumentError) { review(limit: 101) }
    assert_raises(ArgumentError) { review(min_score: 20, max_score: 20) }
  end
end
