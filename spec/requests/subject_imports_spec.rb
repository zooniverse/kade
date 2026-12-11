# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'CSV import API', type: :request do
  fixtures :contexts
  let(:context) { contexts(:galaxy_zoo_cosmic_active_learning_project) }
  let(:path) { "/contexts/#{context.id}/subject_imports" }
  let(:headers) do
    { 'HTTP_AUTHORIZATION' => ActionController::HttpAuthentication::Basic.encode_credentials(
      Rails.application.config.api_basic_auth_username, Rails.application.config.api_basic_auth_password
    ) }
  end
  before do
    allow(SubjectImportJob).to receive(:perform_async).and_return('queued')
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with('AZURE_STORAGE_ACCOUNT_NAME').and_return('pocstorage')
  end

  it 'accepts multiple filename columns and persists them for background processing' do
    with_manifest("Front,Back\ncat.jpg,back.png\n") do |file|
      post path, params: { subject_import: { manifest: file, filename_columns: %w[Front Back] } }, headers: headers
    end
    expect(response).to have_http_status(:accepted)
    expect(SubjectImport.find(response.parsed_body.fetch('id')).filename_columns).to eq(%w[Front Back])
  end

  it 'requires API authentication' do
    get "#{path}/configuration"
    expect(response).to have_http_status(:unauthorized)
    post path
    expect(response).to have_http_status(:unauthorized)
  end

  it 'returns the context-derived storage folder without any Azure credential' do
    get "#{path}/configuration", headers: headers
    expect(response.parsed_body).to eq('context_id' => context.id, 'account_name' => 'pocstorage',
                                       'container' => 'uploads', 'prefix' => 'test/galaxy_zoo/cosmic_dawn/')
  end

  it 'uses the same CSV importer as the admin UI and exposes persistent status and retry' do
    with_manifest do |file|
      post path, params: { subject_import: { manifest: file, filename_columns: ['Image'] } }, headers: headers
    end
    expect(response).to have_http_status(:accepted)
    url = response.parsed_body.fetch('status_url')
    import = SubjectImport.find(response.parsed_body.fetch('id'))
    expect(import.filename_columns).to eq(['Image'])
    get url, headers: headers
    expect(response.parsed_body).to include('status' => 'queued', 'context_id' => context.id)
    post "#{url}/retry", headers: headers
    expect(response).to have_http_status(:unprocessable_entity)
    import.update!(status: 'failed', error: 'Azure unavailable')
    post "#{url}/retry", headers: headers
    expect(response).to have_http_status(:accepted)
    expect(import.reload.error).to be_nil
  end

  it 'rejects file-descriptor JSON and missing filename-column selection' do
    post path, params: { subject_import: { filename: 'cat.jpg' } }, headers: headers, as: :json
    expect(response).to have_http_status(:unprocessable_entity)
    with_manifest do |file|
      post path, params: { subject_import: { manifest: file } }, headers: headers
    end
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body.fetch('error')).to include('filename column')
    expect(SubjectImport.count).to eq(0)
  end

  it 'reports storage failures clearly without saving Subjects or queueing an import' do
    allow(ActiveStorage::Blob).to receive(:create_and_upload!).and_raise(StandardError, 'Storage unavailable')
    with_manifest do |file|
      post path, params: { subject_import: { manifest: file, filename_columns: ['Image'] } }, headers: headers
    end
    expect(response).to have_http_status(:service_unavailable)
    expect(response.parsed_body.fetch('error')).to include('Could not store the CSV')
    expect(SubjectImport.count).to eq(0)
    expect(SubjectImportJob).not_to have_received(:perform_async)
  end

  it 'paginates results and prevents access through another context' do
    import = create_import(context)
    results = (1..120).map do |i|
      { 'row' => i + 1, 'filename' => "#{i}.jpg", 'status' => 'missing' }
    end
    import.update!(status: 'completed', results: results)
    get "#{path}/#{import.id}", params: { page: 2, page_size: 50 }, headers: headers
    expect(response.parsed_body).to include('page' => 2, 'total_pages' => 3)
    expect(response.parsed_body.fetch('results').first.fetch('filename')).to eq('51.jpg')
    expect {
      get "/contexts/2/subject_imports/#{import.id}", headers: headers
    }.to raise_error(ActiveRecord::RecordNotFound)
  end
end
