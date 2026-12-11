class IndexProjectsCanonicalProject < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :projects, :canonical_project_id, where: "canonical_project_id IS NOT NULL", algorithm: :concurrently
  end
end
