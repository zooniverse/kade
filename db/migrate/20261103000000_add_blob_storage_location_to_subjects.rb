# frozen_string_literal: true

class AddBlobStorageLocationToSubjects < ActiveRecord::Migration[7.0]
  def change
    add_column :subjects, :blob_storage_location, :jsonb, null: false, default: []
    add_column :subjects, :panoptes_registration_started_at, :datetime
    add_column :subjects, :panoptes_upload_completed_at, :datetime
    change_column_null :subjects, :zooniverse_subject_id, true
  end
end
