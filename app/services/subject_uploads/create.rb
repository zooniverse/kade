# frozen_string_literal: true

module SubjectUploads
  class Create
    def initialize(context, row, location, properties)
      @context, @row, @location, @properties = context, row, location, properties
    end

    def run
      inferred_type = BlobStorage::IMAGE_TYPES[File.extname(@row.fetch('filename')).downcase]
      raise ArgumentError, 'Unsupported image filename extension' unless inferred_type
      raise ArgumentError, 'Image is empty' unless @properties.fetch(:content_length).to_i.positive?
      if @properties[:copy_status].present? && @properties[:copy_status] != 'success'
        raise ArgumentError, 'Azure image copy has not completed'
      end
      type = @properties[:content_type].to_s.split(';').first
      type = inferred_type if type.blank? || type == 'application/octet-stream'
      raise ArgumentError, 'Blob content type is not an image' unless type.match?(%r{\Aimage/[a-zA-Z0-9.+-]+\z})

      attributes = {
        'metadata' => @row.fetch('metadata'), 'upload_content_type' => type
      }
      # No Azure calls while this lock is held. Different imports reuse one Subject.
      @context.with_lock do
        subject = @context.subjects.where(blob_storage_location: @location).order(:id).first
        if subject
          unless subject.attributes.slice(*attributes.keys) == attributes
            raise ArgumentError, 'This filename already belongs to a different image or metadata'
          end
          [subject, 'already_imported']
        else
          subject = @context.subjects.create!(attributes.merge('blob_storage_location' => @location))
          [subject, 'imported']
        end
      end
    end
  end
end
