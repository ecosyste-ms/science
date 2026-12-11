class AddCanonicalProjectIdToProjects < ActiveRecord::Migration[8.1]
  def change
    add_reference :projects, :canonical_project, index: false
    add_foreign_key :projects, :projects, column: :canonical_project_id, validate: false
    add_check_constraint :projects, "canonical_project_id IS NULL OR (url IS NULL AND canonical_project_id <> id)",
      name: "registry_project_alias", validate: false
  end
end
