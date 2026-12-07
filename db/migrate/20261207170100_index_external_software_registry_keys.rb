class IndexExternalSoftwareRegistryKeys < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :external_software_records, :registry_keys, using: :gin, algorithm: :concurrently,
      name: "index_external_software_records_on_registry_keys"
  end
end
