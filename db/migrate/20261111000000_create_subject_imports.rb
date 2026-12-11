# frozen_string_literal: true

class CreateSubjectImports < ActiveRecord::Migration[7.0]
  def change
    create_table :subject_imports do |t|
      t.references :context, null: false, foreign_key: true
      t.string :status, null: false, default: 'queued'
      t.jsonb :filename_columns, null: false
      t.string :storage_prefix, null: false
      t.integer :total_rows, null: false, default: 0
      t.integer :processed_rows, null: false, default: 0
      t.jsonb :counts, null: false, default: {}
      t.jsonb :results, null: false, default: []
      t.text :error
      t.timestamps
    end
  end
end
