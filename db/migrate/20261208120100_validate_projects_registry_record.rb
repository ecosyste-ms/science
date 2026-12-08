class ValidateProjectsRegistryRecord < ActiveRecord::Migration[8.1]
  def change
    validate_foreign_key :projects, :external_software_records, column: :registry_record_id
  end
end
