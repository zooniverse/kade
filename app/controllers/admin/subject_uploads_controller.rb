# frozen_string_literal: true

module Admin
  class SubjectUploadsController < BaseController
    before_action :set_context

    rescue_from ArgumentError, ActiveRecord::RecordInvalid, ActionController::ParameterMissing do |e|
      render json: { error: e.message }, status: :unprocessable_entity
    end

    rescue_from SubjectImport::StorageError do |e|
      render json: { error: e.message }, status: :service_unavailable
    end

    def new
      @storage_prefix = ::SubjectUploads::BlobStorage.prefix_for(@context)
    end

    def create
      input = params.require(:subject_import).permit(:manifest, :filename_columns, filename_columns: [])
      import = SubjectImport.submit!(context: @context, file: input[:manifest],
                                     filename_columns: input[:filename_columns])
      render json: import.report.merge(status_url: admin_context_subject_upload_path(@context, import)),
             status: :accepted
    end

    def show
      @import = @context.subject_imports.find(params[:id])
      respond_to do |format|
        format.html
        format.json { render json: @import.report(page: params[:page], page_size: params[:page_size] || 50) }
      end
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
end
