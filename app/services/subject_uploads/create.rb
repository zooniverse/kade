# frozen_string_literal: true

module SubjectUploads
  class Create
    def initialize(context, row, locations, properties)
      @context, @row, @locations, @properties = context, row, locations, properties
    end

    def run
      filenames = @row.fetch('filenames')
      images = filenames.each_with_index.map do |filename, index|
        { 'location' => @locations.fetch(index), 'content_type' => content_type(filename, @properties.fetch(index)) }
      end
      attributes = {
        'metadata' => @row.fetch('metadata'), 'blob_storage_location' => images
      }
      # No Azure calls while this lock is held. Different imports reuse one Subject.
      @context.with_lock do
        subject = @context.subjects.where("blob_storage_location->0->>'location' = ?",
                                          @locations.first).order(:id).first
        if subject
          unless subject.attributes.slice(*attributes.keys) == attributes
            raise ArgumentError, 'This filename already belongs to a different image or metadata'
          end

          [subject, 'already_imported']
        else
          subject = @context.subjects.create!(attributes)
          [subject, 'imported']
        end
      end
    end

    private

    def content_type(filename, properties)
      inferred_type = BlobStorage::IMAGE_TYPES[File.extname(filename).downcase]
      raise ArgumentError, 'Unsupported image filename extension' unless inferred_type
      raise ArgumentError, "Image is empty: #{filename}" unless properties.fetch(:content_length).to_i.positive?
      if properties[:copy_status].present? && properties[:copy_status] != 'success'
        raise ArgumentError, 'Azure image copy has not completed'
      end

      type = properties[:content_type].to_s.split(';').first
      type = inferred_type if type.blank? || type == 'application/octet-stream'
      raise ArgumentError, 'Blob content type is not an image' unless type.match?(%r{\Aimage/[a-zA-Z0-9.+-]+\z})

      type
    end
  end
end
