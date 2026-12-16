# frozen_string_literal: true

require 'rails_helper'
require 'csv'

RSpec.describe 'Training export with existing Azure images' do
  fixtures :contexts

  let(:context) { contexts(:galaxy_zoo_cosmic_active_learning_project) }
  let(:blob_path) { 'uploads/development/galaxy_zoo/rubin_dp_1/cat.jpg' }
  let!(:blob_subject) do
    context.subjects.create!(zooniverse_subject_id: 101, blob_storage_location: [{ 'location' => blob_path, 'content_type' => 'image/jpeg' }], locations: [{ 'image/jpeg' =>
                               'https://panoptes-uploads-staging.zooniverse.org/subject_location/renamed.jpeg' }])
  end
  let!(:native_subject) do
    context.subjects.create!(zooniverse_subject_id: 102, locations: [{ 'image/jpeg' =>
                              'https://panoptes-uploads-staging.zooniverse.org/subject_location/native.jpeg' }])
  end
  let(:export) do
    TrainingDataExport.create!(workflow_id: context.workflow_id,
                               storage_path: TrainingDataExport.storage_path(context.workflow_id))
  end
  let(:storage) { instance_double(Azure::Storage::Blob::BlobService) }

  before do
    [blob_subject, native_subject].each do |subject|
      Reduction.create!(subject: subject, zooniverse_subject_id: subject.zooniverse_subject_id,
                        workflow_id: context.workflow_id, task_key: 'T0', unique_id: "reduction-#{subject.id}",
                        labels: { 'smooth-or-featured-cd_smooth' => 3 })
    end
    # An imported image without classification reductions must not become a training row.
    context.subjects.create!(blob_storage_location: [{
                               'location' => 'uploads/development/galaxy_zoo/rubin_dp_1/unlabelled.jpg', 'content_type' => 'image/jpeg'
                             }])
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with('TRAINING_PATH_PREFIX', '/test')
                                 .and_return('/mnt/batch/tasks/fsmounts/training/catalogues/test/images')
    allow(Azure::Storage::Blob::BlobService).to receive(:create).and_return(storage)
    allow(storage).to receive(:get_blob_properties).and_return(instance_double(Azure::Storage::Blob::Blob,
                                                                               properties: {}))
    allow(storage).to receive(:copy_blob_from_uri).and_return(['copy-id', 'success'])
  end

  after do
    export.file.purge if export.file.attached?
  end

  it 'copies only the Panoptes-only image and exports both labelled Subjects with their correct paths' do
    TrainingDataSyncerJob.new.perform(blob_subject.id)
    TrainingDataSyncerJob.new.perform(native_subject.id)
    Export::TrainingData.new(export).run

    expect(storage).to have_received(:copy_blob_from_uri).once.with(
      Zoobot::Storage.container_name, 'catalogues/test/images/native.jpeg',
      'https://panoptesuploadsstaging.blob.core.windows.net/public/subject_location/native.jpeg'
    )
    expect(Azure::Storage::Blob::BlobService).to have_received(:create).once
    expect(export.reload).to be_finished
    rows = CSV.parse(export.file.download, headers: true).index_by { |row| row['id_str'] }
    expect(rows.size).to eq(2)
    expect(rows.fetch("reduction-#{blob_subject.id}")['file_loc']).to eq("/mnt/batch/tasks/fsmounts/#{blob_path}")
    expect(rows.fetch("reduction-#{native_subject.id}")['file_loc']).to eq(
      '/mnt/batch/tasks/fsmounts/training/catalogues/test/images/native.jpeg'
    )
    expect(rows.values.map { |row| row['smooth-or-featured-cd_smooth'] }).to eq(%w[3 3])
  end
end
