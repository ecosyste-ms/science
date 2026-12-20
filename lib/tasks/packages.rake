namespace :packages do
  desc "Report candidate repositories from dependent packages (REGISTRY=pypi.org LIMIT=5)"
  task dependent_candidates: :environment do
    discovery = DependentPackageDiscovery.new(ENV.fetch("REGISTRY"))
    puts JSON.pretty_generate(discovery.report(limit: ENV.fetch("LIMIT", 5)))
  end

  desc "Create projects for candidate repositories from the next two seed packages per registry (optional: REGISTRY=pypi.org)"
  task import_dependent_candidates: :environment do
    registries = ENV["REGISTRY"].present? ? [ENV.fetch("REGISTRY")] : DependentPackageDiscovery::REGISTRIES
    stats = DependentPackageDiscovery.import_all(registries)
    puts JSON.generate(stats)
    abort "Dependent candidate import incomplete" if stats.any? { |entry| entry[:error] || entry[:failed].any? }
  end

  desc "Refresh dependent counts for the seed pool, or a registry batch with AFTER_ID (REGISTRY=pypi.org)"
  task refresh_dependent_counts: :environment do
    discovery = DependentPackageDiscovery.new(ENV.fetch("REGISTRY"))
    puts JSON.pretty_generate(discovery.refresh_counts(after_id: ENV["AFTER_ID"]))
  end

  desc "Collect current CRAN citations for stored package versions (FILE=JSON array OUTPUT=report.json; maximum 25)"
  task collect_cran: :environment do
    input_path = ENV.fetch("FILE")
    output_path = ENV.fetch("OUTPUT")
    raise ArgumentError, "Input and output must be different files" if File.expand_path(input_path) == File.expand_path(output_path)
    input = File.read(input_path, 1.megabyte + 1)
    raise ArgumentError, "Input file must be at most 1 MB" if input.bytesize > 1.megabyte

    report = CranCitationCollector.collect(JSON.parse(input))
    File.write(output_path, JSON.pretty_generate(report) + "\n")
    puts "CRAN citation collection: #{report.fetch('counts').inspect}"
  end

  desc "Extract paper candidates from collected package files (FILE=collection.json OUTPUT=candidates.json)"
  task extract_paper_candidates: :environment do
    input_path = ENV.fetch("FILE")
    output_path = ENV.fetch("OUTPUT")
    raise ArgumentError, "Input and output must be different files" if File.expand_path(input_path) == File.expand_path(output_path)
    input = File.read(input_path, 25.megabytes + 1)
    raise ArgumentError, "Collection report must be at most 25 MB" if input.bytesize > 25.megabytes

    report = PackageCitationCandidates.new.call(JSON.parse(input))
    File.write(output_path, JSON.pretty_generate(report) + "\n")
    puts "Package citation candidates: #{report.fetch('summary').inspect}"
  end

  desc "Scan model Projects from pinned Hugging Face PURLs (FILE=JSON array, optional OUTPUT=report.json; maximum 25)"
  task collect_huggingface: :environment do
    input_path = ENV.fetch("FILE")
    output_path = ENV["OUTPUT"].presence
    if output_path && File.expand_path(input_path) == File.expand_path(output_path)
      raise ArgumentError, "Input and output must be different files"
    end
    input = File.read(input_path, 1.megabyte + 1)
    raise ArgumentError, "Input file must be at most 1 MB" if input.bytesize > 1.megabyte

    report = HuggingFacePackageScanner.collect(JSON.parse(input))
    if output_path
      File.write(output_path, JSON.pretty_generate(report) + "\n")
      puts "Model project scans: #{report.fetch('counts').inspect}"
    else
      puts JSON.pretty_generate(report)
    end
  end

  desc "Import explicit Hugging Face PURLs (FILE=JSON array, DRY_RUN=true; maximum 500)"
  task import_huggingface: :environment do
    dry_run = ENV.fetch("DRY_RUN", "true")
    raise ArgumentError, "DRY_RUN must be true or false" unless %w[true false].include?(dry_run)
    input = File.read(ENV.fetch("FILE"), 1.megabyte + 1)
    raise ArgumentError, "Input file must be at most 1 MB" if input.bytesize > 1.megabyte
    report = HuggingFacePackageImport.new(
      purls: JSON.parse(input), dry_run: dry_run == "true"
    ).call
    puts JSON.pretty_generate(report)
  end

  desc "Import reviewed package-project relationships from JSON (FILE=path; purl, repository_url, role, evidence)"
  task import_project_pairs: :environment do
    rows = JSON.parse(File.read(ENV.fetch("FILE")))
    puts "Package-project relationships: #{PackageProject.import_verified!(rows).inspect}"
  end

  desc "Sync package registries from packages.ecosyste.ms"
  task sync_registries: :environment do
    result = PackageRegistry.sync_from_ecosystems!
    puts "Package registries: #{result.inspect}"
  end

  desc "Resolve project dependencies to packages (LIMIT=1000 RETRY_ERRORS=false)"
  task resolve_dependencies: :environment do
    retry_errors = ActiveModel::Type::Boolean.new.cast(
      ENV.fetch("RETRY_ERRORS", "false")
    )
    result = ProjectDependencyResolver.resolve_batch!(
      limit: ENV.fetch("LIMIT", ProjectDependencyResolver::DEFAULT_LIMIT),
      retry_errors: retry_errors
    )
    puts "Package resolution: #{result.inspect}"
  end

  desc "Sync package metadata from packages.ecosyste.ms (LIMIT=100 RETRY_STOPPED=false)"
  task sync_metadata: :environment do
    retry_stopped = ActiveModel::Type::Boolean.new.cast(
      ENV.fetch("RETRY_STOPPED", "false")
    )
    result = PackageMetadataSync.sync_batch!(
      limit: ENV.fetch("LIMIT", PackageMetadataSync::DEFAULT_LIMIT),
      retry_stopped: retry_stopped
    )
    puts "Package metadata: #{result.inspect}"
  end

  desc "Match package repository URLs to projects (LIMIT=500)"
  task match_projects: :environment do
    result = PackagePublicationMatcher.match_batch!(
      limit: ENV.fetch("LIMIT", PackagePublicationMatcher::DEFAULT_LIMIT)
    )
    puts "Package project matching: #{result.inspect}"
  end

  desc "Refresh stale zero-score package projects (LIMIT=25, maximum 25)"
  task refresh_projects: :environment do
    enqueued = PackageProjectRefreshEnqueuer.new(
      limit: ENV.fetch("LIMIT", PackageProjectRefreshEnqueuer::DEFAULT_LIMIT)
    ).enqueue
    puts "Enqueued #{enqueued} package project refresh jobs"
  rescue ArgumentError => error
    abort error.message
  end

  desc "Normalize cached package ranking metadata (LIMIT=1000)"
  task normalize_rankings: :environment do
    result = PackageRankingMetadataNormalizer.normalize_batch!(
      limit: ENV.fetch(
        "LIMIT",
        PackageRankingMetadataNormalizer::DEFAULT_LIMIT
      )
    )
    puts "Package ranking normalization: #{result.inspect}"
  end

  desc "Review Science Score inputs for current package candidates"
  task science_score_review: :environment do
    purls = ENV["PURLS"]&.split(",")
    report = PackageScienceScoreReviewReport.new(
      purls: purls,
      limit: ENV.fetch("LIMIT", PackageScienceScoreReviewReport::DEFAULT_LIMIT),
      max_score: ENV.fetch(
        "MAX_SCORE",
        PackageScienceScoreReviewReport::DEFAULT_MAX_SCORE
      )
    )
    puts JSON.pretty_generate(report.generate)
  end
end
