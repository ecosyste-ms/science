require "test_helper"

class SubmissionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @host = Host.create!(name: "GitHub", url: "https://github.com")
    @owner_url = "https://repos.ecosyste.ms/api/v1/hosts/GitHub/owners/numpy"
    clear_submission_jobs
  end

  teardown { clear_submission_jobs }

  def clear_submission_jobs
    SyncProjectWorker.clear
    ImportSubmittedOrganizationWorker.clear
    prefix = ImportSubmittedOrganizationWorker.get_sidekiq_options.fetch("lock_prefix")
    SidekiqUniqueJobs::Digests.new.delete_by_pattern("#{prefix}:*")
  end

  def stub_lookup(url, status: 200)
    stub_request(:get, "https://repos.ecosyste.ms/api/v1/repositories/lookup").with(query: { url: url })
      .to_return(status: status, body: "{}")
  end

  test "a repository that cannot be found is not added" do
    lookup = stub_lookup("https://github.com/numpy/missing", status: 404)
    post submissions_path, params: { url: "https://github.com/numpy/missing" }
    assert_response :unprocessable_entity
    assert_requested lookup
    assert_empty Project.all
    assert_empty SyncProjectWorker.jobs
  end

  test "the rate limit counts the visitor address sent by the proxy" do
    stub_lookup("https://github.com/numpy/numpy")
    keys = []
    SubmissionsController.cache_store.stubs(:increment).with { |key, *| keys << key }.returns(1)
    post submissions_path, params: { url: "https://github.com/numpy/numpy" }, headers: { "CF-Connecting-IP" => "203.0.113.7" }
    assert_match "203.0.113.7", keys.sole
  end

  test "a search miss leads to the form and a normalized project awaiting sync" do
    get search_projects_path(q: "numpy")
    assert_select "a[href=?]", new_submission_path
    get new_submission_path
    assert_select "form[action=?][method=post] input[name=url]", submissions_path

    stub_lookup("https://github.com/numpy/numpy")
    assert_difference "Project.count", 1 do
      post submissions_path, params: { url: "https://GitHub.com/NumPy/NumPy.git/" }
    end
    assert_response :success
    project = Project.find_by!(url: "https://github.com/numpy/numpy")
    assert_select "a[href=?]", project_path(project)
    assert_equal [project.id], SyncProjectWorker.jobs.sole["args"]
    get project_path(project)
    assert_response :success

    post submissions_path, params: { url: "https://github.com/numpy/numpy" }
    assert_select "a[href=?]", project_path(project)
    assert_equal 1, SyncProjectWorker.jobs.size
  end

  test "aliases lead to the current project and ambiguous aliases are refused" do
    original = "https://github.com/numpy/old"
    project = Project.create!(url: "https://github.com/numpy/current")
    project.repository_aliases.create!(url: original)
    post submissions_path, params: { url: original }
    assert_select "a[href=?]", project_path(project)
    Project.create!(url: "https://github.com/numpy/other").repository_aliases.create!(url: original)
    post submissions_path, params: { url: original }
    assert_response :unprocessable_entity
    assert_empty SyncProjectWorker.jobs
    refute Project.exists?(url: original)
  end

  test "only supported public repository and organization URLs are accepted" do
    @host.owners.create!(login: "Hidden", hidden: true)
    @host.owners.create!(login: "person", kind: "user")
    gitlab = Host.create!(name: "gitlab.lab.edu", kind: "GitLab")
    gitlab.owners.create!(login: "Team/Hidden", hidden: true)
    [nil, ["url"], "not a URL", "https://github.com/hidden", "https://github.com/Hidden/repo",
      "https://github.com/person", "https://github.com/topics/science", "https://unknown.example/lab/tool",
      "https://github.com:8000/lab/tool", "https://user@github.com/lab/tool", "https://gitlab.lab.edu/team/hidden/tool"].each do |url|
      post submissions_path, params: { url: url }
      assert_response :unprocessable_entity, url.inspect
    end
    assert_empty ImportSubmittedOrganizationWorker.jobs
    assert_empty SyncProjectWorker.jobs
    assert_empty Project.all
    stub_lookup("https://gitlab.lab.edu/team/subgroup/tool")
    post submissions_path, params: { url: "https://gitlab.lab.edu/team/subgroup/tool" }
    assert_response :success
    assert_equal "https://gitlab.lab.edu/team/subgroup/tool", Project.sole.url
  end

  test "organization submissions verify the account and import missing repositories only" do
    existing = Project.create!(url: "https://github.com/numpy/current")
    existing.repository_aliases.create!(url: "https://github.com/numpy/old")
    post submissions_path, params: { url: "https://github.com/orgs/NumPy/" }
    assert_response :success
    post submissions_path, params: { url: "https://github.com/numpy" }
    assert_equal ["numpy"], ImportSubmittedOrganizationWorker.jobs.sole["args"]
    stub_request(:get, @owner_url).to_return(body: { login: "NumPy", kind: "organization" }.to_json)
    stub_request(:get, "#{@owner_url}/repositories?page=1").to_return(body: [
      { html_url: "https://github.com/numpy/old" }, { html_url: existing.url },
      { html_url: "https://github.com/another/other" }, { html_url: "https://github.com/NumPy/new" }
    ].to_json)
    stub_request(:get, "#{@owner_url}/repositories?page=2").to_return(body: "[]")
    assert_difference "Project.count", 1 do
      ImportSubmittedOrganizationWorker.perform_one
    end
    assert_equal [Project.find_by!(url: "https://github.com/numpy/new").id], SyncProjectWorker.jobs.sole["args"]
    assert_equal "organization", @host.owners.find_by!(login: "NumPy").kind
  end

  test "a verified account gets a profile even if all its projects are already indexed" do
    Project.create!(url: "https://github.com/numpy/numpy")
    post submissions_path, params: { url: "https://github.com/numpy" }
    stub_request(:get, @owner_url).to_return(body: { login: "numpy", kind: "organization", name: "NumPy" }.to_json)
    stub_request(:get, "#{@owner_url}/repositories?page=1").to_return(body: [{ html_url: Project.sole.url }].to_json)
    stub_request(:get, "#{@owner_url}/repositories?page=2").to_return(body: "[]")
    ImportSubmittedOrganizationWorker.perform_one
    assert_equal "NumPy", @host.owners.sole.name
    assert_empty SyncProjectWorker.jobs
    get host_owner_path(@host, "numpy")
    assert_response :success
  end

  test "a personal GitHub profile cannot trigger a repository import" do
    post submissions_path, params: { url: "https://github.com/numpy" }
    stub_request(:get, @owner_url).to_return(body: { login: "numpy", kind: "user" }.to_json)
    ImportSubmittedOrganizationWorker.perform_one
    assert_empty SyncProjectWorker.jobs
  end

  test "a hidden account is checked again before the queued job runs" do
    post submissions_path, params: { url: "https://github.com/numpy" }
    @host.owners.create!(login: "NumPy", hidden: true)
    ImportSubmittedOrganizationWorker.perform_one
    assert_empty SyncProjectWorker.jobs
  end

  test "retrying a failed organization page does not queue the first page twice" do
    post submissions_path, params: { url: "https://github.com/numpy" }
    login = ImportSubmittedOrganizationWorker.jobs.sole.fetch("args").sole
    stub_request(:get, @owner_url).to_return(body: { login: login, kind: "organization" }.to_json)
    stub_request(:get, "#{@owner_url}/repositories?page=1").to_return(body: [{ html_url: "https://github.com/numpy/one" }].to_json)
    stub_request(:get, "#{@owner_url}/repositories?page=2").to_return({ status: 503 },
      { body: [{ html_url: "https://github.com/numpy/two" }].to_json })
    stub_request(:get, "#{@owner_url}/repositories?page=3").to_return(body: "[]")
    assert_raises(RuntimeError) { ImportSubmittedOrganizationWorker.perform_one }
    ImportSubmittedOrganizationWorker.new.perform(login)
    assert_equal 2, Project.count
    assert_equal Project.order(:id).pluck(:id), SyncProjectWorker.jobs.map { |job| job["args"].sole }
  end

  test "rate limited submissions do not queue work" do
    SubmissionsController.cache_store.stubs(:increment).returns(6)
    post submissions_path, params: { url: "https://github.com/numpy/numpy" }
    assert_response :too_many_requests
    assert_empty Project.all
    assert_empty SyncProjectWorker.jobs
  end
end
