# frozen_string_literal: true

require 'rails_helper'
require 'timeout'

RSpec.describe 'Concurrent CSV imports' do
  self.use_transactional_tests = false

  before do
    @context = Context.create!(project_id: 99_101, workflow_id: 99_101, active_subject_set_id: 1,
                               module_name: 'galaxy_zoo', extractor_name: 'cosmic_dawn', prediction_source: 'azure_catalogue')
    @ready, @release = Queue.new, Queue.new
    @threads = []
    allow(SubjectImportJob).to receive(:perform_async).and_return('queued')
  end

  after do
    2.times { @release << true }
    @threads.each { |thread| thread.join(2); thread.kill.join if thread.alive? }
    @context.subject_imports.each { |record| record.manifest.purge; record.destroy! }
    Subject.where(context_id: @context.id).delete_all
    Context.where(id: @context.id).delete_all
  end

  it 'creates one Subject for the same blob from two imports' do
    @threads = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          @ready << true
          @release.pop
          row = { 'filename' => 'cat.jpg', 'filenames' => %w[cat.jpg back.png], 'metadata' => { 'Image' => 'cat.jpg' } }
          locations = %w[uploads/test/cat.jpg uploads/test/back.png]
          properties = [
            { content_length: 4, content_type: 'image/jpeg' },
            { content_length: 4, content_type: 'image/png' }
          ]
          SubjectUploads::Create.new(Context.find(@context.id), row, locations, properties).run.first.id
        end
      end
    end
    Timeout.timeout(10) { 2.times { @ready.pop } }
    2.times { @release << true }
    ids = @threads.map { |thread| Timeout.timeout(10) { thread.value } }
    expect(ids.uniq.size).to eq(1)
    expect(@context.subjects.count).to eq(1)
  end

  it 'allows only one worker to process the same import' do
    record = create_import(@context)
    storage = instance_double(SubjectUploads::BlobStorage)
    allow(storage).to receive(:find_images) do
      @ready << true
      @release.pop
      { 'cat.jpg' => { content_length: 4, content_type: 'image/jpeg' } }
    end
    allow(SubjectUploads::BlobStorage).to receive(:new).and_return(storage)
    @threads << Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        SubjectImportJob.new.perform(record.id)
      end
    end
    Timeout.timeout(10) { @ready.pop }
    expect { Timeout.timeout(5) { SubjectImportJob.new.perform(record.id) } }.not_to change(Subject, :count)
    @release << true
    Timeout.timeout(10) { @threads.first.value }
    expect(record.reload.status).to eq('completed')
    expect(@context.subjects.count).to eq(1)
    expect(record.counts).to eq('imported' => 1)
  end
end
