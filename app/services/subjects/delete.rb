# frozen_string_literal: true

module Subjects
  class Delete
    def initialize(subjects)
      @subjects = subjects.reorder(nil)
    end

    def run
      Subject.transaction do
        ids = @subjects.select(:id)
        Prediction.where(subject_id: ids).delete_all
        Reduction.where(subject_id: ids).delete_all
        @subjects.delete_all
      end
    end
  end
end
