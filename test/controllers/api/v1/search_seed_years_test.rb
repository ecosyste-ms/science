require "test_helper"

class Api::V1::SearchSeedYearsTest < ActionDispatch::IntegrationTest
  test "version sync separates legacy dates, catalogue fallbacks and coincident source dates through both APIs" do
    owner = project("sync")
    registry = PackageRegistry.create!(name: "pypi.org", url: "https://pypi.org", ecosystem: "PyPI", purl_type: "pypi")
    url = "https://packages.ecosyste.ms/api/v1/registries/pypi.org/packages/tool/versions"
    tool = package(owner, registry, "tool", "versions_url" => url, "first_release_published_at" => "2000-01-01T00:00:00Z")
    date = "2026-01-01T00:00:00Z"
    payload = { "id" => 10, "number" => "1.0", "created_at" => date, "published_at" => date, "metadata" => { "tag" => "v1" } }
    query = { sort: "created_at", order: "asc", per_page: "100", page: "1" }
    stub_request(:get, url).with(query: query).to_return(
      { body: [payload].to_json },
      { body: [payload.merge("registry_published_at" => nil)].to_json }
    )
    SyncPackageVersionsWorker.new.perform(tool.id)
    version = tool.package_versions.sole
    assert_nil version.publication_evidence
    get api_v1_package_version_url(tool, version)
    assert_response :success
    assert_equal "unknown", response.parsed_body.fetch("published_at_source")
    year = package_year
    assert_nil year["earliest_release_at"]
    assert_nil year["suggested_start_year"]
    assert_equal 1, year["evidence"].last.fetch("unverified_records")

    travel 2.days do
      SyncPackageVersionsWorker.new.perform(tool.id)
      assert_equal({ "registry_published_at" => nil }, version.reload.publication_evidence)
      get api_v1_package_versions_url(tool)
      assert_response :success
      row = response.parsed_body.sole
      assert_nil row.fetch("registry_published_at")
      assert_equal "catalogue", row.fetch("published_at_source")
      assert_equal Time.iso8601(date), Time.iso8601(row.fetch("published_at"))
      assert_equal row["published_at"], row["ecosystems_created_at"]
      assert_equal payload["metadata"], row["metadata"]
      year = package_year
      assert_nil year["earliest_release_at"]
      assert_nil year["suggested_start_year"]
      assert_equal 1, year["evidence"].last.fetch("fallback_records")
      assert_equal 0, year["evidence"].last.fetch("dated_records")
    end

    since = (Time.iso8601(tool.reload.version_sync_state.fetch("synced_through")) - 5.minutes).iso8601
    stub_request(:get, url).with(query: query.merge(updated_after: since))
      .to_return(body: [payload.merge("registry_published_at" => date)].to_json)
    travel 4.days do
      SyncPackageVersionsWorker.new.perform(tool.id)
      assert_equal Time.iso8601(date), Time.iso8601(version.reload.registry_published_at)
      get api_v1_package_version_url(tool, version)
      assert_response :success
      assert_equal "adapter", response.parsed_body.fetch("published_at_source")
      assert_equal Time.iso8601(date), Time.iso8601(response.parsed_body.fetch("registry_published_at"))
      year = package_year
      assert_equal date, year["earliest_release_at"]
      assert_equal 2025, year["suggested_start_year"]
      assert_equal [false, true], year["evidence"].pluck("supports_bound")
    end

    registry.update!(ecosystem: "Docker")
    year = package_year
    assert_nil year["earliest_release_at"]
    assert_nil year["suggested_start_year"]
    assert_equal false, year["evidence"].last["supports_bound"]
  end

  def package_year
    get "/api/v1/projects/search_seeds"
    assert_response :success
    response.parsed_body.sole.fetch("packages").sole.fetch("search_year")
  end

  test "retains release evidence and only suggests a bound for completed dated histories" do
    complete = project("complete")
    release(complete, "v1", "2012-05-01", tag_date: "2011-06-01")
    release(complete, "v2", "2020-01-01", tag_date: "2020-01-01")
    incomplete = project("incomplete")
    release(incomplete, "v2", "2020-01-01", tag_date: "2020-01-01")
    incomplete.update!(release_sync_state: incomplete.release_sync_state.deep_merge("tags" => { "page" => 2 }))
    undated = project("undated")
    release(undated, "v1", "2010-01-01", tag_date: "2010-01-01")
    release(undated, "v2", nil, tag_date: nil)
    stale = project("stale")
    release(stale, "v1", "2015-01-01", tag_date: "2015-01-01")
    stale.update!(repository: stale.repository.merge("tags_url" => "https://repos.example/changed/tags"))
    missing = Project.create!(url: "https://github.com/seed-years/missing", science_score: 50)
    conflicted = project("conflicted")
    release(conflicted, "v1", "2015-01-01", tag_date: "2015-01-01")
    conflicted.update!(release_sync_state: conflicted.release_sync_state.deep_merge("releases" => { "conflicts" => 1 }))
    tags_only = project("tags-only")
    tags_only.releases.create!(tag_name: "v1", tag_published_at: "2007-01-01", tag_fetched_at: Time.current)

    get "/api/v1/projects/search_seeds"

    assert_response :success
    records = response.parsed_body.index_by { |item| item.fetch("project_id") }
    assert_equal 2010, records.fetch(complete.id).dig("search_year", "suggested_start_year")
    assert_equal "2011-06-01T00:00:00Z", records.fetch(complete.id).dig("search_year", "earliest_release_at")
    evidence = records.fetch(complete.id).dig("search_year", "evidence")
    assert_equal %w[releases.tag_published_at releases.published_at], evidence.pluck("source")
    assert evidence.all? { |item| item["supports_bound"] }
    [incomplete, undated, stale, missing, conflicted].each do |item|
      assert_nil records.fetch(item.id).dig("search_year", "suggested_start_year"), item.url
    end
    assert_equal "2020-01-01T00:00:00Z", records.fetch(incomplete.id).dig("search_year", "earliest_release_at")
    assert_empty records.fetch(missing.id).dig("search_year", "evidence")
    assert_equal 2006, records.fetch(tags_only.id).dig("search_year", "suggested_start_year")
  end

  test "only complete dated version histories support package bounds" do
    owner = project("packages")
    release(owner, "v1", "2010-01-01", tag_date: "2010-01-01")
    registry = PackageRegistry.create!(name: "pypi.org", url: "https://pypi.org", ecosystem: "pypi", purl_type: "pypi")
    explicit = package(owner, registry, "explicit", "first_release_published_at" => "2008-02-03T00:00:00Z")
    complete = package(owner, registry, "complete", "versions_url" => "https://packages.ecosyste.ms/api/v1/registries/pypi.org/packages/complete/versions")
    complete.update!(version_sync_state: PackageVersionSync.new(complete).source_identity.merge(
      "page" => 1, "completed_at" => Time.current.iso8601, "synced_through" => Time.current.iso8601))
    incomplete = package(owner, registry, "incomplete")
    undated = package(owner, registry, "undated", "versions_url" => "https://packages.ecosyste.ms/api/v1/registries/pypi.org/packages/undated/versions")
    undated.update!(version_sync_state: PackageVersionSync.new(undated).source_identity.merge(
      "page" => 1, "completed_at" => Time.current.iso8601, "synced_through" => Time.current.iso8601))
    [complete, incomplete, undated].each do |item|
      PackageVersion.import!(item, { "id" => item.id, "number" => "1.0", "published_at" => "2014-01-01T00:00:00Z",
        "registry_published_at" => "2014-01-01T00:00:00Z" })
    end
    PackageVersion.import!(undated, { "id" => undated.id + 10000, "number" => "2.0" })
    owner.update!(packages: [{ "name" => "legacy", "first_release_published_at" => "2001-01-01T00:00:00Z" },
      { "name" => "invalid", "first_release_published_at" => "not a date" }])

    get "/api/v1/projects/search_seeds"

    assert_response :success
    record = response.parsed_body.sole
    assert_equal 2009, record.dig("search_year", "suggested_start_year")
    entries = record.fetch("packages").index_by { |item| item["package_id"] }
    assert_nil entries.fetch(explicit.id).dig("search_year", "suggested_start_year")
    assert_nil entries.fetch(explicit.id).dig("search_year", "earliest_release_at")
    assert_equal 2013, entries.fetch(complete.id).dig("search_year", "suggested_start_year")
    assert_nil entries.fetch(incomplete.id).dig("search_year", "suggested_start_year")
    assert_equal false, entries.fetch(incomplete.id).dig("search_year", "evidence").sole.fetch("supports_bound")
    assert_nil entries.fetch(undated.id).dig("search_year", "suggested_start_year")
    legacy = record.fetch("packages").find { |item| item["seeds"].any? { |seed| seed["value"] == "legacy" } }
    assert_nil legacy.dig("search_year", "suggested_start_year")
    assert_equal "project.packages[0].first_release_published_at", legacy.dig("search_year", "evidence").sole.fetch("source")
  end

  def project(name)
    repository = { "tags_url" => "https://repos.example/#{name}/tags", "releases_url" => "https://repos.example/#{name}/releases" }
    state = %w[tags releases].to_h { |source| [source, { "url" => repository.fetch("#{source}_url"), "page" => 1, "completed_at" => Time.current.iso8601 }] }
    Project.create!(url: "https://github.com/seed-years/#{name}", science_score: 50, repository: repository, release_sync_state: state)
  end

  def release(project, tag, date, tag_date:)
    project.releases.create!(tag_name: tag, uuid: tag, published_at: date, tag_published_at: tag_date, tag_fetched_at: Time.current)
  end

  def package(project, registry, name, metadata = {})
    Package.create!(published_by_project: project, package_registry: registry, name: name, purl: "pkg:pypi/#{name}", metadata: metadata)
  end
end
