class AddRegistryRecordToProjects < ActiveRecord::Migration[8.1]
  def change
    add_reference :projects, :registry_record, index: false
    add_foreign_key :projects, :external_software_records, column: :registry_record_id, validate: false
  end
end
