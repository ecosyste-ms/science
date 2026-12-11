require "test_helper"

class ResearchOrganizationDomainMatcherTest < ActiveSupport::TestCase
  def setup
    create_research_organization_domain(
      "inbo.be",
      source: "ror",
      version: "matcher",
      external_id: "https://ror.org/00j54wy13",
      organization_name: "Research Institute for Nature and Forest",
      organization_types: ["facility"],
      strength: 1.0
    )
    create_research_organization_domain(
      "example.com",
      source: "ror",
      version: "matcher",
      external_id: "https://ror.org/company",
      organization_name: "Example Research Company",
      organization_types: ["company"],
      strength: 0.4
    )
    ResearchOrganizationDomainMatcher.reset_cache!
  end

  def teardown
    ResearchOrganizationDomainMatcher.reset_cache!
  end

  test "matches exact and subdomains from the active table" do
    exact = ResearchOrganizationDomainMatcher.match("inbo.be")
    subdomain = ResearchOrganizationDomainMatcher.match("data.inbo.be")

    assert_equal "https://ror.org/00j54wy13", exact[:external_id]
    assert_equal "inbo.be", subdomain[:domain]
    assert_equal 1.0, subdomain[:strength]
  end

  test "retains company organizations but excludes their academic email evidence" do
    match = ResearchOrganizationDomainMatcher.match("labs.example.com")

    assert_equal 0.4, match[:strength]
    assert_equal ["company"], match[:organization_types]
    assert_nil ResearchOrganizationDomainMatcher.academic_match("labs.example.com")
  end

  test "rejects substring matches" do
    assert_nil ResearchOrganizationDomainMatcher.match("notinbo.be")
  end

  test "extracts a normalized domain from an owner website" do
    assert_equal "data.inbo.be", ResearchOrganizationDomainMatcher.domain_from_url("https://www.data.inbo.be/projects")
  end

  test "only root URLs on shared hosts identify the host organization" do
    matcher = ResearchOrganizationDomainMatcher
    assert_nil matcher.owner_website_domain("Twitter.com/example", fallback: "twitter.com")
    assert_nil matcher.owner_website_domain("https://uk.linkedin.com/in/example")
    assert_equal "twitter.com", matcher.owner_website_domain("https://www.Twitter.com/?ref=org#about")
    assert_equal "nottwitter.com", matcher.owner_website_domain("https://nottwitter.com/lab")
  end

  test "Google hosting services never identify Google" do
    matcher = ResearchOrganizationDomainMatcher
    %w[groups.google.com/g/example sites.google.com/ docs.google.com].each do |website|
      assert_nil matcher.owner_website_domain(website, fallback: "google.com")
    end
    assert_equal "google.com", matcher.owner_website_domain("https://www.google.com/")
  end

  test "tenant homepages do not identify Slack or Medium" do
    matcher = ResearchOrganizationDomainMatcher
    assert_nil matcher.owner_website_domain("https://myproject.slack.com/", fallback: "slack.com")
    assert_nil matcher.owner_website_domain("someuser.medium.com")
    assert_equal "slack.com", matcher.owner_website_domain("https://www.slack.com/")
    assert_equal "medium.com", matcher.owner_website_domain("https://medium.com")
    assert_equal "engineering.linkedin.com", matcher.owner_website_domain("https://engineering.linkedin.com/")
  end

  test "legacy social profile URLs do not identify the provider" do
    matcher = ResearchOrganizationDomainMatcher
    assert_nil matcher.owner_website_domain("https://twitter.com/#!/example")
    assert_nil matcher.owner_website_domain("www.facebook.com/#!/pages/Example/123")
    assert_nil matcher.owner_website_domain("https://www.facebook.com/?ref=org&id=123#about")
    assert_equal "facebook.com", matcher.owner_website_domain("https://facebook.com/?ref=org#about")
    assert_equal "twitter.com", matcher.owner_website_domain("https://twitter.com/?id=123")
    assert_nil matcher.owner_website_domain("http://en-gb.facebook.com/#!/pages/Example/123")
    assert_nil matcher.owner_website_domain("https://m.facebook.com/?id=123")
    assert_nil matcher.owner_website_domain("https://mobile.twitter.com/#!/example")
  end

  test "paper, model hub and researcher pages do not identify the host" do
    matcher = ResearchOrganizationDomainMatcher
    assert_nil matcher.owner_website_domain("https://arxiv.org/abs/1902.08318", fallback: "arxiv.org")
    assert_nil matcher.owner_website_domain("https://huggingface.co/ggml-org")
    assert_nil matcher.owner_website_domain("https://orcid.org/0000-0002-0798-8977")
    assert_equal "huggingface.co", matcher.owner_website_domain("https://huggingface.co/")
    assert_equal "arxiv.org", matcher.owner_website_domain("arxiv.org")
  end
end
