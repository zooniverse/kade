# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CandidatePool::ProcessResults do
  let(:context) do
    Context.create!(project_id: 1, workflow_id: 2, active_subject_set_id: 3, prediction_source: 'azure_catalogue')
  end
  let!(:high) { uploaded_subject('high.jpg') }
  let!(:low) { uploaded_subject('low.jpg') }
  let(:manifest) do
    [high, low].map do |subject|
      ["https://images.example.com/#{subject.blob_storage_location}", {
        project_id: 1, subject_id: subject.id.to_s, mime_type: subject.upload_content_type, metadata: subject.metadata
      }.to_json]
    end
  end
  let(:job) do
    PredictionJob.create!(context: context, manifest_url: 'https://example.com/manifest.json',
                          results_url: 'https://example.com/results.json', state: 'completed',
                          subject_set_id: 3, probability_threshold: 0.8, randomisation_factor: 0)
  end
  let(:data) { { high.id.to_s => { '0' => [0.9] }, low.id.to_s => { '0' => [0.2] } } }
  let(:api) { double('Panoptes transport', delete: nil) }
  let(:client) { instance_double(Panoptes::Client, panoptes: api) }
  let(:current_ids) { %w[202 999] }
  let(:service) { described_class.new(job) }

  def uploaded_subject(filename)
    context.subjects.create!(blob_storage_location: "training/catalogues/test/galaxy_zoo/cosmic_dawn/#{filename}",
                             metadata: { '!filename' => filename }, upload_content_type: 'image/jpeg')
  end

  before do
    allow(Panoptes::Api).to receive(:client).and_return(client)
    stub_request(:get, job.manifest_url).to_return { { body: manifest.to_json } }
    stub_request(:get, job.results_url).to_return { { body: { data: data }.to_json } }
    allow(client).to receive(:subject_set).with(3).and_return('links' => { 'project' => '1' })
    allow(client).to receive(:subjects).with(subject_set_id: 3) { current_ids.map { |id| { 'id' => id } } }
    allow(client).to receive(:add_subjects_to_subject_set)
    allow(CandidatePool::RegisterSubject).to receive(:new) do |subject, _url|
      double(run: subject.update!(zooniverse_subject_id: 1000 + subject.id, panoptes_upload_completed_at: Time.current))
    end
  end

  it 'registers selected existing Subjects, adds them, and keeps all current active members' do
    expect { service.run }.not_to(change(Subject, :count))
    expect(CandidatePool::RegisterSubject).to have_received(:new).with(high, manifest.first.first).once
    expect(CandidatePool::RegisterSubject).not_to have_received(:new).with(low, anything)
    expect(client).to have_received(:add_subjects_to_subject_set).with(3, [(1000 + high.id).to_s])
    expect(api).not_to have_received(:delete)
    expect(low.reload.zooniverse_subject_id).to be_nil
    expect(job.reload.applied_at).to be_present
  end

  it 'does not register or remove anyone when no Subjects meet the threshold' do
    data[high.id.to_s]['0'] = [0.2]
    service.run
    expect(CandidatePool::RegisterSubject).not_to have_received(:new)
    expect(client).not_to have_received(:add_subjects_to_subject_set)
    expect(api).not_to have_received(:delete)
  end

  it 'does not add a selected Subject that is already an active member' do
    current_ids << (1000 + high.id).to_s
    service.run
    expect(client).not_to have_received(:add_subjects_to_subject_set)
  end

  it 'selects a score equal to the threshold and uses sample 0 only' do
    data[high.id.to_s] = { '0' => [0.8], '1' => [0.1] }
    data[low.id.to_s]['1'] = [0.99]
    service.run
    expect(CandidatePool::RegisterSubject).to have_received(:new).with(high, manifest.first.first)
    expect(CandidatePool::RegisterSubject).not_to have_received(:new).with(low, anything)
  end

  it 'recomputes the same exact random sample after failure without saving a selection' do
    manifest
    3.times do |index|
      subject = uploaded_subject("extra-#{index}.jpg")
      manifest << ["https://images.example.com/#{subject.blob_storage_location}", {
        project_id: 1, subject_id: subject.id.to_s, mime_type: 'image/jpeg', metadata: subject.metadata
      }.to_json]
      data[subject.id.to_s] = { '0' => [0.1] }
    end
    job.update!(randomisation_factor: 1)
    chosen = []
    allow(CandidatePool::RegisterSubject).to receive(:new) do |subject, _url|
      chosen << subject.id
      double(run: subject.update!(zooniverse_subject_id: 1000 + subject.id, panoptes_upload_completed_at: Time.current))
    end
    allow(client).to receive(:add_subjects_to_subject_set).and_raise(StandardError, 'membership failed')
    expect { service.run }.to raise_error('membership failed')
    first_attempt = chosen.dup
    expect(first_attempt.size).to eq(2) # One above threshold, exactly one random Subject below it.
    expect(first_attempt).to include(high.id)
    expect(job.reload.applied_at).to be_nil
    chosen.clear
    allow(client).to receive(:add_subjects_to_subject_set)
    described_class.new(job).run
    expect(chosen).to eq(first_attempt)
    expect(job.reload.applied_at).to be_present
  end

  it 'uploads and adds selected Subjects in batches of at most ten' do
    manifest
    11.times do |index|
      subject = uploaded_subject("selected-#{index}.jpg")
      manifest << ["https://images.example.com/#{subject.blob_storage_location}", {
        project_id: 1, subject_id: subject.id.to_s, mime_type: 'image/jpeg', metadata: subject.metadata
      }.to_json]
      data[subject.id.to_s] = { '0' => [0.9] }
    end
    batches = []
    allow(client).to receive(:add_subjects_to_subject_set) { |_set, ids| batches << ids }
    service.run
    expect(batches.map(&:size)).to eq([10, 2])
    expect(batches.flatten.uniq.size).to eq(12)
    expect(job.reload.applied_at).to be_present
  end

  it 'skips an already applied job before downloading its files or calling Panoptes' do
    job.update!(applied_at: Time.current)
    service.run
    expect(client).not_to have_received(:subject_set)
    expect(WebMock).not_to have_requested(:get, job.manifest_url)
  end

  it 'rejects missing, extra, or malformed results before registration' do
    [data.except(low.id.to_s), data.merge('unexpected' => { '0' => [0.9] }), []].each do |results|
      stub_request(:get, job.results_url).to_return(body: { data: results }.to_json)
      expect { described_class.new(job).run }.to raise_error(ArgumentError, /every manifest Subject/)
    end
    expect(CandidatePool::RegisterSubject).not_to have_received(:new)
  end

  it 'rejects missing or invalid scores' do
    [{}, { '0' => [] }, nil, { '0' => [-0.1] }, { '0' => [1.1] }, { '0' => ['bad'] }].each do |result|
      data[high.id.to_s] = result
      expect { service.run }.to raise_error(ArgumentError)
    end
    expect(CandidatePool::RegisterSubject).not_to have_received(:new)
  end

  it 'rejects empty manifests and duplicate identities' do
    [[], [manifest.first, manifest.first]].each do |rows|
      stub_request(:get, job.manifest_url).to_return(body: rows.to_json)
      expect { described_class.new(job).run }.to raise_error(ArgumentError)
    end
    expect(CandidatePool::RegisterSubject).not_to have_received(:new)
  end

  it 'rejects a manifest from another project' do
    manifest.first[1] = JSON.parse(manifest.first.last).merge('project_id' => 99).to_json
    expect { service.run }.to raise_error(ArgumentError, /prediction project/)
    expect(client).not_to have_received(:subject_set)
  end

  it 'rejects Subjects from another context before any registration' do
    other = Context.create!(project_id: 2, workflow_id: 3, active_subject_set_id: 4, prediction_source: 'azure_catalogue')
    low.update!(context: other)
    expect { service.run }.to raise_error(ArgumentError, /belong to the prediction context/)
    expect(CandidatePool::RegisterSubject).not_to have_received(:new)
  end

  it 'does not reject harmless metadata changes after prediction export' do
    manifest
    high.update!(metadata: { 'description' => 'updated' })
    service.run
    expect(CandidatePool::RegisterSubject).to have_received(:new).with(high, manifest.first.first)
    expect(job.reload.applied_at).to be_present
  end

  it 'rejects an active set in another project before registration' do
    allow(client).to receive(:subject_set).and_return('links' => { 'project' => '99' })
    expect { service.run }.to raise_error(ArgumentError, /prediction project/)
    expect(CandidatePool::RegisterSubject).not_to have_received(:new)
  end

  it 'does not activate a Subject with an existing Panoptes ID and an incomplete upload' do
    high.update!(zooniverse_subject_id: 101)
    allow(CandidatePool::RegisterSubject).to receive(:new).and_return(double(run: nil))
    expect { service.run }.to raise_error(CandidatePool::RegisterSubject::UploadFailed, /media upload is incomplete/)
    expect(client).not_to have_received(:add_subjects_to_subject_set)
    expect(job.reload.applied_at).to be_nil
  end

  it 'does not mark the job applied or add memberships if media registration fails' do
    allow(CandidatePool::RegisterSubject).to receive(:new).and_raise(CandidatePool::RegisterSubject::UploadFailed, 'upload failed')
    expect { service.run }.to raise_error(CandidatePool::RegisterSubject::UploadFailed)
    expect(job.reload.applied_at).to be_nil
    expect(client).not_to have_received(:add_subjects_to_subject_set)
  end
end
