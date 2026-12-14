class AddPublicationEvidenceToPackageVersions < ActiveRecord::Migration[8.1]
  def change
    add_column :package_versions, :publication_evidence, :jsonb
  end
end
