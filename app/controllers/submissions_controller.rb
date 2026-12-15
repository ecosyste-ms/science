class SubmissionsController < ApplicationController
  protect_from_forgery with: :exception
  rate_limit to: 5, within: 1.hour, only: :create, with: :too_many_submissions,
    by: -> { request.headers["CF-Connecting-IP"] || request.remote_ip }

  def new
  end

  def create
    @submission = RepositorySubmission.new(params[:url])
    if @submission.submit
      render :confirmation
    else
      @error = "Enter a public repository or GitHub organization URL that can be indexed."
      render :new, status: :unprocessable_entity
    end
  end

  def too_many_submissions
    @error = "You’ve reached the submission limit. Try again in an hour."
    render :new, status: :too_many_requests
  end
end
