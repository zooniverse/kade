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

      RemoteFile::Reader.stream_to_tempfile(@source_url) do |file|
        remote = create_subject
        upload(remote.fetch('locations'), file)
        locations = panoptes_client.subject(@subject.zooniverse_subject_id).fetch('locations')
        media_url(locations) # Validate before recording a completed upload.
        @subject.update!(locations: locations, panoptes_upload_completed_at: Time.current)
      end
    end

    private

    def create_subject
      now = Time.current
      claimed = Subject.where(id: @subject.id, zooniverse_subject_id: nil, panoptes_registration_started_at: nil)
                       .update_all(panoptes_registration_started_at: now, updated_at: now)
      unless claimed == 1
        raise UploadFailed, "Subject #{@subject.id}: unresolved Panoptes registration; reconcile its Panoptes ID before retrying"
      end

      remote = panoptes_client.panoptes.post(
        '/subjects',
        subjects: {
          external_id: "kade-subject-#{@subject.id}", links: { project: @subject.context.project_id },
          metadata: @subject.metadata.merge('#kade_subject_id' => @subject.id.to_s),
          locations: [@subject.upload_content_type]
        }
      ).fetch('subjects').sole
      # Save the ID before transferring media so a failed upload cannot create another subject.
      @subject.update!(zooniverse_subject_id: remote.fetch('id'))
      remote
    end

    def panoptes_client
      @panoptes_client ||= Panoptes::Api.client
    end

    def media_url(locations)
      url = locations.sole.fetch(@subject.upload_content_type)
      uri = URI.parse(url)
      raise UploadFailed, "Subject #{@subject.id}: Panoptes returned an invalid media URL" unless uri.is_a?(URI::HTTPS) && uri.host

      uri
    end

    def upload(locations, file)
      uri = media_url(locations)
      request = Net::HTTP::Put.new(uri)
      request['Content-Type'] = @subject.upload_content_type
      request['x-ms-blob-type'] = 'BlockBlob'
      request.content_length = file.size
      request.body_stream = file
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 120, write_timeout: 120) do |http|
        http.request(request)
      end
      return if response.is_a?(Net::HTTPSuccess)

      raise UploadFailed, "Subject #{@subject.id}: Panoptes media upload failed (HTTP #{response.code})"
    end
  end
end
