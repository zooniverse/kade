# frozen_string_literal: true

require 'rails_helper'
require 'rake'

RSpec.describe 'candidate_pool tasks' do
  let(:context) do
    Context.create!(project_id: 1, workflow_id: 2, active_subject_set_id: 3, prediction_source: 'azure_catalogue')
  end

  around do |example|
    original = Rake.application
    Rake.application = Rake::Application.new
    Rake::Task.define_task(:environment)
    load Rails.root.join('lib/tasks/candidate_pool.rake')
    example.run
  ensure
    Rake.application = original
  end

  it 'starts the existing prediction worker for an Azure context' do
    worker = instance_double(PredictionManifestExportJob, perform: nil)
    allow(PredictionManifestExportJob).to receive(:new).and_return(worker)
    Rake::Task['candidate_pool:predict'].invoke(context.id.to_s)
    expect(worker).to have_received(:perform).with(context.id)
  end

end
