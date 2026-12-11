# frozen_string_literal: true

class SubjectImportsController < ApplicationController
  include ActionController::HttpAuthentication::Basic::ControllerMethods
  http_basic_authenticate_with(
    name: Rails.application.config.api_basic_auth_username,
    password: Rails.application.config.api_basic_auth_password
  )
  before_action :set_context

  rescue_from ArgumentError, ActiveRecord::RecordInvalid, ActionController::ParameterMissing do |e|
    render json: { error: e.message }, status: :unprocessable_entity
  end
  rescue_from KeyError do
    render json: { error: 'Azure storage account is not configured on KaDE' }, status: :service_unavailable
  end

  rescue_from SubjectImport::StorageError do |e|
    render json: { error: e.message }, status: :service_unavailable
  end

  def configuration
    render json: SubjectUploads::BlobStorage.configuration(@context)
  end

  def create
    input = params.require(:subject_import).permit(:manifest, :filename_columns, filename_columns: [])
    import = SubjectImport.submit!(context: @context, file: input[:manifest],
                                   filename_columns: input[:filename_columns])
    render json: import.report.merge(status_url: context_subject_import_path(@context, import)), status: :accepted
  end

  def show
    render json: @context.subject_imports.find(params[:id]).report(page: params[:page],
                                                                   page_size: params[:page_size] || 50)
  end

  def retry_import
    import = @context.subject_imports.find(params[:id])
    import.retry_import!
    render json: import.report, status: :accepted
  end

  private

  def set_context
    @context = Context.find(params[:context_id])
  end
end
