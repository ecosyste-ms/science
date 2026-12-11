class ValidateCanonicalProjectId < ActiveRecord::Migration[8.1]
  def change
    validate_foreign_key :projects, :projects, column: :canonical_project_id
    validate_check_constraint :projects, name: "registry_project_alias"
  end
end
