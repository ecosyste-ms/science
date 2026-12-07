class AddRegistryKeysToExternalSoftwareRecords < ActiveRecord::Migration[8.1]
  def change
    add_column :external_software_records, :registry_keys, :text, array: true, null: false, default: []
  end
end
