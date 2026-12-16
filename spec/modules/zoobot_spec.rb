# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Zoobot do
  describe '.label_column_headers' do
    it 'returns the correct list' do
      expected_column_headers = %w[id_str file_loc] | LabelExtractors::GalaxyZoo::CosmicDawn.question_answers_schema
      expect(described_class.label_column_headers('GalaxyZoo','CosmicDawn')).to eq(expected_column_headers)
    end
  end
end

module Zoobot
  RSpec.describe Storage do
    let(:image_url) do
      'https://panoptes-uploads.zooniverse.org/subject_location/2f2490b4-65c1-4dca-ba25-c44128aa7a39.jpeg'
    end

    describe '.training_image_path' do
      let(:expected_path) { 'catalogues/test/images/2f2490b4-65c1-4dca-ba25-c44128aa7a39.jpeg' }

      it 'converts the url to a training container path' do
        extracted_path = described_class.training_image_path(image_url)
        expect(extracted_path).to eq(expected_path)
      end
    end

    describe '.container_image_path' do
      let(:expected_path) { '/test/2f2490b4-65c1-4dca-ba25-c44128aa7a39.jpeg' }

      it 'converts the url to a training container path' do
        extracted_path = described_class.container_image_path(image_url)
        expect(extracted_path).to eq(expected_path)
      end

      it 'allows the env var to inject a prefix into the training container path' do
        prefix = '/compute_dir/training_storage/training_images'
        allow(ENV).to receive(:fetch).with('TRAINING_PATH_PREFIX', "/#{Rails.env}").and_return(prefix)
        extracted_path = described_class.container_image_path(image_url)
        expect(extracted_path).to eq("#{prefix}/2f2490b4-65c1-4dca-ba25-c44128aa7a39.jpeg")
      end
    end

    describe '.container_blob_path' do
      let(:blob_path) { 'training/catalogues/development/galaxy_zoo/rubin_dp_1/cat.jpg' }

      it 'keeps the stored container, environment and folders in the Batch mount path' do
        expect(described_class.container_blob_path(blob_path)).to eq("/mnt/batch/tasks/fsmounts/#{blob_path}")
      end

      it 'supports a different Batch mount root' do
        allow(ENV).to receive(:fetch).with('AZ_BATCH_NODE_MOUNTS_DIR', '/mnt/batch/tasks/fsmounts').and_return('/other/mounts')
        expect(described_class.container_blob_path(blob_path)).to eq("/other/mounts/#{blob_path}")
      end
    end

    describe '.path_key' do
      let(:exported_workflow_id) { 4 }
      let(:expected_path_key) { "/training/catalogues/test/workflow-#{exported_workflow_id}" }

      it 'converts the url to a training container path' do
        extracted_path_key = described_class.path_key(exported_workflow_id)
        expect(extracted_path_key).to eq(expected_path_key)
      end
    end
  end
end
