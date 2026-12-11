# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SubjectImportJob do
  fixtures :contexts
  let(:context) { contexts(:galaxy_zoo_cosmic_active_learning_project) }
  let(:storage) { instance_double(SubjectUploads::BlobStorage) }
  let(:properties) { { content_length: 4, content_type: 'image/jpeg' } }
  let(:images) { { 'cat.jpg' => properties } }
  let(:import) { create_import(context) }

  before do
    allow(SubjectImportJob).to receive(:perform_async).and_return('queued')
    allow(SubjectUploads::BlobStorage).to receive(:new).and_return(storage)
    allow(storage).to receive(:find_images).and_return(images)
  end

  it 'creates only present images and records results for every row' do
    record = create_import(context, csv: "Image,#id\ncat.jpg,001\nmissing.jpg,002\nempty.jpg,003\nnotes.txt,004\n")
    images['empty.jpg'] = properties.merge(content_length: 0)
    images['notes.txt'] = properties.merge(content_type: 'text/plain')
    expect { described_class.new.perform(record.id) }.to change(Subject, :count).by(1)
    expect(record.reload.status).to eq('completed')
    expect(record.counts).to eq('imported' => 1, 'missing' => 1, 'failed' => 2)
    expect(record.processed_rows).to eq(4)
    expect(record.results.map { |row| row.fetch('status') }).to eq(%w[imported missing failed failed])
    subject = context.subjects.find(record.results.first.fetch('subject_id'))
    expect(subject).to have_attributes(zooniverse_subject_id: nil, metadata: { 'Image' => 'cat.jpg', '#id' => '001' })
    expect(subject.blob_storage_location).to eq([{ 'location' => "#{record.storage_prefix}cat.jpg",
                                                   'content_type' => 'image/jpeg' }])
  end

  it 'reuses Subjects across CSVs, size changes and duplicate rows, preserving the Panoptes ID' do
    described_class.new.perform(import.id)
    subject = context.subjects.find(import.reload.results.first.fetch('subject_id'))
    subject.update!(zooniverse_subject_id: 123)
    images['cat.jpg'] = properties.merge(content_length: 40)
    repeated = create_import(context, csv: "Image,#id\ncat.jpg,001\ncat.jpg,001\n")
    expect { described_class.new.perform(repeated.id) }.not_to change(Subject, :count)
    expect(repeated.reload.counts).to eq('already_imported' => 2)
    expect(subject.reload.zooniverse_subject_id).to eq(123)
    expect { described_class.new.perform(repeated.id) }.not_to change(Subject, :count)
  end

  it 'reports conflicting stored metadata rather than creating or modifying a Subject' do
    described_class.new.perform(import.id)
    conflicting = create_import(context, csv: "Image,#id\ncat.jpg,changed\n")
    expect { described_class.new.perform(conflicting.id) }.not_to change(Subject, :count)
    expect(conflicting.reload.results.sole).to include('status' => 'failed', 'reason' => /different image or metadata/)
  end

  it 'does not mark filenames missing when listing fails, and can retry a failed job' do
    record = import
    allow(storage).to receive(:find_images).and_raise(StandardError, 'permission failure')
    expect do
      expect { described_class.new.perform(record.id) }.to raise_error(StandardError, 'permission failure')
    end.not_to change(Subject, :count)
    expect(record.reload).to have_attributes(status: 'failed', results: [], counts: {})
    allow(storage).to receive(:find_images).and_return(images)
    described_class.new.perform(record.id)
    expect(record.reload.counts).to eq('imported' => 1)
  end

  it 'retries missing rows after the images are added without duplicating successes' do
    record = create_import(context, csv: "Image,#id\ncat.jpg,001\nnew.jpg,002\n")
    described_class.new.perform(record.id)
    expect(record.reload.counts).to eq('imported' => 1, 'missing' => 1)
    images['new.jpg'] = properties
    record.retry_import!
    expect { described_class.new.perform(record.id) }.to change(Subject, :count).by(1)
    expect(record.reload.counts).to eq('already_imported' => 1, 'imported' => 1)
  end

  it 'records permanent CSV errors without retrying or creating any Subjects' do
    record = create_import(context, csv: "Image,#id\ncat.jpg,001\nbad.jpg\n")
    expect { described_class.new.perform(record.id) }.not_to change(Subject, :count)
    expect(record.reload).to have_attributes(status: 'failed', total_rows: 0)
    expect(record.error).to include('CSV row 3', 'columns', 'corrected CSV')
    expect(storage).not_to have_received(:find_images)
  end

  it 'reuses committed Subjects after a worker failure partway through creation' do
    record = create_import(context, csv: "Image,#id\ncat.jpg,001\nnew.jpg,002\n")
    images['new.jpg'] = properties
    allow(SubjectUploads::Create).to receive(:new).and_wrap_original do |original, *args|
      raise 'worker failure' if args[1].fetch('filename') == 'new.jpg'

      original.call(*args)
    end
    expect { described_class.new.perform(record.id) }.to raise_error(RuntimeError, 'worker failure')
    expect(record.reload.status).to eq('failed')
    expect(context.subjects.where("blob_storage_location->0->>'location' = ?",
                                  "#{record.storage_prefix}cat.jpg").count).to eq(1)
    allow(SubjectUploads::Create).to receive(:new).and_call_original
    expect { described_class.new.perform(record.id) }.to change(Subject, :count).by(1)
    expect(record.reload.counts).to eq('already_imported' => 1, 'imported' => 1)
  end

  it 'imports all images as one Subject, and reimports without duplicating it' do
    record = create_import(context, csv: "Front,Back,#id\ncat.jpg,back.png,001\n", column: %w[Front Back])
    images['back.png'] = properties.merge(content_type: 'image/png')
    expect { described_class.new.perform(record.id) }.to change(Subject, :count).by(1)
    subject = context.subjects.find(record.reload.results.sole.fetch('subject_id'))
    expect(subject.blob_storage_location).to eq([
                                                  { 'location' => "#{record.storage_prefix}cat.jpg",
                                                    'content_type' => 'image/jpeg' },
                                                  { 'location' => "#{record.storage_prefix}back.png",
                                                    'content_type' => 'image/png' }
                                                ])
    expect(storage).to have_received(:find_images).with(record.storage_prefix, %w[cat.jpg back.png])
    repeated = create_import(context, csv: record.manifest.download, column: %w[Front Back])
    expect { described_class.new.perform(repeated.id) }.not_to change(Subject, :count)
    expect(repeated.reload.counts).to eq('already_imported' => 1)
  end

  it 'imports repeated filenames once and reuses the Subject when either duplicate column is selected' do
    csv = "Front,!filename\ncat.jpg,cat.jpg\n"
    record = create_import(context, csv: csv, column: %w[Front !filename])
    expect { described_class.new.perform(record.id) }.to change(Subject, :count).by(1)
    subject = context.subjects.find(record.reload.results.sole.fetch('subject_id'))
    expect(subject.blob_storage_location).to eq([{ 'location' => "#{record.storage_prefix}cat.jpg",
                                                   'content_type' => 'image/jpeg' }])
    expect(subject.metadata).to eq('Front' => 'cat.jpg', '!filename' => 'cat.jpg')
    expect(storage).to have_received(:find_images).with(record.storage_prefix, ['cat.jpg']).once

    repeated = create_import(context, csv: csv, column: ['!filename'])
    expect { described_class.new.perform(repeated.id) }.not_to change(Subject, :count)
    expect(repeated.reload.counts).to eq('already_imported' => 1)
  end

  it 'does not create a partial Subject when an additional image is missing or invalid' do
    record = create_import(context, csv: "Front,Back\ncat.jpg,back.png\n", column: %w[Front Back])
    expect { described_class.new.perform(record.id) }.not_to change(Subject, :count)
    expect(record.reload.results.sole).to include('status' => 'missing', 'reason' => /back.png/)
    images['back.png'] = properties.merge(content_length: 0)
    record.retry_import!
    expect { described_class.new.perform(record.id) }.not_to change(Subject, :count)
    expect(record.reload.results.sole).to include('status' => 'failed', 'reason' => /empty/)
  end

  it 'rejects a changed image list rather than changing an existing Subject' do
    record = create_import(context, csv: "Front,Back\ncat.jpg,back.png\n", column: %w[Front Back])
    images['back.png'] = properties.merge(content_type: 'image/png')
    described_class.new.perform(record.id)
    changed = create_import(context, csv: record.manifest.download, column: ['Front'])
    expect { described_class.new.perform(changed.id) }.not_to change(Subject, :count)
    expect(changed.reload.results.sole).to include('status' => 'failed', 'reason' => /different image or metadata/)
  end

  it 'checks thousands of rows through one folder lookup and paginates saved results' do
    csv = "Image\n" + (1..3000).map { |index| "image-#{index}.jpg\n" }.join
    record = create_import(context, csv: csv)
    allow(storage).to receive(:find_images).and_return({})
    expect { described_class.new.perform(record.id) }.not_to change(Subject, :count)
    expect(storage).to have_received(:find_images).once.with(record.storage_prefix,
                                                             an_object_having_attributes(size: 3000))
    expect(record.reload.counts).to eq('missing' => 3000)
    expect(record.report(page: 2, page_size: 50)).to include(total_pages: 60)
    expect(record.report(page: 2)[:results].first.fetch('filename')).to eq('image-51.jpg')
  end
end
