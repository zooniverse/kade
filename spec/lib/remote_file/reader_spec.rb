# frozen_string_literal: true

require 'rails_helper'
require 'remote_file/reader'

RSpec.describe RemoteFile::Reader do
  let(:url) { 'https://example.com/download' }

  it 'preserves binary image bytes and removes the temporary file afterward' do
    bytes = "\xFF\xD8\xFF\xE0\x00JPEG\xFF\xD9".b
    stub_request(:get, url).to_return(body: bytes, headers: { 'Content-Type' => 'image/jpeg' })
    path = nil

    described_class.stream_to_tempfile(url) do |file|
      path = file.path
      expect(file.read.bytes).to eq(bytes.bytes)
    end

    expect(File.exist?(path)).to be(false)
  end

  it 'still supports JSON containing UTF-8 text' do
    data = { 'filename' => 'étoile.jpg' }
    stub_request(:get, url).to_return(body: data.to_json, headers: { 'Content-Type' => 'application/json' })

    described_class.stream_to_tempfile(url) do |file|
      expect(JSON.parse(file.read)).to eq(data)
    end
  end
end
