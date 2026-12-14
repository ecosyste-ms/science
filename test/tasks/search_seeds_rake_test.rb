require "test_helper"
require "rake"
require "sqlite3"
require "tmpdir"

class SearchSeedsRakeTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("search_seeds:export")
    Rake::Task["search_seeds:export"].reenable
    Rake::Task["search_seeds:export_parquet"].reenable
    @original_env = %w[OUTPUT LIMIT CLUE_EXPORT_BUCKET].to_h { |key| [key, ENV[key]] }
    @directory = Dir.mktmpdir("search-seeds-test")
    ENV["OUTPUT"] = File.join(@directory, "snapshot.sqlite3")
    ENV.delete("LIMIT")
    @records = []
  end

  teardown do
    @records.each { |record| record.destroy! if record.persisted? }
    @original_env.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    FileUtils.remove_entry(@directory)
  end

  test "README refresh rejects oversized batches before queuing jobs" do
    original = ENV["IDS"]
    task = Rake::Task["search_seeds:refresh_readmes"]
    ENV["IDS"] = (1..26).to_a.join(",")
    RepositoryScanWorker.expects(:perform_async).never
    task.reenable
    assert_raises(ArgumentError) { task.invoke }
  ensure
    ENV["IDS"] = original
    task.reenable
  end

  test "rake task writes queryable identities, provenance, coverage and snapshot metadata" do
    project = create(Project,
      url: "https://github.com/export/climate", name: "Climate's Tools\nLab", science_score: 50,
      description: "Climate models",
      repository: { "archived" => true, "previous_names" => ["export/ClimateLegacy"], "language" => "Python",
        "fork" => false, "source_name" => nil, "mirror_url" => "https://example.org/climate", "last_synced_at" => "2026-10-23T12:00:00Z",
        "metadata" => { "r_package_descriptions" => [{ "path" => "r/DESCRIPTION", "revision" => "abc123", "sha256" => "digest",
          "fields" => { "Package" => "ClimateR", "Description" => "R climate tools", "URL" => "https://example.org/climate" } }] } },
      packages: [{ "name" => "STATS", "ecosystem" => "conda" }],
      codemeta: { "identifier" => "10.1234/climate" }.to_json
    )
    other = create(Project, url: "https://github.com/export/stats", name: "Stats", science_score: 50)
    create(Project, url: "https://github.com/export/below-threshold", science_score: 19)
    host = create(Host, name: "Export GitHub")
    owner = create(Owner, host: host, login: "hidden", hidden: true)
    hidden = create(Project, url: "https://github.com/export/hidden", science_score: 50)
    hidden.update_columns(owner_id: owner.id)
    registry = create(PackageRegistry,
      name: "pypi.org", url: "https://pypi.org", ecosystem: "pypi", purl_type: "pypi"
    )
    package = create(Package,
      name: "Stats", package_registry: registry, published_by_project: project, purl: "pkg:pypi/stats"
    )
    field = create(Field, name: "Export Physics", domain: "Physical Sciences", openalex_id: "fields/31")
    create(ProjectField, project: project, field: field, confidence_score: 0.8)
    create(ProjectDependency, project: project, package_name: "numpy", ecosystem: "pypi", direct: true,
      metadata: { "source" => "repos_manifests", "occurrences" => [{ "filepath" => "requirements.txt" }] })

    output, progress = capture_io { Rake::Task["search_seeds:export"].invoke }

    result = JSON.parse(output)
    assert_equal ENV.fetch("OUTPUT"), result.fetch("output")
    assert_equal 2, result.dig("counts", "projects")
    assert_includes progress, "Exported 2 projects"
    SQLite3::Database.new(result.fetch("output")) do |db|
      assert_equal "ok", db.get_first_value("PRAGMA integrity_check")
      assert_empty db.execute("PRAGMA foreign_key_check")
      assert_equal [project.id, other.id], db.execute("SELECT project_id FROM projects ORDER BY project_id").flatten
      assert_equal "Climate's Tools\nLab", db.get_first_value("SELECT value FROM seeds WHERE source = 'project.name' AND project_id = ?", project.id)
      assert_equal [package.id, "pkg:pypi/stats"], db.get_first_row("SELECT package_id, purl FROM packages WHERE package_id IS NOT NULL")
      assert_equal ["10.1234/climate", "codemeta.identifier", "software"], db.get_first_row("SELECT normalized_value, source, relation FROM seeds WHERE type = 'doi'")
      assert_equal 2, db.get_first_value("SELECT projects FROM name_collisions WHERE normalized_value = 'stats'")
      assert_equal 1, db.get_first_value("SELECT projects FROM field_coverage WHERE openalex_id = 'fields/31'")
      assert_equal 1, db.get_first_value("SELECT package_entries FROM registry_coverage WHERE registry = 'PyPI.ORG'")
      assert_equal 1, db.get_first_value("SELECT entries_without_purl FROM registry_coverage WHERE ecosystem = 'CONDA'")
      assert_equal 3, db.get_first_value("PRAGMA user_version")
      assert_equal 2, db.get_first_value("SELECT COUNT(*) FROM project_contexts")
      context = JSON.parse(db.get_first_value("SELECT data FROM project_contexts WHERE project_id = ?", project.id))
      assert_equal "Climate models", context.fetch("descriptions").sole.fetch("value")
      assert_equal "Python", context.fetch("languages").sole.fetch("value")
      assert_equal "numpy", context.fetch("direct_dependencies").sole.fetch("name")
      assert_equal false, context.fetch("repository_provenance").fetch("fork").fetch("value")
      assert_nil context.fetch("repository_provenance").fetch("source_name").fetch("value")
      manifest = context.fetch("package_manifests").sole
      assert_equal "r/DESCRIPTION", manifest.fetch("path")
      assert_equal "ClimateR", manifest.fetch("names").sole.fetch("value")
      assert_equal "R climate tools", manifest.fetch("descriptions").sole.fetch("value")
      session = ActionDispatch::Integration::Session.new(Rails.application)
      session.get("/api/v1/projects/#{project.id}/search_context")
      assert_equal 200, session.response.status
      assert_equal session.response.parsed_body, context
      metadata = db.execute("SELECT key, value FROM metadata").to_h.transform_values { |value| JSON.parse(value) }
      assert_equal result.fetch("snapshot_id"), metadata.fetch("snapshot_id")
      assert_equal 3, metadata.fetch("schema_version")
      assert_equal 20, metadata.dig("selection", "minimum_science_score")
      assert_nil metadata.dig("selection", "limit")
      assert_equal "repeatable_read, read_only", metadata.fetch("source_isolation")
      assert_equal 1, metadata.dig("counts", "projects_without_packages")
      assert_equal 1, metadata.dig("counts", "projects_without_dois")
      assert_equal 1, metadata.dig("counts", "projects_without_fields")
      assert_equal 1, metadata.dig("counts", "package_entries_without_package_id")
      assert_equal 1, metadata.dig("counts", "package_entries_without_purl")
      assert_match(/\A[0-9a-f]{64}\z/, metadata.fetch("extractor_sha256"))
      assert_match(/\A[0-9a-f]{64}\z/, metadata.fetch("context_extractor_sha256"))
      assert_match(/\A[0-9a-f]{64}\z/, metadata.fetch("package_extractor_sha256"))
      assert_operator Time.iso8601(metadata.fetch("completed_at")), :>=, Time.iso8601(metadata.fetch("started_at"))
      plan = db.execute("EXPLAIN QUERY PLAN SELECT * FROM seeds WHERE type = 'name' AND normalized_value = 'stats'").flatten.join(" ")
      assert_includes plan, "seeds_lookup"
    end
  end

  test "rake task honours an explicit limit and records the subset" do
    first = create(Project, url: "https://github.com/export/first", science_score: 20)
    create(Project, url: "https://github.com/export/second", science_score: 20)
    ENV["LIMIT"] = "1"

    capture_io { Rake::Task["search_seeds:export"].invoke }

    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      assert_equal [first.id], db.execute("SELECT project_id FROM projects").flatten
      assert_equal 1, JSON.parse(db.get_first_value("SELECT value FROM metadata WHERE key = 'selection'")).fetch("limit")
    end
  end

  test "operator admission does not change the frozen export score requirement" do
    project = create(Project, url: "https://github.com/export/qualifying", science_score: 20)
    admitted = create(Project, url: "https://github.com/export/operator-admitted", science_score: 0)
    create(Catalogue::Admission, project: admitted, repository_url: admitted.url, decision: "accepted",
      reason: "Source implements a research solver", reviewed_by: "operator", reviewed_at: Time.current)
    capture_io { Rake::Task["search_seeds:export"].invoke }
    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      assert_equal [project.id], db.execute("SELECT project_id FROM projects").flatten
    end
  end

  test "a registry product and a namesake package keep their PostgreSQL project IDs in the clue export" do
    wrapper = create(Project, url: "https://github.com/example/analysis-wrapper", science_score: 50,
      packages: [{ "name" => "AnalysisKit", "purl" => "pkg:pypi/analysiskit" }])
    SwmathImporter.new.sync_page([{ "id" => 91234, "name" => "AnalysisKit" }])
    registry = ExternalSoftwareRecord.find_by!(source: "swmath", identifier: "91234")
    product = registry.projects.sole
    @records.push(product, registry)

    capture_io { Rake::Task["search_seeds:export"].invoke }
    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      clue, shared = db.get_first_row("SELECT id, shared_name FROM clues WHERE value = 'analysiskit'")
      assert_equal 1, shared
      assert_equal [[wrapper.id, wrapper.url], [product.id, nil]], db.execute(
        "SELECT DISTINCT project_id, repository_url FROM clue_candidate_details WHERE clue_id = ? ORDER BY project_id", [clue])
      assert_equal "registry_label", db.get_first_value(
        "SELECT json_extract(name_evidence, '$.kind') FROM seeds WHERE project_id = ? AND source = 'external_software_records.metadata.name'", [product.id])
    end
  end

  test "literal clue export deduplicates evidence while preserving candidates matching rules and years" do
    first = create(Project, url: "https://github.com/clues/first", name: "Star", science_score: 50,
      repository: { "homepage" => "https://EXAMPLE.org/Docs", "releases_url" => "https://repos.example/first/releases" },
      release_sync_state: { "releases" => { "url" => "https://repos.example/first/releases", "page" => 1, "completed_at" => Time.current.iso8601 } },
      codemeta: { "name" => "Star", "alternateName" => ["Star", "Climate\t Lab"], "identifier" => "10.1234/Star" }.to_json,
      packages: [{ "name" => "Star", "purl" => "pkg:pypi/star", "first_release_published_at" => "2005-01-01T00:00:00Z" }])
    create(Release, project: first, tag_name: "v1", uuid: "first", published_at: "2011-01-01")
    second = create(Project, url: "https://github.com/clues/second", name: "Star", science_score: 50,
      repository: { "homepage" => "https://example.org/docs" }, codemeta: { "alternateName" => ["Climate\u00a0Lab"] }.to_json)
    create(Project, url: "https://github.com/clues/third", name: "Sage", science_score: 50)
    record = create(ExternalSoftwareRecord, source: "rrid", identifier: "SCR_002285", status: "ok",
      retrieved_at: Time.current, next_refresh_at: 1.day.from_now)
    [first, second].each do |project|
      create(ProjectExternalSoftwareRecord, project: project, external_software_record: record,
        match_status: "matched", relationship: "source_code_repository", evidence: [{ "source_field" => "distributions.current" }])
    end
    duplicate = create(ExternalSoftwareRecord, source: "rrid", identifier: "RRID:SCR_002285", status: "ok",
      retrieved_at: Time.current, next_refresh_at: 1.day.from_now)
    create(ProjectExternalSoftwareRecord, project: first, external_software_record: duplicate,
      match_status: "matched", relationship: "source_code_repository", evidence: [{ "source_field" => "distributions.alternate" }])
    { "wikidata" => "Q123", "biotools" => "ClimateTools", "ascl" => "2401.123", "swmath" => "123" }.each do |scheme, value|
      identifier = create(ExternalSoftwareRecord, source: scheme, identifier: value, status: "ok",
        retrieved_at: Time.current, next_refresh_at: 1.day.from_now)
      create(ProjectExternalSoftwareRecord, project: first, external_software_record: identifier,
        match_status: "matched", relationship: "source_code_repository")
    end

    capture_io { Rake::Task["search_seeds:export"].invoke }

    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      assert_equal "ok", db.get_first_value("PRAGMA integrity_check")
      assert_empty db.execute("PRAGMA foreign_key_check")
      assert_equal 1, db.get_first_value("SELECT COUNT(*) FROM clues WHERE value = 'star' AND case_sensitive = 0")
      assert_equal [1, 1, 1, nil], db.get_first_row("SELECT shared_name, ordinary_word, ambiguous, suggested_start_year FROM clues WHERE value = 'star'")
      candidates = db.execute("SELECT project_id, package_entry_id, suggested_start_year FROM clue_candidates WHERE clue_id = (SELECT id FROM clues WHERE value = 'star') ORDER BY project_id, package_entry_id")
      assert_equal [first.id, first.id, second.id], candidates.map(&:first)
      assert_equal [2010, nil, nil], candidates.map(&:last)
      assert_equal [0, 1, 1], db.get_first_row("SELECT shared_name, ordinary_word, ambiguous FROM clues WHERE value = 'sage'")
      assert_equal [1, nil], db.get_first_row("SELECT shared_name, ordinary_word FROM clues WHERE value = 'climate lab'")
      assert_equal ["Climate\t Lab", "Climate\u00a0Lab"], db.execute(<<~SQL).flatten
        SELECT DISTINCT s.value FROM clue_seeds cs JOIN seeds s ON s.id = cs.seed_id
        JOIN clues c ON c.id = cs.clue_id WHERE c.value = 'climate lab' ORDER BY s.project_id
      SQL
      assert_equal 2, db.get_first_value("SELECT COUNT(*) FROM clues WHERE value IN ('example.org/Docs', 'example.org/docs') AND case_sensitive = 1")
      assert_equal 0, db.get_first_value("SELECT COUNT(*) FROM clues WHERE value LIKE 'https://example.org/%'")
      assert_equal ["10.1234/star"], db.execute("SELECT value FROM clues WHERE value LIKE '%10.1234/star' ORDER BY value").flatten
      assert_equal [first.id, second.id], db.execute("SELECT project_id FROM clue_candidates WHERE clue_id = (SELECT id FROM clues WHERE value = 'scr_002285') ORDER BY project_id").flatten
      assert_equal 3, db.get_first_value("SELECT COUNT(*) FROM clue_seeds WHERE clue_id = (SELECT id FROM clues WHERE value = 'scr_002285')")
      assert_equal ["ascl:2401.123", "climatetools", "https://ascl.net/2401.123", "https://zbmath.org/software/123", "q123", "swmath:123"], db.execute(<<~SQL).flatten
        SELECT DISTINCT c.value FROM clues c JOIN clue_seeds cs ON cs.clue_id = c.id
        JOIN seeds s ON s.id = cs.seed_id WHERE s.type IN ('ascl', 'biotools', 'wikidata', 'swmath') ORDER BY c.value
      SQL
      evidence = JSON.parse(db.get_first_value("SELECT identifier_evidence FROM seeds WHERE type = 'rrid' LIMIT 1"))
      assert_equal record.id, evidence.fetch("external_software_record_id")
      assert_equal "rrid", evidence.fetch("scheme")
      assert_equal [{ "source_field" => "distributions.current" }], evidence.fetch("evidence")
      assert_equal 0, db.get_first_value("SELECT COUNT(*) FROM seeds s WHERE NOT EXISTS (SELECT 1 FROM clue_seeds cs WHERE cs.seed_id = s.id)")
      assert_equal db.get_first_value("SELECT COUNT(*) FROM seeds"), db.get_first_value("SELECT COUNT(DISTINCT seed_id) FROM clue_seeds")
      assert_equal 2010, JSON.parse(db.get_first_value("SELECT search_year FROM projects WHERE project_id = ?", first.id)).fetch("suggested_start_year")
      metadata = JSON.parse(db.get_first_value("SELECT value FROM metadata WHERE key = 'literal_variants'"))
      assert_equal %w[identifier], metadata.fetch("rrid")
    end
  end

  test "export merges GitHub repository case variants and retains source spellings and candidates" do
    first = create(Project, url: "https://github.com/clues/first", name: "github.com/clues/mixedtool", science_score: 50,
      codemeta: { "codeRepository" => "https://GitHub.com/Clues/MixedTool" }.to_json,
      packages: [{ "name" => "MixedTool", "homepage" => "http://github.com/CLUES/MIXEDTOOL" }])
    second = create(Project, url: "https://github.com/clues/second", science_score: 50,
      repository: { "homepage" => "https://github.com/clues/mixedtool" })

    capture_io { Rake::Task["search_seeds:export"].invoke }

    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      assert_equal [[0]], db.execute("SELECT case_sensitive FROM clues WHERE value='github.com/clues/mixedtool'")
      assert_equal [first.id, second.id], db.execute(<<~SQL).flatten
        SELECT DISTINCT project_id FROM clue_candidates
        WHERE clue_id=(SELECT id FROM clues WHERE value='github.com/clues/mixedtool') ORDER BY project_id
      SQL
      assert_equal 1, db.get_first_value(<<~SQL)
        SELECT COUNT(DISTINCT package_entry_id) FROM clue_candidates
        WHERE clue_id=(SELECT id FROM clues WHERE value='github.com/clues/mixedtool')
      SQL
      assert_equal ["http://github.com/CLUES/MIXEDTOOL", "https://GitHub.com/Clues/MixedTool", "https://github.com/clues/mixedtool"], db.execute(<<~SQL).flatten.sort
        SELECT DISTINCT s.value FROM seeds s JOIN clue_seeds cs ON cs.seed_id=s.id JOIN clues c ON c.id=cs.clue_id
        WHERE c.value='github.com/clues/mixedtool' AND s.type IN ('repository_url', 'homepage_url')
      SQL
      assert_equal ['schemeless_url'], db.execute(<<~SQL).flatten
        SELECT DISTINCT cs.variant FROM clue_seeds cs JOIN seeds s ON s.id=cs.seed_id JOIN clues c ON c.id=cs.clue_id
        WHERE c.value='github.com/clues/mixedtool' AND s.type IN ('repository_url', 'homepage_url')
      SQL
      assert_equal 0, db.get_first_value('SELECT COUNT(*) FROM seeds s WHERE NOT EXISTS (SELECT 1 FROM clue_seeds cs WHERE cs.seed_id=s.id)')
    end
  end

  test "export marks reviewed institutional homepages while preserving specific URLs and their candidates" do
    urls = {
      "http://archive.org" => 1,
      "http://www.ncbi.nlm.nih.gov/" => 1,
      "https://www.ibm.com" => 1,
      "https://www.ibm.com/products/spss-statistics" => 0,
      "https://archive.org/?item=tool" => 0,
      "https://project.example/" => 0,
      "https://archive.org.example/" => 0,
    }
    urls.each_key.with_index do |url, i|
      create(Project, url: "https://github.com/homepages/tool#{i}", science_score: 50, repository: { "homepage" => url })
    end

    capture_io { Rake::Task["search_seeds:export"].invoke }

    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      urls.each do |url, flag|
        assert_equal [[url.sub(%r{\Ahttps?://}, ""), 1, flag, flag]], db.execute(<<~SQL, url), url
          SELECT c.value, c.case_sensitive, c.non_specific_url, c.ambiguous
          FROM clues c JOIN clue_seeds cs ON cs.clue_id = c.id JOIN seeds s ON s.id = cs.seed_id
          JOIN clue_candidates cc ON cc.clue_id = c.id AND cc.project_id = s.project_id
          WHERE s.source = 'repository.homepage' AND s.value = ?
        SQL
      end
    end
  end

  test "GitHub case normalization preserves other URL distinctions" do
    urls = {
      'https://www.github.com/Clues/MixedTool' => ['www.github.com/clues/mixedtool', 0],
      'https://github.com/Clues/MixedTool/' => ['github.com/clues/mixedtool/', 0],
      'https://github.com/Clues/MixedTool.git' => ['github.com/clues/mixedtool.git', 0],
      'https://github.com/Clues/MixedTool/blob/Main/README.md' => ['github.com/Clues/MixedTool/blob/Main/README.md', 1],
      'https://github.com/Clues/MixedTool/blob/main/readme.md' => ['github.com/Clues/MixedTool/blob/main/readme.md', 1],
      'https://github.com/Clues/MixedTool?tab=Readme' => ['github.com/Clues/MixedTool?tab=Readme', 1],
      'https://github.com/Clues/MixedTool#Section' => ['github.com/Clues/MixedTool#Section', 1],
      'https://github.com/Clues/MixedTool?' => ['github.com/Clues/MixedTool?', 1],
      'https://github.com/Topics/Science' => ['github.com/Topics/Science', 1],
      'https://github.com:8443/Clues/MixedTool' => ['github.com:8443/Clues/MixedTool', 1],
      'https://github.com//Clues/MixedTool' => ['github.com//Clues/MixedTool', 1],
      'https://github.com/Clues/%4DixedTool' => ['github.com/Clues/%4DixedTool', 1],
      'https://clues.github.io/Docs/Index' => ['clues.github.io/Docs/Index', 1],
      'https://github.com.example.org/Clues/MixedTool' => ['github.com.example.org/Clues/MixedTool', 1],
      'https://gitlab.com/Clues/MixedTool' => ['gitlab.com/Clues/MixedTool', 1],
    }
    create(Project, url: "https://github.com/clues/url-variants", science_score: 50,
      packages: urls.keys.map.with_index { |url, i| { "name" => "Tool#{i}", "homepage" => url } })

    capture_io { Rake::Task["search_seeds:export"].invoke }

    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      urls.each do |original, (literal, rule)|
        assert_equal [literal, rule], db.get_first_row(<<~SQL, original), original
          SELECT c.value, c.case_sensitive FROM clues c JOIN clue_seeds cs ON cs.clue_id=c.id
          JOIN seeds s ON s.id=cs.seed_id WHERE s.value=? AND s.type='homepage_url'
        SQL
      end
    end
  end

  test "export flags ordinary words and keeps punctuation-only names as raw seeds" do
    project = create(Project, url: "https://github.com/clues/and", name: "AND", science_score: 50,
      packages: [{ "name" => "and", "ecosystem" => "cran" }],
      codemeta: { "alternateName" => ["Can", "based", "Fig", "Differences", "Survey", "Sample", "Patterns",
        "Method", "Content", "======", "***", "\u2026\u2014\u2026", "Δ", "目录", "123", "C++", "ClueTestName"] }.to_json)

    capture_io { Rake::Task["search_seeds:export"].invoke }

    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      %w[and can based fig differences survey sample patterns method content].each do |word|
        assert_equal [1, 0, 1], db.get_first_row(
          "SELECT ordinary_word, punctuation_only, ambiguous FROM clues WHERE value = ?", word), word
      end
      ["δ", "目录", "123", "c++", "cluetestname", "github.com/clues/and"].each do |value|
        assert_equal [nil, 0], db.get_first_row(
          "SELECT ordinary_word, punctuation_only FROM clues WHERE value = ?", value), value
      end
      assert_equal 1, db.get_first_value("SELECT COUNT(*) FROM clues WHERE value = 'and'")
      assert_equal %w[project.name project.packages[0].name project.url], db.execute(<<~SQL).flatten.sort
        SELECT DISTINCT s.source FROM clue_seeds cs JOIN seeds s ON s.id = cs.seed_id
        JOIN clues c ON c.id = cs.clue_id WHERE c.value = 'and'
      SQL
      assert_equal [project.id], db.execute(<<~SQL).flatten
        SELECT DISTINCT project_id FROM clue_candidates
        WHERE clue_id = (SELECT id FROM clues WHERE value = 'and')
      SQL
      assert_equal ["***", "======", "…—…"], db.execute(<<~SQL).flatten
        SELECT s.value FROM seeds s WHERE NOT EXISTS (SELECT 1 FROM clue_seeds cs WHERE cs.seed_id = s.id)
        ORDER BY s.value
      SQL
    end
  end

  test "Parquet flags ordinary words with evidence for each reviewed language" do
    ENV["OUTPUT"] = File.join(@directory, "parquet")
    project = create(Project, url: "https://github.com/ryanxhr/por", name: "Por", science_score: 50,
      codemeta: { "alternateName" => ["A\u0301RBOL", "Cable", "目录"] }.to_json)
    create(Project, url: "https://github.com/dvdscripter/ini", name: "INI", science_score: 50)
    capture_io { Rake::Task["search_seeds:export_parquet"].invoke }

    directory = ENV.fetch("OUTPUT")
    clues = Parquet.each_row(File.join(directory, "clues.parquet")).index_by { |row| row.fetch("value") }
    sources = JSON.parse(File.read(File.join(directory, "manifest.json"))).fetch("word_sources").index_by { |row| row.fetch("id") }
    { "por" => %w[es pt], "ini" => %w[id] }.each do |word, languages|
      clue = clues.fetch(word)
      assert_equal [1, 1], clue.values_at("ordinary_word", "ambiguous"), word
      evidence = JSON.parse(clue.fetch("word_evidence")).select { |item| item["kind"] == "reviewed_list" }
      assert_equal languages, evidence.pluck("language").sort
      evidence.each do |item|
        source = sources.fetch(item.fetch("source"))
        assert_equal [item.fetch("language"), "reviewed_list"], source.values_at("language", "kind")
        assert_equal Digest::SHA256.file(Rails.root.join(source.fetch("file"))).hexdigest, source.fetch("sha256")
      end
    end
    dictionaries = sources.values.select { |source| source["kind"] == "dictionary" }
    assert_equal %w[en es], dictionaries.pluck("language").sort
    assert_equal %w[en es], JSON.parse(clues.fetch("cable").fetch("word_evidence"))
      .select { |item| item["kind"] == "dictionary" }.pluck("language").sort
    tree = clues.fetch("árbol")
    assert_equal [1, 1], tree.values_at("ordinary_word", "ambiguous")
    match = JSON.parse(tree.fetch("word_evidence")).find { |item| item["source"] == "mcr-es" }
    assert match.fetch("senses").any? { |sense| sense["definition"].to_s.include?("planta") && sense["synset"].present? }
    assert_empty JSON.parse(clues.fetch("目录").fetch("word_evidence"))
    candidates = Parquet.each_row(File.join(directory, "candidates.parquet"))
    assert candidates.any? { |candidate| candidate["clue_id"] == tree["id"] && candidate["project_id"] == project.id }
    assert_equal 0, clues.fetch("github.com/dvdscripter/ini").fetch("ambiguous")
  end

  test "export marks reviewed phrases and colon headings while preserving the original name seeds" do
    project = create(Project, url: "https://github.com/clues/eacirc", name: "The Framework", science_score: 50,
      citation_file: <<~CFF,
        cff-version: 1.2.0
        title: Data curation
        message: Please cite this software.
        authors:
          - name: Data Curation Team
      CFF
      codemeta: { "alternateName" => ["Figure 1:", "Methods:", "Methods::", "C++"] }.to_json)

    capture_io { Rake::Task["search_seeds:export"].invoke }

    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      rows = db.execute(<<~SQL, project.id)
        SELECT s.value, s.source, c.value, c.generic_name, c.ambiguous
        FROM clues c JOIN clue_seeds cs ON cs.clue_id = c.id JOIN seeds s ON s.id = cs.seed_id
        JOIN clue_candidates cc ON cc.clue_id = c.id AND cc.project_id = s.project_id
        WHERE s.project_id = ? AND s.type = 'name'
      SQL
      assert_includes rows, ["The Framework", "project.name", "the framework", 1, 1]
      assert_includes rows, ["Data curation", "citation_cff.title", "data curation", 1, 1]
      assert_includes rows, ["Figure 1:", "codemeta.alternateName", "figure 1:", 1, 1]
      assert_includes rows, ["Methods:", "codemeta.alternateName", "methods:", 1, 1]
      assert_includes rows, ["Methods::", "codemeta.alternateName", "methods::", 0, 0]
      assert_includes rows, ["C++", "codemeta.alternateName", "c++", 0, 0]
    end
  end

  test "export flags scientific words calendar names and reviewed acronyms while retaining evidence" do
    project = create(Project, url: "https://github.com/clues/qgis", name: "QGIS", science_score: 50,
      codemeta: { "alternateName" => %w[substrate outlier metrics plasticity December Monday HCP ALS TensorFlow ClueTestName] }.to_json)
    record = create(ExternalSoftwareRecord, source: "wikidata", identifier: "Q123", status: "ok",
      retrieved_at: Time.current, next_refresh_at: 1.day.from_now,
      metadata: { "aliases" => { "pl" => [{ "language" => "pl", "value" => "GIS" }] } })
    create(ProjectExternalSoftwareRecord, project: project, external_software_record: record,
      match_status: "matched", relationship: "source_code_repository")

    capture_io { Rake::Task["search_seeds:export"].invoke }

    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      %w[substrate outlier metrics plasticity december monday].each do |word|
        assert_equal [1, 1], db.get_first_row("SELECT ordinary_word, ambiguous FROM clues WHERE value=?", word), word
        evidence = JSON.parse(db.get_first_value("SELECT word_evidence FROM clues WHERE value=?", word))
        source = %w[december monday].include?(word) ? 'reviewed' : 'esdb'
        assert evidence.any? { |item| item['source'] == source }, word
      end
      %w[gis hcp als].each do |word|
        assert_equal [1, 1], db.get_first_row("SELECT generic_name, ambiguous FROM clues WHERE value=?", word), word
        assert_equal [project.id], db.execute(<<~SQL, word).flatten
          SELECT project_id FROM clue_candidates WHERE clue_id=(SELECT id FROM clues WHERE value=?)
        SQL
      end
      assert_equal ['pl', record.id], db.get_first_row(<<~SQL)
        SELECT json_extract(s.name_evidence, '$.language'), json_extract(s.name_evidence, '$.external_software_record_id')
        FROM seeds s JOIN clue_seeds cs ON cs.seed_id=s.id JOIN clues c ON c.id=cs.clue_id WHERE c.value='gis'
      SQL
      %w[tensorflow cluetestname].each do |word|
        assert_equal [nil, 0], db.get_first_row("SELECT ordinary_word, ambiguous FROM clues WHERE value=?", word), word
      end
      metadata = db.execute('SELECT key, value FROM metadata').to_h.transform_values { |value| JSON.parse(value) }
      dictionary = metadata.fetch('word_sources').find { |source| source['id'] == 'esdb' }
      assert_equal Digest::SHA256.file(Rails.root.join('config/search_seed_dictionary/english.txt')).hexdigest, dictionary.fetch('sha256')
      assert_equal File.readlines(Rails.root.join('config/search_seed_dictionary/english.txt')).size, dictionary.fetch('entries')
      assert_equal 0, db.get_first_value('SELECT COUNT(*) FROM seeds s WHERE NOT EXISTS (SELECT 1 FROM clue_seeds cs WHERE cs.seed_id=s.id)')
    end
  end

  test "export records URL specificity word evidence name origins and subset collisions" do
    original = create(Project, url: "https://github.com/clues/original", name: "SharedTool", science_score: 50,
      repository: { "fork" => false, "homepage" => "https://project.example/" },
      codemeta: { "alternateName" => ["ice", "perception", "cross", "About", "ClueTestName"] }.to_json,
      packages: [{ "name" => "SharedTool", "ecosystem" => "cran" }])
    fork = create(Project, url: "https://github.com/clues/fork", name: "SharedTool", science_score: 50,
      repository: { "fork" => true, "source_name" => "clues/original", "homepage" => "https://GITHUB.com/" })
    create(Project, url: "https://github.com/clues/unassessed", name: "SharedTool", science_score: 50)
    outside = create(Project, url: "https://github.com/clues/outside", name: "SharedTool", science_score: 50)
    ENV["LIMIT"] = "3"

    capture_io { Rake::Task["search_seeds:export"].invoke }

    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      assert_equal [1, 1], db.get_first_row("SELECT non_specific_url, ambiguous FROM clues WHERE value='github.com/'")
      assert_equal 0, db.get_first_value("SELECT non_specific_url FROM clues WHERE value='project.example/'")
      %w[ice perception cross].each do |word|
        assert_equal 1, db.get_first_value("SELECT ordinary_word FROM clues WHERE value=?", word)
        evidence = JSON.parse(db.get_first_value("SELECT word_evidence FROM clues WHERE value=?", word))
        assert evidence.any? { |item| item['source'] == 'esdb' && item['language'] == 'en' && item['kind'] == 'dictionary' }
      end
      assert_nil db.get_first_value("SELECT ordinary_word FROM clues WHERE value='cluetestname'")
      assert_equal [], JSON.parse(db.get_first_value("SELECT word_evidence FROM clues WHERE value='cluetestname'"))
      assert_equal [1, 1], db.get_first_row("SELECT generic_name, ambiguous FROM clues WHERE value='about'")
      assert_equal 'unknown', JSON.parse(db.get_first_value("SELECT name_evidence FROM seeds WHERE project_id=? AND source='project.name'", original.id)).fetch('kind')
      assert_equal 'declared_metadata', JSON.parse(db.get_first_value("SELECT name_evidence FROM seeds WHERE normalized_value='about'")).fetch('kind')
      assert_equal [3, 1, 1, 1, 'exported_projects'], db.get_first_row(<<~SQL)
        SELECT project_candidates, package_candidates, fork_projects, unknown_fork_projects, count_scope
        FROM clue_candidate_summary WHERE clue_id=(SELECT id FROM clues WHERE value='sharedtool')
      SQL
      assert_equal [1, 'clues/original'], db.get_first_row(<<~SQL, fork.id)
        SELECT fork, fork_source_name FROM clue_candidate_details
        WHERE clue_id=(SELECT id FROM clues WHERE value='sharedtool') AND project_id=?
      SQL
      assert_nil db.get_first_value('SELECT project_id FROM projects WHERE project_id=?', outside.id)
      metadata = db.execute('SELECT key, value FROM metadata').to_h.transform_values { |v| JSON.parse(v) }
      assert_equal 'exported_projects', metadata.fetch('candidate_count_scope')
      assert_equal 'en', metadata.fetch('word_sources').find { |source| source['id'] == 'esdb' }.fetch('language')
      assert_includes metadata.fetch('word_sources').find { |source| source['id'] == 'esdb' }.fetch('copyright_notice'), 'Kevin Atkinson'
    end
  end

  test "URL flags respect hosting paths and preserve dedicated homepages" do
    urls = {
      'https://github.com/' => 1, 'https://GITHUB.com/owner' => 1,
      'https://github.com/search?q=owner/repo' => 1, 'https://github.com/owner/repo' => 0,
      'https://gitlab.com/group' => 1, 'https://gitlab.com/group/subgroup/repo' => 0,
      'https://codeberg.org/' => 1, 'https://bitbucket.org/team/' => 1,
      'https://project.example/' => 0, 'https://project.github.io/' => 0,
    }
    urls.each_with_index do |(url, _), i|
      create(Project, url: "https://github.com/url-test/project#{i}", science_score: 50, repository: { 'homepage' => url })
    end

    capture_io { Rake::Task['search_seeds:export'].invoke }

    SQLite3::Database.new(ENV.fetch('OUTPUT')) do |db|
      urls.each do |url, expected|
        literal = url.sub('https://', '').sub('GITHUB.com', 'github.com')
        assert_equal expected, db.get_first_value('SELECT non_specific_url FROM clues WHERE value=?', literal), url
      end
    end
  end

  test "version refresh exports incomplete, corrected and fallback dates separately" do
    registry = create(PackageRegistry, name: "pypi.org", url: "https://pypi.org", ecosystem: "pypi", purl_type: "pypi")
    project = create(Project, url: "https://github.com/clues/dates", science_score: 50)
    packages = %w[incomplete corrected fallback].map.with_index do |name, index|
      url = "https://packages.ecosyste.ms/api/v1/registries/pypi.org/packages/#{name}/versions"
      package = create(Package, name: name, package_registry: registry, published_by_project: project,
        ecosystems_id: index + 1, purl: "pkg:pypi/#{name}", metadata: { "versions_url" => url })
      package.update!(version_sync_state: PackageVersionSync.new(package).source_identity.merge(
        "page" => 1, "completed_at" => 2.days.ago.iso8601, "synced_through" => 2.days.ago.iso8601))
      created = "2026-01-01T00:00:00Z"
      create(PackageVersion, package: package, number: "1.0", ecosystems_id: 101, published_at: created, fetched_at: 1.week.ago)
      date = "2012-06-01T00:00:00Z" unless name == "fallback"
      payload = { id: 101, number: "1.0", published_at: date || created, registry_published_at: date, created_at: created }
      headers = name == "incomplete" ? { "Link" => %(<#{url}?page=2>; rel="next") } : {}
      stub_request(:get, url).with(query: { per_page: "100", page: "1", sort: "created_at", order: "asc" })
        .to_return(body: [payload].to_json, headers: headers)
      SyncPackageVersionsWorker.new.perform(package.id)
      package
    end

    capture_io { Rake::Task["search_seeds:export"].invoke }

    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      incomplete, corrected, fallback = packages.map do |package|
        JSON.parse(db.get_first_value("SELECT search_year FROM packages WHERE package_id = ?", package.id))
      end
      assert_equal "2012-06-01T00:00:00Z", incomplete["earliest_release_at"]
      assert_nil incomplete["suggested_start_year"]
      assert_equal 2011, corrected["suggested_start_year"]
      assert_equal "package_versions.registry_published_at", corrected["evidence"].sole.fetch("source")
      assert_nil fallback["earliest_release_at"]
      assert_nil fallback["suggested_start_year"]
      assert_equal 1, fallback["evidence"].sole.fetch("fallback_records")
    end
  ensure
    SyncPackageVersionsWorker.jobs.clear
  end

  test "shared clue year covers the earliest known candidate when all candidate bounds are known" do
    [2012, 2001].each_with_index do |year, index|
      url = "https://repos.example/#{index}/releases"
      project = create(Project, url: "https://github.com/clues/#{index}", name: "SharedName", science_score: 50,
        repository: { "releases_url" => url },
        release_sync_state: { "releases" => { "url" => url, "completed_at" => Time.current.iso8601 } })
      create(Release, project: project, uuid: "release-#{index}", tag_name: "v1", published_at: "#{year}-01-01")
    end

    capture_io { Rake::Task["search_seeds:export"].invoke }

    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      assert_equal 2000, db.get_first_value("SELECT suggested_start_year FROM clues WHERE value = 'sharedname'")
      assert_equal [2000, 2011], db.execute("SELECT suggested_start_year FROM clue_candidates WHERE clue_id = (SELECT id FROM clues WHERE value = 'sharedname') ORDER BY suggested_start_year").flatten
    end
  end

  test "Parquet flags standalone years and preserves names containing a year" do
    ENV["OUTPUT"] = File.join(@directory, "parquet")
    create(Project, url: "https://github.com/export/year-clues", name: "Excel 2019", science_score: 50,
      codemeta: { "alternateName" => %w[1899 1900 1999 2019 2099 2100 20190] }.to_json)

    capture_io { Rake::Task["search_seeds:export_parquet"].invoke }
    clues = Parquet.each_row(File.join(ENV.fetch("OUTPUT"), "clues.parquet")).index_by { |row| row.fetch("value") }

    %w[1900 1999 2019 2099].each do |year|
      assert_equal [1, 1], clues.fetch(year).values_at("bare_year", "ambiguous"), year
    end
    ["1899", "2100", "20190", "excel 2019"].each do |value|
      assert_equal [0, 0], clues.fetch(value).values_at("bare_year", "ambiguous"), value
    end
  end

  test "Parquet flags dotted numbers and keeps their candidate and source" do
    ENV["OUTPUT"] = File.join(@directory, "parquet")
    project = create(Project, url: "https://github.com/miditoolbox/1.1", name: "MIDI Toolbox 1.1", science_score: 50,
      codemeta: { "alternateName" => %w[0.0 4.1.1 10.1038 v1.1 1..1 11] }.to_json)

    capture_io { Rake::Task["search_seeds:export_parquet"].invoke }
    directory = ENV.fetch("OUTPUT")
    clues = Parquet.each_row(File.join(directory, "clues.parquet")).index_by { |row| row.fetch("value") }
    %w[0.0 1.1 4.1.1 10.1038].each do |value|
      assert_equal [1, 1], clues.fetch(value).values_at("dotted_number", "ambiguous"), value
    end
    ["midi toolbox 1.1", "github.com/miditoolbox/1.1", "v1.1", "1..1", "11"].each do |value|
      assert_equal 0, clues.fetch(value).fetch("dotted_number"), value
    end

    clue_id = clues.fetch("1.1").fetch("id")
    candidate = Parquet.each_row(File.join(directory, "candidates.parquet")).find { |row| row["clue_id"] == clue_id }
    source = Parquet.each_row(File.join(directory, "provenance.parquet")).find { |row| row["clue_id"] == clue_id }
    assert_equal project.url, candidate.fetch("repository_url")
    assert_equal "project.url", source.fetch("source")
  end

  test "Parquet export omits bare DOI resolver URLs and retains identifiable DOIs" do
    ENV["OUTPUT"] = File.join(@directory, "parquet")
    create(Project, url: "https://github.com/export/doi", science_score: 50,
      repository: { "homepage" => "https://DOI.org" },
      citation_file: { "cff-version" => "1.2.0", "title" => "Example Tool", "message" => "Please cite this software.",
        "authors" => [{ "name" => "Example Team" }], "url" => "http://dx.doi.org/", "repository-code" => "https://www.doi.org/",
        "doi" => "10.1234/tool" }.to_yaml)
    create(Project, url: "https://github.com/export/doi-path", science_score: 50,
      repository: { "homepage" => "https://doi.org/10.1234/tool" })

    capture_io { Rake::Task["search_seeds:export_parquet"].invoke }

    literals = Parquet.each_row(File.join(ENV.fetch("OUTPUT"), "clues.parquet")).map { |row| row.fetch("value") }
    assert_empty literals & %w[doi.org dx.doi.org/ www.doi.org/]
    assert_includes literals, "10.1234/tool"
    assert_includes literals, "doi.org/10.1234/tool"
  end

  test "Parquet files resolve shared clues to their project, package and source" do
    File.stubs(:link).raises(Errno::ENOTSUP)
    ENV["OUTPUT"] = File.join(@directory, "parquet")
    first = create(Project, url: "https://github.com/export/parquet-a", name: "SampleLib", science_score: 50)
    other = create(Project, url: "https://github.com/export/parquet-b", name: "Other", science_score: 20,
      packages: [{ "name" => "SampleLib", "ecosystem" => "pypi" }])
    create(Project, url: "https://github.com/export/excluded", name: "Excluded", science_score: 19)

    output, = capture_io { Rake::Task["search_seeds:export_parquet"].invoke }
    directory = ENV.fetch("OUTPUT")
    result = JSON.parse(output)
    manifest = JSON.parse(File.read(File.join(directory, "manifest.json")))
    assert_equal result.fetch("snapshot_id"), manifest.fetch("snapshot_id")
    assert_equal result.fetch("files"), manifest.fetch("files")
    rows = %w[clues candidates provenance].to_h do |name|
      records = Parquet.each_row(File.join(directory, "#{name}.parquet")).to_a
      assert_equal records.length, manifest.fetch("files").fetch("#{name}.parquet")
      [name, records]
    end
    clue = rows.fetch("clues").select { |r| r["value"] == "samplelib" }.sole
    assert_equal [0, 1, 1], clue.values_at("case_sensitive", "ambiguous", "shared_name")
    candidates = rows.fetch("candidates").select { |r| r["clue_id"] == clue["id"] }.index_by { |r| r["project_id"] }
    assert_equal [first.id, other.id].sort, candidates.keys.sort
    assert_nil candidates.fetch(first.id)["package_entry_id"]
    assert_equal first.url, candidates.fetch(first.id)["repository_url"]
    package_id = candidates.fetch(other.id).fetch("package_entry_id")
    assert_not_nil package_id
    sources = rows.fetch("provenance").select { |r| r["clue_id"] == clue["id"] }
    original = sources.find { |r| r["source"] == "project.name" && r["project_id"] == first.id }
    assert_equal ["SampleLib", "whitespace"], original.values_at("value", "variant")
    assert JSON.parse(original.fetch("name_evidence")).key?("kind")
    assert sources.any? { |r| r["package_entry_id"] == package_id && r["project_id"] == other.id }
    assert_equal [first.id, other.id].sort, rows.fetch("candidates").pluck("project_id").uniq.sort
    assert_equal manifest.dig("counts", "clue_seed_links"), rows.fetch("provenance").size
  end

  test "Parquet exports only the repository URL for a below-threshold registry project" do
    ENV["OUTPUT"] = File.join(@directory, "parquet")
    project = create(Project, url: "https://github.com/export/Bandage", name: "Bandage", science_score: 0,
      packages: [{ "name" => "bandage-tools", "ecosystem" => "conda" }])
    biotools = create(ExternalSoftwareRecord, source: "biotools", identifier: "bandage",
      status: "ok", retrieved_at: Time.current, next_refresh_at: 1.day.from_now)
    rrid = create(ExternalSoftwareRecord, source: "rrid", identifier: "SCR_022772",
      status: "error", retrieved_at: 1.day.ago, next_refresh_at: 1.day.from_now)
    [biotools, rrid].each do |record|
      create(ProjectExternalSoftwareRecord, project: project, external_software_record: record,
        match_status: "matched", relationship: "source_code_repository", evidence: [{ "repository_url" => project.url }])
    end
    hidden = create(Project, url: "https://github.com/export/hidden-bandage", science_score: 4)
    host = create(Host, name: "Export GitHub")
    hidden.update_columns(owner_id: create(Owner, host: host, login: "hidden", hidden: true).id)
    create(ProjectExternalSoftwareRecord, project: hidden, external_software_record: biotools,
      match_status: "matched", relationship: "source_code_repository")
    other = create(Project, url: "https://github.com/export/other-bandage", science_score: 19)
    create(ProjectExternalSoftwareRecord, project: other, external_software_record: biotools,
      match_status: "ambiguous", relationship: "source_code_repository")
    create(ProjectExternalSoftwareRecord, project: other, external_software_record: rrid,
      match_status: "matched", relationship: "software_version")
    wikidata = create(ExternalSoftwareRecord, source: "wikidata", identifier: "Q123",
      status: "ok", retrieved_at: Time.current, next_refresh_at: 1.day.from_now)
    create(ProjectExternalSoftwareRecord, project: other, external_software_record: wikidata,
      match_status: "matched", relationship: "source_code_repository")

    capture_io { Rake::Task["search_seeds:export_parquet"].invoke }

    directory = ENV.fetch("OUTPUT")
    clue = Parquet.each_row(File.join(directory, "clues.parquet")).to_a.sole
    assert_equal "github.com/export/bandage", clue.fetch("value")
    candidate = Parquet.each_row(File.join(directory, "candidates.parquet")).to_a.sole
    assert_equal [clue.fetch("id"), project.id, nil], candidate.values_at("clue_id", "project_id", "purl")
    sources = Parquet.each_row(File.join(directory, "provenance.parquet")).map do |row|
      assert_equal [clue.fetch("id"), project.id, "repository_url"], row.values_at("clue_id", "project_id", "type")
      JSON.parse(row.fetch("identifier_evidence")).values_at("scheme", "identifier")
    end
    assert_equal [["biotools", "bandage"], ["rrid", "SCR_022772"]], sources.sort
  end

  test "Parquet includes the former URL matched by the registry for a below-threshold project" do
    ENV["OUTPUT"] = File.join(@directory, "parquet")
    project = create(Project, url: "https://github.com/export/current", science_score: 1)
    former = "https://github.com/export/former"
    create(ProjectRepositoryAlias, project: project, url: former)
    create(ProjectRepositoryAlias, project: project, url: "https://github.com/export/unconfirmed")
    BiotoolsImporter.new.sync_page([{ "biotoolsID" => "renamed", "name" => "Renamed",
      "link" => [{ "type" => ["Repository"], "url" => former }] }])
    @records.unshift(ExternalSoftwareRecord.find_by!(source: "biotools", identifier: "renamed"))

    capture_io { Rake::Task["search_seeds:export_parquet"].invoke }

    clues = Parquet.each_row(File.join(ENV.fetch("OUTPUT"), "clues.parquet")).index_by { |row| row.fetch("value") }
    assert_equal %w[github.com/export/current github.com/export/former], clues.keys.sort
    alias_id = clues.fetch("github.com/export/former").fetch("id")
    provenance = Parquet.each_row(File.join(ENV.fetch("OUTPUT"), "provenance.parquet")).find { |row| row["clue_id"] == alias_id }
    assert_equal [project.id, "project_repository_aliases.url"], provenance.values_at("project_id", "source")
    assert_equal %w[biotools renamed], JSON.parse(provenance.fetch("identifier_evidence")).values_at("scheme", "identifier")
  end

  test "Parquet export skips punctuation-only URL and name clues" do
    ENV["OUTPUT"] = File.join(@directory, "parquet")
    create(Project, url: "https://github.com/export/dot", name: "-", science_score: 50,
      repository: { "homepage" => "http://." }, codemeta: { "alternateName" => ["C++"] }.to_json)
    create(Project, url: "https://github.com/export/ellipsis", name: ":", science_score: 50,
      repository: { "homepage" => "http://..." })

    capture_io { Rake::Task["search_seeds:export_parquet"].invoke }

    values = Parquet.each_row(File.join(ENV.fetch("OUTPUT"), "clues.parquet")).map { |row| row.fetch("value") }
    assert_empty values & %w[. ... - :]
    assert_includes values, "c++"
  end

  test "scheduled task publishes the complete export before updating latest" do
    require "aws-sdk-s3"
    create(Project, url: "https://github.com/export/first", name: "First", science_score: 30)
    create(Project, url: "https://github.com/export/second", name: "Second", science_score: 30)
    ENV["LIMIT"] = "1"
    ENV["CLUE_EXPORT_BUCKET"] = "configured-clue-bucket"
    client = Aws::S3::Client.new(stub_responses: true)
    Aws::S3::Client.stubs(:new).returns(client)
    uploads = {}
    client.stub_responses(:put_object, lambda { |ctx|
      assert_equal "configured-clue-bucket", ctx.params[:bucket]
      body = ctx.params.fetch(:body)
      uploads[ctx.params.fetch(:key)] = body.respond_to?(:read) ? body.read : body
      {}
    })

    task = Rake::Task["search_seeds:export_and_publish"]
    task.reenable
    output, = capture_io { task.invoke }
    manifest_key = JSON.parse(output).fetch("manifest")
    manifest = JSON.parse(uploads.fetch(manifest_key))
    assert_equal 2, manifest.dig("counts", "projects")
    manifest.fetch("files").each_key do |filename|
      assert uploads.fetch(File.join(File.dirname(manifest_key), filename)).start_with?("PAR1")
    end
    assert_equal "clues/latest.json", uploads.keys.last
    assert_equal manifest_key, JSON.parse(uploads.fetch("clues/latest.json")).fetch("manifest")
  end

  test "empty Parquet datasets retain their schema and an existing destination is preserved" do
    ENV["OUTPUT"] = File.join(@directory, "empty")
    capture_io { Rake::Task["search_seeds:export_parquet"].invoke }
    path = File.join(ENV.fetch("OUTPUT"), "clues.parquet")
    assert_empty Parquet.each_row(path).to_a
    assert_includes Parquet.metadata(path).fetch("schema").fetch("fields").pluck("name"), "id"
    task = Rake::Task["search_seeds:export_parquet"]
    task.reenable
    assert_raises(Errno::EEXIST) { task.invoke }
    assert_equal ["empty"], Dir.children(@directory)
  end

  test "a failed Parquet write leaves no partial dataset" do
    require "parquet"
    ENV["OUTPUT"] = File.join(@directory, "failed")
    Parquet.stubs(:write_rows).raises(IOError, "disk full")
    assert_raises(IOError) { capture_io { Rake::Task["search_seeds:export_parquet"].invoke } }
    assert_empty Dir.children(@directory)
  end

  test "invalid limits fail before creating a file" do
    ENV["LIMIT"] = "0"

    error = assert_raises(ArgumentError) { Rake::Task["search_seeds:export"].invoke }

    assert_includes error.message, "LIMIT must be a positive integer"
    assert_empty Dir.children(@directory)
  end

  test "existing output is preserved" do
    File.write(ENV.fetch("OUTPUT"), "existing snapshot")

    assert_raises(Errno::EEXIST) { Rake::Task["search_seeds:export"].invoke }

    assert_equal "existing snapshot", File.read(ENV.fetch("OUTPUT"))
    assert_equal ["snapshot.sqlite3"], Dir.children(@directory)
  end

  test "a failed export leaves no partial snapshot" do
    create(Project, url: "https://github.com/export/failure", science_score: 20)
    ProjectSearchSeeds.any_instance.stubs(:as_json).raises("source failure")

    error = assert_raises(RuntimeError) { Rake::Task["search_seeds:export"].invoke }

    assert_equal "source failure", error.message
    assert_empty Dir.children(@directory)
  end

  test "source snapshot is read only and consistent across batches" do
    first = create(Project, url: "https://github.com/export/consistent-first", name: "First", science_score: 20)
    second = create(Project, url: "https://github.com/export/consistent-second", name: "Before", science_score: 20)
    changed = false
    progress = lambda do |_message|
      assert_equal "on", Project.connection.select_value("SHOW transaction_read_only")
      assert_equal "repeatable read", Project.connection.select_value("SHOW transaction_isolation")
      next if changed

      Thread.new do
        Project.connection_pool.with_connection do
          Project.where(id: second.id).update_all(name: "After")
        end
      end.value
      changed = true
    end

    SearchSeedExport.new(output: ENV.fetch("OUTPUT"), batch_size: 1, progress: progress).export

    assert_equal "After", second.reload.name
    SQLite3::Database.new(ENV.fetch("OUTPUT")) do |db|
      assert_equal [[first.id, "First"], [second.id, "Before"]], db.execute(
        "SELECT project_id, value FROM seeds WHERE source = 'project.name' ORDER BY project_id"
      )
    end
  end

  def create(model, **attributes)
    model.create!(attributes).tap { |record| @records.unshift(record) }
  end
end
