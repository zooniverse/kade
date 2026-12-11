# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CandidatePool::ExportManifest do
  let(:context) do
    Context.create!(project_id: 1, workflow_id: 2, active_subject_set_id: 3,
                    prediction_source: 'azure_catalogue', metadata: {
                      selection: { probability_threshold: 0.6 }
                    })
  end
  let!(:uploaded_subject) do
    context.subjects.create!(blob_storage_location: [{ 'location' => 'training/catalogues/test/galaxy_zoo/cosmic_dawn/a.jpg', 'content_type' => 'image/jpeg' }],
                             metadata: { '!filename' => 'a.jpg', '#id' => '001' })
  end
  let(:uploaded) { [] }
  let(:storage) { instance_double(SubjectUploads::BlobStorage) }

  before do
    allow(SubjectUploads::BlobStorage).to receive(:new).and_return(storage)
    allow(storage).to receive(:public_url) { |path| "https://pocstorage.blob.core.windows.net/#{path}" }
    allow(ActiveStorage::Blob).to receive(:create_and_upload!) do |**attributes|
      uploaded << JSON.parse(attributes.fetch(:io).read)
      ActiveStorage::Blob.new(key: attributes.fetch(:key))
    end
  end

  it 'exports saved metadata and local Subject IDs without creating records' do
    service = nil
    expect { service = described_class.new(context).run }.not_to(change(Subject, :count))
    url, metadata_json = uploaded.sole.sole
    expect(url).to eq("https://pocstorage.blob.core.windows.net/#{uploaded_subject.blob_storage_location.first.fetch('location')}")
    expect(JSON.parse(metadata_json)).to eq(
      'project_id' => 1, 'subject_id' => uploaded_subject.id.to_s,
      'mime_type' => 'image/jpeg', 'metadata' => { '!filename' => 'a.jpg', '#id' => '001' }
    )
    expect(service.manifest_url).to start_with('https://pocstorage.blob.core.windows.net/predictions/catalogues/test/candidates-')
    expect(uploaded_subject.reload.zooniverse_subject_id).to be_nil
    expect(ActiveStorage::Blob).to have_received(:create_and_upload!).with(hash_including(service_name: 'test-predictions'))
  end

  it 'keeps one prediction row using the first image of a multi-image Subject' do
    uploaded_subject.update!(blob_storage_location: uploaded_subject.blob_storage_location + [{
      'location' => 'uploads/test/back.png', 'content_type' => 'image/png'
    }])
    described_class.new(context).run
    expect(uploaded.sole.size).to eq(1)
    expect(uploaded.sole.sole.first).to eq("https://pocstorage.blob.core.windows.net/#{uploaded_subject.blob_storage_location.first.fetch('location')}")
    expect(JSON.parse(uploaded.sole.sole.last).fetch('subject_id')).to eq(uploaded_subject.id.to_s)
  end

  it 'includes only unregistered imported Subjects from this context' do
    attributes = uploaded_subject.attributes.except('id', 'created_at', 'updated_at')
    context.subjects.create!(attributes.merge('zooniverse_subject_id' => 123))
    other = Context.create!(project_id: 2, workflow_id: 3, active_subject_set_id: 4,
                            prediction_source: 'azure_catalogue')
    other.subjects.create!(attributes.merge('context_id' => other.id))
    described_class.new(context).run
    expect(uploaded.sole.map { |row| JSON.parse(row.last).fetch('subject_id') }).to eq([uploaded_subject.id.to_s])
  end

  it 'rejects a context with no eligible uploads before creating a manifest blob' do
    uploaded_subject.update!(zooniverse_subject_id: 123)
    expect { described_class.new(context).run }.to raise_error(ArgumentError, /No unregistered imported/)
    expect(ActiveStorage::Blob).not_to have_received(:create_and_upload!)
    expect(SubjectUploads::BlobStorage).not_to have_received(:new)
  end

  it 'requires the Azure catalogue source' do
    context.update!(prediction_source: 'panoptes_subject_set', pool_subject_set_id: 4)
    expect { described_class.new(context).run }.to raise_error(ArgumentError, /azure_catalogue/)
    expect(ActiveStorage::Blob).not_to have_received(:create_and_upload!)
  end

  it 'propagates upload failures without reporting a manifest URL' do
    allow(ActiveStorage::Blob).to receive(:create_and_upload!).and_raise(StandardError, 'Azure unavailable')
    service = described_class.new(context)
    expect { service.run }.to raise_error(StandardError, 'Azure unavailable')
    expect(service.manifest_url).to be_nil
  end
end
