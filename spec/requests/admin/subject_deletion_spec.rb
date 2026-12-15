# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin Subject deletion', type: :request do
  fixtures :contexts

  let(:context) { contexts(:galaxy_zoo_cosmic_active_learning_project) }
  let(:other_context) { contexts(:galaxy_zoo_euclid_active_learning_project) }
  let!(:first) { context.subjects.create!(zooniverse_subject_id: 101) }
  let!(:second) { context.subjects.create!(zooniverse_subject_id: 102) }
  let!(:other) { other_context.subjects.create!(zooniverse_subject_id: 103) }
  let(:headers) do
    { 'HTTP_AUTHORIZATION' => ActionController::HttpAuthentication::Basic.encode_credentials(
      Rails.application.config.admin_basic_auth_username, Rails.application.config.admin_basic_auth_password
    ) }
  end

  it 'filters by workflow and keeps the filter in pagination and deletion forms' do
    get admin_subjects_path, params: { workflow_id: context.workflow_id, page_size: 1 }, headers: headers
    expect(response).to have_http_status(:ok)
    document = Nokogiri::HTML(response.body)
    expect(document.css('input[name="subject_ids[]"]').map { |input| input['value'] }).to eq([second.id.to_s])
    expect(document.at_css('select[name="workflow_id"] option[selected]')['value']).to eq(context.workflow_id.to_s)
    expect(document.at_css('input[type=hidden][name="workflow_id"]')['value']).to eq(context.workflow_id.to_s)
    expect(document.css('a').map { |link| link['href'] }).to include(
      a_string_including("workflow_id=#{context.workflow_id}", 'page=2')
    )
  end

  it 'combines the workflow and Zooniverse ID filters' do
    get admin_subjects_path, params: { workflow_id: context.workflow_id, zooniverse_subject_id: first.zooniverse_subject_id },
                             headers: headers
    document = Nokogiri::HTML(response.body)
    expect(document.css('input[name="subject_ids[]"]').map { |input| input['value'] }).to eq([first.id.to_s])
  end

  it 'deletes a Subject from its detail page' do
    get admin_subject_path(first), headers: headers
    expect(Nokogiri::HTML(response.body).at_css("form[action='/admin/subjects/#{first.id}']")).to be_present

    delete admin_subject_path(first), headers: headers

    expect(response).to redirect_to(admin_subjects_path)
    expect(Subject.exists?(first.id)).to be(false)
    expect(Subject.where(id: [second.id, other.id]).count).to eq(2)
  end

  it 'deletes only selected Subjects and preserves the workflow filter' do
    delete destroy_selected_admin_subjects_path,
           params: { subject_ids: [first.id], workflow_id: context.workflow_id, page_size: 25 }, headers: headers
    expect(response).to redirect_to(admin_subjects_path(workflow_id: context.workflow_id, page_size: 25))
    expect(Subject.exists?(first.id)).to be(false)
    expect(Subject.where(id: [second.id, other.id]).count).to eq(2)
  end

  it 'supports selecting Subjects from multiple workflows when no filter is set' do
    delete destroy_selected_admin_subjects_path, params: { subject_ids: [first.id, other.id] }, headers: headers
    expect(Subject.where(id: [first.id, other.id])).to be_empty
    expect(Subject.exists?(second.id)).to be(true)
  end

  it 'rejects empty, malformed, stale, and out-of-filter selections without partial deletion' do
    [[], ['bad-id'], [first.id, 999_999], [first.id, other.id]].each do |ids|
      delete destroy_selected_admin_subjects_path,
             params: { subject_ids: ids, workflow_id: context.workflow_id }, headers: headers
      expect(response).to redirect_to(admin_subjects_path(workflow_id: context.workflow_id))
      expect(flash[:alert]).to be_present
      expect(Subject.where(id: [first.id, second.id, other.id]).count).to eq(3)
    end
  end

  it 'clears all Subjects from one Context while retaining the Context and other Subjects' do
    get admin_context_path(context), headers: headers
    expect(response.body).to include('Delete all 2 Subjects')

    delete destroy_subjects_admin_context_path(context), headers: headers

    expect(response).to redirect_to(admin_context_path(context))
    expect(context.subjects.reload).to be_empty
    expect(Context.exists?(context.id)).to be(true)
    expect(Subject.exists?(other.id)).to be(true)
  end

  it 'requires admin authentication for every deletion action' do
    delete admin_subject_path(first)
    expect(response).to have_http_status(:unauthorized)
    delete destroy_selected_admin_subjects_path, params: { subject_ids: [first.id] }
    expect(response).to have_http_status(:unauthorized)
    delete destroy_subjects_admin_context_path(context)
    expect(response).to have_http_status(:unauthorized)
    expect(Subject.where(id: [first.id, second.id, other.id]).count).to eq(3)
  end
end
