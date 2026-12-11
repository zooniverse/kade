# frozen_string_literal: true

class Subject < ApplicationRecord
  belongs_to :context

  has_many :reductions, dependent: :restrict_with_exception

  has_many :predictions, -> { order(id: :desc) }, inverse_of: :subject, dependent: :restrict_with_exception

  validates :zooniverse_subject_id, presence: true, unless: -> { blob_storage_location.present? }
  validates :zooniverse_subject_id,
            uniqueness: { scope: :context_id, message: 'Subject must be unique for the context' }, allow_nil: true
  validate :validate_blob_images

  def update_locations_from_api?
    locations.blank?
  end

  private

  def validate_blob_images
    valid = blob_storage_location.is_a?(Array) && blob_storage_location.all? do |image|
      image.is_a?(Hash) && image['location'].is_a?(String) && image['location'].present? &&
        image['content_type'].is_a?(String) && image['content_type'].match?(%r{\Aimage/[a-zA-Z0-9.+-]+\z})
    end
    errors.add(:blob_storage_location, 'must contain image paths and content types') unless valid
  end
end
