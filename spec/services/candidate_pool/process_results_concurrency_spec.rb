# frozen_string_literal: true

require 'rails_helper'
require 'timeout'

RSpec.describe 'Uploaded Subject prediction workers' do
  self.use_transactional_tests = false

  let(:context_record) do
    Context.create!(project_id: 99_001, workflow_id: 99_001, active_subject_set_id: 3, pool_subject_set_id: 4,
                    prediction_source: 'azure_catalogue')
  end
  let!(:subject_record) do
    context_record.subjects.create!(
      blob_storage_location: [{ 'location' => 'training/images/a.jpg', 'content_type' => 'image/jpeg' }], metadata: {}
    )
  end
  let(:job) do
    PredictionJob.create!(context: context_record, state: 'completed', subject_set_id: 3,
                          manifest_url: 'https://example.com/manifest.json', results_url: 'https://example.com/results.json', probability_threshold: 0.8, randomisation_factor: 0)
  end
  let(:api) { double('Panoptes transport', delete: nil) }
  let(:client) { instance_double(Panoptes::Client, panoptes: api) }
  let(:source_url) { 'https://images.example.com/training/images/a.jpg' }
  let(:upload_url) { 'https://panoptesuploads.blob.core.windows.net/public/subject_location/a.jpeg?sig=secret' }
  let(:locations) { [{ 'image/jpeg' => 'https://panoptes-uploads.zooniverse.org/subject_location/a.jpeg' }] }

  before do
    allow(Panoptes::Api).to receive(:client).and_return(client)
    @threads = []
    @release = Queue.new
    job
    manifest = [[source_url, {
      project_id: context_record.project_id, subject_id: subject_record.id.to_s, mime_type: 'image/jpeg', metadata: {}
    }.to_json]]
    stub_request(:get, job.manifest_url).to_return(body: manifest.to_json)
    stub_request(:get,
                 job.results_url).to_return(body: { data: { subject_record.id.to_s => { '0' => [0.9] } } }.to_json)
    stub_request(:get, source_url).to_return(body: 'jpeg')
    stub_request(:put, upload_url).to_return(status: 201)
    allow(api).to receive(:post).and_return('subjects' => [{ 'id' => '101',
                                                             'locations' => [{ 'image/jpeg' => upload_url }] }])
    allow(client).to receive(:subject).with(101).and_return('locations' => locations)
    allow(client).to receive(:subject_set).and_return('links' => { 'project' => context_record.project_id.to_s })
    allow(client).to receive(:subjects).and_return([])
    allow(client).to receive(:add_subjects_to_subject_set)
  end

  after do
    4.times { @release << true }
    @threads.each { |thread| thread.join(10); thread.kill.join if thread.alive? }
    PredictionJob.where(context_id: context_record.id).delete_all
    Subject.where(context_id: context_record.id).delete_all
    Context.where(id: context_record.id).delete_all
  end

  def start_worker(&block)
    ready = Queue.new
    thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        ready << connection.select_value('SELECT pg_backend_pid()')
        block.call
      end
    end
    @threads << thread
    [thread, Timeout.timeout(10) { ready.pop }]
  end

  def finish(thread)
    raise 'worker did not finish' unless thread.join(10)

    thread.value
  end

  def wait_for_lock_waiter(pid)
    Timeout.timeout(10) do
      loop do
        waiting = ActiveRecord::Base.connection.select_value(
          "SELECT EXISTS (SELECT 1 FROM pg_locks WHERE pid = #{Integer(pid)} AND locktype = 'advisory' AND NOT granted)"
        )
        break if waiting

        sleep 0.01
      end
    end
  end

  def block_reconciliation
    entered = Queue.new
    project_id = context_record.project_id.to_s
    allow(client).to receive(:subject_set).with(3) do
      entered << true
      Timeout.timeout(10) { @release.pop }
      { 'links' => { 'project' => project_id } }
    end
    entered
  end

  it 'atomically claims registration when workers hold stale copies of the same Subject' do
    copies = 2.times.map { Subject.find(subject_record.id) }
    entered, outcomes = Queue.new, Queue.new
    allow(api).to receive(:post) do
      entered << true
      Timeout.timeout(10) { @release.pop }
      { 'subjects' => [{ 'id' => '101', 'locations' => [{ 'image/jpeg' => upload_url }] }] }
    end
    workers = copies.map do |copy|
      start_worker do
        begin
          CandidatePool::RegisterSubject.new(copy, source_url).run
          outcomes << :registered
        rescue CandidatePool::RegisterSubject::UploadFailed => e
          outcomes << e.message
        end
      end.first
    end
    Timeout.timeout(10) { entered.pop }
    expect(subject_record.reload.panoptes_registration_started_at).to be_present
    expect(Timeout.timeout(10) { outcomes.pop }).to include('unresolved Panoptes registration')
    @release << true
    workers.each { |thread| finish(thread) }
    expect(subject_record.reload.zooniverse_subject_id).to eq(101)
    expect(subject_record.panoptes_upload_completed_at).to be_present
    expect(api).to have_received(:post).once
    expect(WebMock).to have_requested(:put, upload_url).once
  end

  it 'serializes duplicate deliveries and reloads applied_at after waiting' do
    entered = block_reconciliation
    first_copy, stale_copy = PredictionJob.find(job.id), PredictionJob.find(job.id)
    first, = start_worker { CandidatePool::ProcessResults.new(first_copy).run }
    Timeout.timeout(10) { entered.pop }
    second, pid = start_worker { CandidatePool::ProcessResults.new(stale_copy).run }
    wait_for_lock_waiter(pid)
    @release << true
    finish(first)
    finish(second)
    expect(job.reload.applied_at).to be_present
    expect(api).to have_received(:post).once
    expect(client).to have_received(:add_subjects_to_subject_set).with(3, ['101']).once
    expect(client).to have_received(:add_subjects_to_subject_set).with(4, ['101']).once
    expect(api).not_to have_received(:delete)
  end

  it 'allows an older run to add its selection after a newer run without deleting existing members' do
    older = PredictionJob.find(job.id)
    newer = job.dup
    newer.probability_threshold = 1
    newer.save!
    entered = block_reconciliation
    allow(client).to receive(:subjects).and_return([{ 'id' => '999' }])
    first, = start_worker { CandidatePool::ProcessResults.new(newer).run }
    Timeout.timeout(10) { entered.pop }
    second, pid = start_worker { CandidatePool::ProcessResults.new(older).run }
    wait_for_lock_waiter(pid)
    @release << true
    finish(first)
    @release << true
    finish(second)
    expect(newer.reload.applied_at).to be_present
    expect(older.reload.applied_at).to be_present
    expect(client).to have_received(:add_subjects_to_subject_set).with(3, ['101'])
    expect(client).to have_received(:add_subjects_to_subject_set).with(4, ['101']).once
    expect(api).not_to have_received(:delete)
  end

  it 'releases the lock on failure and reuses completed media on a membership retry' do
    allow(client).to receive(:add_subjects_to_subject_set).and_raise(StandardError, 'membership failed')
    first, = start_worker do
      begin
        CandidatePool::ProcessResults.new(PredictionJob.find(job.id)).run
      rescue StandardError => e
        e.message
      end
    end
    expect(finish(first)).to eq('membership failed')
    expect(subject_record.reload.zooniverse_subject_id).to eq(101)
    expect(subject_record.panoptes_upload_completed_at).to be_present
    expect(job.reload.applied_at).to be_nil
    allow(client).to receive(:add_subjects_to_subject_set)
    second, = start_worker { CandidatePool::ProcessResults.new(PredictionJob.find(job.id)).run }
    finish(second)
    expect(job.reload.applied_at).to be_present
    expect(api).to have_received(:post).once
    expect(WebMock).to have_requested(:put, upload_url).once
  end
end
