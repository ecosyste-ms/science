require "digest"
require "fileutils"
require "tempfile"

class SearchSeedExport
  SCHEMA_VERSION = 3
  BATCH_SIZE = 250
  COLUMNS = {
    projects: %i[project_id repository_url science_score updated_at last_synced_at search_year suggested_start_year],
    packages: %i[project_id package_id purl registry ecosystem search_year suggested_start_year],
    seeds: %i[project_id package_entry_id type value normalized_value source relation identifier_evidence name_evidence],
    project_fields: %i[project_id openalex_id name domain confidence_score],
    project_contexts: %i[project_id data],
  }.freeze

  attr_reader :output, :limit, :batch_size, :progress, :database, :statements

  def initialize(output: nil, limit: nil, batch_size: BATCH_SIZE, progress: nil)
    @output = File.expand_path(output.presence || Rails.root.join(
      "tmp", "search-seeds-#{Time.current.utc.strftime('%Y%m%dT%H%M%SZ')}.sqlite3"
    ))
    @limit = positive_integer(limit, "LIMIT") if limit.present?
    @batch_size = positive_integer(batch_size, "batch size")
    @progress = progress
    @statements = {}
  end

  def export
    require "sqlite3"

    raise Errno::EEXIST, output if File.exist?(output) || File.symlink?(output)

    FileUtils.mkdir_p(File.dirname(output))
    Tempfile.create([".search-seeds-", ".sqlite3"], File.dirname(output)) do |file|
      write_database(file.path)
      File.link(file.path, output)
    end
    { output: output, snapshot_id: @snapshot_id, counts: @counts }
  end

  def write_database(path)
    @database = SQLite3::Database.new(path)
    database.execute_batch(File.read(Rails.root.join("db/search_seeds.sql")))
    prepare_statements
    @snapshot_id = SecureRandom.uuid
    database.transaction do
      write_metadata("schema_version", SCHEMA_VERSION)
      write_metadata("snapshot_id", @snapshot_id)
      write_metadata("started_at", Time.current.utc.iso8601(6))
      write_metadata("selection", {
        visible: true,
        minimum_science_score: Project::SCIENCE_SCORE_THRESHOLD,
        registry_projects: true,
        below_threshold_repository_url: ProjectExternalSoftwareRecord::RESEARCH_REGISTRIES,
        order: "project_id ASC",
        limit: limit,
      })
      write_metadata("extractor_sha256", Digest::SHA256.file(
        Rails.root.join("app/services/project_search_seeds.rb")
      ).hexdigest)
      write_metadata("context_extractor_sha256", Digest::SHA256.file(
        Rails.root.join("app/services/project_search_context.rb")
      ).hexdigest)
      write_metadata("package_extractor_sha256", Digest::SHA256.file(
        Rails.root.join("app/services/project_package_entries.rb")
      ).hexdigest)
      %w[search_seed_year search_seed_clues search_seed_words software_identifier].each do |name|
        write_metadata("#{name}_sha256", Digest::SHA256.file(Rails.root.join("app/services/#{name}.rb")).hexdigest)
      end
      write_metadata("common_words_sha256", Digest::SHA256.file(Rails.root.join("config/search_seed_common_words.txt")).hexdigest)
      write_metadata("generic_names_sha256", Digest::SHA256.file(Rails.root.join("config/search_seed_generic_names.txt")).hexdigest)
      words = SearchSeedWords.new
      write_metadata("word_sources", words.sources)
      write_metadata("candidate_count_scope", "exported_projects")
      write_metadata("literal_variants", SearchSeedClues::RULES)
      write_metadata("source_isolation", "repeatable_read, read_only")
      export_projects
      SearchSeedClues.populate(database, words: words)
      @counts = coverage_counts
      write_metadata("counts", @counts)
      write_metadata("completed_at", Time.current.utc.iso8601(6))
    end
    database.execute("ANALYZE")
    raise "SQLite integrity check failed" unless database.get_first_value("PRAGMA quick_check") == "ok"
    raise "SQLite foreign key check failed" if database.execute("PRAGMA foreign_key_check").any?
  ensure
    statements.each_value(&:close)
    @statements = {}
    database&.close
  end

  def export_projects
    Project.transaction(isolation: :repeatable_read) do
      Project.connection.execute("SET TRANSACTION READ ONLY")
      Project.uncached do
        registry_links = ProjectExternalSoftwareRecord.research_registry_matches
          .where("LOWER(project_external_software_records.relationship) = ?", "source_code_repository")
        below_threshold = Project.where(science_score: ...Project::SCIENCE_SCORE_THRESHOLD, id: registry_links.select(:project_id))
        ids = Project.scientific.or(below_threshold).or(Project.registry_catalogued).visible.order(:id).limit(limit).select(:id)
        # Select eligible IDs once rather than repeating the registry join for each batch.
        Project.connection.execute("DECLARE export_project_ids NO SCROLL CURSOR FOR #{ids.to_sql}")
        count = 0
        loop do
          batch = Project.connection.select_values("FETCH FORWARD #{batch_size} FROM export_project_ids")
          break if batch.empty?

          projects = ProjectSearchSeeds.scope(Project.where(id: batch)).select(*ProjectSearchContext::PROJECT_COLUMNS)
            .preload(direct_project_dependencies: { package: :package_registry }, project_fields: :field).to_a
          years = SearchSeedYear.new(projects)
          catalogued = Project.registry_catalogued.where(id: batch).pluck(:id).to_set
          registry_ids = projects.reject { |project| catalogued.include?(project.id) || project.science_score >= Project::SCIENCE_SCORE_THRESHOLD }.map(&:id)
          links = registry_links.where(project_id: registry_ids).preload(:external_software_record).order(:id).group_by(&:project_id)
          projects.each { |project| write_project(project, years: years, registry_links: links[project.id]) }
          count += projects.length
          progress&.call("Exported #{count} projects")
        end
      end
    end
  end

  def write_project(project, years:, registry_links:)
    extractor = ProjectSearchSeeds.new(project, years: years)
    record = if registry_links
      extractor.project_attributes.merge(seeds: extractor.registry_repository_seeds(registry_links), packages: [])
    else
      extractor.as_json
    end
    insert(:projects, record.merge(suggested_start_year: record.dig(:search_year, :suggested_start_year)))
    insert(:project_contexts, project_id: project.id, data: ProjectSearchContext.new(project).to_json)
    record.fetch(:seeds).each do |seed|
      insert(:seeds, seed.merge(project_id: project.id, package_entry_id: nil))
    end
    record.fetch(:packages).each do |package|
      insert(:packages, package.merge(project_id: project.id, suggested_start_year: package.dig(:search_year, :suggested_start_year)))
      package_entry_id = database.last_insert_row_id
      package.fetch(:seeds).each do |seed|
        insert(:seeds, seed.merge(project_id: project.id, package_entry_id: package_entry_id))
      end
    end
    project.project_fields.each do |assignment|
      field = assignment.field
      next if field.openalex_id.blank?

      insert(:project_fields, {
        project_id: project.id, openalex_id: field.openalex_id,
        name: field.name, domain: field.domain, confidence_score: assignment.confidence_score,
      })
    end
  end

  def prepare_statements
    COLUMNS.each do |table, columns|
      statements[table] = database.prepare(
        "INSERT INTO #{table} (#{columns.join(', ')}) VALUES (#{(['?'] * columns.length).join(', ')})"
      )
    end
  end

  def insert(table, record)
    values = COLUMNS.fetch(table).map do |column|
      value = if %i[identifier_evidence name_evidence search_year].include?(column)
        record[column]&.to_json
      else
        record.fetch(column)
      end
      value.respond_to?(:iso8601) ? value.iso8601(6) : value
    end
    statements.fetch(table).execute(*values)
  end

  def write_metadata(key, value)
    database.execute("INSERT INTO metadata (key, value) VALUES (?, ?)", [key, JSON.generate(value)])
  end

  def coverage_counts
    {
      projects: database.get_first_value("SELECT COUNT(*) FROM projects"),
      package_entries: database.get_first_value("SELECT COUNT(*) FROM packages"),
      seeds: database.get_first_value("SELECT COUNT(*) FROM seeds"),
      projects_without_packages: database.get_first_value(<<~SQL),
        SELECT COUNT(*) FROM projects p
        WHERE NOT EXISTS (SELECT 1 FROM packages WHERE project_id = p.project_id)
      SQL
      projects_without_dois: database.get_first_value(<<~SQL),
        SELECT COUNT(*) FROM projects p
        WHERE NOT EXISTS (SELECT 1 FROM seeds WHERE project_id = p.project_id AND type = 'doi')
      SQL
      projects_without_fields: database.get_first_value(<<~SQL),
        SELECT COUNT(*) FROM projects p
        WHERE NOT EXISTS (SELECT 1 FROM project_fields WHERE project_id = p.project_id)
      SQL
      package_entries_without_package_id: database.get_first_value("SELECT COUNT(*) FROM packages WHERE package_id IS NULL"),
      package_entries_without_purl: database.get_first_value("SELECT COUNT(*) FROM packages WHERE purl IS NULL"),
      shared_names: database.get_first_value("SELECT COUNT(*) FROM name_collisions"),
      search_strings: database.get_first_value("SELECT COUNT(*) FROM clues"),
      clue_seed_links: database.get_first_value("SELECT COUNT(*) FROM clue_seeds"),
      ambiguous_search_strings: database.get_first_value("SELECT COUNT(*) FROM clues WHERE ambiguous = 1"),
    }
  end

  def positive_integer(value, name)
    number = Integer(value, exception: false)
    raise ArgumentError, "#{name} must be a positive integer" unless number&.positive?

    number
  end
end
