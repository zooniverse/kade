# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SubjectImport do
  fixtures :contexts
  let(:context) { contexts(:galaxy_zoo_cosmic_active_learning_project) }
  before { allow(SubjectImportJob).to receive(:perform_async).and_return('queued') }

  it 'keeps the original CSV, chosen column and target folder before enqueueing' do
    expect(SubjectUploads::ParseManifest).not_to receive(:new)
    record = create_import(context)
    expect(record).to have_attributes(status: 'queued', total_rows: 0, filename_columns: ['Image'],
                                      storage_prefix: 'uploads/test/galaxy_zoo/cosmic_dawn/')
    expect(record.manifest).to be_attached
    expect(record.manifest.blob.service_name).to eq('test')
    expect(SubjectImportJob).to have_received(:perform_async).with(record.id)
  end

  it 'uses the uploads storage service outside tests' do
    allow(Rails.env).to receive(:test?).and_return(false)
    allow(ActiveStorage::Blob).to receive(:create_and_upload!).and_wrap_original do |original, **attributes|
      expect(attributes.fetch(:service_name)).to eq('uploads')
      expect(attributes.fetch(:key)).to match(%r{\Acatalogues/test/imports/[^/]+\.csv\z})
      original.call(**attributes.merge(service_name: 'test'))
    end

    record = create_import(context)
    expect(record.manifest.download).to eq("Image,#id\ncat.jpg,001\n")
    service = Rails.application.config.active_storage.service_configurations.fetch('uploads')
    expect(service.fetch('service')).to eq('AzureStorage')
    expect(service.fetch('container')).to eq(ENV.fetch('AZURE_UPLOADS_STORAGE_CONTAINER', 'uploads'))
  ensure
    record.manifest.purge if record&.manifest&.attached?
  end

  it 'stores and parses a CSV larger than the former 20 MB limit' do
    metadata = 'x' * (21 * 1024 * 1024)
    record = create_import(context, csv: "Image,note\ncat.jpg,#{metadata}\n")

    expect(record).to be_persisted
    rows = SubjectUploads::ParseManifest.new(record.manifest.download, 'Image').run
    expect(rows.sole.fetch('metadata').fetch('note')).to eq(metadata)
  ensure
    record.manifest.purge if record&.manifest&.attached?
  end

  it 'retains an actionable failed import if queueing fails and allows retry' do
    allow(SubjectImportJob).to receive(:perform_async).and_raise(StandardError, 'Redis unavailable')
    record = create_import(context)
    expect(record.status).to eq('failed')
    expect(record.manifest).to be_attached
    expect(record.error).to include('Could not queue')
    allow(SubjectImportJob).to receive(:perform_async).and_return('queued')
    record.retry_import!
    expect(record.reload).to have_attributes(status: 'queued', error: nil)
  end

  it 'prevents deletion of a context with import history' do
    create_import(context)
    expect { context.destroy! }.to raise_error(ActiveRecord::DeleteRestrictionError)
  end
end
