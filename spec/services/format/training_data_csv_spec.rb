# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Format::TrainingDataCsv do
  describe '#run' do
    fixtures :contexts

    let(:workflow_id) { 4 }
    let(:formatter) { described_class.new(workflow_id, Zoobot.label_column_headers) }
    let(:subject_locations) do
      [
        { 'image/jpeg': 'https://panoptes-uploads.zooniverse.org/subject_location/2f2490b4-65c1-4dca-ba25-c44128aa7a39.jpeg' }
      ]
    end
    let(:reduction_subject) do
      Subject.create(zooniverse_subject_id: 1, context_id: 1, locations: subject_locations)
    end
    let(:reduction_attributes) do
      {
        subject_id: reduction_subject.id,
        zooniverse_subject_id: reduction_subject.zooniverse_subject_id,
        workflow_id: workflow_id,
        labels: {
          'smooth-or-featured-cd_smooth' => 3,
          'smooth-or-featured-cd_featured-or-disk' => 9,
          'smooth-or-featured-cd_problem' => 0
        },
        unique_id: '8000_231121_468',
        raw_payload: {},
        task_key: 'T0'
      }
    end
    let(:export_file) { formatter.run }

    before do
      Reduction.create(reduction_attributes)
    end

    it 'returns a temp file' do
      expect(formatter.run).to be_a(Tempfile)
    end

    it 'returns the csv data in the temp file' do
      rows = CSV.read(export_file.path, headers: true)
      expect(rows.headers).to eq(Zoobot.label_column_headers)
      expect(rows.size).to eq(1)
      expect(rows.first.fields.first(5)).to eq([
                                                 '8000_231121_468', '/test/2f2490b4-65c1-4dca-ba25-c44128aa7a39.jpeg', '3', '9', '0'
                                               ])
      expect(rows.first.fields.drop(5)).to all(eq('0'))
    end

    context 'with multiple reductions for one subject' do
      let(:another_task_reduction_attributes) do
        {
          subject_id: reduction_subject.id,
          zooniverse_subject_id: reduction_subject.zooniverse_subject_id,
          workflow_id: workflow_id,
          labels: {
            'how-rounded-cd_round' => 1,
            'how-rounded-cd_in-between' => 5,
            'how-rounded-cd_cigar-shaped' => 3
          },
          unique_id: '8000_231121_468',
          task_key: 'T1'
        }
      end

      before do
        Reduction.create(another_task_reduction_attributes)
      end

      it 'combines the reductions results into 1 row' do
        rows = CSV.read(export_file.path, headers: true)
        expect(rows.size).to eq(1)
        expect(rows.first.fields.first(8)).to eq([
                                                   '8000_231121_468', '/test/2f2490b4-65c1-4dca-ba25-c44128aa7a39.jpeg', '3', '9', '0', '1', '5', '3'
                                                 ])
        expect(rows.first.fields.drop(8)).to all(eq('0'))
      end
    end

    context 'with a multi image subject' do
      let(:subject_locations) do
        [
          { 'image/jpeg': 'https://panoptes-uploads.zooniverse.org/subject_location/2f2490b4-65c1-4dca-ba25-c44128aa7a39.jpeg' },
          { 'image/jpeg': 'https://panoptes-uploads.zooniverse.org/subject_location/fdccb1cf-0fc9-49b5-b054-62c83bccb9cd.jpeg' }
        ]
      end
      it 'exports one row using the first image' do
        rows = CSV.read(export_file.path, headers: true)
        expect(rows.size).to eq(1)
        expect(rows.first['file_loc']).to eq('/test/2f2490b4-65c1-4dca-ba25-c44128aa7a39.jpeg')
      end
    end

    context 'with an existing Azure blob location' do
      let(:blob_path) { 'training/catalogues/development/galaxy_zoo/rubin_dp_1/cat.jpg' }

      before do
        reduction_subject.update!(blob_storage_location: [{ 'location' => blob_path, 'content_type' => 'image/jpeg' }])
      end

      it 'uses the original blob path instead of the Panoptes media filename' do
        rows = CSV.read(export_file.path, headers: true)
        expect(rows.first['file_loc']).to eq("/mnt/batch/tasks/fsmounts/#{blob_path}")
        expect(rows.first['smooth-or-featured-cd_smooth']).to eq('3')
        expect(rows.first['smooth-or-featured-cd_featured-or-disk']).to eq('9')
      end

      it 'keeps the existing first-image training behavior for imported multi-image Subjects' do
        reduction_subject.update!(blob_storage_location: reduction_subject.blob_storage_location + [{
          'location' => 'uploads/test/back.png', 'content_type' => 'image/png'
        }])
        rows = CSV.read(export_file.path, headers: true)
        expect(rows.size).to eq(1)
        expect(rows.first['file_loc']).to eq("/mnt/batch/tasks/fsmounts/#{blob_path}")
      end

      it 'preserves different folders for images sharing the same filename' do
        other = Subject.create!(context_id: 1, zooniverse_subject_id: 2, locations: subject_locations,
                                blob_storage_location: [{ 'location' => 'training/catalogues/development/galaxy_zoo/other/cat.jpg', 'content_type' => 'image/jpeg' }])
        Reduction.create!(reduction_attributes.merge(subject_id: other.id, zooniverse_subject_id: 2,
                                                     unique_id: 'other-subject'))
        paths = CSV.read(export_file.path, headers: true).map { |row| row['file_loc'] }
        expect(paths).to contain_exactly("/mnt/batch/tasks/fsmounts/#{blob_path}",
                                         '/mnt/batch/tasks/fsmounts/training/catalogues/development/galaxy_zoo/other/cat.jpg')
      end

      context 'without Panoptes locations' do
        let(:subject_locations) { [] }

        it 'exports the existing blob without requiring location backfilling' do
          expect(CSV.read(export_file.path,
                          headers: true).first['file_loc']).to eq("/mnt/batch/tasks/fsmounts/#{blob_path}")
        end
      end
    end

    context 'with no subject locations - pending backfilling' do
      let(:subject_locations) { [] }

      it 'raises an error' do
        expect {
          export_file
        }.to raise_error(Format::TrainingDataCsv::MissingLocationData, "For subject id: #{reduction_subject.id}")
      end
    end
  end
end
