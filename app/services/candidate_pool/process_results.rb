# frozen_string_literal: true

require 'remote_file/reader'
require 'panoptes/api'

module CandidatePool
  class ProcessResults
    def initialize(prediction_job)
      @job = prediction_job
    end

    def run
      with_context_lock do
        @job.reload
        next if @job.applied_at

        data = read_json(@job.results_url).fetch('data')
        unless data.is_a?(Hash) && data.size == manifest.size && manifest.each_key.all? { |id| data.key?(id) }
          raise ArgumentError, 'prediction results must contain exactly one result for every manifest Subject'
        end
        unless @job.context.subjects.where(id: manifest.keys).count == manifest.size
          raise ArgumentError, 'manifest Subjects must belong to the prediction context'
        end
        above_threshold_count = data.count { |_id, result| prediction_score(result) >= @job.probability_threshold }
        Sync { apply_selection(data, above_threshold_count) }
        @job.update!(applied_at: Time.current)
      end
    ensure
      Faraday.default_connection.close if @panoptes_client
    end

    private

    def with_context_lock
      # Serialize runs for the context without rolling back IDs saved during remote work.
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        key = Integer(@job.context_id)
        connection.execute("SELECT pg_advisory_lock(#{key})")
        begin
          yield
        ensure
          connection.execute("SELECT pg_advisory_unlock(#{key})")
        end
      end
    end

    def manifest
      @manifest ||= begin
        rows = read_json(@job.manifest_url)
        raise ArgumentError, 'prediction manifest must be a nonempty array' unless rows.is_a?(Array) && rows.any?

        rows.each_with_object({}) do |(url, json), catalogue|
          metadata = JSON.parse(json)
          id = metadata.fetch('subject_id')
          unless id.is_a?(String) && id.match?(/\A[1-9]\d*\z/) && !catalogue.key?(id) &&
                 metadata.fetch('project_id').to_s == @job.context.project_id.to_s
            raise ArgumentError, 'manifest needs unique local Subject IDs and the prediction project'
          end
          catalogue[id] = url
        end
      end
    end

    def selected_subject_ids(data, above_threshold_count)
      Enumerator.new do |selected_ids|
        remaining_below_threshold = data.size - above_threshold_count
        random_picks_remaining = [
          (above_threshold_count * @job.randomisation_factor).floor,
          remaining_below_threshold
        ].min
        random = Random.new(@job.id) # Repeat the same choices when this job is retried.

        manifest.each_key do |id|
          if prediction_score(data.fetch(id)) < @job.probability_threshold
            # Choose exactly the required sample without collecting all IDs in memory.
            chosen_for_random_sample = random.rand(remaining_below_threshold) < random_picks_remaining
            remaining_below_threshold -= 1
            next unless chosen_for_random_sample

            random_picks_remaining -= 1
          end
          selected_ids << id
        end
      end
    end

    def prediction_score(result)
      score = result.fetch('0').fetch(0)
      unless score.is_a?(Numeric) && score.finite? && score.between?(0, 1)
        raise ArgumentError, 'prediction score must be a finite number between 0 and 1'
      end
      score
    rescue IndexError, NoMethodError, TypeError, KeyError
      raise ArgumentError, 'prediction must contain sample 0 with a score as its first value'
    end

    def apply_selection(data, above_threshold_count)
      set = panoptes_client.subject_set(@job.subject_set_id)
      unless set.dig('links', 'project').to_s == @job.context.project_id.to_s
        raise ArgumentError, 'active subject set does not belong to the prediction project'
      end

      current_ids = panoptes_client.subjects(subject_set_id: @job.subject_set_id).map { |subject| subject.fetch('id').to_s }
      selected_subject_ids(data, above_threshold_count).each_slice(10) do |ids|
        selected_ids = ids.map do |id|
          subject = @job.context.subjects.find(id)
          RegisterSubject.new(subject, manifest.fetch(id)).run
          unless subject.panoptes_upload_completed_at
            raise RegisterSubject::UploadFailed, "Subject #{id}: Panoptes ID exists but media upload is incomplete; complete it manually"
          end
          subject.zooniverse_subject_id.to_s
        end
        missing_ids = selected_ids - current_ids
        panoptes_client.add_subjects_to_subject_set(@job.subject_set_id, missing_ids) if missing_ids.any?
      end
    end

    def panoptes_client
      @panoptes_client ||= Panoptes::Api.client
    end

    def read_json(url)
      RemoteFile::Reader.stream_to_tempfile(url) { |file| return JSON.parse(file.read) }
    end
  end
end
