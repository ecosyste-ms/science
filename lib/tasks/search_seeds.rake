namespace :search_seeds do
  desc "Refresh README search context for up to 25 projects (IDS=id,id)"
  task refresh_readmes: :environment do
    ids = ENV.fetch("IDS", "").split(",", -1)
    raise ArgumentError, "Provide 1 to 25 positive project IDs" unless ids.size.between?(1, 25) && ids.all? { |id| id.match?(/\A[1-9]\d*\z/) }

    ids.map(&:to_i).uniq.each { |id| RepositoryScanWorker.perform_async(id, "readme_context") }
  end

  desc "Index software names and identifiers for web search and API lookup (optional: LIMIT=n AFTER_ID=n)"
  task index: :environment do
    after_id = Integer(ENV.fetch("AFTER_ID", "0"), 10)
    limit = Integer(ENV["LIMIT"], 10) if ENV["LIMIT"].present?
    raise ArgumentError, "AFTER_ID must be nonnegative and LIMIT positive" if after_id.negative? || (limit && limit < 1)

    scope = Project.visible.listed.select(:id).where("id > ?", after_id)
    scope = scope.limit(limit) if limit
    count = 0
    scope.find_each(batch_size: 250) do |project|
      SoftwareSearchIndexer.index(project.id)
      count += 1
      after_id = project.id
      warn "Indexed #{count} projects; AFTER_ID=#{after_id}" if (count % 250).zero?
    end
    puts JSON.pretty_generate(indexed: count, last_project_id: after_id)
  end

  desc "Export software search seeds to SQLite (optional: OUTPUT=path LIMIT=n)"
  task export: :environment do
    export = SearchSeedExport.new(
      output: ENV["OUTPUT"],
      limit: ENV["LIMIT"],
      progress: ->(message) { warn message }
    )
    puts JSON.pretty_generate(export.export)
  end

  desc "Export matching clues, candidates and provenance to Parquet (optional: OUTPUT=directory LIMIT=n)"
  task export_parquet: :environment do
    result = SearchSeedParquetExport.new(output: ENV["OUTPUT"], limit: ENV["LIMIT"], progress: ->(message) { warn message }).export
    puts JSON.pretty_generate(result)
  end

  desc "Publish a completed Parquet export to S3 (OUTPUT=directory CLUE_EXPORT_BUCKET=bucket)"
  task publish_parquet: :environment do
    publisher = SearchSeedParquetPublisher.new(directory: ENV.fetch("OUTPUT"), bucket: ENV.fetch("CLUE_EXPORT_BUCKET"))
    puts JSON.pretty_generate(publisher.publish)
  end

  desc "Export the full Parquet clue catalogue and publish it to CLUE_EXPORT_BUCKET"
  task export_and_publish: :environment do
    require "tmpdir"
    bucket = ENV.fetch("CLUE_EXPORT_BUCKET")
    raise ArgumentError, "CLUE_EXPORT_BUCKET is blank" if bucket.blank?

    Dir.mktmpdir("science-clues-") do |work|
      directory = File.join(work, "catalogue")
      SearchSeedParquetExport.new(output: directory, progress: ->(message) { warn message }).export
      puts JSON.pretty_generate(SearchSeedParquetPublisher.new(directory: directory, bucket: bucket).publish)
    end
  end
end
