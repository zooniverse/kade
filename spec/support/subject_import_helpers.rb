module SubjectImportHelpers
  def with_manifest(csv = "Image,#id\ncat.jpg,001\n")
    Tempfile.create(['subjects', '.csv']) do |file|
      file.write(csv)
      file.rewind
      yield Rack::Test::UploadedFile.new(file.path, 'text/csv')
    end
  end

  def create_import(context, csv: "Image,#id\ncat.jpg,001\n", column: 'Image')
    with_manifest(csv) { |file| SubjectImport.submit!(context: context, file: file, filename_columns: column) }
  end
end

RSpec.configure { |config| config.include SubjectImportHelpers }
