require "test_helper"
require "rake"

class RepositoryTopicsRakeTest < ActiveSupport::TestCase
  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("projects:import_topics")
    @task = Rake::Task["projects:import_topics"]
    @task.reenable
    travel_to Time.utc(2026, 12, 17, 10, 34)
    @first, @second = RepositoryTopics.batch(Time.current)
  end

  test "two topics per hour cover the whole list before repeating" do
    start = Time.current
    cycle = 25.times.flat_map { |hour| RepositoryTopics.batch(start + hour.hours) }
    assert_equal RepositoryTopics::TOPICS.sort, cycle.uniq.sort
    assert_equal cycle.size, cycle.uniq.size
    assert_equal cycle.first(2), RepositoryTopics.batch(start + 25.hours)
  end

  test "only new visible repositories get a sync request across topics and reruns" do
    host = Host.create!(name: "GitHub")
    Owner.create!(host: host, login: "hidden", hidden: true)
    project = Project.create!(url: "https://github.com/team/current")
    ProjectRepositoryAlias.create!(project: project, url: "https://github.com/team/old")
    stub_topic(@first, [
      { html_url: project.url }, { html_url: "https://github.com/Team/Old" },
      { html_url: "https://github.com/Hidden/New" }, { html_url: "https://github.com/team/fork", fork: true },
      { html_url: "https://github.com/team/archive", archived: true },
      { html_url: "https://github.com/Team/Tool.git" }
    ])
    stub_topic(@second, [{ html_url: "https://github.com/team/tool" }])

    assert_difference(["Project.count", "ExternalProjectSync.count"], 1) do
      output, = capture_io { @task.invoke }
      assert_equal 1, JSON.parse(output).fetch("created")
    end
    tool = Project.find_by!(url: "https://github.com/team/tool")
    request = ExternalProjectSync.pending.find_by!(project_id: tool.id)
    @task.reenable
    travel 1.minute
    assert_no_changes -> { request.reload.requested_at } do
      output, = capture_io { @task.invoke }
      assert_equal 0, JSON.parse(output).fetch("created")
    end
  end

  test "checks hidden GitLab namespaces by configured host URL" do
    host = Host.create!(name: "University Forge", kind: "GitLab", url: "https://git.university.example/")
    Owner.create!(host: host, login: "Lab/Private", hidden: true)
    stub_topic(@first, [
      { html_url: "https://git.university.example/lab/private/tool" },
      { html_url: "https://git.university.example/lab/public/tool" }
    ])
    stub_topic(@second, [])

    assert_difference(["Project.count", "ExternalProjectSync.count"], 1) { capture_io { @task.invoke } }
    assert Project.exists?(url: "https://git.university.example/lab/public/tool")
  end

  test "stored repository and alias URL variants exclude candidates" do
    project = Project.create!(url: "https://github.com/team/tool.git")
    Project.create!(url: "https://github.com/team/other/")
    ProjectRepositoryAlias.create!(project: project, url: "https://github.com/team/old.git/")
    stub_topic(@first, %w[tool other old].map { |name| { html_url: "https://github.com/team/#{name}" } })
    stub_topic(@second, [])

    assert_no_difference(["Project.count", "ExternalProjectSync.count"]) { capture_io { @task.invoke } }
  end

  test "a failed sync request rolls back only that project and reports the topic" do
    stub_topic(@first, %w[broken tool].map { |name| { html_url: "https://github.com/team/#{name}" } })
    stub_topic(@second, [])
    ExternalProjectSync.expects(:request).twice.raises(ActiveRecord::StatementInvalid).then.returns(true)

    output, = capture_io { assert_raises(SystemExit) { @task.invoke } }
    stats = JSON.parse(output)
    assert_equal [@first], stats.fetch("failed_topics")
    assert_equal 1, stats.fetch("created")
    refute Project.exists?(url: "https://github.com/team/broken")
    assert Project.exists?(url: "https://github.com/team/tool")
  end

  test "reports a top-level array as a failed topic and imports the next page" do
    stub_request(:get, RepositoryTopics.url(@first)).to_return(status: 200, body: "[]")
    stub_topic(@second, [{ html_url: "https://github.com/team/tool" }])

    output, = capture_io { assert_raises(SystemExit) { @task.invoke } }
    stats = JSON.parse(output)
    assert_equal [@first], stats.fetch("failed_topics")
    assert_equal 1, stats.fetch("created")
    assert ExternalProjectSync.pending.exists?(project_id: Project.find_by!(url: "https://github.com/team/tool").id)
  end

  test "reports an unavailable topic after processing the other page" do
    stub_topic(@first, [], status: 503)
    stub_topic(@second, [{ html_url: "https://github.com/team/tool" }])
    output, = capture_io { assert_raises(SystemExit) { @task.invoke } }
    assert_equal [@first], JSON.parse(output).fetch("failed_topics")
    assert ExternalProjectSync.pending.exists?(project_id: Project.find_by!(url: "https://github.com/team/tool").id)
  end

  def stub_topic(topic, repositories, status: 200)
    stub_request(:get, "https://repos.ecosyste.ms/api/v1/topics/#{topic}")
      .with(query: { per_page: "100", sort: "created_at", order: "desc", fork: "false", archived: "false" })
      .to_return(status: status, body: { repositories: repositories }.to_json)
  end
end
