# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CandidatePool::RegisterSubject do
  let(:context) {
    Context.create!(project_id: 1, workflow_id: 2, active_subject_set_id: 3, prediction_source: 'azure_catalogue')
  }
  let!(:subject_record) do
    context.subjects.create!(blob_storage_location: [{ 'location' => 'training/catalogues/test/galaxy_zoo/cosmic_dawn/cat.jpg', 'content_type' => 'image/jpeg' }],
                             metadata: { 'Filename' => 'cat.jpg' })
  end
  let(:source_url) { 'https://images.example.com/cat.jpg' }
  let(:upload_url) { 'https://panoptesuploads.blob.core.windows.net/public/subject_location/cat.jpeg?sig=secret' }
  let(:locations) { [{ 'image/jpeg' => 'https://panoptes-uploads.zooniverse.org/subject_location/cat.jpeg' }] }
  let(:remote) { { 'id' => '101', 'locations' => [{ 'image/jpeg' => upload_url }] } }
  let(:api) { double('Panoptes transport') }
  let(:client) { instance_double(Panoptes::Client, panoptes: api) }
  let(:service) { described_class.new(subject_record, source_url) }

  before do
    allow(Panoptes::Api).to receive(:client).and_return(client)
    stub_request(:get, source_url).to_return(body: 'jpeg')
    stub_request(:put, upload_url).with(body: 'jpeg',
                                        headers: {
                                          'Content-Type' => 'image/jpeg', 'x-ms-blob-type' => 'BlockBlob'
                                        })
                                  .to_return(status: 201)
    allow(api).to receive(:post).and_return('subjects' => [remote])
    allow(client).to receive(:subject).with(101).and_return('id' => '101', 'locations' => locations)
  end

  it 'creates managed media, saves the ID before uploading, and stores permanent locations after success' do
    allow(api).to receive(:post) do |path, subjects:|
      expect(subject_record.reload.panoptes_registration_started_at).to be_present
      expect(path).to eq('/subjects')
      expect(subjects).to eq(external_id: "kade-subject-#{subject_record.id}", links: { project: 1 },
                             metadata: { 'Filename' => 'cat.jpg', '#kade_subject_id' => subject_record.id.to_s }, locations: ['image/jpeg'])
      { 'subjects' => [remote] }
    end
    stub_request(:put, upload_url).with(body: 'jpeg').to_return do
      expect(subject_record.reload.zooniverse_subject_id).to eq(101)
      expect(subject_record.panoptes_upload_completed_at).to be_nil
      { status: 201 }
    end
    expect { service.run }.not_to(change(Subject, :count))
    expect(subject_record.reload.locations).to eq(locations)
    expect(subject_record.panoptes_upload_completed_at).to be_present
    expect(subject_record.blob_storage_location.first.fetch('location')).to end_with('/cat.jpg')
  end

  it 'does nothing on a retry after a successful media upload' do
    service.run
    described_class.new(subject_record, source_url).run
    expect(api).to have_received(:post).once
    expect(WebMock).to have_requested(:get, source_url).once
    expect(WebMock).to have_requested(:put, upload_url).once
  end

  it 'skips a Subject with a Panoptes ID even when its media upload is incomplete' do
    subject_record.update!(zooniverse_subject_id: 101)
    service.run
    expect(Panoptes::Api).not_to have_received(:client)
    expect(WebMock).not_to have_requested(:get, source_url)
    expect(api).not_to have_received(:post)
    expect(subject_record.reload.panoptes_upload_completed_at).to be_nil
  end

  it 'keeps the ID after a failed transfer and does not retry the upload' do
    stub_request(:put, upload_url).to_return(status: 403)
    expect { service.run }.to raise_error(described_class::UploadFailed, /HTTP 403/)
    expect(subject_record.reload.zooniverse_subject_id).to eq(101)
    expect(subject_record.panoptes_upload_completed_at).to be_nil
    expect(subject_record.locations).to be_empty
    described_class.new(subject_record, source_url).run
    expect(api).to have_received(:post).once
    expect(WebMock).to have_requested(:get, source_url).once
    expect(WebMock).to have_requested(:put, upload_url).once
    expect(client).not_to have_received(:subject)
  end

  it 'blocks ambiguous creation retries rather than creating another remote subject' do
    allow(api).to receive(:post).and_raise(Timeout::Error)
    expect { service.run }.to raise_error(Timeout::Error)
    expect(subject_record.reload.panoptes_registration_started_at).to be_present
    expect(subject_record.zooniverse_subject_id).to be_nil
    expect {
      described_class.new(subject_record,
                          source_url).run
    }.to raise_error(described_class::UploadFailed, /unresolved Panoptes registration/)
    expect(api).to have_received(:post).once
  end

  it 'does not create a remote subject when downloading the source fails' do
    stub_request(:get, source_url).to_return(status: 404)
    expect { service.run }.to raise_error(RemoteFile::Reader::Failed)
    expect(subject_record.reload.panoptes_registration_started_at).to be_nil
    expect(api).not_to have_received(:post)
  end

  it 'streams binary image bytes with their actual request length' do
    bytes = "\xFF\xD8\xFF\xE0\x00JPEG\xFF\xD9".b
    stub_request(:get, source_url).to_return(body: bytes)
    transfer = stub_request(:put, upload_url).with(body: bytes,
                                                   headers: { 'Content-Length' => bytes.bytesize.to_s }).to_return(status: 201)
    service.run
    expect(transfer).to have_been_requested.once
    expect(subject_record.reload.panoptes_upload_completed_at).to be_present
  end

  it 'uploads every image in order with its own content type to one Panoptes Subject' do
    subject_record.update!(blob_storage_location: subject_record.blob_storage_location + [
      { 'location' => 'uploads/test/back.png', 'content_type' => 'image/png' },
      { 'location' => 'uploads/test/third.jpg', 'content_type' => 'image/jpeg' }
    ])
    storage = instance_double(SubjectUploads::BlobStorage)
    allow(SubjectUploads::BlobStorage).to receive(:new).and_return(storage)
    transfers = [['back.png', 'image/png', 'png'], ['third.jpg', 'image/jpeg', 'third jpeg']].map do |name, type, bytes|
      source = "https://images.example.com/#{name}"
      destination = "https://panoptesuploads.blob.core.windows.net/public/#{name}?sig=secret"
      allow(storage).to receive(:public_url).with("uploads/test/#{name}").and_return(source)
      stub_request(:get, source).to_return(body: bytes)
      remote['locations'] << { type => destination }
      locations << { type => "https://panoptes-uploads.zooniverse.org/#{name}" }
      stub_request(:put, destination).with(body: bytes, headers: { 'Content-Type' => type }).to_return(status: 201)
    end

    service.run

    expect(api).to have_received(:post).with(
      '/subjects', subjects: hash_including(locations: ['image/jpeg', 'image/png', 'image/jpeg'])
    ).once
    transfers.each { |transfer| expect(transfer).to have_been_requested.once }
    expect(subject_record.reload.locations).to eq(locations)
    expect(subject_record.panoptes_upload_completed_at).to be_present
  end

  it 'does not mark a multi-image upload complete if a later image fails' do
    subject_record.update!(blob_storage_location: subject_record.blob_storage_location + [{
      'location' => 'uploads/test/back.png', 'content_type' => 'image/png'
    }])
    storage = instance_double(SubjectUploads::BlobStorage, public_url: 'https://images.example.com/back.png')
    allow(SubjectUploads::BlobStorage).to receive(:new).and_return(storage)
    remote['locations'] << { 'image/png' => 'https://panoptesuploads.blob.core.windows.net/public/back.png' }
    stub_request(:get, 'https://images.example.com/back.png').to_return(status: 404)
    expect { service.run }.to raise_error(RemoteFile::Reader::Failed)
    expect(subject_record.reload.zooniverse_subject_id).to eq(101)
    expect(subject_record.panoptes_upload_completed_at).to be_nil
    expect(client).not_to have_received(:subject)
  end

  it 'rejects invalid media URLs instead of sending image bytes to an insecure endpoint' do
    remote['locations'] = [{ 'image/jpeg' => 'http://example.com/upload' }]
    expect { service.run }.to raise_error(described_class::UploadFailed, /invalid media URL/)
    expect(subject_record.reload.panoptes_upload_completed_at).to be_nil
  end
end
