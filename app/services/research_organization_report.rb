class ResearchOrganizationReport
  attr_reader :organization, :include_descendants

  def self.boolean(value, default: false)
    return default if value.nil?
    return true if value == true || value == "true"
    return false if value == false || value == "false"
    raise ArgumentError, "boolean parameters must be true or false"
  end

  def initialize(organization, include_descendants: false)
    @organization = organization
    @include_descendants = include_descendants
  end

  def organizations
    records = ResearchOrganization.where(id: organization.id)
    include_descendants ? records.or(ResearchOrganization.where(id: organization.descendants.select(:id))) : records
  end

  def links
    OwnerResearchOrganization.joins(:owner).merge(Owner.visible)
      .where(research_organization_id: organizations.select(:id), relationship: "repository_owner")
  end

  def accounts
    Owner.visible.where(id: links.where(match_status: "matched").select(:owner_id))
      .includes(:host).order(Arel.sql("LOWER(owners.login)"), :id)
  end

  def projects
    Project.visible.in_catalogue.where(owner_id: links.where(match_status: "matched").select(:owner_id))
      .includes(:host, :owner_record, :registry_record, project_fields: :field).order(science_score: :desc, id: :asc)
  end

  def packages
    Package.where(published_by_project_id: projects.reselect(:id).reorder(nil))
      .includes(:package_registry, :published_by_project).order(Arel.sql("LOWER(packages.name)"), :id)
  end

  def indexed_project_ids
    @indexed_project_ids ||= projects.except(:includes, :order)
      .where.not(dependencies_indexed_at: nil).where(dependencies_index_error: nil).pluck(:id)
  end

  def direct_dependencies
    ProjectDependency.where(project_id: indexed_project_ids, direct: true)
  end

  def dependency_coverage
    { indexed: indexed_project_ids.size, unresolved: direct_dependencies.unresolved.count }
  end

  def dependencies
    usage = direct_dependencies.where.not(package_id: nil).group(:package_id)
      .select("package_id, COUNT(DISTINCT project_id) AS project_count")
    Package.visible.joins("INNER JOIN (#{usage.to_sql}) AS usage ON usage.package_id = packages.id")
      .select(:id, :name, :purl, :package_registry_id, "usage.project_count").preload(:package_registry)
      .order(Arel.sql("usage.project_count DESC, LOWER(packages.name), packages.id"))
  end

  def counts
    @counts ||= { organizations: organizations.count, accounts: accounts.count,
      scientific_projects: projects.count, packages: packages.count,
      ambiguous_accounts: links.where(match_status: "ambiguous").distinct.count(:owner_id) }
  end
end
