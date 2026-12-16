# frozen_string_literal: true

require 'csv'

module SubjectUploads
  class ParseManifest
    class ValidationError < ArgumentError; end

    def initialize(csv, filename_columns)
      @csv = csv.dup.force_encoding(Encoding::UTF_8)
      @filename_columns = Array(filename_columns)
    end

    def run
      raise ValidationError, 'Manifest must use UTF-8 encoding' unless @csv.valid_encoding?

      table = CSV.parse(@csv.delete_prefix("\uFEFF"))
      headers = Array(table.shift).map { |value| value.to_s.strip.delete_prefix('%') }
      if headers.empty? || headers.any?(&:empty?) || headers.uniq.size != headers.size
        raise ValidationError, 'Manifest headings must be nonempty and unique after cleanup'
      end
      unless @filename_columns.any? && @filename_columns.uniq == @filename_columns && (@filename_columns - headers).empty?
        raise ValidationError, 'Choose the filename columns'
      end

      @filename_columns = headers.select { |header| @filename_columns.include?(header) }
      raise ValidationError, 'Manifest must contain at least one subject row' if table.empty?

      seen = {}
      table.each_with_index.map do |values, index|
        number = index + 2
        raise ValidationError,
              "CSV row #{number}: expected #{headers.size} columns, got #{values.size}" unless values.size == headers.size

        metadata = headers.zip(values.map { |value| value.to_s.strip }).to_h
        filenames = @filename_columns.map { |column| metadata.fetch(column) }.uniq
        filenames.each do |filename|
          if filename.empty? || %w[. ..].include?(filename) || filename.match?(%r{[/\\\x00-\x1f\x7f]})
            raise ValidationError, "CSV row #{number}: filename must be a basename without a folder path"
          end
        end
        if seen.key?(filenames) && seen[filenames] != metadata
          raise ValidationError, "CSV row #{number}: conflicting metadata for #{filenames.join(', ')}"
        end

        seen[filenames] = metadata
        { 'row' => number, 'filename' => filenames.first, 'filenames' => filenames, 'metadata' => metadata }
      end
    rescue CSV::MalformedCSVError => e
      raise ValidationError, "Invalid CSV: #{e.message}"
    end
  end
end
