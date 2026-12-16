# frozen_string_literal: true

require 'net/http'
require 'panoptes/api'
require 'remote_file/reader'

module CandidatePool
  class RegisterSubject
    class UploadFailed < StandardError; end

    def initialize(subject, source_url)
      @subject, @source_url = subject, source_url
    end

    def run
      @subject.reload
      return if @subject.zooniverse_subject_id

      images = @subject.blob_storage_location
      sources = [@source_url]
      if images.size > 1
        storage = SubjectUploads::BlobStorage.new
        sources.concat(images.drop(1).map { |image| storage.public_url(image.fetch('location')) })
      end
      remote = nil
      images.each_with_index do |image, index|
        RemoteFile::Reader.stream_to_tempfile(sources.fetch(index)) do |file|
          remote ||= create_subject
          upload(remote.fetch('locations').fetch(index), image.fetch('content_type'), file)
        end
      end
      locations = panoptes_client.subject(@subject.zooniverse_subject_id).fetch('locations')
      unless locations.size == images.size
        raise UploadFailed, "Subject #{@subject.id}: Panoptes returned an unexpected number of images"
      end

      images.each_with_index { |image, index| media_url(locations.fetch(index), image.fetch('content_type')) }
      @subject.update!(locations: locations, panoptes_upload_completed_at: Time.current)
    end

    private

    def create_subject
      now = Time.current
      claimed = Subject.where(id: @subject.id, zooniverse_subject_id: nil, panoptes_registration_started_at: nil)
                       .update_all(panoptes_registration_started_at: now, updated_at: now)
      unless claimed == 1
        raise UploadFailed,
              "Subject #{@subject.id}: unresolved Panoptes registration; reconcile its Panoptes ID before retrying"
      end

      remote = panoptes_client.panoptes.post(
        '/subjects',
        subjects: {
          external_id: "kade-subject-#{@subject.id}", links: { project: @subject.context.project_id },
          metadata: @subject.metadata.merge('#kade_subject_id' => @subject.id.to_s),
          locations: @subject.blob_storage_location.map { |image| image.fetch('content_type') }
        }
      ).fetch('subjects').sole
      # Save the ID before transferring media so a failed upload cannot create another subject.
      @subject.update!(zooniverse_subject_id: remote.fetch('id'))
      remote
    end

    def panoptes_client
      @panoptes_client ||= Panoptes::Api.client
    end

    def media_url(location, content_type)
      url = location.fetch(content_type)
      uri = URI.parse(url)
      raise UploadFailed,
            "Subject #{@subject.id}: Panoptes returned an invalid media URL" unless uri.is_a?(URI::HTTPS) && uri.host

      uri
    end

    def upload(location, content_type, file)
      uri = media_url(location, content_type)
      request = Net::HTTP::Put.new(uri)
      request['Content-Type'] = content_type
      request['x-ms-blob-type'] = 'BlockBlob'
      request.content_length = file.size
      request.body_stream = file
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 120,
                                                     write_timeout: 120) do |http|
        http.request(request)
      end
      return if response.is_a?(Net::HTTPSuccess)

      raise UploadFailed, "Subject #{@subject.id}: Panoptes media upload failed (HTTP #{response.code})"
    end
  end
end
