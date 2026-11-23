# frozen_string_literal: true

namespace :candidate_pool do
  desc 'Export and submit a candidate prediction run: candidate_pool:predict[context_id]'
  task :predict, [:context_id] => :environment do |_task, args|
    context = Context.find(args.fetch(:context_id))
    raise ArgumentError, 'context must use azure_catalogue' unless context.azure_catalogue?

    PredictionManifestExportJob.new.perform(context.id)
  end
end
