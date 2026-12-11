# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CandidatePool::ProcessResults do
  let(:context) do
    Context.create!(project_id: 1, workflow_id: 2, active_subject_set_id: 3, pool_subject_set_id: 4,
                    prediction_source: 'azure_catalogue')
  end
  let!(:high) { uploaded_subject('high.jpg') }
  let!(:low) { uploaded_subject('low.jpg') }
  let(:manifest) do
    [high, low].map do |subject|
      ["https://images.example.com/#{subject.blob_storage_location.first.fetch('location')}", {
        project_id: 1, subject_id: subject.id.to_s, mime_type: subject.blob_storage_location.first.fetch('content_type'), metadata: subject.metadata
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
    context.subjects.create!(blob_storage_location: [{ 'location' => "training/catalogues/test/galaxy_zoo/cosmic_dawn/#{filename}", 'content_type' => 'image/jpeg' }],
                             metadata: { '!filename' => filename })
  end

  before do
    allow(Panoptes::Api).to receive(:client).and_return(client)
    stub_request(:get, job.manifest_url).to_return { { body: manifest.to_json } }
    stub_request(:get, job.results_url).to_return { { body: { data: data }.to_json } }
    allow(client).to receive(:subject_set).with(3).and_return('links' => { 'project' => '1' })
    allow(client).to receive(:subject_set).with(4).and_return('links' => { 'project' => '1' })
    allow(client).to receive(:subjects).with(subject_set_id: 3) { current_ids.map { |id| { 'id' => id } } }
    allow(client).to receive(:add_subjects_to_subject_set)
    allow(CandidatePool::RegisterSubject).to receive(:new) do |subject, _url|
      double(run: subject.zooniverse_subject_id ? nil : subject.update!(zooniverse_subject_id: 1000 + subject.id,
                                                                        panoptes_upload_completed_at: Time.current))
    end
  end

  it 'enrolls selected Subjects in the pool and adds them to the context active set' do
    job.update!(subject_set_id: 99) # Membership uses the context's sets.
    expect(client).to receive(:add_subjects_to_subject_set).with(4, [(1000 + high.id).to_s]).ordered
    expect(client).to receive(:add_subjects_to_subject_set).with(3, [(1000 + high.id).to_s]).ordered
    expect { service.run }.not_to(change(Subject, :count))
    expect(CandidatePool::RegisterSubject).to have_received(:new).with(high, manifest.first.first).once
    expect(CandidatePool::RegisterSubject).not_to have_received(:new).with(low, anything)
    expect(api).not_to have_received(:delete)
    expect(client).not_to have_received(:subjects).with(subject_set_id: 4)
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
    expect(client).to have_received(:add_subjects_to_subject_set).with(4, [(1000 + high.id).to_s])
    expect(client).not_to have_received(:add_subjects_to_subject_set).with(3, anything)
    expect(api).not_to have_received(:delete)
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
      manifest << ["https://images.example.com/#{subject.blob_storage_location.first.fetch('location')}", {
        project_id: 1, subject_id: subject.id.to_s, mime_type: 'image/jpeg', metadata: subject.metadata
      }.to_json]
      data[subject.id.to_s] = { '0' => [0.1] }
    end
    job.update!(randomisation_factor: 1)
    chosen = []
    allow(CandidatePool::RegisterSubject).to receive(:new) do |subject, _url|
      chosen << subject.id
      double(run: subject.zooniverse_subject_id ? nil : subject.update!(zooniverse_subject_id: 1000 + subject.id,
                                                                        panoptes_upload_completed_at: Time.current))
    end
    allow(client).to receive(:add_subjects_to_subject_set).and_raise(StandardError, 'membership failed')
    expect { service.run }.to raise_error('membership failed')
    expect(api).not_to have_received(:delete)
    first_attempt = chosen.dup
    expect(first_attempt.size).to eq(2) # One above threshold, exactly one random Subject below it.
    expect(first_attempt).to include(high.id)
    expect(job.reload.applied_at).to be_nil
    chosen.clear
    allow(client).to receive(:add_subjects_to_subject_set)
    described_class.new(job).run
    expect(chosen).to eq(first_attempt)
    expect(client).to have_received(:add_subjects_to_subject_set).with(4, first_attempt.map { |id|
                                                                            (1000 + id).to_s
                                                                          }).twice
    expect(api).not_to have_received(:delete)
    expect(job.reload.applied_at).to be_present
  end

  it 'uploads and adds selected Subjects in batches of at most ten' do
    manifest
    11.times do |index|
      subject = uploaded_subject("selected-#{index}.jpg")
      manifest << ["https://images.example.com/#{subject.blob_storage_location.first.fetch('location')}", {
        project_id: 1, subject_id: subject.id.to_s, mime_type: 'image/jpeg', metadata: subject.metadata
      }.to_json]
      data[subject.id.to_s] = { '0' => [0.9] }
    end
    batches = []
    allow(client).to receive(:add_subjects_to_subject_set).with(3, anything) { |_set, ids| batches << ids }
    service.run
    expect(batches).to all(satisfy { |ids| ids.size <= 10 })
    expect(batches.flatten.uniq.size).to eq(12)
    batches.each do |ids|
      expect(client).to have_received(:add_subjects_to_subject_set).with(4, ids).once
    end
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
    other = Context.create!(project_id: 2, workflow_id: 3, active_subject_set_id: 4,
                            prediction_source: 'azure_catalogue')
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
    allow(client).to receive(:subject_set).with(3).and_return('links' => { 'project' => '99' })
    expect { service.run }.to raise_error(ArgumentError, /prediction project/)
    expect(CandidatePool::RegisterSubject).not_to have_received(:new)
  end

  it 'removes below-threshold registered Subjects from active while keeping the pool and unrelated active members' do
    low.update!(zooniverse_subject_id: 202, panoptes_upload_completed_at: Time.current)
    service.run
    expect(api).to have_received(:delete).with('/subject_sets/3/links/subjects/202').once
    expect(api).not_to have_received(:delete).with(a_string_starting_with('/subject_sets/4/'))
    expect(CandidatePool::RegisterSubject).not_to have_received(:new).with(low, anything)
    expect(low.reload.zooniverse_subject_id).to eq(202)
    expect(job.reload.applied_at).to be_present
  end

  it 'keeps a below-threshold random sample active and in the pool' do
    low.update!(zooniverse_subject_id: 202, panoptes_upload_completed_at: Time.current)
    job.update!(randomisation_factor: 1)
    service.run
    expect(api).not_to have_received(:delete)
    expect(client).to have_received(:add_subjects_to_subject_set).with(4, array_including('202'))
    expect(client).not_to have_received(:add_subjects_to_subject_set).with(3, array_including('202'))
  end

  it 'removes all scored active Subjects when none are selected' do
    high.update!(zooniverse_subject_id: 201, panoptes_upload_completed_at: Time.current)
    low.update!(zooniverse_subject_id: 202, panoptes_upload_completed_at: Time.current)
    current_ids << '201'
    data[high.id.to_s]['0'] = [0.2]
    service.run
    expect(api).to have_received(:delete).with('/subject_sets/3/links/subjects/201,202').once
    expect(client).not_to have_received(:add_subjects_to_subject_set)
    expect(CandidatePool::RegisterSubject).not_to have_received(:new)
  end

  it 'retries pool additions while avoiding repeated active additions after an active removal failure' do
    low.update!(zooniverse_subject_id: 202, panoptes_upload_completed_at: Time.current)
    allow(client).to receive(:add_subjects_to_subject_set) do |set, ids|
      current_ids.concat(ids) if set == 3
    end
    allow(api).to receive(:delete).and_raise(StandardError, 'active removal failed')
    expect { service.run }.to raise_error('active removal failed')
    expect(job.reload.applied_at).to be_nil

    allow(api).to receive(:delete)
    described_class.new(job).run
    expect(client).to have_received(:add_subjects_to_subject_set).with(3, [(1000 + high.id).to_s]).once
    expect(client).to have_received(:add_subjects_to_subject_set).with(4, [(1000 + high.id).to_s]).twice
    expect(api).to have_received(:delete).with('/subject_sets/3/links/subjects/202').twice
    expect(job.reload.applied_at).to be_present
  end

  it 'rejects a pool set in another project before registration' do
    allow(client).to receive(:subject_set).with(4).and_return('links' => { 'project' => '99' })
    expect { service.run }.to raise_error(ArgumentError, /pool subject set/)
    expect(CandidatePool::RegisterSubject).not_to have_received(:new)
    expect(api).not_to have_received(:delete)
  end

  it 'requires distinct active and pool sets before calling Panoptes' do
    [nil, context.active_subject_set_id].each do |pool_id|
      context.update!(pool_subject_set_id: pool_id)
      expect { service.run }.to raise_error(ArgumentError, /distinct active and pool/)
    end
    expect(client).not_to have_received(:subject_set)
  end

  it 'does not activate a Subject with an existing Panoptes ID and an incomplete upload' do
    high.update!(zooniverse_subject_id: 101)
    allow(CandidatePool::RegisterSubject).to receive(:new).and_return(double(run: nil))
    expect { service.run }.to raise_error(CandidatePool::RegisterSubject::UploadFailed, /media upload is incomplete/)
    expect(client).not_to have_received(:add_subjects_to_subject_set)
    expect(job.reload.applied_at).to be_nil
  end

  it 'does not mark the job applied or add memberships if media registration fails' do
    allow(CandidatePool::RegisterSubject).to receive(:new).and_raise(CandidatePool::RegisterSubject::UploadFailed,
                                                                     'upload failed')
    expect { service.run }.to raise_error(CandidatePool::RegisterSubject::UploadFailed)
    expect(job.reload.applied_at).to be_nil
    expect(client).not_to have_received(:add_subjects_to_subject_set)
  end
end
