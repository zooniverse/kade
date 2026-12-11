# frozen_string_literal: true

require 'json'
require 'stringio'

module CandidatePool
  class ExportManifest
    attr_reader :manifest_url

    def initialize(context)
      @context = context
    end

    def run
      raise ArgumentError, 'context must use azure_catalogue' unless @context.azure_catalogue?

      @context.validate!
      subjects = @context.subjects.where(zooniverse_subject_id: nil)
                         .where("blob_storage_location <> '[]'::jsonb").order(:id).to_a
      raise ArgumentError, 'No unregistered imported Subjects for this context' if subjects.empty?

      storage = SubjectUploads::BlobStorage.new

      manifest_rows = subjects.map do |subject|
        [storage.public_url(subject.blob_storage_location.first.fetch('location')), JSON.generate(
          project_id: @context.project_id,
          subject_id: subject.id.to_s,
          mime_type: subject.blob_storage_location.first.fetch('content_type'),
          metadata: subject.metadata
        )]
      end

      key = "/catalogues/#{Rails.env}/candidates-#{@context.id}-#{SecureRandom.uuid}.json"
      blob = ActiveStorage::Blob.create_and_upload!(
        key: key, io: StringIO.new(JSON.generate(manifest_rows)), filename: File.basename(key),
        content_type: 'application/json', identify: false, service_name: "#{Rails.env}-predictions"
      )
      container = ENV.fetch('AZURE_STORAGE_PREDICTIONS_CONTAINER', 'predictions')
      @manifest_url = storage.public_url("#{container}#{blob.key}")
      self
    end
  end
end
