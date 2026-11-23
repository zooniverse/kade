# frozen_string_literal: true

class Subject < ApplicationRecord
  belongs_to :context

  has_many :reductions, dependent: :restrict_with_exception

  has_many :predictions, -> { order(id: :desc) }, inverse_of: :subject, dependent: :restrict_with_exception

  validates :zooniverse_subject_id, presence: true, unless: -> { blob_storage_location.present? }
  validates :zooniverse_subject_id, uniqueness: { scope: :context_id, message: 'Subject must be unique for the context' }, allow_nil: true
  validates :upload_content_type, presence: true, if: :blob_storage_location?
  validates :upload_content_type, format: { with: %r{\Aimage/[a-zA-Z0-9.+-]+\z} }, allow_nil: true

  def update_locations_from_api?
    locations.blank?
  end
end
