# frozen_string_literal: true

class SubjectImportJob
  include Sidekiq::Job

  def perform(import_id)
    import = SubjectImport.find(import_id)
    # A session lock is released on worker death, so Sidekiq can retry a running import.
    # Negative keys do not conflict with the positive context locks used by predictions.
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      key = -import.id
      claimed = connection.select_value("SELECT pg_try_advisory_lock(#{key})")
      next unless claimed

      begin
        process(import) unless import.reload.status == 'completed'
      ensure
        connection.execute("SELECT pg_advisory_unlock(#{key})")
      end
    end
  end

  private

  def process(import)
    import.update!(status: 'running', total_rows: 0, processed_rows: 0, counts: {}, results: [], error: nil)
    rows = SubjectUploads::ParseManifest.new(import.manifest.download, import.filename_columns).run
    import.update!(total_rows: rows.size)
    filenames = rows.flat_map { |row| row.fetch('filenames') }
    images = SubjectUploads::BlobStorage.new.find_images(import.storage_prefix, filenames)
    results = []
    counts = Hash.new(0)
    rows.each do |row|
      result = row.slice('row', 'filename', 'filenames')
      filenames = row.fetch('filenames')
      missing = filenames.reject { |filename| images.key?(filename) }
      if missing.empty?
        begin
          locations = filenames.map { |filename| "#{import.storage_prefix}#{filename}" }
          properties = filenames.map { |filename| images.fetch(filename) }
          subject, status = SubjectUploads::Create.new(import.context, row, locations, properties).run
          result.merge!('status' => status, 'subject_id' => subject.id)
        rescue ArgumentError, ActiveRecord::RecordInvalid => e
          result.merge!('status' => 'failed', 'reason' => e.message)
        end
      else
        result.merge!('status' => 'missing',
                      'reason' => "Images not found in the expected Azure folder: #{missing.join(', ')}")
      end
      results << result
      counts[result.fetch('status')] += 1
      save_progress(import, results, counts) if (results.size % 500).zero?
    end
    save_progress(import, results, counts)
    import.update!(status: 'completed')
  rescue SubjectUploads::ParseManifest::ValidationError => e
    # Retrying the same invalid CSV cannot fix it. Keep an actionable result for the admin.
    import.update!(status: 'failed',
                   error: "#{e.message}. Submit a new import with a corrected CSV or the correct filename column.")
  rescue StandardError => e
    Rails.logger.error("Subject import #{import.id} failed: #{e.class}")
    # Keep permission/connection failures distinct from missing images. No Azure error bodies or signed URLs in UI errors.
    message = e.is_a?(ArgumentError) || e.is_a?(SubjectUploads::BlobStorage::ConfigurationError) ? e.message : 'Import failed. Check the worker logs and Azure access, then retry.'
    import.update!(status: 'failed', error: message)
    raise
  end

  def save_progress(import, results, counts)
    import.update!(processed_rows: results.size, counts: counts, results: results)
  end
end
