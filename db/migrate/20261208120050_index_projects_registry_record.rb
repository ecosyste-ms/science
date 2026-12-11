class IndexProjectsRegistryRecord < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :projects, :registry_record_id, unique: true, where: "registry_record_id IS NOT NULL", algorithm: :concurrently
  end
end
