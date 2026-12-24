# frozen_string_literal: true

module DataDrip
  class CellSelection
    attr_reader :remote_cell_ids, :linked_cell_ids

    def self.from_run(run)
      return nil if run.nil? || run.remote? || !DataDrip.dispatching?

      dispatched = run.dispatches.pluck(:cell_id)

      new(
        remote_cell_ids: DataDrip.multi_cell? ? dispatched & DataDrip.remote_cell_ids : [],
        linked_cell_ids: dispatched & DataDrip.linked_cell_ids,
        current_cell: !run.skipped?
      )
    end

    def initialize(remote_cell_ids:, linked_cell_ids:, current_cell:)
      @remote_cell_ids = remote_cell_ids
      @linked_cell_ids = linked_cell_ids
      @current_cell = current_cell
    end

    def current_cell?
      @current_cell
    end

    def multi_cell?
      remote_cell_ids.any? || !current_cell?
    end
  end
end
