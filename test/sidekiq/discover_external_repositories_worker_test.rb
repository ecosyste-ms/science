require "test_helper"
require "rake"
require_relative "../support/biotools_pipeline"
require_relative "../support/wikidata_pipeline"

class DiscoverExternalRepositoriesWorkerTest < ActiveSupport::TestCase
  include BiotoolsPipeline
  include WikidataPipeline

  setup do
    clear_discovery_jobs
    Rails.application.load_tasks unless Rake::Task.task_defined?("external_software:discover")
  end
  teardown { clear_discovery_jobs }

  def clear_discovery_jobs
    [DiscoverExternalRepositoriesWorker, SyncExternalProjectWorker].each do |worker|
      worker.clear
      SidekiqUniqueJobs::Digests.new.delete_by_pattern("#{worker.get_sidekiq_options.fetch('lock_prefix')}:*")
    end
    SyncProjectWorker.clear
  end

  def import_biotools(id = "scanpy", urls: nil)
    payload = @biotools.fetch(id).deep_dup
    payload["link"] = urls.map { |url| { "url" => url, "type" => ["Repository"] } } if urls
    biotools_record(id, payload: payload)
    SyncBiotoolsWorker.new.perform([id])
    ExternalSoftwareRecord.find_by!(source: "biotools", identifier: id)
  end

  def discover(limit = 100)
    DiscoverExternalRepositoriesWorker.perform_async(limit)
    DiscoverExternalRepositoriesWorker.perform_one
    ExternalProjectSync.enqueue_pending(limit: limit)
  end

  test "discovery report distinguishes current candidates from projects created on earlier scans" do
    record = import_biotools(urls: ["https://github.com/research/solver", "https://unsupported.example/lab/tool"])
    discover
    project = Project.find_by!(url: "https://github.com/research/solver")
    project.update!(last_synced_at: Time.current, science_score: 80)
    record.reload.update!(next_discovery_at: 1.minute.ago)
    discover

    task = Rake::Task["external_software:discovery_report"]
    task.reenable
    report = JSON.parse(capture_io { task.invoke }.first).fetch("biotools")
    assert_equal 1, report["discovered_records"]
    assert_equal({ "existing" => 1, "unsupported" => 1 }, report["latest_candidates"])
    assert_equal({ "total" => 1, "synced" => 1, "currently_scientific" => 1 }, report["created_projects"])
  end

  test "discovery report filters sources and counts distinct project IDs across records" do
    project = Project.create!(url: "https://github.com/lab/shared", science_score: 0)
    result = { "repositories" => [{ "status" => "existing", "project_ids" => [project.id] }],
      "created_project_ids" => [project.id] }
    %w[Q123 Q456].each do |identifier|
      ExternalSoftwareRecord.create!(source: "wikidata", identifier: identifier, discovered_at: Time.current,
        next_refresh_at: Time.current, discovery_result: result)
    end
    ExternalSoftwareRecord.create!(source: "ascl", identifier: "1201.001", discovered_at: Time.current,
      next_refresh_at: Time.current, discovery_result: { "repositories" => [], "created_project_ids" => [] })
    task = Rake::Task["external_software:discovery_report"]
    previous = ENV["SOURCE"]
    ENV["SOURCE"] = "WikiData"
    task.reenable
    report = JSON.parse(capture_io { task.invoke }.first)
    assert_equal ["wikidata"], report.keys
    assert_equal 2, report.dig("wikidata", "latest_candidates", "existing")
    assert_equal({ "total" => 1, "synced" => 0, "currently_scientific" => 0 }, report.dig("wikidata", "created_projects"))
  ensure
    ENV["SOURCE"] = previous
  end

  test "scheduled task discovers unlabelled repositories and retains provenance without awarding scores" do
    payload = JSON.parse(Rails.root.join("test/fixtures/files/wikidata.json").read)
    entity = payload.fetch("entities").fetch("Q5971368")
    entity["claims"] = entity["claims"].slice("P1324")
    entity.delete("labels")
    stub_request(:get, WikidataClient::API_URL)
      .with(query: { action: "wbgetentities", ids: "Q5971368", format: "json", maxlag: 5 })
      .to_return(body: { entities: { Q5971368: entity } }.to_json)
    SyncWikidataWorker.new.perform(["Q5971368"])
    bio = import_biotools(urls: ["http://github.com/SymPy/SymPy.git", "https://github.com/sympy/sympy/"])
    assert_equal 0, Project.count
    ENV["LIMIT"] = "2"
    Rake::Task["external_software:discover"].reenable
    capture_io { Rake::Task["external_software:discover"].invoke }
    assert_difference "Project.count", 1 do
      DiscoverExternalRepositoriesWorker.perform_one
    end
    assert_empty SyncExternalProjectWorker.jobs
    Rake::Task["external_software:sync"].reenable
    capture_io { Rake::Task["external_software:sync"].invoke }
    project = Project.sole
    assert_equal "https://github.com/sympy/sympy", project.url
    assert_equal 0, project.science_score.to_f
    assert_nil project.last_synced_at
    assert_equal 2, project.external_software_records.count
    assert_equal 2, bio.project_external_software_records.sole.evidence.size
    assert_equal 1, ExternalProjectSync.pending.count
    assert_equal 1, SyncExternalProjectWorker.jobs.size
    assert ExternalSoftwareRecord.all.all?(&:discovered_at)
    assert_empty ExternalRepositoryDiscovery.due
    before = ExternalProjectSync.sole.requested_at
    discover
    assert_equal before, ExternalProjectSync.sole.reload.requested_at
    assert_equal 1, SyncExternalProjectWorker.jobs.size
    assert_equal 1, Project.count
  ensure
    ENV.delete("LIMIT")
  end

  test "homepage discovery recovers a previously empty result and keeps tutorial and software candidates unconfirmed" do
    { "deepcci" => "https://github.com/JiangBioLab/DeepCCI",
      "heap_streaming_demo" => "https://github.com/HEAP-EXPOSOME/streaming-demo" }.each do |id, homepage|
      @biotools[id] = { "biotoolsID" => id, "name" => id, "link" => [], "homepage" => homepage }
      record = import_biotools(id)
      record.update!(next_discovery_at: nil, next_refresh_at: 1.minute.ago, discovery_result: { "repositories" => [] })
      import_biotools(id)
      stub_request(:head, homepage.downcase).to_return(status: 200)
      assert_difference "Project.count", 1 do
        discover
      end
      project = Project.find_by!(url: homepage.downcase)
      candidate = record.reload.discovery_result.fetch("repositories").sole
      assert_equal({ "url" => project.url, "project_ids" => [project.id], "status" => "created",
        "source_url" => homepage, "source_field" => "homepage" }, candidate)
      assert_empty record.project_external_software_records

      record.update!(next_refresh_at: 1.minute.ago)
      @biotools[id]["description"] = "Updated description"
      import_biotools(id)
      assert_no_difference "Project.count" do
        discover
      end
      refreshed = record.reload.discovery_result.fetch("repositories").sole
      assert_equal "existing", refreshed["status"]
      assert_equal [project.id], refreshed["project_ids"]
      assert_empty record.project_external_software_records
    end
  end

  test "a redirected homepage reuses the project indexed under the destination alias" do
    project = Project.create!(url: "https://github.com/scverse/scanpy")
    project.repository_aliases.create!(url: "https://github.com/theislab/scanpy")
    @biotools["scanpy"]["homepage"] = "https://github.com/former/scanpy"
    record = import_biotools(urls: [])
    stub_request(:head, @biotools["scanpy"]["homepage"]).to_return(status: 301, headers: { "Location" => "/TheisLab/scanpy" })
    stub_request(:head, "https://github.com/theislab/scanpy").to_return(status: 200)
    assert_no_difference "Project.count" do
      discover
    end
    candidate = record.reload.discovery_result.fetch("repositories").sole
    assert_equal "existing", candidate["status"]
    assert_equal [project.id], candidate["project_ids"]
    assert_equal "https://github.com/theislab/scanpy", candidate["url"]
    assert_empty record.project_external_software_records
  end

  test "GitHub Retry-After defers other homepages across workers and leaves typed links due" do
    freeze_time do
      first = import_biotools(urls: [])
      @biotools["multiqc"]["homepage"] = "https://github.com/multiqc/multiqc"
      second = import_biotools("multiqc", urls: [])
      typed = import_biotools("nextflow", urls: ["https://github.com/nextflow-io/nextflow"])
      deadline = 2.hours.from_now
      first_request = stub_request(:head, first.metadata["homepage"].downcase)
        .to_return(status: 429, headers: { "Retry-After" => deadline.httpdate }).then.to_return(status: 200)
      second_request = stub_request(:head, second.metadata["homepage"]).to_return(status: 200)

      DiscoverExternalRepositoriesWorker.new.perform(1)
      DiscoverExternalRepositoriesWorker.new.perform
      assert_equal [deadline, deadline], [first.reload.next_discovery_at, second.reload.next_discovery_at]
      assert_equal "created", typed.reload.discovery_result.fetch("repositories").sole["status"]
      assert_requested first_request, times: 1
      assert_not_requested second_request

      travel_to deadline
      DiscoverExternalRepositoriesWorker.new.perform
      assert_requested first_request, times: 2
      assert_requested second_request, times: 1
    end
  ensure
    Sidekiq.redis { |redis| redis.call("DEL", BiotoolsRepositoryHomepage::COOLDOWN_KEY) }
  end

  test "a homepage changed during lookup stays due and the old destination is discarded" do
    record = import_biotools(urls: [])
    stub_request(:head, record.metadata["homepage"].downcase).to_return do
      record.update!(next_refresh_at: 1.minute.ago)
      @biotools["scanpy"]["homepage"] = "https://github.com/scverse/scanpy"
      import_biotools(urls: [])
      { status: 200 }
    end
    discover
    assert_empty Project.all
    assert_includes ExternalRepositoryDiscovery.due, record
    assert_nil record.reload.discovery_error
    stub_request(:head, record.metadata["homepage"]).to_return(status: 200)
    discover
    assert_equal "https://github.com/scverse/scanpy", Project.sole.url
  end

  test "an unavailable homepage is retried without creating a project" do
    record = import_biotools(urls: [])
    stub_request(:head, @biotools["scanpy"]["homepage"].downcase).to_return(status: 404)
    discover
    assert_empty Project.all
    assert_equal "unsupported", record.reload.discovery_result.fetch("repositories").sole["status"]
    assert record.next_discovery_at.future?
  end

  test "homepage paths below a repository root are ignored before URL normalization" do
    @biotools["scanpy"]["homepage"] = "https://github.com/scverse/scanpy/tree/main/tutorials"
    record = import_biotools(urls: [])
    discover
    assert_empty record.reload.discovery_result.fetch("repositories")
    assert_empty Project.all
  end

  test "aliases and case insensitive current URLs prevent duplicate projects" do
    project = Project.create!(url: "https://github.com/ScVerse/ScanPy", science_score: 42, last_synced_at: 1.day.ago)
    project.repository_aliases.create!(url: "https://github.com/theislab/scanpy")
    record = import_biotools(urls: ["https://github.com/theislab/scanpy.git", project.url.downcase])
    assert_no_difference "Project.count" do
      discover
    end
    assert_equal [project.id], record.projects.pluck(:id)
    assert_equal %w[existing existing], record.reload.discovery_result["repositories"].pluck("status")
    assert_empty ExternalProjectSync.all
    assert_equal 42, project.reload.science_score
  end

  test "ambiguous aliases retain both matches and do not enqueue enrichment" do
    projects = %w[first second].map { |name| Project.create!(url: "https://github.com/#{name}/scanpy", science_score: 0) }
    projects.each { |project| project.repository_aliases.create!(url: "https://github.com/theislab/scanpy") }
    record = import_biotools
    discover
    assert_equal 2, Project.count
    assert_equal ["ambiguous"], record.project_external_software_records.distinct.pluck(:match_status)
    assert_equal "ambiguous", record.reload.discovery_result["repositories"].sole["status"]
    assert_empty ExternalProjectSync.all
  end

  test "hidden owners and hidden project aliases cannot be recreated" do
    host = Host.create!(name: "GitHub", url: "https://github.com", kind: "github")
    owner = host.owners.create!(login: "blocked", hidden: false)
    project = Project.create!(url: "https://github.com/blocked/scanpy", owner_record: owner)
    project.repository_aliases.create!(url: "https://github.com/former/scanpy")
    owner.update!(hidden: true)
    record = import_biotools(urls: [project.url, "https://github.com/former/scanpy", "https://github.com/BLOCKED/new-tool"])
    assert_no_difference "Project.count" do
      discover
    end
    assert_equal ["hidden"], record.reload.discovery_result["repositories"].pluck("status").uniq
    assert_empty ExternalProjectSync.all
    assert_empty record.project_external_software_records
  end

  test "resolved ambiguity requests enrichment without needing a source metadata change" do
    projects = %w[first second].map { |name| Project.create!(url: "https://github.com/#{name}/scanpy", science_score: 0) }
    projects.each { |project| project.repository_aliases.create!(url: "https://github.com/theislab/scanpy") }
    record = import_biotools
    discover
    assert_empty ExternalProjectSync.all
    projects.last.repository_aliases.delete_all
    travel 31.days do
      discover
    end
    assert_equal [projects.first.id], ExternalProjectSync.pending.pluck(:project_id)
    assert_equal "existing", record.reload.discovery_result["repositories"].sole["status"]
    assert_equal "matched", record.project_external_software_records.sole.match_status
  end

  test "nested hidden GitLab namespaces and nonstandard ports are not imported" do
    host = Host.create!(name: "gitlab.institute.edu", url: "https://gitlab.institute.edu", kind: "GitLab")
    host.owners.create!(login: "lab/team", hidden: true)
    record = import_biotools(urls: ["https://gitlab.institute.edu/lab/team/software",
      "https://github.com:8080/lab/software"])
    discover
    assert_empty Project.all
    assert_equal %w[hidden unsupported], record.reload.discovery_result["repositories"].pluck("status")
  end

  test "known GitLab hosts preserve nested namespaces and other hosts remain unresolved" do
    Host.create!(name: "gitlab.institute.edu", url: "https://gitlab.institute.edu", kind: "GitLab")
    urls = ["https://gitlab.institute.edu/lab/team/software/-/tree/main",
      "https://gitlab.com/collective/group/tool.git", "https://unknown.example/lab/software",
      "https://github.com/topics/science", "https://github.com/lab/../secret",
      "https://user:secret@github.com/lab/software"]
    record = import_biotools(urls: urls)
    discover
    assert_equal ["https://gitlab.com/collective/group/tool", "https://gitlab.institute.edu/lab/team/software"], Project.order(:url).pluck(:url)
    assert_equal 2, ExternalProjectSync.count
    statuses = record.reload.discovery_result["repositories"].pluck("status").tally
    assert_equal({ "created" => 2, "unsupported" => 3 }, statuses)
  end

  test "new evidence requeues zero score projects but unchanged source refreshes do not" do
    project = Project.create!(url: "https://github.com/theislab/scanpy", science_score: 0, last_synced_at: 1.day.ago)
    record = import_biotools
    discover
    request = ExternalProjectSync.sole
    request.update!(completed_at: request.requested_at)
    clear_discovery_jobs
    record.update!(next_refresh_at: 1.minute.ago)
    import_biotools
    discover
    assert_empty ExternalProjectSync.pending
    assert_nil record.reload.next_discovery_at

    @biotools["scanpy"]["description"] = "New scientific metadata"
    record.update!(next_refresh_at: 1.minute.ago)
    import_biotools
    discover
    assert_equal [project.id], ExternalProjectSync.pending.pluck(:project_id)
    assert_equal 0, project.reload.science_score
  end

  test "timestamp-only changes and reordered source fields do not request another sync" do
    record = import_biotools
    discover
    request = ExternalProjectSync.sole
    request.update!(completed_at: request.requested_at)
    clear_discovery_jobs
    record.update!(next_refresh_at: 1.minute.ago)
    @biotools["scanpy"]["lastUpdate"] = "2026-10-03T00:00:00Z"
    @biotools["scanpy"]["link"].reverse!
    import_biotools
    discover
    assert_empty ExternalProjectSync.pending
  end

  test "bounded batches resume and missing or failed source records do not create projects" do
    records = %w[scanpy multiqc nextflow].map { |id| import_biotools(id) }
    records.last.update!(status: "missing")
    discover(1)
    assert_equal 1, Project.count
    assert_equal 1, ExternalRepositoryDiscovery.due.count
    discover(1)
    assert_equal 2, Project.count
    assert_empty ExternalRepositoryDiscovery.due
    records.last.update!(status: "error")
    discover
    assert_equal 2, Project.count
    [0, 101, "10"].each do |limit|
      assert_raises(ArgumentError) { DiscoverExternalRepositoriesWorker.new.perform(limit) }
    end
  end

  test "database failure rolls back the record and retries without partial projects or joins" do
    record = import_biotools
    ExternalSoftwareImporter.any_instance.stubs(:persist_links).raises(ActiveRecord::Deadlocked, "retry")
    result = DiscoverExternalRepositoriesWorker.new.perform(1)
    assert_equal 1, result[:failed]
    assert_equal 0, Project.count
    assert_empty ExternalProjectSync.all
    assert_empty ProjectExternalSoftwareRecord.all
    assert_match "retry", record.reload.discovery_error
    assert record.next_discovery_at > 59.minutes.from_now
    ExternalSoftwareImporter.any_instance.unstub(:persist_links)
    travel 61.minutes do
      discover
    end
    assert_equal 1, Project.count
    assert_nil record.reload.discovery_error
  end

  test "a lost queue submission leaves durable sync requests for the next task" do
    record = import_biotools
    SyncExternalProjectWorker.stubs(:perform_async).raises(RedisClient::CannotConnectError)
    DiscoverExternalRepositoriesWorker.new.perform
    assert_raises(RedisClient::CannotConnectError) { ExternalProjectSync.enqueue_pending }
    assert record.reload.discovered_at
    assert_equal 1, Project.count
    assert_equal 1, ExternalProjectSync.pending.count
    SyncExternalProjectWorker.unstub(:perform_async)
    discover
    assert_equal 1, SyncExternalProjectWorker.jobs.size
    assert_equal 1, Project.count
  end

  test "discovery queries use bounded IDs and omit full project metadata for existing matches" do
    Project.create!(url: "https://github.com/theislab/scanpy", science_score: 42, last_synced_at: 1.day.ago)
    import_biotools
    queries = []
    ActiveSupport::Notifications.subscribed(->(*args) { queries << args.last[:sql] }, "sql.active_record") { discover(1) }
    selection = queries.find { |sql| sql.include?('SELECT "external_software_records"."id"') }
    assert_match "LIMIT", selection
    reads = queries.select { |sql| sql.start_with?("SELECT") && sql.include?('FROM "projects"') }
    assert_equal 2, reads.size
    reads.each do |sql|
      refute_includes sql, '"projects".*'
      refute_includes sql, '"projects"."repository"'
      assert_match /"projects"\."url" (IN|=)/, sql
    end
  end
end
