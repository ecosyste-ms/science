require 'test_helper'

class Api::V1::ProjectsControllerTest < ActionDispatch::IntegrationTest
  test "index orders pages by id by default and breaks score ties by id" do
    projects = 3.times.map do |i|
      Project.create!(url: "https://github.com/example/item-#{i}", last_synced_at: Time.current, score: i.zero? ? 1 : 2)
    end
    projects.second.update_column(:description, "changed")
    ids = projects.map(&:id)
    [{}, { sort: "score", order: "desc" }].each do |sort|
      results = [1, 2].flat_map do |page|
        get api_v1_projects_path, params: sort.merge(page: page, per_page: 2)
        assert_response :success
        response.parsed_body.pluck("id")
      end
      assert_equal sort.empty? ? ids : ids.rotate, results
    end
  end

  test "packages ranks active projects including unlisted projects by total downloads" do
    low = Project.create!(url: "https://github.com/example/low", archived: false, packages: [{ downloads: 5 }])
    high = Project.create!(url: "https://github.com/example/high", archived: false, science_score: 0,
      packages: [{ downloads: 3 }, { downloads: 4 }, { downloads: nil }])
    Project.create!(url: "https://github.com/example/empty", archived: false, packages: [])
    Project.create!(url: "https://github.com/example/archive", archived: true, packages: [{ downloads: 10 }])

    get packages_api_v1_projects_path
    assert_response :success
    assert_equal [high.id, low.id], response.parsed_body.pluck("id")
  end

  test "lookup rejects missing input and queues a new project once" do
    get lookup_api_v1_projects_path
    assert_response :bad_request
    get lookup_api_v1_projects_path, params: { url: "" }
    assert_response :not_found
    SyncProjectWorker.expects(:perform_async).once
    get lookup_api_v1_projects_path, params: { url: "https://github.com/example/New" }
    assert_response :success
    assert_equal "https://github.com/example/new", response.parsed_body["url"]
  end

  test "search orders filtered results by id across pages" do
    projects = 25.times.map do |index|
      Project.create!(url: "https://github.com/pagination/item-#{25 - index}", language: "R", keywords: ["biology"])
    end
    projects.first.update_column(:description, "Updated after the other rows")
    queries = []
    pages = ActiveSupport::Notifications.subscribed(->(*args) { queries << args.last[:sql] }, "sql.active_record") do
      [1, 2].map do |page|
        get search_api_v1_projects_url, params: { q: "/pagination/", language: "R", keywords: "biology", page: page }
        assert_response :success
        response.parsed_body.pluck("id")
      end
    end
    assert_equal projects.map(&:id), pages.flatten
    assert_equal [20, 5], pages.map(&:size)
    assert queries.any? { |sql| sql.include?('ORDER BY "projects"."id" ASC') }
  end
  test 'index includes funding links when some packages have no metadata' do
    project = Project.create!(
      url: 'https://github.com/example/funding-project',
      last_synced_at: 1.hour.ago,
      packages: [
        { 'name' => 'missing-metadata' },
        { 'name' => 'null-metadata', 'metadata' => nil },
        { 'name' => 'empty-metadata', 'metadata' => {} },
        { 'name' => 'string-funding', 'metadata' => { 'funding' => 'https://example.com/sponsor' } },
        { 'name' => 'object-funding', 'metadata' => { 'funding' => { 'url' => 'https://example.com/donate' } } },
        { 'name' => 'array-funding', 'metadata' => { 'funding' => ['https://example.com/support'] } }
      ]
    )

    get api_v1_projects_path

    assert_response :success
    result = response.parsed_body.find { |entry| entry['id'] == project.id }
    assert_equal [
      'https://example.com/sponsor',
      'https://example.com/donate',
      'https://example.com/support'
    ], result['funding_links']
  end

  test "GET names returns unique package and project names" do
    Project.create!(
      url: 'https://github.com/test/project1',
      name: 'Climate Tool',
      science_score: 50,
      packages: [{ 'name' => 'climate-pkg' }, { 'name' => 'Weather-Lib' }]
    )
    Project.create!(
      url: 'https://github.com/test/project2',
      name: 'Weather System',
      science_score: 75,
      packages: [{ 'name' => 'weather-lib' }]
    )

    Rails.cache.clear
    get names_api_v1_projects_url

    assert_response :success

    json_response = JSON.parse(response.body)
    assert_kind_of Array, json_response
    assert_includes json_response, 'climate-pkg'
    assert_includes json_response, 'weather-lib'
    assert_includes json_response, 'climate tool'
    assert_includes json_response, 'weather system'
  end

  test "GET names excludes projects with zero science score" do
    Project.create!(
      url: 'https://github.com/test/scientific',
      name: 'Scientific Project',
      science_score: 50,
      packages: [{ 'name' => 'science-pkg' }]
    )
    Project.create!(
      url: 'https://github.com/test/nonscientific',
      name: 'Non-Scientific Project',
      science_score: 0,
      packages: [{ 'name' => 'nonscience-pkg' }]
    )

    Rails.cache.clear
    get names_api_v1_projects_url

    assert_response :success

    json_response = JSON.parse(response.body)
    assert_includes json_response, 'science-pkg'
    assert_not_includes json_response, 'nonscience-pkg'
  end

  test "GET names reads only names across batches without instantiating projects" do
    rows = 1_005.times.map do |index|
      { url: "https://huggingface.co/lab/model-#{index}", name: "Model #{index}", science_score: 8,
        packages: [{ 'name' => "Lab/Model-#{index}", 'downloads' => index, 'description' => 'metadata ' * 100 }],
        repository: { 'description' => 'repository data ' * 100 }, readme: 'readme ' * 100 }
    end
    rows.first[:packages] += [{ 'name' => 'LAB/MODEL-1004' }, { 'name' => nil }, { 'description' => 'No name' }]
    rows.last[:name] = nil
    Project.insert_all!(rows)
    queries = []
    instantiated = []
    Rails.cache.clear
    ActiveSupport::Notifications.subscribed(->(*args) { queries << args.last[:sql] }, 'sql.active_record') do
      ActiveSupport::Notifications.subscribed(->(*args) { instantiated << args.last[:class_name] }, 'instantiation.active_record') do
        get names_api_v1_projects_url
      end
    end

    assert_response :success
    expected = ((0...1_004).map { |i| "model #{i}" } + (0...1_005).map { |i| "lab/model-#{i}" }).sort
    assert_equal expected, response.parsed_body
    refute_includes instantiated, 'Project'
    project_queries = queries.grep(/SELECT .*FROM "projects"/)
    assert_operator project_queries.size, :>, 1
    project_queries.each do |sql|
      projection = sql.split('FROM "projects"').first
      refute_match(/\*|"repository"|"readme"|"brief"|"projects"\."packages"/, projection.gsub("'$[*].name'", "''"))
    end
  end

  test "GET names preserves visibility and package filters and caches the result" do
    host = Host.create!(name: 'GitHub', url: 'https://github.com', kind: 'github')
    owner = Owner.create!(host: host, login: 'hidden')
    Project.create!(url: 'https://github.com/hidden/tool', owner_id: owner.id, name: 'Hidden', science_score: 30, packages: [{ 'name' => 'hidden-pkg' }])
    owner.update!(hidden: true)
    Project.create!(url: 'https://github.com/example/empty', name: 'Empty', science_score: 30, packages: [])
    Project.create!(url: 'https://github.com/example/nil', name: 'Nil', science_score: 30)
    Project.create!(url: 'https://github.com/example/visible', name: 'Visible', science_score: 1, packages: [{ 'name' => 'Homebrew' }])
    store = ActiveSupport::Cache::MemoryStore.new
    Rails.stubs(:cache).returns(store)
    get names_api_v1_projects_url
    assert_equal %w[empty homebrew visible], response.parsed_body
    queries = []
    ActiveSupport::Notifications.subscribed(->(*args) { queries << args.last[:sql] }, 'sql.active_record') do
      get names_api_v1_projects_url
    end
    assert_equal %w[empty homebrew visible], response.parsed_body
    assert_empty queries.grep(/FROM "projects"/)
  end

  test "GET show includes a zero science score and its breakdown" do
    breakdown = {
      "score" => 0.0,
      "breakdown" => {
        "has_citation_file" => { "present" => false },
      },
      "max_score" => 100,
    }
    project = Project.create!(
      url: "https://github.com/test/unscored-project",
      science_score: 0,
      science_score_breakdown: breakdown
    )

    get api_v1_project_url(project)

    assert_response :success
    json_response = JSON.parse(response.body)
    assert_equal 0.0, json_response.fetch("science_score")
    assert_equal breakdown, json_response.fetch("science_score_breakdown")
  end

  test "GET show includes export URLs when citation_file is present" do
    cff_content = <<~CFF
      cff-version: 1.2.0
      title: "Test Project"
      authors:
        - family-names: "Doe"
          given-names: "John"
    CFF
    project = Project.create!(
      url: 'https://github.com/test/with-citation',
      name: 'Test Project',
      science_score: 50,
      citation_file: cff_content
    )

    get api_v1_project_url(project)

    assert_response :success
    json_response = JSON.parse(response.body)
    assert json_response['bibtex_url'].present?
    assert json_response['apalike_url'].present?
    assert_match(/export/, json_response['bibtex_url'])
    assert_match(/bibtex/, json_response['bibtex_url'])
    assert_match(/apalike/, json_response['apalike_url'])
  end

  test "GET show excludes export URLs when citation_file is absent" do
    project = Project.create!(
      url: 'https://github.com/test/without-citation',
      name: 'Test Project',
      science_score: 50
    )

    get api_v1_project_url(project)

    assert_response :success
    json_response = JSON.parse(response.body)
    assert_nil json_response['bibtex_url']
    assert_nil json_response['apalike_url']
  end

  test "GET show includes arXiv IDs and ORCIDs" do
    project = Project.create!(
      url: 'https://github.com/test/with-identifiers',
      readme: <<~README,
        Paper: https://arxiv.org/abs/2202.01037v2?utm_source=readme
        Author: https://orcid.org/0000-0002-0088-0058
      README
      codemeta: '{"author":{"@id":"https://orcid.org/0000-0003-0166-248x"}}'
    )

    get api_v1_project_url(project)

    assert_response :success
    json_response = JSON.parse(response.body)
    assert_equal ['2202.01037'], json_response['arxiv_ids']
    assert_equal [
      '0000-0002-0088-0058',
      '0000-0003-0166-248X',
    ], json_response['orcids']
  end

  test "GET show includes several ranked OpenAlex fields" do
    project = Project.create!(
      url: "https://github.com/test/with-fields",
      name: "Scientific Toolkit",
      science_score: 70
    )
    engineering = Field.create!(
      name: "Engineering",
      domain: "Physical Sciences",
      openalex_id: "https://openalex.org/fields/22"
    )
    computer_science = Field.create!(
      name: "Computer Science",
      domain: "Physical Sciences",
      openalex_id: "https://openalex.org/fields/17"
    )
    legacy = Field.create!(name: "Legacy Field", domain: "physical_sciences")
    ProjectField.create!(project: project, field: engineering, confidence_score: 0.62)
    ProjectField.create!(project: project, field: computer_science, confidence_score: 0.84)
    ProjectField.create!(project: project, field: legacy, confidence_score: 0.99)

    get api_v1_project_url(project)

    assert_response :success
    fields = JSON.parse(response.body).fetch("fields")
    assert_equal [
      "https://openalex.org/fields/17",
      "https://openalex.org/fields/22",
    ], fields.map { |field| field.fetch("id") }
    assert_equal ["Computer Science", "Engineering"], fields.map { |field| field.fetch("name") }
    assert_equal [0.84, 0.62], fields.map { |field| field.fetch("score") }
    assert fields.all? { |field| field.fetch("domain") == "Physical Sciences" }
  end
end
