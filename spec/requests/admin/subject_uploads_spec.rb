# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin CSV subject imports', type: :request do
  fixtures :contexts
  let(:context) { contexts(:galaxy_zoo_cosmic_active_learning_project) }
  let(:path) { "/admin/contexts/#{context.id}/subject_uploads" }
  let(:headers) do
    { 'HTTP_AUTHORIZATION' => ActionController::HttpAuthentication::Basic.encode_credentials(
      Rails.application.config.admin_basic_auth_username, Rails.application.config.admin_basic_auth_password
    ) }
  end
  before { allow(SubjectImportJob).to receive(:perform_async).and_return('queued') }

  it 'accepts multiple filename columns and persists them for background processing' do
    with_manifest("Front,Back\ncat.jpg,back.png\n") do |file|
      post path, params: { subject_import: { manifest: file, filename_columns: %w[Front Back] } }, headers: headers
    end
    expect(response).to have_http_status(:accepted)
    expect(SubjectImport.find(response.parsed_body.fetch('id')).filename_columns).to eq(%w[Front Back])
  end

  it 'requires authentication for the form and import creation' do
    get "#{path}/new"
    expect(response).to have_http_status(:unauthorized)
    post path
    expect(response).to have_http_status(:unauthorized)
  end

  it 'renders a CSV-only picker, selected-column control and exact target folder' do
    get "#{path}/new", headers: headers
    expect(response).to have_http_status(:ok)
    document = Nokogiri::HTML(response.body)
    expect(document.at_css('input[type=file]')['accept']).to eq('.csv,text/csv')
    expect(document.at_css('input[type=file]')['multiple']).to be_nil
    picker = document.at_css('select[name="subject_import[filename_columns][]"]')
    expect(picker).to be_present
    expect(picker['multiple']).to be_nil
    expect(document.at_css('button[data-upload-add-column]')['type']).to eq('button')
    expect(response.body).to include('uploads/test/galaxy_zoo/cosmic_dawn/')
  end

  it 'stores the CSV and queues background processing without creating Subjects' do
    expect do
      with_manifest do |file|
        post path, params: { subject_import: { manifest: file, filename_columns: ['Image'] } }, headers: headers
      end
    end.not_to change(Subject, :count)
    expect(response).to have_http_status(:accepted)
    import = SubjectImport.find(response.parsed_body.fetch('id'))
    expect(import.manifest.download).to eq("Image,#id\ncat.jpg,001\n")
    expect(response.parsed_body.fetch('status_url')).to eq("#{path}/#{import.id}")
    expect(SubjectImportJob).to have_received(:perform_async).with(import.id)
  end

  it 'saves malformed CSV for background validation and exposes the saved error after refresh' do
    expect do
      with_manifest("Image\nfolder/cat.jpg\n") do |file|
        post path, params: { subject_import: { manifest: file, filename_columns: ['Image'] } }, headers: headers
      end
    end.not_to change(Subject, :count)
    expect(response).to have_http_status(:accepted)
    import = SubjectImport.find(response.parsed_body.fetch('id'))
    expect(import.manifest).to be_attached
    expect(SubjectImportJob).to have_received(:perform_async).with(import.id)
    SubjectImportJob.new.perform(import.id)
    get "#{path}/#{import.id}.json", headers: headers
    expect(response.parsed_body).to include('status' => 'failed', 'total_rows' => 0)
    expect(response.parsed_body.fetch('error')).to include('CSV row 2', 'basename', 'corrected CSV')
  end

  it 'shows persisted status/results after refresh and refuses duplicate retry queueing' do
    import = create_import(context)
    get "#{path}/#{import.id}", headers: headers
    expect(response).to have_http_status(:ok)
    get "#{path}/#{import.id}.json", headers: headers
    expect(response.parsed_body).to include('status' => 'queued', 'total_rows' => 0)
    post "#{path}/#{import.id}/retry", headers: headers
    expect(response).to have_http_status(:unprocessable_entity)
    import.update!(status: 'completed', counts: { missing: 1 },
                   results: [{ 'row' => 2, 'filename' => 'cat.jpg', 'status' => 'missing', 'reason' => 'Image not found' }])
    post "#{path}/#{import.id}/retry", headers: headers
    expect(response).to have_http_status(:accepted)
    expect(import.reload.status).to eq('queued')
  end

  it 'scopes result access to the selected context' do
    import = create_import(context)
    expect {
      get "/admin/contexts/2/subject_uploads/#{import.id}.json",
          headers: headers
    }.to raise_error(ActiveRecord::RecordNotFound)
  end
end
