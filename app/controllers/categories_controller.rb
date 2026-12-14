class CategoriesController < ApplicationController
  def index
    @categories = Project.category_tree
  end

  def show
    @categories = Project.category_tree
    @category = params[:id]
    category = @categories.find { |entry| entry[:category] == @category }
    raise ActiveRecord::RecordNotFound unless category

    @sub_categories = category[:sub_categories]
    if params[:sub_category]
      @sub_category = params[:sub_category]
      raise ActiveRecord::RecordNotFound unless @sub_categories.any? { |entry| entry[:sub_category] == @sub_category }
      project_scope = Project.visible.where(category: @category, sub_category: @sub_category).order('score DESC')
      contributor_scope = Contributor.visible.category(@category).sub_category(@sub_category).display.order('name ASC')
    else
      project_scope = Project.visible.where(category: @category).order('score DESC')
      contributor_scope = Contributor.visible.category(@category).display.order('name ASC')
    end

    @pagy, @projects = pagy(project_scope.includes(project_fields: :field))
    @contributors_pagy, @contributors = pagy(contributor_scope)
  end
end
