# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Subjects::Delete do
  let(:context) do
    Context.create!(project_id: 1, workflow_id: 2, active_subject_set_id: 3, pool_subject_set_id: 4,
                    prediction_source: 'azure_catalogue')
  end
  let(:other_context) do
    Context.create!(project_id: 1, workflow_id: 5, active_subject_set_id: 6, pool_subject_set_id: 7)
  end
  let!(:subject_record) { context.subjects.create!(zooniverse_subject_id: 101) }
  let!(:other_subject) { other_context.subjects.create!(zooniverse_subject_id: 102) }
  let(:scope) { context.subjects }
  let(:service) { described_class.new(scope) }

  def reduction_for(subject)
    Reduction.create!(subject: subject, zooniverse_subject_id: subject.zooniverse_subject_id,
                      workflow_id: subject.context.workflow_id, task_key: 'T0', unique_id: subject.id.to_s, labels: {})
  end

  it 'deletes selected Subjects and their related records while preserving other Subjects and the Context' do
    reduction = reduction_for(subject_record)
    prediction = Prediction.create!(subject: subject_record, image_url: 'https://example.com/a.jpg', results: {})
    other_reduction = reduction_for(other_subject)
    other_prediction = Prediction.create!(subject: other_subject, image_url: 'https://example.com/b.jpg', results: {})
    unselected = context.subjects.create!(zooniverse_subject_id: 103)

    expect(described_class.new(scope.where(id: subject_record.id)).run).to eq(1)

    expect(Subject.exists?(subject_record.id)).to be(false)
    expect(Reduction.exists?(reduction.id)).to be(false)
    expect(Prediction.exists?(prediction.id)).to be(false)
    expect(Subject.where(id: [other_subject.id, unselected.id]).count).to eq(2)
    expect(Reduction.exists?(other_reduction.id)).to be(true)
    expect(Prediction.exists?(other_prediction.id)).to be(true)
    expect(Context.exists?(context.id)).to be(true)
  end

  it 'deletes an imported Subject while preserving import history and avoiding remote storage calls' do
    subject_record.update!(zooniverse_subject_id: nil, blob_storage_location: [
                             { 'location' => 'uploads/test/image.jpg', 'content_type' => 'image/jpeg' }
                           ])
    import = SubjectImport.create!(context: context, status: 'completed', filename_columns: ['Image'],
                                   storage_prefix: 'uploads/test/', results: [{ 'subject_id' => subject_record.id }])

    expect(service.run).to eq(1)

    expect(import.reload.results).to eq([{ 'subject_id' => subject_record.id }])
    expect(WebMock).not_to have_requested(:any, /./)
  end

  it 'rolls back related deletions if Subject deletion fails' do
    reduction = reduction_for(subject_record)
    prediction = Prediction.create!(subject: subject_record, image_url: 'https://example.com/a.jpg', results: {})
    allow(scope).to receive(:reorder).with(nil).and_return(scope)
    allow(scope).to receive(:delete_all).and_raise(ActiveRecord::StatementInvalid, 'delete failed')

    expect { service.run }.to raise_error(ActiveRecord::StatementInvalid, /delete failed/)

    expect(Subject.exists?(subject_record.id)).to be(true)
    expect(Reduction.exists?(reduction.id)).to be(true)
    expect(Prediction.exists?(prediction.id)).to be(true)
  end
end
