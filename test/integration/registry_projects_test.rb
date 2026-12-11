require "test_helper"

class RegistryProjectsTest < ActionDispatch::IntegrationTest
  def item(qid, label, property, value)
    { "id" => qid, "type" => "item", "labels" => { "en" => { "value" => label } },
      "claims" => { property => [{ "rank" => "normal", "mainsnak" => {
        "snaktype" => "value", "datavalue" => { "value" => value } } }] } }
  end

  def import_item(entity)
    id = entity.fetch("id")
    ExternalSoftwareRecord.where(source: "wikidata", identifier: id).update_all(next_refresh_at: 1.minute.ago)
    stub_request(:get, WikidataClient::API_URL)
      .with(query: hash_including("ids" => id)).to_return(body: { entities: { id => entity } }.to_json)
    SyncWikidataWorker.new.perform([id])
  end

  test "both registry import orders retain one project ID per product and keep namesake packages separate" do
    wrapper = Project.create!(url: "https://github.com/example/stats-wrapper", name: "Stats", science_score: 65,
      packages: [{ "ecosystem" => "pypi", "name" => "Stats" }])
    products = %w[711 712].map.with_index do |id, index|
      software = { "id" => id.to_i, "name" => "Stats", "description" => "Statistical software" }
      entity = item("Q6#{id}", "Stats", "P6830", id)
      SwmathImporter.new.sync_page([software]) if index.zero?
      import_item(entity)
      project = ExternalSoftwareRecord.find_by!(source: "wikidata", identifier: entity["id"]).projects.sole
      SwmathImporter.new.sync_page([software])
      import_item(entity)
      assert_equal project.id, ExternalSoftwareRecord.find_by!(source: "swmath", identifier: id).projects.sole.id
      assert_predicate project.reload, :catalogued?
      assert_nil project.repository_url
      assert_nil project.sync
      SoftwareSearchIndexer.index(project.id)
      get project_path(project)
      assert_response :success
      get api_v1_project_path(project, format: :json)
      assert_equal project.id, response.parsed_body.fetch("id")
      assert_nil response.parsed_body.fetch("url")
      assert_equal project.registry_record.record_url, response.parsed_body.fetch("registry_record_url")
      project
    end
    assert_equal 3, [wrapper, *products].pluck(:id).uniq.size
    SoftwareSearchIndexer.index(wrapper.id)
    get "/api/v1/software/lookup", params: { kind: "name", q: "Stats" }
    assert_response :success
    assert_equal [wrapper, *products].pluck(:id).sort, response.parsed_body.fetch("projects").pluck("project_id").sort
    assert_equal 2, response.parsed_body.fetch("projects").count { |row| row.fetch("repository_url").nil? }
  end

  test "an existing repository is canonical in either import order and the former ID still works" do
    %w[811 812 813].each_with_index do |id, index|
      repository = Project.create!(url: "https://github.com/example/tool-#{id}", science_score: 0)
      software = { "id" => id.to_i, "name" => "Tool #{id}" }
      entity = item("Q6#{id}", software["name"], "P6830", id)
      if index.zero?
        SwmathImporter.new.sync_page([software])
        former = ExternalSoftwareRecord.find_by!(source: "swmath", identifier: id).projects.sole
      elsif index == 2
        import_item(entity)
        former = ExternalSoftwareRecord.find_by!(source: "wikidata", identifier: entity["id"]).projects.sole
      end
      entity["claims"].merge!(item(entity["id"], software["name"], "P1324", repository.url).fetch("claims"))
      import_item(entity)
      SwmathImporter.new.sync_page([software])
      import_item(entity)
      DiscoverExternalRepositoriesWorker.new.perform(10)

      [ExternalSoftwareRecord.find_by!(source: "wikidata", identifier: entity["id"]),
        ExternalSoftwareRecord.find_by!(source: "swmath", identifier: id)].each do |record|
        assert_equal [repository.id], record.projects.ids
      end
      assert_predicate repository.reload, :catalogued?
      SoftwareSearchIndexer.index(repository.id)
      get "/api/v1/software/lookup", params: { kind: "name", q: software["name"] }
      assert_equal [repository.id], response.parsed_body.fetch("projects").pluck("project_id")
      next unless former

      assert_equal repository.id, former.reload.canonical_project_id
      assert_not Project.visible.exists?(former.id)
      get project_path(former)
      assert_response :success
      assert_select "a[href=?]", repository.url
      get api_v1_project_path(former, format: :json)
      assert_equal repository.id, response.parsed_body.fetch("id")
      get "/api/v1/projects/#{former.id}/search_context"
      assert_equal repository.id, response.parsed_body.fetch("project_id")
    end
  end

  test "destroying a repository removes its aliases and a registry record with a project cannot be destroyed" do
    SwmathImporter.new.sync_page([{ "id" => 831, "name" => "Tool 831" }])
    record = ExternalSoftwareRecord.find_by!(source: "swmath", identifier: "831")
    former = record.projects.sole
    assert_not record.destroy
    assert Project.exists?(former.id)

    repository = Project.create!(url: "https://github.com/example/tool-831", science_score: 0)
    entity = item("Q6831", "Tool 831", "P6830", "831")
    entity["claims"].merge!(item("Q6831", "Tool 831", "P1324", repository.url).fetch("claims"))
    import_item(entity)
    assert_equal repository.id, former.reload.canonical_project_id
    repository.destroy!
    assert_not Project.exists?(former.id)
  end

  test "a repository URL that redirects to an existing project leaves the registry project as its alias" do
    existing = Project.create!(url: "https://github.com/example/new-tool", science_score: 0)
    entity = item("Q6841", "Old Tool", "P6830", "841")
    import_item(entity)
    record = ExternalSoftwareRecord.find_by!(source: "wikidata", identifier: "Q6841")
    former = record.projects.sole
    old_url = "https://github.com/example/old-tool"
    entity["claims"].merge!(item("Q6841", "Old Tool", "P1324", old_url).fetch("claims"))
    import_item(entity)
    DiscoverExternalRepositoriesWorker.new.perform(10)
    assert_equal old_url, former.reload.url

    stub_request(:get, old_url).to_return(status: 301, headers: { "Location" => existing.url })
    stub_request(:get, existing.url).to_return(status: 200)
    former.sync

    assert_equal existing.id, former.reload.canonical_project_id
    assert_nil former.url
    assert_equal record.id, existing.reload.registry_record_id
    assert_equal [existing.id], record.projects.reload.ids
    assert_predicate existing, :catalogued?
    get project_path(former)
    assert_response :success
    assert_select "a[href=?]", existing.url
  end

  test "registry projects created separately for one product merge when a shared swMATH ID appears" do
    entity = item("Q6851", "Paired Stats", "P31", { "id" => RegistryProject::STATISTICAL_PACKAGE })
    import_item(entity)
    wikidata = ExternalSoftwareRecord.find_by!(source: "wikidata", identifier: "Q6851")
    first = wikidata.projects.sole
    software = { "id" => 851, "name" => "Paired Stats" }
    SwmathImporter.new.sync_page([software])
    swmath = ExternalSoftwareRecord.find_by!(source: "swmath", identifier: "851")
    second = swmath.projects.sole
    assert_not_equal first.id, second.id

    entity["claims"].merge!(item("Q6851", "Paired Stats", "P6830", "851").fetch("claims"))
    import_item(entity)
    SwmathImporter.new.sync_page([software])
    import_item(entity)

    assert_equal [first.id], wikidata.projects.reload.ids
    assert_equal [first.id], swmath.projects.reload.ids
    assert_equal first.id, second.reload.canonical_project_id
    assert_predicate first.reload, :catalogued?
    get api_v1_project_path(second, format: :json)
    assert_equal first.id, response.parsed_body.fetch("id")
  end

  test "a refused registry record destroy inside a transaction keeps its project links" do
    SwmathImporter.new.sync_page([{ "id" => 861, "name" => "Kept Links" }])
    record = ExternalSoftwareRecord.find_by!(source: "swmath", identifier: "861")
    ExternalSoftwareRecord.transaction { assert_not record.destroy }
    assert_equal 1, record.project_external_software_records.count
  end

  test "a Wikidata item with two swMATH IDs cannot combine the two swMATH products" do
    repository = Project.create!(url: "https://github.com/example/two-identifiers")
    entity = item("Q6871", "Shared name", "P6830", "821")
    entity["claims"]["P6830"] += item(entity["id"], "Shared name", "P6830", "822").dig("claims", "P6830")
    entity["claims"].merge!(item(entity["id"], "Shared name", "P1324", repository.url).fetch("claims"))
    import_item(entity)
    ids = %w[821 822].map do |id|
      SwmathImporter.new.sync_page([{ "id" => id.to_i, "name" => "Shared name" }])
      ExternalSoftwareRecord.find_by!(source: "swmath", identifier: id).projects.sole.id
    end
    assert_equal 3, [repository.id, *ids].uniq.size
  end

  test "a registry link restored by unsupported repository discovery survives the next identical refresh" do
    entity = item("Q880", "Application", "P6830", "817")
    import_item(entity)
    record = ExternalSoftwareRecord.find_by!(source: "wikidata", identifier: entity["id"])
    id = record.projects.sole.id
    %w[https://github.com/example/application https://unsupported.example/svn/application].each do |url|
      entity["claims"].merge!(item(entity["id"], "Application", "P1324", url).fetch("claims"))
      import_item(entity)
      DiscoverExternalRepositoriesWorker.new.perform(10)
    end
    assert_equal [id], record.projects.reload.ids
    import_item(entity)
    assert_equal [id], record.projects.reload.ids
  end

  test "an unsupported repository host leaves a catalogue project identified by its registry record" do
    entity = item("Q688", "Statistical Workbench", "P6830", "816")
    url = "https://svn.example.org/tools/statistical-workbench"
    entity["claims"].merge!(item("Q688", "Statistical Workbench", "P1324", url).fetch("claims"))
    import_item(entity)
    DiscoverExternalRepositoriesWorker.new.perform(10)
    record = ExternalSoftwareRecord.find_by!(source: "wikidata", identifier: "Q688")
    assert_equal ["unsupported"], record.discovery_result.fetch("repositories").pluck("status")
    project = record.projects.sole
    assert_predicate project, :catalogued?
    assert_nil project.repository_url
    import_item(entity)
    assert_equal project.id, record.projects.reload.sole.id
  end

  test "discovering a repository later retains the registry project's ID" do
    entity = item("Q886", "Research Suite", "P6830", "815")
    import_item(entity)
    record = ExternalSoftwareRecord.find_by!(source: "wikidata", identifier: "Q886")
    project = record.projects.sole
    url = "https://github.com/example/research-suite"
    entity["claims"].merge!(item("Q886", "Research Suite", "P1324", url).fetch("claims"))
    import_item(entity)
    assert_equal [project.id], record.projects.reload.ids
    DiscoverExternalRepositoriesWorker.new.perform(10)
    assert_equal url, project.reload.repository_url
    assert_equal [project.id], record.projects.reload.ids
    assert_equal "source_code_repository", record.project_external_software_records.sole.relationship
    assert_predicate project, :catalogued?
  end

  test "a statistical package can enter on its own QID and lose catalogue eligibility on refresh" do
    entity = item("Q867", "Analysis Lab", "P31", { "id" => RegistryProject::STATISTICAL_PACKAGE })
    import_item(entity)
    record = ExternalSoftwareRecord.find_by!(source: "wikidata", identifier: "Q867")
    project = record.projects.sole
    assert_predicate project, :catalogued?
    assert_equal project.id, Project.registry_catalogued.sole.id
    entity["claims"]["P31"].first["rank"] = "deprecated"
    import_item(entity)
    assert_empty record.projects.reload
    assert_not_predicate project.reload, :catalogued?
    entity["claims"]["P31"].first["rank"] = "preferred"
    import_item(entity)
    assert_equal project.id, record.projects.reload.sole.id
  end
end
