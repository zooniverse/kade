# frozen_string_literal: true

require 'csv'

module SubjectUploads
  class ParseManifest
    class ValidationError < ArgumentError; end

    def initialize(csv, filename_column)
      @csv = csv.dup.force_encoding(Encoding::UTF_8)
      @filename_column = filename_column.to_s
    end

    def run
      raise ValidationError, 'Manifest must use UTF-8 encoding' unless @csv.valid_encoding?

      table = CSV.parse(@csv.delete_prefix("\uFEFF"))
      headers = Array(table.shift).map { |value| value.to_s.strip.delete_prefix('%') }
      if headers.empty? || headers.any?(&:empty?) || headers.uniq.size != headers.size
        raise ValidationError, 'Manifest headings must be nonempty and unique after cleanup'
      end
      raise ValidationError, 'Choose the filename column' unless headers.include?(@filename_column)
      raise ValidationError, 'Manifest must contain at least one subject row' if table.empty?

      seen = {}
      table.each_with_index.map do |values, index|
        number = index + 2
        raise ValidationError, "CSV row #{number}: expected #{headers.size} columns, got #{values.size}" unless values.size == headers.size

        metadata = headers.zip(values.map { |value| value.to_s.strip }).to_h
        filename = metadata.fetch(@filename_column)
        if filename.empty? || %w[. ..].include?(filename) || filename.match?(%r{[/\\\x00-\x1f\x7f]})
          raise ValidationError, "CSV row #{number}: filename must be a basename without a folder path"
        end
        if seen.key?(filename) && seen[filename] != metadata
          raise ValidationError, "CSV row #{number}: conflicting metadata for #{filename}"
        end
        seen[filename] = metadata
        { 'row' => number, 'filename' => filename, 'metadata' => metadata }
      end
    rescue CSV::MalformedCSVError => e
      raise ValidationError, "Invalid CSV: #{e.message}"
    end
  end
end
