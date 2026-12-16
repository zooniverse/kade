# frozen_string_literal: true

class SubjectImport < ApplicationRecord
  class StorageError < StandardError; end

  belongs_to :context
  has_one_attached :manifest

  validates :filename_columns, :storage_prefix, presence: true
  validates :status, inclusion: { in: %w[queued running completed failed] }

  def self.submit!(context:, file:, filename_columns:)
    unless file.respond_to?(:read) && file.respond_to?(:original_filename) && File.extname(file.original_filename).casecmp?('.csv')
      raise ArgumentError, 'Choose one CSV manifest'
    end

    filename_columns = Array(filename_columns).reject(&:blank?).uniq
    raise ArgumentError, 'Choose the filename columns' if filename_columns.empty?

    file.rewind
    prefix = SubjectUploads::BlobStorage.prefix_for(context)
    blob = begin
      ActiveStorage::Blob.create_and_upload!(
        key: "catalogues/#{Rails.env}/imports/#{SecureRandom.uuid}.csv", io: file,
        filename: File.basename(file.original_filename), content_type: 'text/csv', identify: false,
        service_name: Rails.env.test? ? 'test' : 'uploads'
      )
    rescue StandardError => e
      Rails.logger.error("CSV storage failure: #{e.class}")
      raise StorageError, 'Could not store the CSV. Check Azure storage settings and access, then submit it again.'
    end
    record = transaction do
      import = create!(context: context, filename_columns: filename_columns, storage_prefix: prefix)
      import.manifest.attach(blob)
      import
    end
    record.schedule!
    record
  end

  def retry_import!
    with_lock do
      raise ArgumentError, 'Import is already queued or running' if %w[queued running].include?(status)

      update!(status: 'queued', error: nil)
    end
    schedule!
  end

  def schedule!
    raise 'Import worker was not queued' unless SubjectImportJob.perform_async(id)
  rescue StandardError => e
    Rails.logger.error("Subject import #{id} queue failure: #{e.class}")
    update!(status: 'failed', error: 'Could not queue import. Check the worker/Redis connection and retry.')
  end

  def report(page: 1, page_size: 50)
    page = [page.to_i, 1].max
    page_size = page_size.to_i.clamp(1, 100)
    {
      id: id, context_id: context_id, status: status, filename_columns: filename_columns,
      storage_prefix: storage_prefix, total_rows: total_rows, processed_rows: processed_rows,
      counts: counts, error: error, page: page, page_size: page_size,
      total_pages: [(results.size.to_f / page_size).ceil, 1].max,
      results: results.slice((page - 1) * page_size, page_size) || []
    }
  end
end
