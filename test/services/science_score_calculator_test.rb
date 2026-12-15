require 'test_helper'
require 'stringio'

class ScienceScoreCalculatorTest < ActiveSupport::TestCase
  def setup
    JossVocabularyAnalyzer.reset_cache!
    %w[edu ac.uk mpg.de nasa.gov].each do |domain|
      create_research_organization_domain(domain, version: "calculator")
    end
    ResearchOrganizationDomainMatcher.reset_cache!
    @project = Project.create!(url: 'https://github.com/test/science-project')
  end

  def teardown
    ResearchOrganizationDomainMatcher.reset_cache!
  end

  test "calculate detects scientific vocabulary through the public boundary" do
    model = JossVocabularyModel.create!(
      term_weights: { "plasma" => 2.0, "simulation" => 1.5, "mpi4py" => 1.0 },
      config: { "top_terms" => 3, "evidence_threshold" => 4.0 },
      source_counts: { "joss_projects" => 100, "background_projects" => 1_000 }
    )
    @project.update!(
      description: "Plasma simulation solver",
      readme: "Sparse Fortran model using mpi4py"
    )

    result = ScienceScoreCalculator.new(@project).calculate
    vocabulary = result[:breakdown][:joss_vocabulary_similarity]

    assert vocabulary[:present]
    assert_equal model.id, vocabulary[:model_id]
    assert_equal %w[plasma simulation mpi4py], vocabulary[:terms]
    assert result[:score] > 0
  end

  test "calculate returns score and breakdown" do
    calculator = ScienceScoreCalculator.new(@project)
    result = calculator.calculate
    
    assert_not_nil result[:score]
    assert_not_nil result[:breakdown]
    assert_equal 100, result[:max_score]
  end

  test "resolved papers contribute twenty points regardless of reference count" do
    2.times do |index|
      paper = Paper.create!(title: "Method #{index}", openalex_id: "https://openalex.org/W#{900 + index}")
      @project.project_papers.create!(paper: paper, role: "reference",
        evidence: [{ "source" => "stored_project_readme", "url" => @project.url }])
      @project.update_science_score
      assert_equal 20, @project.reload.science_score
    end
  end

  test "resolved papers share an allowance with DOI links academic links and README BibTeX" do
    @project.update!(readme: "https://arxiv.org/abs/1810.04805\nhttps://doi.org/10.1234/method\n@article{method, title={A method}, doi={10.1234/method}}\n")
    paper = Paper.create!(title: "A method", doi: "10.1234/method")
    @project.project_papers.create!(paper: paper, role: "reference",
      evidence: [{ "source" => "stored_project_readme", "url" => @project.url }])
    @project.update_science_score
    assert_equal 20, @project.reload.science_score
    %w[has_doi_in_readme has_academic_links has_citation_file].each do |key|
      signal = @project.science_score_breakdown.dig("breakdown", key)
      assert_equal false, signal["present"]
      assert_equal "has_resolved_paper", signal["duplicate_of"]
    end
  end

  test "rescoring keeps line order and appends identifiers spanning lines only once" do
    @project.update!(readme: <<~TEXT)
      PMID: 12345678
      See https://doi.org/10.1234/example
      PMID: 12345678
      arXiv:
      2301.12345
    TEXT

    @project.update_science_score
    signal = @project.reload.science_score_breakdown.dig("breakdown", "has_publication_identifier")
    assert_equal [["pmid", "12345678"], ["doi", "10.1234/example"], ["arxiv", "2301.12345"]],
      signal["identifiers"].pluck("kind", "value")
    assert_equal 20, @project.science_score
  end

  test "rescoring retains BibTeX fields and lists the preferred CFF citation first" do
    @project.update!(readme: <<~BIB, citation_file: <<~CFF)
      @article{example, title={A study}, pmid={12345678}}
    BIB
      ---
      cff-version: 1.2.0
      doi: 10.1234/software
      preferred-citation:
        type: article
        doi: 10.1234/article
    CFF

    @project.update_science_score
    signal = @project.reload.science_score_breakdown.dig("breakdown", "has_publication_identifier")
    assert_equal [["pmid", "12345678"], ["doi", "10.1234/article"], ["doi", "10.1234/software"]],
      signal["identifiers"].pluck("kind", "value")
  end

  test "README BibTeX receives citation credit without a resolved paper" do
    @project.update!(readme: "# Citation\n```bibtex\n@article{method, title={A method}}\n```\n")
    @project.update_science_score
    assert_equal 8, @project.reload.science_score
    assert_equal "Found structured BibTeX in README", @project.science_score_breakdown.dig("breakdown", "has_citation_file", "details")
  end

  test "paper references retain independent CFF credit and existing penalties" do
    @project.update!(citation_file: valid_cff)
    paper = Paper.create!(title: "Method", openalex_id: "https://openalex.org/W900")
    @project.project_papers.create!(paper: paper, role: "implementation",
      evidence: [{ "source" => "verified", "url" => @project.url }])
    @project.update_science_score
    assert_equal 36, @project.reload.science_score
    @project.update!(repository: { "full_name" => "test/homework" })
    @project.update_science_score
    assert_operator @project.reload.science_score, :<, 36
    assert_equal 20, @project.science_score_breakdown.dig("breakdown", "has_resolved_paper", "score")
  end

  test "resolved references do not change the JOSS scoring path" do
    @project.update!(joss_metadata: { "title" => "A method" }, readme: "https://doi.org/10.1234/method")
    before = ScienceScoreCalculator.new(@project).calculate[:score]
    paper = Paper.create!(title: "A method", doi: "10.1234/method")
    @project.project_papers.create!(paper: paper, role: "reference",
      evidence: [{ "source" => "stored_project_readme", "url" => @project.url }])
    assert_equal before, ScienceScoreCalculator.new(@project).calculate[:score]
  end

  test "check_citation_file gives full strength to validated CFF" do
    @project.citation_file = valid_cff
    calculator = ScienceScoreCalculator.new(@project)
    
    result = calculator.check_citation_file
    
    assert result[:present]
    assert_equal 1.0, result[:strength]
    assert_equal "cff", result[:format]
    assert_equal "Citation metadata", result[:description]
    assert_equal "Validated CITATION.cff metadata", result[:details]
  end

  test "check_citation_file gives half strength to BibTeX" do
    @project.citation_file = <<~BIBTEX
      @software{example,
        title = {Example Software}
      }
    BIBTEX

    result = ScienceScoreCalculator.new(@project).calculate

    assert_equal 8.0, result[:score]
    assert result[:breakdown][:has_citation_file][:present]
    assert_equal 0.5, result[:breakdown][:has_citation_file][:strength]
    assert_equal "bibtex", result[:breakdown][:has_citation_file][:format]
  end

  test "detected CFF files earn full credit without valid downloaded content" do
    ["citation.cff", ".github/CITATION.CFF"].each do |path|
      [nil, "cff-version: 1.2.0\n message: Please cite this software\n", "Please cite this software."].each do |content|
        @project.update!(repository: { "metadata" => { "files" => { "citation" => path } } }, citation_file: content)

        assert @project.update_science_score
        @project.reload

        signal = @project.science_score_breakdown.dig(:breakdown, :has_citation_file)
        assert_equal 16.0, @project.science_score
        assert signal[:present]
        assert_equal 1.0, signal[:strength]
        assert_equal "Found CITATION.cff file", signal[:details]
        refute @project.citation_content_classification.cff?
      end
    end
  end

  test "detected BibTeX and plain citation files earn half credit regardless of content validity" do
    %w[citation.bib .github/CITATION.BIB CITATION docs/citation].each do |path|
      [nil, "@software{example,", "Please cite this software."].each do |content|
        @project.update!(repository: { "metadata" => { "files" => { "citation" => path } } }, citation_file: content)

        assert @project.update_science_score
        @project.reload

        signal = @project.science_score_breakdown.dig(:breakdown, :has_citation_file)
        assert_equal 8.0, @project.science_score
        assert signal[:present]
        assert_equal 0.5, signal[:strength]
      end
    end
  end

  test "valid CFF content in a plain citation file retains full credit" do
    @project.update!(repository: { "metadata" => { "files" => { "citation" => "CITATION" } } }, citation_file: valid_cff)

    assert @project.update_science_score
    assert_equal 16.0, @project.reload.science_score
    assert_equal 1.0, @project.science_score_breakdown.dig(:breakdown, :has_citation_file, :strength)
  end

  test "JOSS projects receive the half-strength bonus for detected plain citation files" do
    @project.update!(repository: { "metadata" => { "files" => { "citation" => "CITATION" } } }, joss_metadata: { "title" => "Example Paper" })

    assert @project.update_science_score
    assert_equal 87.5, @project.reload.science_score
    assert_equal 0.5, @project.science_score_breakdown.dig(:breakdown, :has_citation_file, :strength)
  end

  test "unfetched unrelated paths and citation backups do not earn citation credit" do
    %w[README.md CITATION.bib.bak CITATION.cff.bak].each do |path|
      @project.update!(repository: { "metadata" => { "files" => { "citation" => path } } })

      assert @project.update_science_score
      assert_equal 0.0, @project.reload.science_score
      refute @project.science_score_breakdown.dig(:breakdown, :has_citation_file, :present)
    end
  end

  test "JOSS citation bonus gives half strength to BibTeX" do
    @project.joss_metadata = { "title" => "Example Paper" }
    @project.citation_file = <<~BIBTEX
      @software{example,
        title = {Example Software}
      }
    BIBTEX

    result = ScienceScoreCalculator.new(@project).calculate

    assert_equal 87.5, result[:score]
    assert_equal 0.5, result[:breakdown][:has_citation_file][:strength]
  end

  test "check_citation_file rejects invalid and unstructured content" do
    @project.citation_file = "cff-version: 1.2.0\ntitle: Missing required fields\n"
    invalid = ScienceScoreCalculator.new(@project).check_citation_file

    assert_not invalid[:present]
    assert_equal "invalid", invalid[:format]
    assert_match "CFF::ValidationError", invalid[:details]

    @project.citation_file = "Please cite the project README."
    unstructured = ScienceScoreCalculator.new(@project).check_citation_file

    assert_not unstructured[:present]
    assert_equal "unstructured", unstructured[:format]
    assert_equal "Found unstructured citation instructions", unstructured[:details]
  end

  test "check_doi_in_readme detects DOIs" do
    @project.readme = "This research is published at https://doi.org/10.1234/example"
    calculator = ScienceScoreCalculator.new(@project)
    
    result = calculator.check_doi_in_readme
    
    assert result[:present]
    assert_equal "DOI references", result[:description]
    assert_match(/Found \d+ DOI reference/, result[:details])
  end

  test "check_academic_links detects academic sites" do
    @project.readme = "Published on arxiv.org and available at researchgate.net"
    calculator = ScienceScoreCalculator.new(@project)
    
    result = calculator.check_academic_links
    
    assert result[:present]
    assert_equal "Academic publication links", result[:description]
    assert_match(/arxiv\.org/, result[:details])
    assert_match(/researchgate\.net/, result[:details])
    assert_equal ["arxiv.org", "researchgate.net"], result[:sites]
  end

  test "calculate counts a sole Zenodo link once when an archive DOI is present" do
    @project.readme = <<~README
      Archive: https://doi.org/10.5281/zenodo.1234
      Record: https://zenodo.org/records/1234
    README

    result = ScienceScoreCalculator.new(@project).calculate
    doi = result[:breakdown][:has_doi_in_readme]
    links = result[:breakdown][:has_academic_links]

    assert_equal 20.0, result[:score]
    assert_equal 1, doi[:archive_dois]
    refute links[:present]
    assert_equal ["zenodo.org"], links[:sites]
    assert_equal "has_publication_identifier", links[:duplicate_of]
  end

  test "calculate caps archive and preprint identifiers together" do
    @project.readme = <<~README
      Archive: https://doi.org/10.5281/zenodo.1234
      Preprint: https://arxiv.org/abs/1234.5678
      Record: https://zenodo.org/records/1234
    README

    result = ScienceScoreCalculator.new(@project).calculate
    links = result[:breakdown][:has_academic_links]

    assert_equal 20.0, result[:score]
    refute links[:present]
    assert_equal ["arxiv.org", "zenodo.org"], links[:sites]
  end

  test "calculate retains a Zenodo academic link without an archive DOI" do
    @project.readme = "Record: https://zenodo.org/records/1234"

    result = ScienceScoreCalculator.new(@project).calculate

    assert_equal 8.0, result[:score]
    assert result[:breakdown][:has_academic_links][:present]
  end

  test "check_academic_committers detects academic emails" do
    @project.commits = {
      'committers' => [
        {'name' => 'John Doe', 'email' => 'john@university.edu', 'count' => 10},
        {'name' => 'Jane Smith', 'email' => 'jane@college.ac.uk', 'count' => 5},
        {'name' => 'Bob Wilson', 'email' => 'bob@gmail.com', 'count' => 3}
      ]
    }
    
    calculator = ScienceScoreCalculator.new(@project)
    result = calculator.check_academic_committers
    
    assert result[:present]
    assert_equal "Committers with academic emails", result[:description]
    assert_match(/2 of 3 committers/, result[:details])
    assert_equal 2, result[:committers].length
  end

  test "calculate_score returns percentage based on present indicators" do
    @project.citation_file = valid_cff
    @project.readme = "DOI: 10.1234/example"
    @project.joss_metadata = {'title' => 'Test Paper'}
    
    calculator = ScienceScoreCalculator.new(@project)
    result = calculator.calculate
    
    assert result[:score] > 0
    assert result[:score] <= 100
    assert result[:breakdown][:has_citation_file][:present]
    assert result[:breakdown][:has_doi_in_readme][:present]
    assert result[:breakdown][:has_joss_paper][:present]
  end

  test "calculate_score returns 0 when no indicators present" do
    calculator = ScienceScoreCalculator.new(@project)
    result = calculator.calculate

    assert_equal 0.0, result[:score]
    assert_not result[:breakdown][:has_citation_file][:present]
    assert_not result[:breakdown][:has_doi_in_readme][:present]
    assert_not result[:breakdown][:has_academic_links][:present]
  end

  test "check_institutional_owner detects organization with edu domain" do
    host = Host.create!(name: 'GitHub')
    owner = Owner.create!(host: host, login: 'stanford', kind: 'organization', website: 'stanford.edu')
    @project.update(host: host, owner_record: owner)

    calculator = ScienceScoreCalculator.new(@project)
    result = calculator.check_institutional_owner

    assert result[:present]
    assert_equal "Institutional organization owner", result[:description]
    assert_match(/stanford/, result[:details])
    assert_match(/stanford.edu/, result[:details])
  end

  test "check_institutional_owner detects organization with gov domain" do
    host = Host.create!(name: 'GitHub')
    owner = Owner.create!(host: host, login: 'nasa', kind: 'organization', website: 'https://nasa.gov')
    @project.update(host: host, owner_record: owner)

    calculator = ScienceScoreCalculator.new(@project)
    result = calculator.check_institutional_owner

    assert result[:present]
    assert_match(/nasa/, result[:details])
  end

  test "check_institutional_owner returns false for non-institutional domain" do
    host = Host.create!(name: 'GitHub')
    owner = Owner.create!(host: host, login: 'mycompany', kind: 'organization', website: 'mycompany.com')
    @project.update(host: host, owner_record: owner)

    calculator = ScienceScoreCalculator.new(@project)
    result = calculator.check_institutional_owner

    assert_not result[:present]
  end

  test "check_institutional_owner returns false for user owner" do
    host = Host.create!(name: 'GitHub')
    owner = Owner.create!(host: host, login: 'johndoe', kind: 'user', website: 'johndoe.edu')
    @project.update(host: host, owner_record: owner)

    calculator = ScienceScoreCalculator.new(@project)
    result = calculator.check_institutional_owner

    assert_not result[:present]
  end

  test "check_institutional_owner returns false when no owner" do
    calculator = ScienceScoreCalculator.new(@project)
    result = calculator.check_institutional_owner

    assert_not result[:present]
  end

  test "academic_domain? matches suffixes on label boundaries" do
    assert ScienceScoreCalculator.academic_domain?("stanford.edu")
    assert ScienceScoreCalculator.academic_domain?("cs.stanford.edu")
    assert ScienceScoreCalculator.academic_domain?("cam.ac.uk")
    assert ScienceScoreCalculator.academic_domain?("something.mpg.de")
    assert ScienceScoreCalculator.academic_domain?("nasa.gov")
  end

  test "academic_domain? matches label prefixes" do
    assert ScienceScoreCalculator.academic_domain?("uni-hamburg.de")
    assert ScienceScoreCalculator.academic_domain?("tu-berlin.de")
    assert ScienceScoreCalculator.academic_domain?("univ-lyon1.fr")
    assert ScienceScoreCalculator.academic_domain?("u-bordeaux.fr")
  end

  test "academic_domain? matches label words" do
    assert ScienceScoreCalculator.academic_domain?("university.example")
    assert ScienceScoreCalculator.academic_domain?("mail.college.example")
  end

  test "academic_domain? rejects substring false positives" do
    refute ScienceScoreCalculator.academic_domain?("reduce.io")
    refute ScienceScoreCalculator.academic_domain?("universal-robots.com")
    refute ScienceScoreCalculator.academic_domain?("education.com")
    refute ScienceScoreCalculator.academic_domain?("myuniversity.com")
    refute ScienceScoreCalculator.academic_domain?("statu-quo.com")
    refute ScienceScoreCalculator.academic_domain?("acme.com")
    refute ScienceScoreCalculator.academic_domain?(nil)
  end

  test "check_academic_committers reports fraction as strength" do
    @project.commits = {
      'committers' => [
        { 'name' => 'a', 'email' => 'a@stanford.edu', 'count' => 10 },
        { 'name' => 'b', 'email' => 'b@gmail.com', 'count' => 5 },
        { 'name' => 'c', 'email' => 'c@gmail.com', 'count' => 5 },
        { 'name' => 'd', 'email' => 'd@gmail.com', 'count' => 5 },
      ],
    }
    result = ScienceScoreCalculator.new(@project).check_academic_committers
    assert result[:present]
    assert_in_delta 0.25, result[:strength]
  end

  test "check_academic_committers excludes ROR company domains" do
    create_research_organization_domain(
      "microsoft.com",
      source: "ror",
      version: "calculator-company",
      external_id: "https://ror.org/company",
      organization_types: ["company"],
      strength: 0.4
    )
    ResearchOrganizationDomainMatcher.reset_cache!
    @project.commits = {
      "committers" => [
        { "name" => "developer", "email" => "developer@microsoft.com", "count" => 10 }
      ]
    }

    result = ScienceScoreCalculator.new(@project).check_academic_committers

    assert_not result[:present]
  end

  test "check_scientific_registry detects cran/bioconductor" do
    @project.packages = [{ 'ecosystem' => 'cran', 'name' => 'ggplot2' }]
    result = ScienceScoreCalculator.new(@project).check_scientific_registry
    assert result[:present]
    assert_equal "Published on cran", result[:details]

    @project.packages = [{ 'ecosystem' => 'npm', 'name' => 'react' }]
    refute ScienceScoreCalculator.new(@project).check_scientific_registry[:present]

    @project.packages = nil
    refute ScienceScoreCalculator.new(@project).check_scientific_registry[:present]
  end

  test "check_doi_in_readme classifies archive vs journal dois" do
    @project.readme = "Archived at https://doi.org/10.5281/zenodo.12345 and published at https://doi.org/10.1038/s41586-020-1234"
    result = ScienceScoreCalculator.new(@project).check_doi_in_readme
    assert result[:present]
    assert_equal 1, result[:archive_dois]
    assert_equal 1, result[:journal_dois]
    assert_match "1 journal, 1 archive", result[:details]
  end

  test "calculate_score applies strength multiplier for fractional signals" do
    @project.commits = {
      'committers' => [
        { 'name' => 'a', 'email' => 'a@stanford.edu', 'count' => 1 },
        { 'name' => 'b', 'email' => 'b@stanford.edu', 'count' => 1 },
      ],
    }
    full = ScienceScoreCalculator.new(@project).calculate[:score]

    @project.commits = {
      'committers' => [
        { 'name' => 'a', 'email' => 'a@stanford.edu', 'count' => 1 },
        { 'name' => 'b', 'email' => 'b@gmail.com', 'count' => 1 },
      ],
    }
    half = ScienceScoreCalculator.new(@project).calculate[:score]

    assert full > half
    assert half > 0
  end

  test "check_scientific_dependencies fires when project's own package is in the list" do
    @project.packages = [{ 'ecosystem' => 'pypi', 'name' => 'astropy' }]
    @project.stubs(:dependency_packages).returns([])
    result = ScienceScoreCalculator.new(@project).check_scientific_dependencies
    assert result[:present]
    assert_equal 1.0, result[:strength]
    assert_match "Package is in the scientific dependency list", result[:details]
  end

  test "persisted scoring uses direct Brief fallback with repository source precedence" do
    brief = { "dependencies" => [
      { "name" => "SCIPY", "purl" => "pkg:pypi/scipy", "direct" => true },
      { "name" => "scipy", "purl" => "pkg:conda/scipy", "direct" => true },
      { "name" => "astropy", "purl" => "pkg:pypi/astropy", "direct" => false },
      { "name" => "sf", "purl" => "pkg:cran/sf", "direct" => true },
      { "name" => "deSolve", "purl" => "pkg:cran/deSolve", "direct" => true },
    ] }
    @project.stubs(:joss_vocabulary_analysis).returns(score: 0, terms: [], model_id: nil)
    [nil, []].each do |legacy|
      @project.update!(dependencies: legacy, brief: brief)
      @project.update_science_score
      assert_equal 8, @project.reload.science_score
      assert_equal 3, @project.science_score_breakdown.dig("breakdown", "has_scientific_dependencies", "matches")
    end
    @project.update!(dependencies: [{ "ecosystem" => "PyPI", "dependencies" => [
      { "package_name" => "requests", "direct" => true },
      { "package_name" => "scipy", "direct" => false },
      { "package_name" => "sf", "ecosystem" => "Homebrew", "direct" => true },
    ] }])
    @project.update_science_score
    assert_equal 0, @project.reload.science_score
    @project.update!(dependencies: nil, brief: brief.merge("error" => "failed scan"))
    @project.update_science_score
    assert_equal 0, @project.reload.science_score
  end

  test "persisted scoring recognizes deSolve as a package and direct dependency regardless of case" do
    %w[deSolve DESOLVE desolve].each do |name|
      @project.update!(packages: [{ "ecosystem" => "CRAN", "name" => name }], dependencies: nil)
      @project.update_science_score
      assert_equal 1.0, @project.reload.science_score_breakdown.dig("breakdown", "has_scientific_dependencies", "strength")
      @project.update!(packages: [], dependencies: [{ "dependencies" => [{ "ecosystem" => "CRAN", "package_name" => name, "direct" => true }] }])
      @project.update_science_score
      assert_equal 0.4, @project.reload.science_score_breakdown.dig("breakdown", "has_scientific_dependencies", "strength")
    end
  end

  test "check_scientific_dependencies scores by match count" do
    @project.stubs(:dependency_packages).returns([['pypi', 'astropy'], ['pypi', 'requests']])
    result = ScienceScoreCalculator.new(@project).check_scientific_dependencies
    assert result[:present]
    assert_equal 0.4, result[:strength]
    assert_equal 1, result[:matches]
    assert_match 'pypi:astropy', result[:details]

    @project.stubs(:dependency_packages).returns([['pypi', 'astropy'], ['pypi', 'scipy'], ['cran', 'sf']])
    result = ScienceScoreCalculator.new(@project).check_scientific_dependencies
    assert_equal 1.0, result[:strength]
    assert_equal 3, result[:matches]
  end

  test "check_scientific_dependencies absent with no matches" do
    @project.stubs(:dependency_packages).returns([['npm', 'react'], ['pypi', 'requests']])
    refute ScienceScoreCalculator.new(@project).check_scientific_dependencies[:present]

    @project.stubs(:dependency_packages).returns([])
    refute ScienceScoreCalculator.new(@project).check_scientific_dependencies[:present]
  end

  test "check_scientific_dependencies matches case-insensitively across ecosystems" do
    @project.stubs(:dependency_packages).returns([['PyPI', 'ASTROPY'], ['bioconductor', 'DESeq2']])
    result = ScienceScoreCalculator.new(@project).check_scientific_dependencies
    assert_equal 2, result[:matches]
    assert_equal 0.7, result[:strength]
  end

  test "check_scientific_dependencies deduplicates packages across ecosystems" do
    @project.stubs(:dependency_packages).returns([
      ['conda', 'scipy'],
      ['pypi', 'SCIPY'],
      ['pypi', 'requests'],
    ])

    result = ScienceScoreCalculator.new(@project).check_scientific_dependencies

    assert_equal 1, result[:matches]
    assert_equal 0.4, result[:strength]
    assert_equal "1 matched: conda:scipy", result[:details]
  end

  test "calculate adds points only for strong scientific dependency evidence" do
    @project.stubs(:joss_vocabulary_analysis).returns(score: 0, terms: [], model_id: nil)
    @project.stubs(:dependency_packages).returns([
      ['pypi', 'astropy'],
      ['pypi', 'scipy'],
      ['cran', 'sf'],
    ])

    result = ScienceScoreCalculator.new(@project).calculate

    assert_equal 8.0, result[:score]
    assert_equal 8.0, result[:breakdown][:has_scientific_dependencies][:score]

    @project.stubs(:dependency_packages).returns([
      ['pypi', 'astropy'],
      ['pypi', 'scipy'],
    ])

    result = ScienceScoreCalculator.new(@project).calculate

    assert_equal 0.0, result[:score]
    assert_equal 0.0, result[:breakdown][:has_scientific_dependencies][:score]
  end

  test "calculate applies negative indicators after the scientific dependency bonus" do
    @project.repository = { 'topics' => ['awesome-list'] }
    @project.stubs(:joss_vocabulary_analysis).returns(score: 0, terms: [], model_id: nil)
    @project.stubs(:dependency_packages).returns([
      ['pypi', 'astropy'],
      ['pypi', 'scipy'],
      ['cran', 'sf'],
    ])

    result = ScienceScoreCalculator.new(@project).calculate

    assert_equal 1.6, result[:score]
    assert_equal 8.0, result[:breakdown][:has_scientific_dependencies][:score]
  end

  test "check_research_tooling detects tools by taxonomy domain" do
    @project.brief = { "tools" => { "build" => [{ "name" => "Snakemake", "taxonomy" => { "domain" => ["research"] } }] } }
    result = ScienceScoreCalculator.new(@project).check_research_tooling
    assert result[:present]
    assert_equal 1.0, result[:strength]
    assert_match "domain: research", result[:details]
  end

  test "check_research_tooling falls back to name matching by tier" do
    @project.brief = { "tools" => { "docs" => [{ "name" => "Quarto" }] } }
    result = ScienceScoreCalculator.new(@project).check_research_tooling
    assert result[:present]
    assert_equal 0.4, result[:strength]

    @project.brief = { "tools" => { "environment" => [{ "name" => "Jupyter" }] } }
    result = ScienceScoreCalculator.new(@project).check_research_tooling
    assert_equal 0.4, result[:strength]

    @project.brief = { "tools" => { "test" => [{ "name" => "pytest" }] } }
    refute ScienceScoreCalculator.new(@project).check_research_tooling[:present]
  end

  test "calculate gives a strong Fortran project the research tooling bonus" do
    @project.brief = { "languages" => [{ "name" => "Fortran" }], "tools" => {} }
    @project.stubs(:joss_vocabulary_analysis).returns(score: 0, terms: [], model_id: nil)

    result = ScienceScoreCalculator.new(@project).calculate

    assert_equal 20.0, result[:score]
    assert result[:breakdown][:has_research_tooling][:present]
    assert_equal 1.0, result[:breakdown][:has_research_tooling][:strength]
    assert_match "language: fortran", result[:breakdown][:has_research_tooling][:details]
  end

  test "calculate excludes Python development tooling from research evidence" do
    @project.citation_file = valid_cff
    @project.brief = {
      "languages" => [{ "name" => "Python" }],
      "tools" => {
        "docs" => [{ "name" => "Sphinx" }],
        "test" => [{ "name" => "pytest" }],
        "coverage" => [{ "name" => "coverage.py" }],
        "lint" => [{ "name" => "Ruff" }],
        "typecheck" => [{ "name" => "Pyright" }],
      },
    }
    @project.stubs(:joss_vocabulary_analysis).returns(score: 0, terms: [], model_id: nil)

    result = ScienceScoreCalculator.new(@project).calculate

    assert_equal 16.0, result[:score]
    refute result[:breakdown][:has_research_tooling][:present]
  end

  test "calculate does not reward development tooling even with scientific vocabulary" do
    JossVocabularyModel.create!(
      term_weights: { "plasma" => 2.0, "simulation" => 1.5 },
      config: { "top_terms" => 3, "evidence_threshold" => 3.0 },
      source_counts: { "joss_projects" => 100, "background_projects" => 1_000 }
    )
    JossVocabularyAnalyzer.reset_cache!
    @project.readme = "Plasma simulation software"
    @project.brief = {
      "languages" => [{ "name" => "Python" }],
      "tools" => {
        "docs" => [{ "name" => "Sphinx" }],
        "test" => [{ "name" => "pytest" }],
        "coverage" => [{ "name" => "coverage.py" }],
      },
    }

    result = ScienceScoreCalculator.new(@project).calculate

    assert_equal 13.0, result[:score]
    assert result[:breakdown][:joss_vocabulary_similarity][:present]
    refute result[:breakdown][:has_research_tooling][:present]
  end

  test "calculate excludes R and Julia package development tooling" do
    @project.stubs(:joss_vocabulary_analysis).returns(score: 0, terms: [], model_id: nil)
    @project.brief = {
      "languages" => [{ "name" => "R" }],
      "package_managers" => [],
      "tools" => {
        "docs" => [{ "name" => "pkgdown" }, { "name" => "roxygen2" }],
      },
    }
    r_result = @project.calculate_science_score_breakdown
    refute r_result[:breakdown][:has_research_tooling][:present]
    assert_equal 0.0, r_result[:score]

    @project.brief = {
      "languages" => [{ "name" => "Julia" }],
      "package_managers" => [{ "name" => "Pkg" }],
      "tools" => { "docs" => [{ "name" => "Documenter.jl" }] },
    }
    julia_result = @project.calculate_science_score_breakdown
    refute julia_result[:breakdown][:has_research_tooling][:present]
    assert_equal 0.0, julia_result[:score]
  end

  test "calculate requires vocabulary for standalone R authoring tools" do
    @project.stubs(:joss_vocabulary_analysis).returns(score: 0, terms: [], model_id: nil)
    @project.brief = {
      "languages" => [{ "name" => "R" }],
      "tools" => { "docs" => [{ "name" => "R Markdown" }, { "name" => "knitr" }] },
    }

    result = ScienceScoreCalculator.new(@project).calculate

    assert_equal 0.0, result[:score]
    assert_equal 0.4, result[:breakdown][:has_research_tooling][:strength]
    assert_equal 0.0, result[:breakdown][:has_research_tooling][:score]
  end

  test "calculate requires vocabulary for one R package tool" do
    @project.stubs(:joss_vocabulary_analysis).returns(score: 0, terms: [], model_id: nil)
    @project.brief = {
      "languages" => [{ "name" => "R" }],
      "tools" => { "workflow" => [{ "name" => "targets" }] },
    }

    result = ScienceScoreCalculator.new(@project).calculate

    assert_equal 0.0, result[:score]
    assert_equal 0.4, result[:breakdown][:has_research_tooling][:strength]
    assert_equal 0.0, result[:breakdown][:has_research_tooling][:score]
  end

  test "calculate excludes Julia Pkg alone from research evidence" do
    @project.stubs(:joss_vocabulary_analysis).returns(score: 0, terms: [], model_id: nil)
    @project.brief = {
      "languages" => [{ "name" => "Julia" }],
      "package_managers" => [{ "name" => "Pkg" }],
      "tools" => {},
    }

    result = ScienceScoreCalculator.new(@project).calculate

    assert_equal 0.0, result[:score]
    refute result[:breakdown][:has_research_tooling][:present]
  end

  test "development tools cannot add research evidence through their taxonomy" do
    @project.brief = { "tools" => { "build" => [{ "name" => "Fortitude", "taxonomy" => { "domain" => ["research"] } }], "test" => [{ "name" => "nf-test", "taxonomy" => { "domain" => ["bioinformatics"] } }] } }
    result = @project.calculate_science_score_breakdown
    refute result[:breakdown][:has_research_tooling][:present]
  end

  test "Jupyter still adds research tooling evidence alongside development tools" do
    @project.brief = { "tools" => { "environment" => [{ "name" => "Jupyter" }], "coverage" => [{ "name" => "coverage.py" }] } }
    @project.stubs(:joss_vocabulary_analysis).returns(score: 40, terms: ["simulation"], model_id: nil)
    @project.update_science_score
    assert_equal 21.0, @project.reload.science_score
    assert_equal ["tool: jupyter"], @project.science_score_breakdown.dig(:breakdown, :has_research_tooling, :evidence)
  end

  test "scoring retains research evidence for forks with a bare awesome topic" do
    @project.citation_file = valid_cff
    @project.repository = { "full_name" => "research/analysis", "topics" => ["awesome"], "fork" => true, "source_name" => "upstream/analysis" }
    @project.update_science_score
    assert_equal 16.0, @project.reload.science_score
    refute @project.science_score_breakdown.dig(:breakdown, :negative_indicators, :present)
  end

  test "scoring credits validated downloaded CodeMeta without a file listing" do
    @project.codemeta = { "@type" => ["https://schema.org/SoftwareSourceCode"], "name" => "WebWarp" }.to_json
    @project.update_science_score
    assert_equal 13.0, @project.reload.science_score
    assert @project.science_score_breakdown.dig(:breakdown, :has_codemeta, :present)
  end

  test "scoring ignores malformed or unrelated downloaded CodeMeta" do
    ['<html>Not found</html>', '{}', '[]', 'null', '{"name":"Error"}', '{"@type":"Person","name":"Alice"}', '{"@type":"SoftwareSourceCode"}'].each do |content|
      @project.codemeta = content
      result = @project.calculate_science_score_breakdown
      refute result[:breakdown][:has_codemeta][:present], content
    end
  end

  test "check_research_tooling does not treat a generic C++ build as research" do
    @project.brief = {
      "languages" => [{ "name" => "C++" }],
      "tools" => {
        "build" => [{ "name" => "CMake" }],
        "format" => [{ "name" => "clang-format" }],
      },
    }

    result = ScienceScoreCalculator.new(@project).check_research_tooling

    refute result[:present]
  end

  test "check_research_tooling absent when no brief data" do
    refute ScienceScoreCalculator.new(@project).check_research_tooling[:present]
  end

  test "check_research_tooling absent when brief scan errored" do
    @project.brief = { "error" => "clone failed", "attempted_at" => Time.now.iso8601 }
    result = ScienceScoreCalculator.new(@project).check_research_tooling
    refute result[:present]
    assert_match "scan error", result[:details]
  end

  test "check_negative_indicators detects strong topics" do
    @project.repository = { 'topics' => ['awesome-list', 'python'] }
    result = ScienceScoreCalculator.new(@project).check_negative_indicators
    assert result[:present]
    assert_equal 0.8, result[:penalty]
    assert_match 'topic:awesome-list', result[:details]
  end

  test "check_negative_indicators detects weak topics" do
    @project.repository = { 'topics' => ['tutorial'] }
    result = ScienceScoreCalculator.new(@project).check_negative_indicators
    assert result[:present]
    assert_equal 0.5, result[:penalty]
  end

  test "check_negative_indicators detects awesome- name pattern" do
    @project.repository = { 'full_name' => 'user/awesome-bioinformatics', 'topics' => [] }
    result = ScienceScoreCalculator.new(@project).check_negative_indicators
    assert result[:present]
    assert_equal 0.8, result[:penalty]
  end

  test "check_negative_indicators detects coursework repository names" do
    {
      "user/ase-homework-group22" => "name:homework",
      "user/assignment5_proj" => "name:numbered-assignment",
      "user/hsci478_assignment" => "name:course-assignment",
    }.each do |full_name, evidence|
      @project.repository = { "full_name" => full_name, "topics" => [] }
      result = ScienceScoreCalculator.new(@project).check_negative_indicators

      assert_equal 0.8, result[:penalty], full_name
      assert_includes result[:details], evidence, full_name
    end
  end

  test "check_negative_indicators ignores non-coursework assignment names" do
    %w[
      traffic_assignment task-assignment speaker_reassignment
      speciesassignment intervalassignment
    ].each do |name|
      @project.repository = { "full_name" => "user/#{name}", "topics" => [] }
      result = ScienceScoreCalculator.new(@project).check_negative_indicators

      refute result[:present], name
    end
  end

  test "check_negative_indicators absent for normal project" do
    @project.repository = { 'topics' => ['bioinformatics', 'genomics'], 'full_name' => 'user/tool' }
    result = ScienceScoreCalculator.new(@project).check_negative_indicators
    refute result[:present]
    assert_equal 0.0, result[:penalty]
  end

  test "negative_indicators penalty is applied to final score" do
    @project.citation_file = valid_cff
    @project.readme = 'https://doi.org/10.1234/example'
    base = ScienceScoreCalculator.new(@project).calculate[:score]

    @project.repository = { 'topics' => ['awesome-list'] }
    penalised = ScienceScoreCalculator.new(@project).calculate[:score]

    assert_in_delta base * 0.2, penalised, 0.1
  end

  test "negative_indicators penalty does not apply to JOSS projects" do
    @project.citation_file = valid_cff
    @project.joss_metadata = { 'title' => 'x' }
    base = ScienceScoreCalculator.new(@project).calculate[:score]

    @project.repository = { 'topics' => ['tutorial'] }
    penalised = ScienceScoreCalculator.new(@project).calculate[:score]

    assert_equal base, penalised
  end

  test "check_institutional_owner returns false when no website" do
    host = Host.create!(name: 'GitHub')
    owner = Owner.create!(host: host, login: 'someorg', kind: 'organization')
    @project.update(host: host, owner_record: owner)
    @project.update_column(:owner, { 'website' => nil })

    calculator = ScienceScoreCalculator.new(@project)
    result = calculator.check_institutional_owner

    assert_not result[:present]
  end

  test "calculate uses an active ROR owner domain through the scoring boundary" do
    create_research_organization_domain(
      "inbo.be",
      source: "ror",
      version: "calculator-ror",
      external_id: "https://ror.org/00j54wy13",
      organization_name: "Research Institute for Nature and Forest",
      organization_types: ["facility"],
      strength: 1.0
    )
    ResearchOrganizationDomainMatcher.reset_cache!
    host = Host.create!(name: "GitHub")
    owner = Owner.create!(host: host, login: "inbo", kind: "organization", website: "https://www.inbo.be")
    @project.update!(host: host, owner_record: owner)

    result = ScienceScoreCalculator.new(@project).calculate
    signal = result[:breakdown][:has_institutional_owner]

    assert signal[:present]
    assert_equal "ror", signal[:source]
    assert_equal "https://ror.org/00j54wy13", signal[:external_id]
    assert_equal 10.0, result[:score]
  end

  test "calculate uses a root ROR website imported through the scoring boundary" do
    csv = <<~CSV
      id,status,types,domains,links.type.website,names.types.ror_display
      https://ror.org/root-website,active,facility,,https://www.root-research.org/,Root Research
    CSV
    RorResearchOrganizationDomainImporter.import_csv!(
      StringIO.new(csv),
      version: "calculator-root-website",
      published_at: "2026-08-25",
      minimum_domains: 1
    )

    host = Host.create!(name: "GitHub")
    owner = Owner.create!(
      host: host,
      login: "root-research",
      kind: "organization",
      website: "https://root-research.org/software"
    )
    @project.update!(host: host, owner_record: owner)

    result = ScienceScoreCalculator.new(@project).calculate
    signal = result[:breakdown][:has_institutional_owner]

    assert signal[:present]
    assert_equal "root-research.org", signal[:domain]
    assert_equal "https://ror.org/root-website", signal[:external_id]
    assert_equal 10.0, result[:score]
  end

  test "calculate retains weaker ROR company owner evidence" do
    create_research_organization_domain(
      "company.example",
      source: "ror",
      version: "calculator-company-owner",
      external_id: "https://ror.org/company-owner",
      organization_name: "Research Company",
      organization_types: ["company"],
      strength: 0.4
    )
    ResearchOrganizationDomainMatcher.reset_cache!
    host = Host.create!(name: "GitHub")
    owner = Owner.create!(
      host: host,
      login: "research-company",
      kind: "organization",
      website: "https://company.example"
    )
    @project.update!(host: host, owner_record: owner)

    result = ScienceScoreCalculator.new(@project).calculate
    signal = result[:breakdown][:has_institutional_owner]

    assert signal[:present]
    assert_equal 0.4, signal[:strength]
    assert_equal 4.0, result[:score]
  end

  def valid_cff
    <<~CFF
      cff-version: 1.2.0
      message: Cite this software
      title: Example Software
      authors:
        - given-names: Ada
          family-names: Lovelace
    CFF
  end
end
