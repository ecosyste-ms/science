class Api::V1::ProjectsController < Api::V1::ApplicationController
  def bulk_lookup
    render json: ProjectRepositoryLookup.call(params[:repository_urls])
  rescue ArgumentError => error
    render json: { error: error.message }, status: :bad_request
  end

  def index
    @projects = Project.visible
      .includes(:registry_record, project_fields: :field)
      .where.not(last_synced_at: nil)

    if params[:admission].present?
      decision = params[:admission].to_s.downcase
      return render json: { error: "Unknown admission decision" }, status: :bad_request unless Catalogue::Admission::DECISIONS.key?(decision)
      @projects = @projects.where(id: Catalogue::Admission.where(decision: decision).select(:project_id))
    end

    if params[:sort].present? || params[:order].present?
      sort = sanitize_sort(Project.sortable_columns, default: 'projects.updated_at')
      if params[:order] == 'asc'
        @projects = @projects.order(sort.asc.nulls_last)
      else
        @projects = @projects.order(sort.desc.nulls_last)
      end
    end

    @pagy, @projects = pagy_countless(@projects.order(:id))
  end

  def swhids
    project = Project.visible.select(:id, :url, :swhids).find_canonical(params[:id])
    render json: ProjectSwhidEvidence.new(project)
  end

  def external_identifiers
    project = Project.visible.select(:id).find_canonical(params[:id])
    @pagy, links = pagy_countless(project.project_external_software_records
      .includes(:external_software_record).order(:id), limit_max: 100)
    render json: links
  end

  def show
    @project = Project.visible.includes(:catalogue_admission, project_fields: :field).find_canonical(params[:id])
  end

  def lookup
    @project = Project.visible.includes(:registry_record, project_fields: :field)
      .find_by(url: params[:url].downcase)
    if @project.nil?
      @project = Project.create(url: params[:url].downcase)
      raise ActiveRecord::RecordNotFound unless @project.persisted?

      @project.sync_async
    end
    @project.sync_async if @project.last_synced_at.nil? || @project.last_synced_at < 1.day.ago
  end

  def ping
    @project = Project.visible.find_canonical(params[:id])
    @project.sync_async
    render json: { message: 'pong' }
  end

  def packages
    @projects = Project.visible.active
      .includes(:registry_record, project_fields: :field)
      .select { |project| project.packages.present? }
      .sort_by { |project| project.packages.sum { |package| package['downloads'] || 0 } }
      .reverse
  end

  def search
    @scope = Project.visible.includes(:registry_record, project_fields: :field).order(:id)

    if params[:q].present?
      @scope = @scope.where("url ILIKE ?", "%#{params[:q]}%")
    end

    if params[:keywords].present?
      @scope = @scope.keyword(params[:keywords])
    end

    if params[:language].present?
      @scope = @scope.language(params[:language])
    end

    @pagy, @projects = pagy(@scope, limit: 20)
  end

  def names
    render json: Project.all_package_and_project_names
  end

  def search_seeds
    @pagy, projects = pagy_countless(ProjectSearchSeeds.scope, limit_max: 100)
    years = SearchSeedYear.new(projects)
    render json: projects.map { |project| ProjectSearchSeeds.new(project, years: years).as_json }
  end

  def search_context
    project = ProjectSearchContext.scope.find_canonical(params[:id])
    render json: ProjectSearchContext.new(project).as_json
  end
end
