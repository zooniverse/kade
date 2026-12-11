# frozen_string_literal: true

require 'azure/storage/blob'
require 'azure/core/http/http_error'
require 'set'

module SubjectUploads
  class BlobStorage
    class ConfigurationError < StandardError; end

    IMAGE_TYPES = {
      '.jpg' => 'image/jpeg', '.jpeg' => 'image/jpeg', '.png' => 'image/png',
      '.gif' => 'image/gif', '.tif' => 'image/tiff', '.tiff' => 'image/tiff',
      '.webp' => 'image/webp', '.bmp' => 'image/bmp'
    }.freeze

    def self.prefix_for(context)
      unless [context.module_name, context.extractor_name].all? { |name| name.is_a?(String) && name.match?(/\A[\w-]+\z/) }
        raise ArgumentError, 'Context needs a valid module and extractor name before importing'
      end
      "#{ENV.fetch('AZURE_UPLOADS_STORAGE_CONTAINER', 'uploads')}/#{Rails.env}/#{context.module_name}/#{context.extractor_name}/"
    end

    def self.configuration(context)
      container, prefix = prefix_for(context).split('/', 2)
      { context_id: context.id, account_name: ENV.fetch('AZURE_STORAGE_ACCOUNT_NAME'), container: container, prefix: prefix }
    end

    def initialize
      missing = %w[AZURE_STORAGE_ACCOUNT_NAME AZURE_STORAGE_ACCESS_KEY].select { |name| ENV[name].blank? }
      raise ConfigurationError, "Azure storage is not configured. Set #{missing.join(', ')} on the web and worker containers." if missing.any?

      @client = Azure::Storage::Blob::BlobService.create(
        storage_account_name: ENV.fetch('AZURE_STORAGE_ACCOUNT_NAME'), storage_access_key: ENV.fetch('AZURE_STORAGE_ACCESS_KEY')
      )
    end

    def public_url(path)
      @client.generate_uri(path, {}, encode: true).to_s
    end

    # Read the entire listing before deciding that a requested file is missing.
    # Keep only requested filenames, not the whole folder, in memory.
    def find_images(storage_prefix, filenames)
      container, prefix = storage_prefix.split('/', 2)
      wanted = filenames.to_set
      found = {}
      marker = nil
      loop do
        page = @client.list_blobs(container, prefix: prefix, marker: marker)
        page.each do |blob|
          next unless blob.name.start_with?(prefix)

          filename = blob.name.delete_prefix(prefix)
          next unless wanted.include?(filename)

          found[filename] = blob.properties.slice(:content_length, :content_type, :copy_status)
        end
        marker = page.continuation_token
        break if marker.blank?
      end
      found
    end
  end
end
