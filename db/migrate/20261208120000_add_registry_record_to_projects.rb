class AddRegistryRecordToProjects < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_reference :projects, :registry_record, index: false
    add_index :projects, :registry_record_id, unique: true, where: "registry_record_id IS NOT NULL", algorithm: :concurrently
    add_foreign_key :projects, :external_software_records, column: :registry_record_id, validate: false
  end
end
