require "test_helper"

class HostsControllerTest < ActionDispatch::IntegrationTest
  test "should get index" do
    get hosts_url
    assert_response :success
  end

  test "should show host" do
    host = Host.create!(name: "GitHub", url: "https://github.com")
    get host_url(host.name)
    assert_response :success
    assert_select "h1", /#{host.name}/
  end

  test "show lists projects from visible owners only" do
    host = Host.create!(name: "GitHub", url: "https://github.com")
    hidden_owner = Owner.create!(host: host, login: "hidden-owner")
    shown_owner = Owner.create!(host: host, login: "shown-owner")
    Project.create!(host: host, owner_record: hidden_owner, url: "https://github.com/hidden-owner/secret", name: "secret-project", science_score: 50)
    Project.create!(host: host, owner_record: shown_owner, url: "https://github.com/shown-owner/public", name: "public-project", science_score: 50)
    hidden_owner.update!(hidden: true)

    get host_url(host.name)

    assert_response :success
    assert_includes response.body, "public-project"
    assert_not_includes response.body, "secret-project"
  end

  test "should handle host with dots in name" do
    host = Host.create!(name: "git.example.com", url: "https://git.example.com")
    get host_url(host.name)
    assert_response :success
  end

  test "host cards keep repository details and fields without loading unrelated project data" do
    host = Host.create!(name: "GitHub")
    project = Project.create!(host: host, url: "https://github.com/lab/tool", science_score: 60,
      repository: { name: "Lab tool", description: "Research software", icon_url: "https://example.org/icon" },
      keywords: ["physics"], readme: "# Documentation", packages: [{ name: "tool" }])
    field = Field.create!(name: "Physics", domain: "physical_sciences", openalex_id: "17")
    project.project_fields.create!(field: field, confidence_score: 0.85)

    get host_url(host.name)

    assert_response :success
    assert_select "#project_#{project.id}" do
      assert_select "h3", /Lab tool/
      assert_select "img[src='https://example.org/icon']"
      assert_select "p", text: "Research software"
      assert_select "a", text: "Physics"
      assert_select "a", text: "physics"
    end
    card = assigns(:projects).sole
    assert_nil card.readme
    assert_nil card.packages
    refute card.has_attribute?(:commits)
  end

  test "tied model projects retain their display names across host pages" do
    host = Host.create!(name: "Hugging Face")
    purl = "pkg:huggingface/lab/tool"
    Project.create!(host: host, url: "https://huggingface.co/lab/tool", model: true, science_score: 60,
      repository: { metadata: { model_package_purl: purl } },
      packages: [{ purl: purl, metadata: { card_data: { model_name: "Model card title" } } }])
    Project.create!(host: host, url: "https://huggingface.co/lab/second", model: true,
      science_score: 60, readme: "# README title")

    get host_url(host.name), params: { per_page: 1 }
    assert_select "h3", /Model card title/
    assert_select "a[href*='page=2']"

    get host_url(host.name), params: { per_page: 1, page: 2 }
    assert_select "h3", /README title/
  end

  test "should return 404 for missing host" do
    get host_url("nonexistent")
    assert_response :not_found
  end

  test "show falls back to science_score for unknown sort column" do
    host = Host.create!(name: "GitHub", url: "https://github.com")
    get host_url(host.name), params: { sort: 'pg_sleep(1)', order: 'nope' }
    assert_response :success
    sql = assigns(:scope).to_sql
    assert_match 'ORDER BY science_score DESC NULLS LAST', sql
    assert_no_match 'pg_sleep', sql
  end

  test "show renders a page past the last project" do
    host = Host.create!(name: "GitHub", url: "https://github.com")
    get host_url(host.name), params: { page: 99 }
    assert_response :success
  end
end
