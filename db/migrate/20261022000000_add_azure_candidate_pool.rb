# frozen_string_literal: true

class AddAzureCandidatePool < ActiveRecord::Migration[7.0]
  def change
    add_column :contexts, :prediction_source, :string, null: false, default: 'panoptes_subject_set'
    change_column_null :contexts, :pool_subject_set_id, true

    add_column :prediction_jobs, :context_id, :bigint
    add_foreign_key :prediction_jobs, :contexts, validate: false
    add_column :prediction_jobs, :applied_at, :datetime
  end
end
