# frozen_string_literal: true

require "spec_helper"

module RunAgainCellsHelpers
  def page
    Nokogiri::HTML(response.body)
  end

  def multi_cell_box
    page.at_css("input[type=checkbox][name=multi_cell]")
  end

  def current_cell_box
    page.at_css("input[type=checkbox][name=run_in_current_cell]")
  end

  def ticked_cells
    page
      .css("input[type=checkbox][name='target_cell_ids[]']")
      .select { |box| box["checked"] }
      .map { |box| box["value"] }
  end

  def linked_box
    page.at_css("input[type=checkbox][name='linked_cell_ids[]'][value='linked-x']")
  end

  def dispatch_to(run, cell_id, runnable_type)
    DataDrip::CellDispatch.create!(
      group_uuid: run.group_uuid,
      cell_id: cell_id,
      runnable_type: runnable_type,
      status: :dispatched
    )
  end
end

RSpec.describe "Run again and the cells of the source run" do
  shared_examples "a form that copies the cells of the source run" do |runnable_type|
    include RunAgainCellsHelpers

    routes { DataDrip::Engine.routes }
    render_views

    before do
      Employee.create!(name: "Pepe", role: nil, age: 25)
      configure_multi_cell!
      DataDrip.linked_cells = { "linked-x" => { label: "Sandbox", default_for: [ runnable_type ] } }
    end

    it "unticks everything but this cell for a single-cell run" do
      get :new, params: { source_run_id: create_run.id }

      expect(multi_cell_box["checked"]).to be_nil
      expect(linked_box["checked"]).to be_nil
    end

    it "keeps every cell ticked behind the unticked box, as an unticked form does" do
      get :new, params: { source_run_id: create_run.id }

      expect(ticked_cells).to eq(%w[cell-b cell-c])
      expect(current_cell_box["checked"]).to be_present
    end

    it "ticks only the cells the source run was sent to" do
      source = create_run(group_uuid: "g-source", cell_id: "cell-a")
      dispatch_to(source, "cell-c", runnable_type)

      get :new, params: { source_run_id: source.id }

      expect(multi_cell_box["checked"]).to be_present
      expect(ticked_cells).to eq(%w[cell-c])
      expect(current_cell_box["checked"]).to be_present
      expect(linked_box["checked"]).to be_nil
    end

    it "unticks this cell when the source run left it out" do
      source = create_run(group_uuid: "g-source", cell_id: "cell-a")
      source.update_column(:status, source.class.statuses[:skipped])
      dispatch_to(source, "cell-b", runnable_type)

      get :new, params: { source_run_id: source.id }

      expect(multi_cell_box["checked"]).to be_present
      expect(current_cell_box["checked"]).to be_nil
      expect(ticked_cells).to eq(%w[cell-b])
    end

    it "ticks a linked cell the source run was sent to, alone" do
      source = create_run(group_uuid: "g-source", cell_id: "cell-a")
      dispatch_to(source, "linked-x", runnable_type)

      get :new, params: { source_run_id: source.id }

      expect(linked_box["checked"]).to be_present
      expect(multi_cell_box["checked"]).to be_nil
    end

    it "drops a cell that is no longer configured" do
      source = create_run(group_uuid: "g-source", cell_id: "cell-a")
      dispatch_to(source, "cell-b", runnable_type)
      dispatch_to(source, "cell-gone", runnable_type)

      get :new, params: { source_run_id: source.id }

      expect(ticked_cells).to eq(%w[cell-b])
    end

    it "keeps the defaults for a run that arrived from another cell" do
      source =
        create_run(group_uuid: "g-source", cell_id: "cell-a", origin: :remote, origin_cell_id: "cell-b")

      get :new, params: { source_run_id: source.id }

      expect(multi_cell_box["checked"]).to be_present
      expect(ticked_cells).to eq(%w[cell-b cell-c])
      expect(linked_box["checked"]).to be_present
    end

    it "keeps the defaults when the source run does not exist" do
      get :new, params: { source_run_id: 999_999 }

      expect(multi_cell_box["checked"]).to be_present
      expect(ticked_cells).to eq(%w[cell-b cell-c])
      expect(linked_box["checked"]).to be_present
    end
  end

  describe DataDrip::BackfillRunsController, type: :controller do
    let!(:backfiller) { User.create!(name: "Suzie") }

    def create_run(attributes = {})
      DataDrip::BackfillRun.create!(
        {
          backfill_class_name: "AddRoleToEmployee",
          batch_size: 100,
          start_at: 1.hour.from_now,
          backfiller: backfiller
        }.merge(attributes)
      )
    end

    it_behaves_like "a form that copies the cells of the source run", :backfill
  end

  describe DataDrip::ScriptRunsController, type: :controller do
    let!(:backfiller) { User.create!(name: "Suzie") }

    def create_run(attributes = {})
      DataDrip::ScriptRun.create!(
        {
          script_class_name: "GreetEmployees",
          inputs: { greeting: "Hello", dry_run: "1" },
          start_at: 1.hour.from_now,
          backfiller: backfiller
        }.merge(attributes)
      )
    end

    it_behaves_like "a form that copies the cells of the source run", :script
  end
end
