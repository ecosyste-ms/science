class ImportSubmittedOrganizationWorker
  include Sidekiq::Worker

  sidekiq_options queue: "external_metadata", retry: 3, lock: :until_executed, lock_ttl: 1.hour.to_i,
    lock_prefix: "science:#{Rails.env}:submitted-organization"

  def perform(login)
    return unless MetadataRepositoryImporter.valid_github_owner?(login)
    host = Host.find_by_name("GitHub")
    account = host&.owners&.find_by("lower(login) = ?", login.downcase)
    return if account&.hidden? || account&.kind == "user"

    response = Project.ecosystem_http_get("https://repos.ecosyste.ms/api/v1/hosts/GitHub/owners/#{login}")
    return if response.status == 404
    raise "Owner lookup returned HTTP #{response.status}" unless response.success?

    owner = JSON.parse(response.body)
    return unless owner["kind"] == "organization" && owner["login"].to_s.casecmp?(login) && !owner["hidden"]

    host ||= Host.find_or_create_by!(name: "GitHub") { |record| record.url = "https://github.com" }
    if owner["uuid"].present? && host.owners.where(uuid: owner["uuid"]).where.not(id: account&.id).exists?
      return
    end
    unless account
      attributes = owner.slice("kind", "name", "uuid", "website", "description", "icon_url", "repositories_count")
      host.owners.create!(attributes.merge(login: owner["login"], last_synced_at: Time.current))
    end

    failure = Project.each_github_owner_repository(login) do |url|
      next unless url.downcase.start_with?("https://github.com/#{login.downcase}/")

      RepositorySubmission.new(url).submit_repository
    end
    raise "Repository list returned HTTP #{failure.status}" if failure && failure.status != 404
  end
end
