# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SubjectUploads::BlobStorage do
  fixtures :contexts
  let(:context) { contexts(:galaxy_zoo_cosmic_active_learning_project) }
  let(:storage) { described_class.new }
  let(:prefix) { "#{Rails.env}/galaxy_zoo/cosmic_dawn/" }
  let(:endpoint) { 'https://pocstorage.blob.core.windows.net/training' }

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('AZURE_STORAGE_ACCOUNT_NAME').and_return('pocstorage')
    allow(ENV).to receive(:[]).with('AZURE_STORAGE_ACCESS_KEY').and_return(Base64.strict_encode64('test-key'))
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with('AZURE_STORAGE_ACCOUNT_NAME').and_return('pocstorage')
    allow(ENV).to receive(:fetch).with('AZURE_STORAGE_ACCESS_KEY').and_return(Base64.strict_encode64('test-key'))
  end

  def listing(names, marker = '')
    blobs = names.map do |name|
      "<Blob><Name>#{prefix}#{name}</Name><Properties><Content-Length>4</Content-Length><Content-Type>image/jpeg</Content-Type><BlobType>BlockBlob</BlobType></Properties></Blob>"
    end.join
    { headers: { 'Content-Type' => 'application/xml' }, body: "<EnumerationResults><Blobs>#{blobs}</Blobs><NextMarker>#{marker}</NextMarker></EnumerationResults>" }
  end

  it 'builds exact context folder configuration without returning credentials' do
    expect(described_class.configuration(context)).to eq(context_id: context.id, account_name: 'pocstorage', container: 'uploads', prefix: prefix)
    context.module_name = '../escape'
    expect { described_class.prefix_for(context) }.to raise_error(ArgumentError, /module and extractor/)
  end

  it 'uses the configured container and environment/module/extractor image folder' do
    allow(ENV).to receive(:fetch).with('AZURE_UPLOADS_STORAGE_CONTAINER', 'uploads').and_return('custom-uploads')
    stub_const('Zoobot::Storage::CONTAINER_NAME', 'training')
    expect(described_class.configuration(context)).to include(
      container: 'custom-uploads', prefix: 'test/galaxy_zoo/cosmic_dawn/'
    )
  end

  it 'encodes public URLs without an expiring SAS token' do
    expect(storage.public_url('training/cat & space.jpg')).to eq('https://pocstorage.blob.core.windows.net/training/cat%20%26%20space.jpg')
  end

  it 'follows every continuation page and retains only exact requested names, case and extensions' do
    first = stub_request(:get, endpoint).with(query: { restype: 'container', comp: 'list', prefix: prefix })
                                        .to_return(listing(%w[a.jpg unrelated.jpg A.jpg], 'next'))
    second = stub_request(:get, endpoint).with(query: { restype: 'container', comp: 'list', prefix: prefix, marker: 'next' })
                                         .to_return(listing(%w[b.jpg nested/a.jpg]))
    found = storage.find_images("training/#{prefix}", %w[a.jpg b.jpg missing.jpg])
    expect(found.keys).to eq(%w[a.jpg b.jpg])
    expect(found.fetch('a.jpg')).to include(content_length: 4, content_type: 'image/jpeg')
    expect(first).to have_been_requested.once
    expect(second).to have_been_requested.once
  end

  it 'propagates a later-page failure instead of returning an incomplete listing' do
    stub_request(:get, endpoint).with(query: { restype: 'container', comp: 'list', prefix: prefix }).to_return(listing(['a.jpg'], 'next'))
    stub_request(:get, endpoint).with(query: { restype: 'container', comp: 'list', prefix: prefix, marker: 'next' }).to_return(status: 403)
    expect { storage.find_images("training/#{prefix}", %w[a.jpg b.jpg]) }.to raise_error(Azure::Core::Http::HTTPError)
  end

  it 'reports missing credentials by name only' do
    allow(ENV).to receive(:[]).with('AZURE_STORAGE_ACCESS_KEY').and_return('')
    expect { storage }.to raise_error(described_class::ConfigurationError, /AZURE_STORAGE_ACCESS_KEY/)
  end
end
