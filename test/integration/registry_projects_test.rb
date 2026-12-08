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
      assert_equal project.registry_record.record_url, response.parsed_body.fetch("url")
      project
    end
    assert_equal 3, [wrapper, *products].pluck(:id).uniq.size
    SoftwareSearchIndexer.index(wrapper.id)
    get "/api/v1/software/lookup", params: { kind: "name", q: "Stats" }
    assert_response :success
    assert_equal [wrapper, *products].pluck(:id).sort, response.parsed_body.fetch("projects").pluck("project_id").sort
    assert_equal 2, response.parsed_body.fetch("projects").count { |row| row.fetch("repository_url").nil? }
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
