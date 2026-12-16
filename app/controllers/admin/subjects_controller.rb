# frozen_string_literal: true

module Admin
  class SubjectsController < BaseController
    def index
      @workflow_options = Context.order(:workflow_id, :project_id).map do |context|
        ["#{context.workflow_id} — #{context.module_name} / #{context.extractor_name} (project #{context.project_id})",
         context.workflow_id]
      end.uniq { |_label, workflow_id| workflow_id }
      @subjects, @pagination = paginate(subject_scope.includes(:context, :reductions).order(id: :desc))
    end

    def show
      @subject = Subject.includes(:context, :reductions).find(params[:id])
    end

    def destroy
      subject = Subject.find(params[:id])
      Subjects::Delete.new(Subject.where(id: subject.id)).run
      redirect_to admin_subjects_path, notice: "Subject #{subject.id} deleted from KaDE."
    end

    def destroy_selected
      ids = Array(params[:subject_ids]).reject(&:blank?).map { |id| Integer(id.to_s, 10) }.uniq
      raise ArgumentError, 'Select at least one Subject to delete.' if ids.empty?

      subjects = subject_scope.where(id: ids)
      unless subjects.count == ids.size
        raise ArgumentError, 'Some selected Subjects no longer exist or do not match the current filters. Refresh and retry.'
      end

      count = Subjects::Delete.new(subjects).run
      redirect_to admin_subjects_path(filter_params), notice: "#{count} Subjects deleted from KaDE."
    rescue ArgumentError => e
      redirect_to admin_subjects_path(filter_params), alert: e.message
    end

    private

    def subject_scope
      scope = Subject.all
      scope = scope.joins(:context).where(contexts: { workflow_id: params[:workflow_id] }) if params[:workflow_id].present?
      scope = scope.where(zooniverse_subject_id: params[:zooniverse_subject_id]) if params[:zooniverse_subject_id].present?
      scope
    end

    def filter_params
      params.permit(:workflow_id, :zooniverse_subject_id, :page_size).to_h
    end
  end
end
