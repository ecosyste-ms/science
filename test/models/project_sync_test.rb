require "test_helper"

class ProjectSyncTest < ActiveSupport::TestCase
  setup do
    FetchSwhidWorker.jobs.clear
    RepositoryScanWorker.clear
  end
  teardown do
    FetchSwhidWorker.jobs.clear
    RepositoryScanWorker.clear
  end

  def repo_hash
    {
      "full_name" => "numpy/numpy",
      "owner" => "numpy",
      "host" => { "name" => "GitHub", "url" => "https://github.com", "kind" => "github" },
      "html_url" => "https://github.com/numpy/numpy",
      "default_branch" => "main",
      "download_url" => "https://github.com/numpy/numpy/archive/main.tar.gz",
      "releases_url" => "https://repos.ecosyste.ms/api/v1/hosts/GitHub/repositories/numpy/numpy/releases",
      "manifests_url" => "https://repos.ecosyste.ms/api/v1/hosts/GitHub/repositories/numpy/numpy/manifests",
      "metadata" => {
        "files" => {
          "readme" => "README.md",
          "codemeta" => "codemeta.json",
          "citation" => "CITATION.cff",
          "zenodo" => ".zenodo.json",
        },
      },
    }
  end

  def build_project(overrides = {})
    Project.create!({ url: "https://github.com/numpy/numpy", repository: repo_hash }.merge(overrides))
  end

  # ---- URL builders ----

  test "api urls" do
    p = build_project
    assert_equal "https://repos.ecosyste.ms/api/v1/repositories/lookup?url=https://github.com/numpy/numpy", p.repos_api_url
    assert_equal "https://packages.ecosyste.ms/api/v1/packages/lookup?repository_url=https://github.com/numpy/numpy", p.packages_url
    assert_equal "https://commits.ecosyste.ms/api/v1/repositories/lookup?url=https://github.com/numpy/numpy", p.commits_api_url
    assert_equal "https://issues.ecosyste.ms/api/v1/repositories/lookup?url=https://github.com/numpy/numpy", p.issues_api_url
    assert_equal "https://repos.ecosyste.ms/api/v1/hosts/GitHub/owners/numpy", p.owner_api_url
    assert_equal "https://timeline.ecosyste.ms/api/v1/events/numpy/numpy/summary", p.timeline_url
  end

  test "repository urls return nil when no repository is stored" do
    p = Project.new(url: "https://github.com/x/y")
    assert_nil p.owner_api_url
    assert_nil p.timeline_url
  end

  test "repository lookup uses only the repository segment of a GitHub Pages project URL" do
    project = Project.create!(url: "https://NumPy.github.io/NumPy/docs/index.html?version=stable")
    stub_request(:get, "https://repos.ecosyste.ms/api/v1/repositories/lookup")
      .with(query: { url: "https://github.com/numpy/numpy" }).to_return(body: repo_hash.to_json)
    project.fetch_repository
    assert_equal "numpy/numpy", project.reload.repository["full_name"]
    assert_equal "https://github.com/numpy/numpy", project.repository_url
    %w[https://numpy.github.io.evil.example/numpy https://evil.example/numpy.github.io/numpy
      https://numpy.github.io/ https://numpy.github.io/numpy.html].each do |url|
      assert_nil project.github_pages_to_repo_url(url)
    end
  end

  test "file urls" do
    p = build_project
    assert_equal "https://github.com/numpy/numpy/archive/main.tar.gz", p.download_url
    assert_equal "https://github.com/numpy/numpy/blob/main/README.md", p.readme_url
    assert_equal "https://github.com/numpy/numpy/blob/main/foo", p.blob_url("foo")
    assert_equal "https://github.com/numpy/numpy/raw/main/foo", p.raw_url("foo")
    assert_equal "https://archives.ecosyste.ms/api/v1/archives/contents?url=https://github.com/numpy/numpy/archive/main.tar.gz&path=README.md", p.archive_url("README.md")
  end

  test "timeline_url is nil for non-github hosts" do
    p = build_project(repository: repo_hash.merge("host" => { "name" => "GitLab" }))
    assert_nil p.timeline_url
  end

  # ---- fetchers ----

  test "fetch_repository stores parsed body" do
    p = Project.create!(url: "https://github.com/numpy/numpy")
    stub_request(:get, p.repos_api_url).to_return(status: 200, body: { full_name: "numpy/numpy" }.to_json)
    p.fetch_repository
    assert_equal "numpy/numpy", p.reload.repository["full_name"]
  end

  test "fetch_owner stores parsed body" do
    p = build_project
    stub_request(:get, p.owner_api_url).to_return(status: 200, body: { login: "numpy" }.to_json)
    p.fetch_owner
    assert_equal "numpy", p.reload.owner["login"]
  end

  test "fetch_owner returns early without owner_api_url" do
    p = Project.create!(url: "https://github.com/x/y")
    assert_nil p.fetch_owner
  end

  test "fetch_packages stores records and links existing unlinked packages" do
    p = build_project
    registry = PackageRegistry.create!(
      name: "pypi.org",
      url: "https://pypi.org",
      ecosystem: "pypi",
      purl_type: "pypi",
      default: true
    )
    package = Package.create!(
      package_registry: registry,
      name: "numpy",
      purl: "pkg:pypi/numpy"
    )
    record = package_record(
      name: "numpy",
      purl: "pkg:pypi/numpy@2.3.0",
      registry: registry
    )
    stub_request(:get, p.packages_url).to_return(
      status: 200,
      body: [record].to_json
    )

    p.fetch_packages

    assert_equal "numpy", p.reload.packages.first["name"]
    assert_equal p, package.reload.published_by_project
  end

  test "fetch_packages links julia packages whose upstream purl carries a uuid" do
    p = build_project
    registry = PackageRegistry.create!(name: "juliahub.com", url: "https://juliahub.com", ecosystem: "julia", purl_type: "julia", default: true)
    package = Package.create!(package_registry: registry, name: "Dates", purl: "pkg:julia/Dates")
    record = package_record(name: "Dates", purl: "pkg:julia/Dates@1.9.0?uuid=ade2ca70-3891-5945-98fb-dc099432e06a", registry: registry)
    stub_request(:get, p.packages_url).to_return(status: 200, body: [record].to_json)

    p.fetch_packages

    assert_equal p, package.reload.published_by_project
  end

  test "fetch_packages keeps one spelling of case-variant Go modules" do
    p = build_project(url: "https://github.com/s-andrews/FastQC", repository: repo_hash.merge("full_name" => "s-andrews/FastQC"))
    registry = PackageRegistry.create!(name: "proxy.golang.org", url: "https://proxy.golang.org", ecosystem: "go", purl_type: "golang")
    lowercase = Package.create!(package_registry: registry, name: "github.com/s-andrews/fastqc", purl: "pkg:golang/github.com/s-andrews/fastqc", published_by_project: p)
    canonical = Package.create!(package_registry: registry, name: "github.com/s-andrews/FastQC", purl: "pkg:golang/github.com/s-andrews/FastQC")
    records = %w[github.com/s-andrews/fastqc github.com/s-andrews/FastQC github.com/S-andrews/FastQC].map do |name|
      package_record(name: name, purl: "pkg:golang/#{name}@v0.12.1", registry: registry).merge("ecosystem" => "go")
    end
    stub_request(:get, p.packages_url).to_return(status: 200, body: records.to_json)

    p.fetch_packages

    assert_equal ["github.com/s-andrews/FastQC"], p.reload.packages.pluck("name")
    assert_equal p, canonical.reload.published_by_project
    assert_nil lowercase.reload.published_by_project
  end

  test "fetch_packages does not create missing packages or change existing links" do
    p = build_project
    other_project = Project.create!(url: "https://github.com/scipy/scipy")
    checked_at = 2.days.ago
    registry = PackageRegistry.create!(
      name: "pypi.org",
      url: "https://pypi.org",
      ecosystem: "pypi",
      purl_type: "pypi",
      default: true
    )
    package = Package.create!(
      package_registry: registry,
      name: "numpy",
      purl: "pkg:pypi/numpy",
      published_by_project: other_project,
      repository_checked_at: checked_at
    )
    checked_at = package.reload.repository_checked_at
    records = [
      package_record(
        name: "numpy",
        purl: "pkg:pypi/numpy",
        registry: registry
      ),
      package_record(
        name: "missing",
        purl: "pkg:pypi/missing",
        registry: registry
      ),
    ]
    stub_request(:get, p.packages_url).to_return(
      status: 200,
      body: records.to_json
    )

    p.fetch_packages

    assert_equal 1, Package.count
    assert_equal other_project, package.reload.published_by_project
    assert_equal checked_at, package.repository_checked_at
  end

  test "fetch_commits stores parsed body" do
    p = build_project(
      contributors_indexed_at: 1.day.ago,
      contributors_index_error: "old error",
      contributors_index_version: 1,
      contributors_source_digest: "old digest"
    )
    stub_request(:get, p.commits_api_url).to_return(status: 200, body: { total_commits: 5 }.to_json)
    p.fetch_commits
    assert_equal 5, p.reload.commits["total_commits"]
    assert_nil p.contributors_indexed_at
    assert_nil p.contributors_index_error
    assert_equal 1, p.contributors_index_version
    assert_equal "old digest", p.contributors_source_digest
  end

  def package_record(name:, purl:, registry:)
    {
      "id" => 123,
      "name" => name,
      "namespace" => nil,
      "purl" => purl,
      "repository_url" => "https://github.com/numpy/numpy",
      "updated_at" => "2026-08-31T12:00:00Z",
      "dependent_repos_count" => 200,
      "rankings" => {
        "dependent_repos_count" => 0.4,
        "average" => 1.5,
      },
      "registry" => {
        "name" => registry.name,
        "url" => registry.url,
        "ecosystem" => registry.ecosystem,
      },
    }
  end

  test "fetch_commits returns early without repository" do
    p = Project.create!(url: "https://github.com/x/y")
    assert_nil p.fetch_commits
  end

  test "fetch_issue_stats stores parsed body" do
    p = build_project
    stub_request(:get, p.issues_api_url).to_return(status: 200, body: { open_issues: 3 }.to_json)
    p.fetch_issue_stats
    assert_equal 3, p.reload.issues_stats["open_issues"]
  end

  test "fetch_events stores summary and last_year" do
    p = build_project
    stub_request(:get, p.timeline_url).to_return(status: 200, body: { pushes: 1 }.to_json)
    stub_request(:get, /#{Regexp.escape(p.timeline_url)}\?after=/).to_return(status: 200, body: { pushes: 2 }.to_json)
    p.fetch_events
    assert_equal 1, p.reload.events["total"]["pushes"]
    assert_equal 2, p.events["last_year"]["pushes"]
  end

  test "fetch_dependencies stores parsed body and clears stale indexing state" do
    p = build_project(
      dependencies: [{ "ecosystem" => "rubygems" }],
      dependencies_indexed_at: 1.day.ago,
      dependencies_index_error: "old error"
    )
    stub_request(:get, repo_hash["manifests_url"])
      .to_return(status: 200, body: [{ ecosystem: "pypi" }].to_json)

    p.fetch_dependencies

    assert_equal "pypi", p.reload.dependencies.first["ecosystem"]
    assert_nil p.dependencies_indexed_at
    assert_nil p.dependencies_index_error
  end

  test "fetch_dependencies retains indexing state for unchanged manifests" do
    manifests = [{ "ecosystem" => "pypi" }]
    indexed_at = 1.day.ago
    p = build_project(
      dependencies: manifests,
      dependencies_indexed_at: indexed_at,
      dependencies_index_error: "retry manually"
    )
    stub_request(:get, repo_hash["manifests_url"])
      .to_return(status: 200, body: manifests.to_json)

    p.fetch_dependencies

    assert_in_delta indexed_at, p.reload.dependencies_indexed_at, 1.second
    assert_equal "retry manually", p.dependencies_index_error
  end

  test "fetch_citation_file stores contents from archives api" do
    p = build_project
    p.update_columns(
      citation_authors_indexed_at: 1.day.ago,
      citation_authors_index_error: "old error",
      citation_authors_index_version: 1,
      citation_authors_source_digest: "old digest"
    )
    stub_request(:get, p.archive_url("CITATION.cff")).to_return(status: 200, body: { contents: "cff-version: 1.2.0" }.to_json)
    p.fetch_citation_file
    assert_equal "cff-version: 1.2.0", p.reload.citation_file
    assert_nil p.citation_authors_indexed_at
    assert_nil p.citation_authors_index_error
    assert_equal 1, p.citation_authors_index_version
    assert_equal "old digest", p.citation_authors_source_digest
  end

  test "fetch_citation_file retains indexing state for unchanged content" do
    content = "cff-version: 1.2.0"
    indexed_at = 1.day.ago
    p = build_project(citation_file: content)
    p.update_columns(
      citation_authors_indexed_at: indexed_at,
      citation_authors_index_error: "retry manually",
      citation_authors_index_version: 1,
      citation_authors_source_digest: Digest::SHA256.hexdigest(content)
    )
    stub_request(:get, p.archive_url("CITATION.cff"))
      .to_return(status: 200, body: { contents: content }.to_json)

    p.fetch_citation_file

    assert_in_delta indexed_at, p.reload.citation_authors_indexed_at, 1.second
    assert_equal "retry manually", p.citation_authors_index_error
  end

  test "fetch_citation_file clears content when repository metadata removes it" do
    repository = repo_hash.deep_dup
    repository.fetch("metadata").fetch("files").delete("citation")
    p = build_project(citation_file: "cff-version: 1.2.0", repository: repository)
    p.update_columns(
      citation_authors_indexed_at: 1.day.ago,
      citation_authors_index_error: "old error",
      citation_authors_source_digest: "old digest"
    )

    p.fetch_citation_file

    assert_nil p.reload.citation_file
    assert_nil p.citation_authors_indexed_at
    assert_nil p.citation_authors_index_error
    assert_equal "old digest", p.citation_authors_source_digest
  end

  test "fetch_zenodo_file stores contents from archives api" do
    p = build_project
    stub_request(:get, p.archive_url(".zenodo.json")).to_return(status: 200, body: { contents: "{}" }.to_json)
    p.fetch_zenodo_file
    assert_equal "{}", p.reload.zenodo
  end

  test "fetch_readme stores contents via archive" do
    p = build_project
    stub_request(:get, p.archive_url("README.md")).to_return(status: 200, body: { contents: "# hello" }.to_json)
    p.fetch_readme
    assert_equal "# hello", p.reload.readme
  end

  test "fetch_readme falls back to raw url when archive fails" do
    p = build_project
    stub_request(:get, p.archive_url("README.md")).to_return(status: 500)
    stub_request(:get, "https://raw.githubusercontent.com/numpy/numpy/main/README.md").to_return(status: 200, body: "# fallback")
    p.fetch_readme
    assert_equal "# fallback", p.reload.readme
  end

  test "fetch_readme prefers Markdown beside an advertised HTML file and records its source" do
    project = build_project(readme: "<html>Rendered analysis</html>", repository: repo_hash.deep_merge(
      "metadata" => { "files" => { "readme" => "README.html" },
        "file_sources" => { "readme" => { "path" => "README.html", "revision" => "a" * 40 } } }))
    content = "# Trap experiment\nhttps://doi.org/10.1371/journal.pone.0261119\n"
    stub_request(:get, project.archive_url("README.md")).to_return(body: { contents: content }.to_json)

    project.fetch_readme

    assert_equal content, project.reload.readme
    assert_equal "README.md", project.readme_file_name
    assert project.readme_is_markdown?
    assert_equal "CITATION.cff", project.citation_file_name
    source = project.repository.dig("metadata", "file_sources", "readme")
    assert_equal project.archive_url("README.md"), source["url"]
    assert_equal Digest::SHA256.hexdigest(content), source["sha256"]
    assert_equal content.bytesize, source["bytes"]
    refute source.key?("revision")
    assert_not_requested :get, project.archive_url("README.html")
  end

  test "fetch_readme retains an HTML README when its Markdown sibling is missing" do
    project = build_project(repository: repo_hash.deep_merge("metadata" => { "files" => { "readme" => "README.html" } }))
    stub_request(:get, project.archive_url("README.md")).to_return(status: 404)
    stub_request(:get, "https://raw.githubusercontent.com/numpy/numpy/main/README.md").to_return(status: 404)
    stub_request(:get, project.archive_url("README.html")).to_return(body: { contents: "<h1>Research</h1>" }.to_json)

    project.fetch_readme

    assert_equal "<h1>Research</h1>", project.reload.readme
    assert_equal "README.html", project.readme_file_name
  end

  test "fetch_readme can use its advertised file after the preferred raw request fails" do
    project = build_project(repository: repo_hash.deep_merge("metadata" => { "files" => { "readme" => "README.html" } }))
    stub_request(:get, project.archive_url("README.md")).to_return(status: 500)
    stub_request(:get, "https://raw.githubusercontent.com/numpy/numpy/main/README.md").to_return(status: 503)
    stub_request(:get, project.archive_url("README.html")).to_return(body: { contents: "<h1>Research</h1>" }.to_json)

    project.fetch_readme

    assert_equal "<h1>Research</h1>", project.reload.readme
  end

  test "fetch_readme tries bounded root filenames when metadata has no detected README" do
    project = build_project(repository: repo_hash.deep_merge("metadata" => { "files" => { "readme" => nil } }))
    %w[README.md README.rst].each do |path|
      stub_request(:get, project.archive_url(path)).to_return(status: 404)
      stub_request(:get, "https://raw.githubusercontent.com/numpy/numpy/main/#{path}").to_return(status: 404)
    end
    stub_request(:get, project.archive_url("README")).to_return(body: { contents: "Phylogenetic analysis" }.to_json)

    project.fetch_readme

    assert_equal "Phylogenetic analysis", project.reload.readme
    assert_equal "README", project.readme_file_name
    assert_not_requested :get, project.archive_url("readme.md")
  end

  test "fetch_readme preserves previous contents and stops probing on a raw server error" do
    project = build_project(readme: "Previous evidence", repository: repo_hash.deep_merge("metadata" => { "files" => { "readme" => nil } }))
    stub_request(:get, project.archive_url("README.md")).to_return(status: 503)
    stub_request(:get, "https://raw.githubusercontent.com/numpy/numpy/main/README.md").to_return(status: 503)

    project.fetch_readme

    assert_equal "Previous evidence", project.reload.readme
    assert_nil project.readme_file_name
    assert_not_requested :get, project.archive_url("README.rst")
  end

  test "fetch_readme ignores malformed archive contents and uses the raw response" do
    project = build_project
    stub_request(:get, project.archive_url("README.md")).to_return(body: { contents: nil }.to_json)
    stub_request(:get, "https://raw.githubusercontent.com/numpy/numpy/main/README.md").to_return(body: "Actual README")

    project.fetch_readme

    assert_equal "Actual README", project.reload.readme
  end

  test "fetch_readme does not rewrite unchanged content or pinned provenance" do
    project = build_project(readme: "Research", repository: repo_hash.deep_merge("metadata" => {
      "file_sources" => { "readme" => { "path" => "README.md", "revision" => "a" * 40 } } }))
    stub_request(:get, project.archive_url("README.md")).to_return(body: { contents: "Research" }.to_json)
    before = project.attributes.deep_dup

    travel 1.minute do
      project.fetch_readme
    end

    assert_equal before, project.reload.attributes
  end

  test "sync worker stores the complete preferred README before applying the unchanged Science Score" do
    project = build_project(science_score: 0, repository: repo_hash.deep_merge("metadata" => { "files" => { "readme" => "README.html" } }))
    content = "# Drought study\n" + ("Methods and inputs.\n" * 600) + "\nhttps://doi.org/10.1234/study\n"
    stub_request(:get, project.archive_url("README.md")).to_return(body: { contents: content }.to_json)
    %i[check_url fetch_repository find_or_create_host fetch_owner find_or_create_owner fetch_dependencies fetch_packages
      fetch_commits fetch_events fetch_issue_stats sync_issues fetch_citation_file fetch_codemeta fetch_zenodo_file
      sync_releases update_committers update_keywords_from_contributors combine_keywords refresh_display_name update_score fetch_swhids_async].each do |method|
      Project.any_instance.stubs(method)
    end

    SyncProjectWorker.new.perform(project.id)

    assert_equal content, project.reload.readme
    assert_equal "README.md", project.readme_file_name
    assert_operator project.science_score, :>=, Project::SCIENCE_SCORE_THRESHOLD
    assert project.science_score_breakdown.dig("breakdown", "has_publication_identifier", "present")
  end

  test "fetch_codemeta stores contents via archive" do
    p = build_project
    stub_request(:get, p.archive_url("codemeta.json")).to_return(status: 200, body: { contents: '{"name":"x"}' }.to_json)
    p.fetch_codemeta
    assert_equal '{"name":"x"}', p.reload.codemeta
  end

  test "fetch_codemeta falls back to raw url when archive fails" do
    p = build_project
    stub_request(:get, p.archive_url("codemeta.json")).to_return(status: 500)
    stub_request(:get, p.raw_url("codemeta.json")).to_return(status: 200, body: '{"name":"y"}')
    p.fetch_codemeta
    assert_equal '{"name":"y"}', p.reload.codemeta
  end

  test "fallback CodeMeta content is credited when repository metadata omits the file" do
    p = build_project(repository: repo_hash.deep_merge("metadata" => { "files" => { "codemeta" => nil } }))
    content = { "@context" => "https://w3id.org/codemeta/3.0", "@type" => "SoftwareSourceCode", "name" => "WebWarp" }.to_json
    stub_request(:get, p.raw_url("codemeta.json")).to_return(status: 200, body: content)

    p.fetch_codemeta
    p.update_science_score

    assert_equal content, p.reload.codemeta
    assert p.science_score_breakdown.dig(:breakdown, :has_codemeta, :present)
  end

  test "routine refresh includes previously synced zero-score registry matches" do
    SyncProjectWorker.clear
    matched = build_project(science_score: 0, last_synced_at: 2.days.ago)
    unrelated = Project.create!(url: "https://example.test/unrelated", science_score: 0, last_synced_at: 2.days.ago)
    record = ExternalSoftwareRecord.create!(source: "ascl", identifier: "2601.002", status: "ok", retrieved_at: Time.current, next_refresh_at: Time.current)
    ProjectExternalSoftwareRecord.create!(project: matched, external_software_record: record, relationship: "repository", match_status: "matched")

    Project.sync_least_recently_synced

    assert_includes SyncProjectWorker.jobs.map { |job| job['args'].first }, matched.id
    refute_includes SyncProjectWorker.jobs.map { |job| job['args'].first }, unrelated.id
  ensure
    SyncProjectWorker.clear
  end

  test "fetch_works looks up each doi against openalex" do
    p = build_project(readme: "See https://doi.org/10.1234/x")
    p.stubs(:readme_doi_urls).returns(["https://doi.org/10.1234/x"])
    stub_request(:get, "https://api.openalex.org/works/https://doi.org/10.1234/x")
      .to_return(status: 200, body: { id: "W1", counts_by_year: [] }.to_json)
    p.fetch_works
    assert_equal "W1", p.reload.works["https://doi.org/10.1234/x"]["id"]
  end

  # ---- check_url ----

  test "check_url updates url on redirect" do
    p = Project.create!(url: "https://github.com/old/name")
    stub_request(:get, "https://github.com/old/name").to_return(status: 301, headers: { "Location" => "https://github.com/new/name" })
    stub_request(:get, "https://github.com/new/name").to_return(status: 200)
    p.check_url
    assert_equal "https://github.com/new/name", p.reload.url
  end

  test "worker stops when redirect target already exists" do
    target = Project.create!(url: "https://github.com/new/name")
    p = Project.create!(url: "https://github.com/old/name")
    stub_request(:get, "https://github.com/old/name").to_return(status: 301, headers: { "Location" => "https://github.com/new/name" })
    stub_request(:get, "https://github.com/new/name").to_return(status: 200)
    Project.any_instance.expects(:fetch_repository).never
    capture_io { SyncProjectWorker.new.perform(p.id) }
    refute Project.exists?(p.id)
    assert_equal "https://github.com/new/name", target.reload.url
  end

  test "worker stops when the database rejects a duplicate redirect target" do
    target = Project.create!(url: "https://github.com/new/name")
    project = Project.create!(url: "https://github.com/old/name")
    stub_request(:get, project.url).to_return(status: 301, headers: { "Location" => target.url })
    stub_request(:get, target.url).to_return(status: 200)
    Project.expects(:find_by_id).with(project.id).returns(project)
    # Simulate validation succeeding before a competing sync saves the target URL.
    project.stubs(:valid?).returns(true)
    project.expects(:fetch_repository).never

    output, = capture_io { SyncProjectWorker.new.perform(project.id) }

    assert_includes output, "ActiveRecord::RecordNotUnique"
    refute Project.exists?(project.id)
    assert_equal "https://github.com/new/name", target.reload.url
  end

  # ---- find_or_create_host / find_or_create_owner ----

  test "find_or_create_host creates and associates host from repository data" do
    p = build_project
    assert_difference("Host.count", 1) { p.find_or_create_host }
    assert_equal "GitHub", p.reload.host.name
  end

  test "find_or_create_owner creates and associates owner from owner data" do
    host = Host.create!(name: "GitHub", url: "https://github.com")
    p = build_project(
      host: host,
      owner: { "login" => "NumPy", "name" => "NumPy" },
      science_score: 20
    )
    assert_difference("Owner.count", 1) { p.find_or_create_owner }
    owner = p.reload.owner_record
    assert_equal "numpy", owner.login
    assert_equal "NumPy", owner.name
    assert_equal 1, owner.projects_count
  end

  test "find_or_create_owner moves project counts between owners" do
    host = Host.create!(name: "GitHub", url: "https://github.com")
    old_owner = Owner.create!(host: host, login: "old-owner")
    project = build_project(
      host: host,
      owner_record: old_owner,
      owner: { "login" => "new-owner", "name" => "New Owner" },
      science_score: 20
    )

    project.find_or_create_owner

    assert_equal 0, old_owner.reload.projects_count
    assert_equal 1, project.reload.owner_record.projects_count
  end

  test "find_or_create_owner classifies the website used by science scoring" do
    create_research_organization_domain(
      "inbo.be",
      source: "ror",
      version: "sync",
      external_id: "https://ror.org/00j54wy13",
      organization_types: ["facility"]
    )
    ResearchOrganizationDomainMatcher.reset_cache!
    host = Host.create!(name: "GitHub", url: "https://github.com")
    project = build_project(
      host: host,
      owner: {
        "login" => "INBO",
        "name" => "Research Institute for Nature and Forest",
        "kind" => "organization",
        "website" => "https://www.inbo.be",
      }
    )

    project.find_or_create_owner
    result = ScienceScoreCalculator.new(project.reload).calculate

    assert project.owner_record.institutional?
    assert result[:breakdown][:has_institutional_owner][:present]
  ensure
    ResearchOrganizationDomainMatcher.reset_cache!
  end

  test "find_or_create_owner reuses existing owner case-insensitively" do
    host = Host.create!(name: "GitHub")
    Owner.create!(host: host, login: "numpy")
    p = build_project(host: host, owner: { "login" => "NumPy" })
    assert_no_difference("Owner.count") { p.find_or_create_owner }
    assert_equal "numpy", p.reload.owner_record.login
  end

  # ---- combine_keywords ----

  test "combine_keywords merges repository topics and package keywords" do
    p = build_project(
      repository: repo_hash.merge("topics" => ["Astro", "python"]),
      packages: [{ "keywords" => ["astro", "science"] }]
    )
    p.combine_keywords
    assert_equal ["Astro", "python", "science"], p.reload.keywords
  end

  test "http clients limit connection and request time" do
    p = build_project

    [p.http_client("https://github.com"), p.ecosystem_http_client("https://repos.ecosyste.ms")].each do |client|
      assert_equal 3, client.options.open_timeout
      assert_equal 10, client.options.timeout
    end
  end

  test "http client emits upstream metrics" do
    p = build_project
    stub_request(:get, "https://repos.example.org/project").to_return(status: 404)
    Appsignal.expects(:increment_counter)
      .with("upstream_http_requests", 1, host: "repos.example.org", status: "404")
    Appsignal.expects(:add_distribution_value)
      .with("upstream_http_duration", anything, host: "repos.example.org")

    p.http_client("https://repos.example.org/project").get
  end

  # ---- sync orchestration ----

  test "worker calls all sync stages and sets last_synced_at" do
    p = build_project
    Project.expects(:find_by_id).with(p.id).returns(p)
    %i[
      check_url fetch_repository find_or_create_host fetch_owner find_or_create_owner
      fetch_dependencies fetch_packages fetch_readme combine_keywords
      fetch_commits fetch_events fetch_issue_stats sync_issues fetch_citation_file
      fetch_codemeta fetch_zenodo_file sync_releases update_committers
      update_keywords_from_contributors update_score update_science_score fetch_swhids_async
    ].each { |m| p.expects(m).once }

    assert_nil p.last_synced_at
    SyncProjectWorker.new.perform(p.id)
    assert_not_nil p.reload.last_synced_at
  end

  test "slow sync timings include each stage" do
    p = build_project
    Rails.logger.expects(:info).with do |message|
      payload = JSON.parse(message)
      payload == {
        "event" => "project_sync_timing",
        "project_id" => p.id,
        "url" => p.url,
        "total_seconds" => 31.235,
        "slow_stages" => { "sync_issues" => 6.789 },
        "stages" => { "fetch_repository" => 1.235, "sync_issues" => 6.789 }
      }
    end

    p.log_sync_timings({ fetch_repository: 1.2345, sync_issues: 6.7894 }, 31.2346)
  end

  test "sync worker enqueues SWHID generation after scoring a newly imported scientific project" do
    project = Project.create!(url: "https://github.com/numpy/numpy", joss_metadata: { "title" => "Scientific arrays" })
    stub_request(:get, project.url).to_return(status: 200)
    stub_request(:get, project.repos_api_url).to_return(status: 200, body: repo_hash.to_json)
    %i[
      find_or_create_host fetch_owner find_or_create_owner fetch_dependencies
      fetch_packages import_mentions fetch_readme combine_keywords fetch_commits
      fetch_events fetch_issue_stats sync_issues fetch_citation_file fetch_codemeta
      fetch_zenodo_file sync_releases update_committers update_keywords_from_contributors
      update_score
    ].each { |method| Project.any_instance.stubs(method) }
    ProjectSwhidScanner.expects(:new).never

    SyncProjectWorker.new.perform(project.id)

    assert_operator project.reload.science_score, :>=, Project::SCIENCE_SCORE_THRESHOLD
    assert_equal [[project.id]], RepositoryScanWorker.jobs.map { |job| job["args"] }
    assert_nil project.swhids
  end

  test "sync refreshes derived names from declared metadata and keeps curated names" do
    readme = "# ***ATTENTION***\n\nPlease use the support forum.\n\n# HUMAnN User Manual\n"
    citation = "cff-version: 1.2.0\nmessage: Cite this software\ntitle: HUMAnN\nauthors:\n  - name: bioBakery\n"
    derived = Project.create!(url: "https://github.com/biobakery/humann", name: "ATTENTION", readme: readme, citation_file: citation,
      repository: repo_hash.merge("full_name" => "biobakery/humann", "metadata" => { "derived_name" => "ATTENTION" }))
    curated = Project.create!(url: "https://github.com/biobakery/curated", name: "Curated", readme: readme,
      repository: repo_hash.merge("full_name" => "biobakery/curated", "metadata" => { "derived_name" => "Other" }))
    [derived, curated].each do |project|
      stub_request(:get, project.url).to_return(status: 200)
      stub_request(:get, project.repos_api_url).to_return(status: 200,
        body: repo_hash.merge("full_name" => project.repository["full_name"], "metadata" => { "files" => { "readme" => "readme.md" } }).to_json)
    end
    %i[
      find_or_create_host fetch_owner find_or_create_owner fetch_dependencies
      fetch_packages import_mentions fetch_readme combine_keywords fetch_commits
      fetch_events fetch_issue_stats sync_issues fetch_citation_file fetch_codemeta
      fetch_zenodo_file sync_releases update_committers update_keywords_from_contributors
      update_score
    ].each { |method| Project.any_instance.stubs(method) }

    SyncProjectWorker.new.perform(derived.id)
    SyncProjectWorker.new.perform(curated.id)

    assert_equal "HUMAnN", derived.reload.name
    assert_equal({ "files" => { "readme" => "readme.md" }, "derived_name" => "HUMAnN",
      "derived_name_evidence" => { "value" => "HUMAnN", "kind" => "declared_metadata", "source" => "citation_cff.title" } }, derived.repository["metadata"])
    assert_equal "Curated", curated.reload.name
    SyncProjectWorker.new.perform(derived.id)
    assert_equal 'citation_cff.title', derived.reload.repository.dig('metadata', 'derived_name_evidence', 'source')
  end

  test "sync does not import paper mentions" do
    project = build_project
    stub_request(:get, project.url).to_return(status: 200)
    stub_request(:get, project.repos_api_url).to_return(status: 200, body: repo_hash.to_json)
    %i[
      find_or_create_host fetch_owner find_or_create_owner fetch_dependencies
      fetch_packages fetch_readme combine_keywords fetch_commits
      fetch_events fetch_issue_stats sync_issues fetch_citation_file fetch_codemeta
      fetch_zenodo_file sync_releases update_committers update_keywords_from_contributors
      update_score
    ].each { |method| Project.any_instance.stubs(method) }
    Project.any_instance.expects(:import_mentions).never

    SyncProjectWorker.new.perform(project.id)

    assert_not_requested :any, /papers\.ecosyste\.ms/
  end

  test "SWHID enqueueing skips ineligible projects, successes and recent errors" do
    project = build_project(science_score: Project::SCIENCE_SCORE_THRESHOLD - 1)
    assert_nil project.fetch_swhids_async
    project.update!(science_score: 42, repository: nil)
    assert_nil project.fetch_swhids_async
    project.update!(repository: repo_hash, swhids: { "status" => "success" })
    assert_nil project.fetch_swhids_async
    project.update!(swhids: { "status" => "error", "attempted_at" => Time.current.iso8601 })
    assert_nil project.fetch_swhids_async
    assert_empty FetchSwhidWorker.jobs
  end

  test "sync worker queues evidence collection for a zero-score registry match" do
    project = build_project(science_score: 0)
    record = ExternalSoftwareRecord.create!(source: "rrid", identifier: "SCR_000001", status: "ok", retrieved_at: Time.current, next_refresh_at: Time.current)
    ProjectExternalSoftwareRecord.create!(project: project, external_software_record: record, relationship: "repository", match_status: "matched")
    %i[check_url fetch_repository find_or_create_host fetch_owner find_or_create_owner fetch_dependencies fetch_packages import_mentions fetch_readme combine_keywords fetch_commits fetch_events fetch_issue_stats sync_issues fetch_citation_file fetch_codemeta fetch_zenodo_file sync_releases update_committers update_keywords_from_contributors update_score].each { |method| Project.any_instance.stubs(method) }
    project.update!(repository: { "clone_url" => "https://example.test/research.git" })

    SyncProjectWorker.new.perform(project.id)

    assert_equal 0.0, project.reload.science_score
    assert_equal [[project.id]], RepositoryScanWorker.jobs.map { |job| job['args'] }
  end

  test "fast sync timings are not logged" do
    p = build_project
    Rails.logger.expects(:info).never

    p.log_sync_timings({ fetch_repository: 4.9996 }, 5.0)
  end

  test "sync creates an owner and increments its project count" do
    host = Host.create!(name: "GitHub", url: "https://github.com")
    project = build_project(
      host: host,
      owner: { "login" => "sync-owner", "name" => "Sync Owner", "kind" => "organization" }
    )
    %i[
      check_url fetch_repository find_or_create_host fetch_owner fetch_dependencies
      fetch_packages import_mentions fetch_readme combine_keywords fetch_commits
      fetch_events fetch_issue_stats sync_issues fetch_citation_file fetch_codemeta
      fetch_zenodo_file sync_releases update_committers update_keywords_from_contributors
      update_score
    ].each { |method| project.stubs(method).returns(nil) }
    project.stubs(:calculate_science_score_breakdown).returns(score: 20, breakdown: {})
    project.stubs(:matching_criteria?).returns(false)

    project.sync

    owner = project.reload.owner_record
    assert_equal "sync-owner", owner.login
    assert_equal 1, owner.projects_count
  end

  test "sync returns early for hidden owner" do
    host = Host.create!(name: "GitHub")
    owner = Owner.create!(host: host, login: "hidden", hidden: true)
    p = Project.new(url: "https://github.com/hidden/x", owner_record: owner)
    p.expects(:check_url).never
    assert_nil p.sync
  end

  test "fetch_brief stores trimmed brief output" do
    p = build_project(
      repository: repo_hash.merge("clone_url" => "https://github.com/numpy/numpy.git"),
      dependencies_indexed_at: 1.day.ago,
      dependencies_index_error: "old error"
    )
    output = {
      version: "0.11.0", languages: [{ name: "Python" }], package_managers: [],
      tools: { test: [{ name: "pytest" }] }, resources: {}, manifests: [], lines: {},
      dependencies: [{ name: "numpy" }], git: {}, stats: {}
    }.to_json
    RepositoryCommand.any_instance.expects(:run).with(["brief", "-json", "/tmp/checkout"]).returns(output)

    p.fetch_brief(checkout: "/tmp/checkout")
    assert_equal "0.11.0", p.reload.brief["version"]
    assert_equal "pytest", p.brief.dig("tools", "test", 0, "name")
    assert_equal "numpy", p.brief.dig("dependencies", 0, "name")
    refute p.brief.key?("git")
    assert_nil p.dependencies_indexed_at
    assert_nil p.dependencies_index_error
  end

  test "fetch_brief returns early when repository absent" do
    Open3.expects(:capture3).never
    assert_nil Project.new(url: "https://github.com/x/y").fetch_brief(checkout: "/tmp/checkout")
  end

  test "fetch_brief handles missing binary" do
    p = build_project
    RepositoryCommand.any_instance.expects(:run).raises(Errno::ENOENT)
    assert_nothing_raised { p.fetch_brief(checkout: "/tmp/checkout") }
    assert p.reload.brief["error"].present?
  end

  test "fetch_brief records error on non-zero exit" do
    p = build_project
    RepositoryCommand.any_instance.expects(:run).raises(RepositoryCommand::Error, "command failed (exit 1): brief failed")
    assert_nothing_raised { p.fetch_brief(checkout: "/tmp/checkout") }
    assert_equal "command failed (exit 1): brief failed", p.reload.brief["error"]
    assert p.brief["attempted_at"].present?
  end

  test "fetch_brief records timeout error" do
    p = build_project
    RepositoryCommand.any_instance.expects(:run).raises(RepositoryCommand::Error, "command timed out after 120 seconds")
    p.fetch_brief(checkout: "/tmp/checkout")
    assert_equal "command timed out after 120 seconds", p.reload.brief["error"]
  end

  test "fetch_brief records error on parse failure" do
    p = build_project
    RepositoryCommand.any_instance.expects(:run).returns("not json")
    p.fetch_brief(checkout: "/tmp/checkout")
    assert_match "parse:", p.reload.brief["error"]
  end

  test "issue sync retries incomplete scans and updates older issues without duplicates" do
    project = build_project
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
    url = "https://issues.ecosyste.ms/api/v1/hosts/GitHub/repositories/numpy/numpy/issues"
    stub_request(:get, project.issues_api_url).to_return(body: { issues_url: url }.to_json)
    first = stub_request(:get, url).with(query: { page: 1, per_page: 1000, pull_request: false, sort: "number", order: "asc" })
      .to_return(body: [{ number: 1, state: "open" }].to_json, headers: { "Link" => %(<#{url}?page=2>; rel="next") })
    stub_request(:get, url).with(query: hash_including("page" => "2"))
      .to_return({ status: 503 }, { body: [{ number: 2, state: "open" }].to_json })

    freeze_time do
      2.times { project.sync_issues }
      assert_requested first, times: 2
      assert_equal [1, 2], project.issues.order(:number).pluck(:number)
      update = stub_request(:get, url).with(query: hash_including("updated_after" => 1.day.ago.iso8601))
        .to_return(body: [{ number: 1, state: "closed" }].to_json)
      project.sync_issues
      assert_requested update
      assert_equal %w[closed open], project.issues.order(:number).pluck(:state)
    end
  end

  test "sync_issues returns early when issues list response is not an array" do
    p = build_project
    stub_request(:get, p.issues_api_url).to_return(
      status: 200,
      body: { issues_url: "https://issues.ecosyste.ms/api/v1/hosts/GitHub/repositories/numpy/numpy/issues" }.to_json
    )
    stub_request(:get, %r{issues\.ecosyste\.ms/api/v1/hosts/GitHub/repositories/numpy/numpy/issues})
      .to_return(status: 200, body: { error: "rate limited" }.to_json)
    assert_nothing_raised { p.sync_issues }
    assert_equal 0, p.issues.count
  end

  test "sync_issues creates issue records from issues api" do
    p = build_project
    stub_request(:get, p.issues_api_url).to_return(
      status: 200,
      body: { issues_url: "https://issues.ecosyste.ms/api/v1/hosts/GitHub/repositories/numpy/numpy/issues" }.to_json
    )
    stub_request(:get, %r{issues\.ecosyste\.ms/api/v1/hosts/GitHub/repositories/numpy/numpy/issues})
      .to_return(status: 200, body: [{ number: 1, title: "bug", state: "open" }].to_json)
    assert_difference("p.issues.count", 1) { p.sync_issues }
    assert_equal "bug", p.issues.first.title
  end
end
