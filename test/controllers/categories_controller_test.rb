require "test_helper"

class CategoriesControllerTest < ActionDispatch::IntegrationTest
  test "owner and category listings load fields in bulk" do
    host = Host.create!(name: "GitHub")
    owner = Owner.create!(host: host, login: "lab")
    field = Field.create!(name: "Biology", domain: "Life Sciences", openalex_id: "11")
    3.times do |i|
      project = Project.create!(url: "https://github.com/lab/tool-#{i}", owner_record: owner, category: "biology", science_score: 80)
      ProjectField.create!(project: project, field: field, confidence_score: 0.9)
    end

    [category_path("biology"), host_owner_path(host.name, owner.login)].each do |path|
      queries = []
      ActiveSupport::Notifications.subscribed(->(*args) { queries << args.last[:sql] }, "sql.active_record") do
        get path
      end
      assert_response :success
      assert_select "a[href=?]", field_path(field), count: 3
      assert_equal 1, queries.grep(/FROM "project_fields"/).size
      assert_equal 1, queries.grep(/FROM "fields"/).size
    end
  end

  test "category navigation skips missing names and only shows visible topics" do
    Project.create!(url: "https://github.com/a/one")
    Project.create!(url: "https://github.com/a/two", category: "biology")
    Project.create!(url: "https://github.com/a/three", category: "biology", sub_category: "genomics", keywords: ["genomes"])
    owner = Owner.create!(host: Host.create!(name: "GitHub"), login: "other")
    Project.create!(url: "https://github.com/other/four", owner_record: owner, category: "biology", keywords: ["excludedtopic"])
    owner.hide!

    get categories_path
    assert_response :success
    assert_select "a[href=?]", sub_category_category_path("biology", "genomics")
    get category_path("biology")
    assert_response :success
    assert_includes response.body, "genomes"
    refute_includes response.body, "excludedtopic"
  end

  test "unknown categories and subcategories return not found" do
    Project.create!(url: "https://github.com/a/two", category: "biology")
    get category_path("missing")
    assert_response :not_found
    get sub_category_category_path("biology", "missing")
    assert_response :not_found
  end
end
