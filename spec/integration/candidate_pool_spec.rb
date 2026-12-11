# frozen_string_literal: true

require 'rails_helper'
require 'bajor/client'
require 'panoptes/api'

RSpec.describe 'Predictions from uploaded Subjects' do
  let(:context) do
    Context.create!(project_id: 1, workflow_id: 2, active_subject_set_id: 3, pool_subject_set_id: 4,
                    prediction_source: 'azure_catalogue', module_name: 'galaxy_zoo', extractor_name: 'cosmic_dawn',
                    metadata: {
                      selection: { probability_threshold: 0.7, randomisation_factor: 0 },
                      batch: { prediction_script_path: 'predict_catalog_with_model.py',
                               pretrained_checkpoint_url: 'https://example.com/models/poc.ckpt' }
                    })
  end
  let!(:subject_record) do
    context.subjects.create!(blob_storage_location: [
                               { 'location' => 'training/catalogues/test/galaxy_zoo/cosmic_dawn/a.jpg',
                                 'content_type' => 'image/jpeg' },
                               { 'location' => 'uploads/test/galaxy_zoo/cosmic_dawn/b.png',
                                 'content_type' => 'image/png' }
                             ],
                             metadata: { '!filename' => 'a.jpg' })
  end
  let(:uploaded_rows) { [] }

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('AZURE_STORAGE_ACCOUNT_NAME').and_return('pocstorage')
    allow(ENV).to receive(:[]).with('AZURE_STORAGE_ACCESS_KEY').and_return(Base64.strict_encode64('test-key'))
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with('AZURE_STORAGE_ACCOUNT_NAME').and_return('pocstorage')
    allow(ENV).to receive(:fetch).with('AZURE_STORAGE_ACCESS_KEY').and_return(Base64.strict_encode64('test-key'))
    allow(ActiveStorage::Blob).to receive(:create_and_upload!) do |**attributes|
      uploaded_rows.replace(JSON.parse(attributes.fetch(:io).read))
      ActiveStorage::Blob.new(key: attributes.fetch(:key))
    end
    allow(PredictionJobSubmissionJob).to receive(:perform_async).and_return('queued')
    allow(PredictionJobMonitorJob).to receive(:perform_in).and_return('monitor-queued')
    allow(ProcessPredictionResultsJob).to receive(:perform_async).and_return('results-queued')
    allow(CandidatePool::ProcessResults).to receive(:new).and_call_original
    allow(Panoptes::Api).to receive(:client).and_call_original
  end

  it 'predicts imported Subjects, uploads selected media, and adds existing Subjects to Panoptes' do
    expect { PredictionManifestExportJob.new.perform(context.id) }.not_to(change(Subject, :count))
    job = PredictionJob.order(:id).last
    expect(uploaded_rows.sole.first).to eq("https://pocstorage.blob.core.windows.net/#{subject_record.blob_storage_location.first.fetch('location')}")
    expect(JSON.parse(uploaded_rows.sole.last)).to include('subject_id' => subject_record.id.to_s)
    expect(job.context_id).to eq(context.id)
    expect(job).to have_attributes(subject_set_id: 3, probability_threshold: 0.7, randomisation_factor: 0)
    context.update!(metadata: context.metadata.merge('selection' => { 'probability_threshold' => 0.9,
                                                                      'randomisation_factor' => 0.5 }))
    expect(job.reload).to have_attributes(probability_threshold: 0.7, randomisation_factor: 0)

    submission = stub_request(:post, "#{Bajor::Client.base_uri}/prediction/jobs/").with do |request|
      payload = JSON.parse(request.body)
      payload.fetch('manifest_url') == job.manifest_url && payload.fetch('opts') == {
        'workflow_name' => 'cosmic_dawn', 'prediction_script_path' => 'predict_catalog_with_model.py',
        'pretrained_checkpoint_url' => 'https://example.com/models/poc.ckpt'
      }
    end.to_return(status: 201, headers: { 'Content-Type' => 'application/json' }, body: { id: 'uploaded-subject-poc' }.to_json)
    PredictionJobSubmissionJob.new.perform(job.id)
    expect(job.reload.state).to eq('submitted')
    status = {
      tasks: [{ execution_info: { result: 'success' } }],
      common_environment_settings: [{ name: 'PREDICTIONS_JOB_RESULTS_DIR', value: 'jobs/uploaded-subject-poc/results' }]
    }
    stub_request(:get, "#{Bajor::Client.base_uri}/prediction/job/uploaded-subject-poc")
      .to_return(headers: { 'Content-Type' => 'application/json' }, body: status.to_json)
    PredictionJobMonitorJob.new.perform(job.id)
    expect(job.reload.state).to eq('completed')
    expect(job.results_url).to end_with('/jobs/uploaded-subject-poc/results/predictions.json')
    expect(ProcessPredictionResultsJob).to have_received(:perform_async).with(job.id)

    panoptes = Panoptes::Client.new(env: :test)
    allow(Panoptes::Api).to receive(:client).and_return(panoptes)
    base = 'https://panoptes-staging.zooniverse.org/api'
    headers = { 'Content-Type' => 'application/json' }
    upload_url = 'https://panoptesuploadsstaging.blob.core.windows.net/public/subject_location/cat.jpeg?sig=secret'
    second_upload_url = 'https://panoptesuploadsstaging.blob.core.windows.net/public/subject_location/back.png?sig=secret'
    locations = [{ 'image/jpeg' => 'https://panoptes-uploads-staging.zooniverse.org/subject_location/cat.jpeg' },
                 { 'image/png' => 'https://panoptes-uploads-staging.zooniverse.org/subject_location/back.png' }]
    stub_request(:get, job.manifest_url).to_return(body: uploaded_rows.to_json)
    stub_request(:get,
                 job.results_url).to_return(body: { data: { subject_record.id.to_s => { '0' => [0.9] } } }.to_json)
    stub_request(:get, uploaded_rows.sole.first).to_return(body: 'jpeg')
    stub_request(:get,
                 'https://pocstorage.blob.core.windows.net/uploads/test/galaxy_zoo/cosmic_dawn/b.png').to_return(body: 'png')
    stub_request(:get, "#{base}/subject_sets/3").to_return(headers: headers,
                                                           body: { subject_sets: [{
                                                             id: '3', links: { project: '1' }
                                                           }] }.to_json)
    stub_request(:get, "#{base}/subject_sets/4").to_return(headers: headers,
                                                           body: { subject_sets: [{
                                                             id: '4', links: { project: '1' }
                                                           }] }.to_json)
    stub_request(:get, "#{base}/subjects").with(query: { subject_set_id: 3 })
                                          .to_return(headers: headers, body: { subjects: [{ id: '999' }],
                                                                               meta: { subjects: { next_href: nil } } }.to_json)
    registration = stub_request(:post, "#{base}/subjects").with do |request|
      payload = JSON.parse(request.body).fetch('subjects')
      payload.fetch('locations') == %w[image/jpeg
                                       image/png] && payload.fetch('metadata').fetch('#kade_subject_id') == subject_record.id.to_s
    end.to_return(headers: headers, body: { subjects: [{ id: '101',
                                                         locations: [{ 'image/jpeg' => upload_url },
                                                                     { 'image/png' => second_upload_url }] }] }.to_json)
    transfer = stub_request(:put, upload_url).with(body: 'jpeg',
                                                   headers: {
                                                     'x-ms-blob-type' => 'BlockBlob', 'Content-Type' => 'image/jpeg'
                                                   }).to_return(status: 201)
    second_transfer = stub_request(:put, second_upload_url).with(body: 'png',
                                                                 headers: { 'Content-Type' => 'image/png' }).to_return(status: 201)
    stub_request(:get, "#{base}/subjects/101").to_return(headers: headers,
                                                         body: { subjects: [{
                                                           id: '101', locations: locations
                                                         }] }.to_json)
    membership = stub_request(:post, "#{base}/subject_sets/3/links/subjects")
                 .with(body: { subjects: ['101'] }.to_json).to_return(headers: headers, body: '{}')

    pool_membership = stub_request(:post, "#{base}/subject_sets/4/links/subjects")
                      .with(body: { subjects: ['101'] }.to_json).to_return(headers: headers, body: '{}')

    expect { ProcessPredictionResultsJob.new.perform(job.id) }.not_to(change(Subject, :count))
    expect(subject_record.reload.zooniverse_subject_id).to eq(101)
    expect(subject_record.locations).to eq(locations)
    expect(subject_record.panoptes_upload_completed_at).to be_present
    expect(job.reload.applied_at).to be_present
    expect(registration).to have_been_requested.once
    expect(transfer).to have_been_requested.once
    expect(second_transfer).to have_been_requested.once
    expect(membership).to have_been_requested.once
    expect(pool_membership).to have_been_requested.once
    expect(WebMock).not_to have_requested(:delete, /subject_sets/)

    # A subsequent export sees no unregistered Subjects, and a duplicate result delivery is harmless.
    expect { CandidatePool::ExportManifest.new(context).run }.to raise_error(ArgumentError, /No unregistered imported/)
    ProcessPredictionResultsJob.new.perform(job.id)
    expect(registration).to have_been_requested.once
    expect(transfer).to have_been_requested.once
    expect(second_transfer).to have_been_requested.once
    expect(submission).to have_been_requested.once
    expect(pool_membership).to have_been_requested.once
  end

  it 'does not create or submit a prediction job when no eligible uploads remain' do
    subject_record.update!(zooniverse_subject_id: 123)
    expect do
      expect {
        PredictionManifestExportJob.new.perform(context.id)
      }.to raise_error(ArgumentError, /No unregistered imported/)
    end.not_to change(PredictionJob, :count)
    expect(ActiveStorage::Blob).not_to have_received(:create_and_upload!)
    expect(PredictionJobSubmissionJob).not_to have_received(:perform_async)
  end
end
