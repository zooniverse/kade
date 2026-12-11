# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SubjectUploads::ParseManifest do
  def parse(csv, column = 'Image')
    described_class.new(csv, column).run
  end

  it 'uses the chosen filename column and preserves cleaned headers and string metadata' do
    rows = parse("\uFEFF %Image ,#id,!note\r\n cat.jpg ,001,\"a,b\nnext\"\r\n")
    expect(rows).to eq([{ 'row' => 2, 'filename' => 'cat.jpg', 'filenames' => ['cat.jpg'], 'metadata' => {
                         'Image' => 'cat.jpg', '#id' => '001', '!note' => "a,b\nnext"
                       } }])
    expect(parse("Other,image_name_1\nmetadata,cat.jpg\n", 'image_name_1').sole.fetch('filename')).to eq('cat.jpg')
  end

  it 'requires a selected column, unique headings and subject rows' do
    ["Other\ncat.jpg\n", "Image,Image\ncat.jpg,cat.jpg\n", "Image,%Image\ncat.jpg,x\n", "Image,\ncat.jpg,x\n", '',
     "Image\n"].each do |csv|
      expect { parse(csv) }.to raise_error(ArgumentError)
    end
  end

  it 'rejects malformed CSV, incorrect row lengths and invalid UTF-8' do
    ["Image\n\"cat.jpg", "Image,#id\ncat.jpg\n", "Image\ncat.jpg,extra\n", "Image\n\xff.jpg\n".b].each do |csv|
      expect { parse(csv) }.to raise_error(ArgumentError)
    end
  end

  it 'rejects URLs, folder paths, empty names and control characters' do
    ['', '.', '..', '../cat.jpg', 'folder\\cat.jpg', 'https://host/cat.jpg', "cat\x00.jpg"].each do |name|
      expect { parse(CSV.generate { |csv| csv << ['Image']; csv << [name] }) }.to raise_error(ArgumentError, /basename/)
    end
  end

  it 'accepts repeated identical rows but rejects conflicting metadata before importing' do
    expect(parse("Image,#id\ncat.jpg,001\ncat.jpg,001\n").size).to eq(2)
    expect { parse("Image,#id\ncat.jpg,001\ncat.jpg,002\n") }.to raise_error(ArgumentError, /conflicting metadata/)
  end

  it 'reads multiple image columns in CSV order and preserves one row per Subject' do
    rows = parse("Front,Back,#id\ncat.jpg,back.png,001\n", %w[Back Front])
    expect(rows.sole).to include('filenames' => %w[cat.jpg back.png], 'filename' => 'cat.jpg',
                                 'metadata' => { 'Front' => 'cat.jpg', 'Back' => 'back.png', '#id' => '001' })
  end

  it 'uses repeated filenames once per Subject while preserving column order and all metadata' do
    row = parse("Front,Back,!filename\ncat.jpg,back.png,cat.jpg\n", %w[Front Back !filename]).sole
    expect(row.fetch('filenames')).to eq(%w[cat.jpg back.png])
    expect(row.fetch('metadata')).to eq('Front' => 'cat.jpg', 'Back' => 'back.png', '!filename' => 'cat.jpg')
    expect(parse("Front,!filename\ncat.jpg,cat.jpg\n", %w[Front !filename]).sole.fetch('filenames')).to eq(['cat.jpg'])
  end

  it 'validates every selected image column before importing' do
    ['', '../back.png'].each do |back|
      expect { parse("Front,Back\ncat.jpg,#{back}\n", %w[Front Back]) }.to raise_error(ArgumentError)
    end
    expect { parse("Front,Back\ncat.jpg,back.png\n", %w[Front Missing]) }.to raise_error(ArgumentError)
  end

  it 'accepts manifests with more than 100,000 rows' do
    rows = parse("Image\n" + ("cat.jpg\n" * 100_001))
    expect(rows.size).to eq(100_001)
    expect(rows.last).to include('row' => 100_002, 'filename' => 'cat.jpg')
  end
end
