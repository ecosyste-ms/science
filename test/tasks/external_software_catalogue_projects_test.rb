require "test_helper"
require "rake"

class ExternalSoftwareCatalogueProjectsTest < ActiveSupport::TestCase
  setup do
    Rails.application.load_tasks unless Rake::Task.task_defined?("external_software:catalogue_projects")
    Rake::Task["external_software:catalogue_projects"].reenable
  end

  def stored_record(identifier, metadata, status: "ok")
    ExternalSoftwareRecord.create!(source: "swmath", identifier: identifier, metadata: metadata, status: status,
      retrieved_at: 1.day.ago, attempted_at: 1.day.ago, next_refresh_at: 1.month.from_now)
  end

  test "stored records without a repository become catalogue projects and repeat runs keep the same project" do
    record = stored_record("901", { "id" => 901, "name" => "Stored Solver", "description" => "Solves things" })
    missing = stored_record("902", { "id" => 902, "name" => "Withdrawn" }, status: "missing")
    with_repository = stored_record("903", { "id" => 903, "name" => "Hosted", "source_code" => "https://github.com/example/hosted" })

    Rake::Task["external_software:catalogue_projects"].invoke
    project = record.projects.sole
    assert_nil project.url
    assert_equal "Stored Solver", project.name
    assert_equal record.id, project.registry_record_id
    assert_predicate project, :catalogued?
    assert_empty missing.projects
    assert_empty with_repository.projects

    Rake::Task["external_software:catalogue_projects"].reenable
    Rake::Task["external_software:catalogue_projects"].invoke
    assert_equal [project.id], record.projects.reload.ids
  end

  test "a record whose refresh failed is catalogued from its stored unsupported discovery result" do
    url = "https://svn.example.org/tools/stored"
    record = stored_record("904", { "id" => 904, "name" => "Stored Suite", "source_code" => url }, status: "error")
    record.update!(discovery_result: { "repositories" => [{ "url" => url, "status" => "unsupported" }] })

    Rake::Task["external_software:catalogue_projects"].invoke
    project = record.projects.sole
    assert_nil project.url
    assert_predicate project, :catalogued?
  end
end
