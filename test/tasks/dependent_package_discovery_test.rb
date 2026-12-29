require "test_helper"
require "rake"

class DependentPackageDiscoveryTest < ActiveSupport::TestCase
  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("packages:dependent_candidates")
    @registry = PackageRegistry.create!(name: "pypi.org", url: "https://pypi.org", ecosystem: "pypi", purl_type: "pypi")
    @users = 4.times.map { |i| Project.create!(url: "https://github.com/lab/user#{i}", science_score: 35) }
  end

  def seed(name, id, score: 60, total: 10)
    project = Project.create!(url: "https://github.com/lab/#{name}", science_score: score, archived: false)
    package = @registry.packages.create!(name: name, purl: "pkg:#{@registry.purl_type}/#{name}",
      ecosystems_id: id, ecosystems_sync_status: "matched", published_by_project: project,
      metadata: { "dependent_repos_count" => total, "dependent_packages_count" => 42, "description" => "tool" })
    @users.each do |user|
      user.project_dependencies.create!(package: package, direct: true, package_name: name, ecosystem: @registry.ecosystem)
    end
    package
  end

  def run_task(name, limit: 5, after_id: nil)
    original = %w[REGISTRY LIMIT AFTER_ID].index_with { |key| ENV[key] }
    ENV["REGISTRY"] = @registry.name.upcase
    ENV["LIMIT"] = limit.to_s
    ENV["AFTER_ID"] = after_id&.to_s
    task = Rake::Task["packages:#{name}"]
    task.reenable
    JSON.parse(capture_io { task.invoke }.first)
  ensure
    original.each { |k, v| ENV[k] = v }
  end

  def row(name)
    url = "https://github.com/Lab/#{name}"
    { name: name, repository_url: "#{url}.git", repo_metadata: { html_url: url.downcase, fork: false, archived: false } }
  end

  def dependents(name, kind, rows)
    %w[stargazers_count latest_release_published_at].each do |sort|
      stub_request(:get, "https://packages.ecosyste.ms/api/v1/registries/#{@registry.name}/packages/#{name}/dependent_packages")
        .with(query: { kind: kind, sort: sort, clickhouse: "true", per_page: "50" })
        .to_return(body: rows.to_json)
    end
  end

  test "ranks by scientific use and combines only new repositories across seeds and sorts" do
    seed("broad", 1, score: 95, total: 5000)
    seed("special", 2)
    seed("other", 3, score: 45)
    seed("inconsistent", 4, total: 2)
    @users.first.repository_aliases.create!(url: "https://github.com/lab/old")
    Owner.create!(host: Host.create!(name: "GitHub"), login: "Hidden", hidden: true)
    hidden_url = "https://github.com/hidden/secret"
    dependents("special", "runtime", [row("new"), row("single"), row("old"), row("user0"),
      row("secret").merge(repository_url: hidden_url, repo_metadata: { html_url: hidden_url, fork: false, archived: false }),
      row("fork").tap { |r| r[:repo_metadata][:fork] = true },
      row("archive").tap { |r| r[:repo_metadata][:archived] = true },
      row("mismatch").merge(repository_url: "https://github.com/another/project")])
    dependents("other", "runtime", [row("new").merge(name: "other-package")])

    assert_no_difference ["Project.count", "SyncProjectWorker.jobs.size"] do
      report = run_task("dependent_candidates", limit: 2)
      assert_equal %w[special other], report["seeds"].pluck("name")
      assert_equal 5, report["eligible_repositories"]
      assert_equal %w[https://github.com/lab/new https://github.com/lab/single], report["candidates"].pluck("url")
      candidate = report["candidates"].first
      assert_equal 2, candidate["seed_count"]
      assert_equal %w[new other-package], candidate["evidence"].pluck("package")
      assert_equal %w[stargazers_count latest_release_published_at], candidate["evidence"].first["sorts"]
    end
  end

  test "import creates and queues new candidates once and moves through the seeds each hour" do
    travel_to Time.utc(2026, 12, 20, 10, 41)
    Owner.create!(host: Host.create!(name: "GitHub"), login: "Hidden", hidden: true)
    hidden_url = "https://github.com/hidden/secret"
    %w[first second third].each_with_index do |name, index|
      seed(name, index + 1, score: 60 - index)
      dependents(name, "runtime", [row("new-#{name}"), row("user0"),
        row("secret").merge(repository_url: hidden_url, repo_metadata: { html_url: hidden_url, fork: false, archived: false })])
    end

    runs = []
    assert_difference(["Project.count", "ExternalProjectSync.count"], 3) do
      runs << run_task("import_dependent_candidates").sole
      travel 1.hour
      runs << run_task("import_dependent_candidates").sole
    end
    assert_equal [2, 1], runs.pluck("created")
    assert_equal %w[first second third], runs.flat_map { |run| run["seeds"] }.uniq.sort
    refute_equal runs.first["seeds"], runs.last["seeds"]
    assert_nil Project.find_by(url: hidden_url)
    assert ExternalProjectSync.pending.exists?(project: Project.find_by!(url: "https://github.com/lab/new-third"))
  end

  test "import carries on to the next registry after a failed request" do
    seed("special", 1)
    stub_request(:get, %r{/packages/special/dependent_packages}).to_return(status: 429)
    original = ENV.delete("REGISTRY")
    task = Rake::Task["packages:import_dependent_candidates"]
    task.reenable
    output, = capture_io { assert_raises(SystemExit) { task.invoke } }
    assert_equal DependentPackageDiscovery::REGISTRIES, JSON.parse(output).pluck("registry")
    assert_equal 4, JSON.parse(output).count { |entry| entry["error"] }
  ensure
    ENV["REGISTRY"] = original
  end

  test "keeps R imports and depends evidence separate without counting a seed twice" do
    @registry = PackageRegistry.create!(name: "cran.r-project.org", url: "https://cran.r-project.org",
      ecosystem: "cran", purl_type: "cran")
    seed("igraph", 1)
    %w[imports depends].each { |kind| dependents("igraph", kind, [row("new")]) }
    candidate = run_task("dependent_candidates")["candidates"].sole
    assert_equal 1, candidate["seed_count"]
    assert_equal %w[imports depends], candidate["evidence"].pluck("kind")
  end

  test "refresh changes only counts, rejects mismatches and resumes after the last ID" do
    package = seed("special", 1)
    other = seed("other", 2)
    checked = 1.day.ago.change(usec: 0)
    package.update!(ecosystems_checked_at: checked)
    record = { id: 1, purl: package.purl, dependent_packages_count: 72, dependent_repos_count: 75 }
    request = stub_request(:post, "https://packages.ecosyste.ms/api/v1/packages/bulk_lookup")
      .with(body: { purls: [package.purl, other.purl], compact: true })
      .to_return(body: [record, record.merge(id: 2)].to_json)
    report = run_task("refresh_dependent_counts")
    assert_equal [other.id], report["skipped"]
    assert_equal 1, report["updated"]
    assert_equal 75, package.reload.general_dependent_repositories_count
    assert_equal 72, package.metadata["dependent_packages_count"]
    assert_equal "tool", package.metadata["description"]
    assert_equal checked, package.ecosystems_checked_at
    assert_equal 10, other.reload.general_dependent_repositories_count
    refute report.key?("last_id")
    assert_equal 0, run_task("refresh_dependent_counts", after_id: other.id)["selected"]
    assert_requested request, times: 1
  end

  test "registry refresh includes non-seeds but leaves an active metadata sync alone" do
    first = seed("first", 1)
    active = seed("active", 2, score: 0)
    active.update!(ecosystems_sync_started_at: Time.current)
    stub_request(:post, "https://packages.ecosyste.ms/api/v1/packages/bulk_lookup")
      .with(body: { purls: [active.purl], compact: true })
      .to_return(body: [{ id: 2, purl: active.purl, dependent_packages_count: 9, dependent_repos_count: 12 }].to_json)

    report = run_task("refresh_dependent_counts", after_id: first.id)
    assert_equal active.id, report["last_id"]
    assert_equal [active.id], report["skipped"]
    assert_equal 42, active.reload.metadata["dependent_packages_count"]
  end

  test "a rate limit stops discovery without retries or partial output" do
    seed("special", 1)
    request = stub_request(:get, %r{/packages/special/dependent_packages}).to_return(status: 429)
    assert_raises(PackagesApiClient::RequestError) { run_task("dependent_candidates") }
    assert_requested request, times: 1
  end
end
