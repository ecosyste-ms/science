require "test_helper"
require "rake"

class Api::V1::SoftwareProductsTest < ActionDispatch::IntegrationTest
  PATH = "/api/v1/software/products"

  def stored(source, identifier, metadata = {})
    ExternalSoftwareRecord.create!(source: source, identifier: identifier, metadata: metadata,
      status: "ok", retrieved_at: Time.current, next_refresh_at: 1.month.from_now)
  end

  def claim(id, value, rank = "normal")
    { "id" => id, "rank" => rank, "mainsnak" => { "snaktype" => "value", "datavalue" => { "value" => value } } }
  end

  def lookup(scheme, identifier, **params)
    get PATH, params: { scheme: scheme, identifier: identifier }.merge(params)
    assert_response :success
    response.parsed_body
  end

  test "a repository-free Wikidata item resolves by its aliases and supported identifiers" do
    metadata = {
      "lastrevid" => 43, "aliases" => { "fr" => [{ "language" => "fr", "value" => "Image J" }] },
      "claims" => { "P6830" => [claim("a", "0042")], "P9712" => [claim("b", "RRID:SCR_003070")],
        "P275" => [claim("c", { "id" => "Q3238057" })],
        "P10283" => [claim("d", "C123"), claim("e", "W999", "deprecated")] }
    }
    item = stored("wikidata", "Q1659584", metadata)
    stored("swmath", "42")
    expected = lookup("wikidata", "q1659584").fetch("products").sole
    refs = expected.fetch("references").index_by { |r| r["scheme"] }
    assert_equal %w[rrid swmath], refs.keys.sort
    assert_equal metadata["claims"]["P6830"].first, refs["swmath"]["statement"]
    assert_equal ["42"], refs["swmath"]["records"].pluck("identifier")
    assert_empty refs["rrid"]["records"]
    assert_equal metadata["claims"]["P275"], expected["licences"]
    assert_equal [expected], lookup("name", "IMAGE   J")["products"]
    assert_equal [expected], lookup("swmath", "0042")["products"]
    assert_equal [expected], lookup("rrid", "scr_003070")["products"]
    stored("rrid", "SCR_003070")
    rrid = lookup("swmath", "42")["products"].sole["references"].find { |ref| ref["scheme"] == "rrid" }
    assert_equal "SCR_003070", rrid["records"].sole["identifier"]
    item.update!(metadata: metadata.merge("claims" => {}))
    assert_empty lookup("rrid", "SCR_003070")["products"]
    item.update!(status: "missing")
    assert_empty lookup("name", "Image J")["products"]
  end

  test "products sharing a name are paginated independently of repository projects" do
    %w[Q100 Q101].each { |qid| stored("wikidata", qid, { "labels" => { "en" => { "value" => "Example" } } }) }
    first = lookup("name", "example", limit: 1)
    assert_equal ["Q100"], first["products"].pluck("qid")
    last = lookup("name", "example", limit: 1, after_id: first.fetch("next_after_id"))
    assert_equal ["Q101"], last["products"].pluck("qid")
    assert_nil last["next_after_id"]
    get PATH, params: { scheme: "openalex", identifier: "C123" }
    assert_response :bad_request
  end

  test "a Wikidata DOI surfaces a referenced OpenAlex work with its own type and title" do
    doi = "10.5281/zenodo.1003420"
    item = stored("wikidata", "Q1131652", { "claims" => { "P356" => [claim("a", doi.upcase)] } })
    work = { "id" => "https://openalex.org/W6929904570", "doi" => "https://doi.org/#{doi}",
      "type" => "other", "display_name" => "Rocq 9.3.0" }
    request = stub_request(:get, "https://api.openalex.org/works")
      .with(query: hash_including("filter" => "doi:#{doi}", "select" => OpenAlexSoftwareClient::FIELDS, "include_xpac" => "true"))
      .to_return(headers: { "Content-Type" => "application/json" }, body: { results: [
        work, work.merge("id" => "W12345", "doi" => "https://doi.org/10.1234/unrelated")
      ] }.to_json)
    2.times { WikidataWorkImport.run(client: OpenAlexApiClient.new(api_key: "test")) }
    assert_requested request, times: 2
    assert_equal 1, ExternalSoftwareRecord.where(source: "openalex").count
    product = lookup("doi", doi)["products"].sole
    evidence = product["references"].sole["records"].sole
    assert_equal "W6929904570", evidence["identifier"]
    assert_equal work.slice("type", "display_name", "doi"), evidence["work"]
    assert_equal [product], lookup("openalex", work["id"])["products"]
    assert_equal [product], lookup("wikidata", item.identifier)["products"]
    assert_empty ProjectExternalSoftwareRecord.where(external_software_record_id: item.id)
  end

  test "the backfill indexes previously stored metadata and can be rerun" do
    record = stored("wikidata", "Q77")
    record.update_columns(metadata: { "claims" => { "P6830" => [claim("a", "777")] } })
    Rails.application.load_tasks unless Rake::Task.task_defined?("wikidata:index_references")
    task = Rake::Task["wikidata:index_references"]
    2.times { task.reenable; task.invoke }
    assert_equal ["Q77"], lookup("swmath", "777")["products"].pluck("qid")
  end

  test "referenced works use the current DOI statements before the lookup index is backfilled" do
    doi = "10.1234/release."
    image_doi = "10.1234/figure.png"
    claims = [claim("a", doi), claim("b", image_doi, "preferred"), claim("c", "10.1234/old", "deprecated")]
    item = stored("wikidata", "Q77", { "claims" => { "P356" => claims } })
    item.update_columns(registry_keys: [])
    works = [doi, image_doi].each_with_index.map do |id, index|
      { "id" => "https://openalex.org/W#{index + 1}", "doi" => "https://doi.org/#{id}", "type" => "other" }
    end
    request = stub_request(:get, "https://api.openalex.org/works")
      .with(query: hash_including("filter" => "doi:#{doi}|#{image_doi}"))
      .to_return(headers: { "Content-Type" => "application/json" }, body: { results: works }.to_json)

    assert_equal 2, WikidataWorkImport.run(client: OpenAlexApiClient.new(api_key: "test"))
    assert_requested request
    references = lookup("wikidata", item.identifier).fetch("products").sole.fetch("references")
    assert_equal [[doi, "W1"], [image_doi, "W2"]], references.map { |ref| [ref["identifier"], ref["records"].sole["identifier"]] }
  end
end
