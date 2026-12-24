# frozen_string_literal: true

module DataDrip
  class BackfillRunsController < DataDrip.base_controller_class.constantize
    include DataDrip::Paginatable
    include DataDrip::BackfillerContext
    include DataDrip::MultiCellContext

    layout "data_drip/layouts/application"
    helper_method :backfill_class_names
    helper DataDrip::BackfillRunsHelper

    def index
      @current_tab = params[:tab] || "my_runs"
      @query = params[:q].to_s.strip
      @status_filter =
        params[:status].presence_in(DataDrip::BackfillRun.statuses.keys)

      runs = DataDrip::BackfillRun.all
      my_runs = runs.where(backfiller: find_current_backfiller)

      @my_runs_count = my_runs.count
      @all_runs_count = runs.count

      @stats = {
        running: runs.running.count,
        enqueued: runs.enqueued.count,
        failed_recently: runs.failed.where(updated_at: 7.days.ago..).count,
        completed_recently: runs.completed.where(updated_at: 7.days.ago..).count
      }

      base_scope = @current_tab == "my_runs" ? my_runs : runs
      if @query.present?
        base_scope =
          base_scope.where(
            "backfill_class_name LIKE ?",
            "%#{DataDrip::BackfillRun.sanitize_sql_like(@query)}%"
          )
      end
      base_scope = base_scope.where(status: @status_filter) if @status_filter

      pagination_data =
        paginate_collection(base_scope.order(created_at: :desc), per_page: 10)

      @backfill_runs = pagination_data[:collection]
      @pagination = pagination_data
      @groups = DataDrip::MultiCellGroup.preload_for(@backfill_runs)
    end

    def new
      @source_run = DataDrip::BackfillRun.find_by(id: params[:source_run_id])
      @cell_selection = DataDrip::CellSelection.from_run(@source_run)
      @run =
        if @source_run
          DataDrip::BackfillRun.new(
            {
              backfill_class_name: @source_run.backfill_class_name,
              batch_size: @source_run.batch_size,
              amount_of_elements: @source_run.amount_of_elements,
              options: copied_options(@source_run)
            }.merge(copied_max_parallel_batches(@source_run))
          )
        else
          DataDrip::BackfillRun.new
        end
      @recent_backfill_class_names = recent_backfill_class_names
    end

    def create
      if params[:backfill_run][:start_at].present?
        user_timezone = params[:user_timezone].presence || @user_timezone

        if user_timezone.present?
          Time.use_zone(user_timezone) do
            local_time = Time.zone.parse(params[:backfill_run][:start_at])
            params[:backfill_run][:start_at] = local_time.utc if local_time
          end
        end
      else
        # "Run immediately" — the schedule field is disabled and not submitted.
        params[:backfill_run][:start_at] = Time.current
      end

      @run =
        DataDrip::BackfillRun.new(
          backfill_run_params.merge(backfiller: find_current_backfiller)
        )

      if save_new_run(@run)
        notice =
          if @run.start_at <= 1.minute.from_now
            "Backfill job for #{@run.backfill_class_name} has been enqueued and will start shortly."
          else
            local_time = @run.start_at.in_time_zone(@user_timezone)
            "Backfill job for #{@run.backfill_class_name} has been enqueued. Will run at #{local_time.strftime("%d-%m-%Y, %H:%M:%S %Z")}."
          end

        redirect_to backfill_runs_path(tab: "my_runs"), notice: notice
      else
        render :new, status: :unprocessable_entity
      end
    end

    def show
      @backfill_run = DataDrip::BackfillRun.find(params[:id])
      load_cell_fanout(@backfill_run, opening: true)

      batch_scope = @backfill_run.batches
      batch_scope = batch_scope.failed if params[:batch_status] == "failed"

      batch_pagination_data =
        paginate_collection(
          batch_scope.order(created_at: :desc),
          per_page: 20,
          page_param: :batch_page
        )

      @batches = batch_pagination_data[:collection]
      @batch_pagination = batch_pagination_data
    end

    def destroy
      @backfill_run = DataDrip::BackfillRun.find(params[:id])
      # Only the run's author may delete it, and only before it has started
      # running — once it has run we keep it as history.
      if !@backfill_run.manageable_by?(find_current_backfiller)
        flash[:alert] = "You can only delete backfill runs you created."
        return redirect_to backfill_runs_path(tab: params[:tab] || "my_runs")
      end
      if !@backfill_run.deletable?
        flash[:alert] = "Backfill run can only be deleted before it has run."
        return redirect_to backfill_runs_path(tab: params[:tab] || "my_runs")
      end

      fanout = delete_remote_legs(@backfill_run) if @backfill_run.multi_cell_run?

      # A leg we could not reach is still scheduled to run in its own cell.
      # Destroying the coordinator's run and its dispatch records would erase
      # the only place that leg is visible or stoppable from, so the deletion is
      # refused until every cell has answered.
      if fanout && !fanout.all_ok?
        flash[:alert] =
          "Backfill run not deleted — its remote legs are still scheduled. #{fanout.message}"
        return redirect_to backfill_run_path(@backfill_run)
      end

      @backfill_run.dispatches.destroy_all if @backfill_run.multi_cell_run?
      @backfill_run.destroy!
      flash[:notice] =
        [ "Backfill run has been deleted.", fanout&.message ].compact.join(" ")
      redirect_to backfill_runs_path(tab: params[:tab] || "my_runs")
    end

    def stop
      @backfill_run = DataDrip::BackfillRun.find(params[:id])
      if !@backfill_run.manageable_by?(find_current_backfiller)
        flash[:alert] = "You can only stop backfill runs you created."
      elsif params[:cell_id].present?
        stop_remote_leg(@backfill_run, params[:cell_id])
      elsif @backfill_run.stoppable? || @backfill_run.group.remote_legs_stoppable?
        # The group is stopped as a whole: this cell's run may already have
        # finished, or not started yet, while other cells are still working.
        local_note =
          if @backfill_run.stoppable?
            @backfill_run.stopped!
            "Backfill run has been stopped."
          end
        remote_note = stop_remote_legs(@backfill_run).message if @backfill_run.multi_cell_run?
        flash[:notice] = [ local_note, remote_note ].compact.join(" ")
      else
        flash[:alert] = "Backfill run is not currently running."
      end

      redirect_to backfill_run_path(@backfill_run)
    end

    def retry_failed_batches
      @backfill_run = DataDrip::BackfillRun.find(params[:id])

      # A remote leg is retried in its own cell, on behalf of the operator
      # acting here; that cell's Cell API applies its ownership rule.
      if params[:cell_id].present?
        if @backfill_run.manageable_by?(find_current_backfiller)
          retry_remote_failed_batches(@backfill_run, params[:cell_id])
        else
          flash[:alert] = "You can only retry batches of runs you created."
        end
        return redirect_to backfill_run_path(@backfill_run)
      end

      if @backfill_run.retryable?
        resumed = @backfill_run.planning_failed?
        count = @backfill_run.retry_failed_batches!
        flash[:notice] = [
          ("Re-enqueued #{count} failed #{count == 1 ? "batch" : "batches"}." if count.positive?),
          ("Resumed planning the rest of the run." if resumed)
        ].compact.join(" ")
      else
        flash[:alert] = "This run has no failed batches to retry."
      end

      redirect_to backfill_run_path(@backfill_run)
    end

    # Re-delivers a failed dispatch to its cell (e.g. after the target cell
    # caught up on a deploy).
    def retry_dispatch
      @backfill_run = DataDrip::BackfillRun.find(params[:id])
      dispatch = @backfill_run.dispatches.failed.find_by(cell_id: params[:cell_id])

      if !@backfill_run.manageable_by?(find_current_backfiller)
        flash[:alert] = "You can only retry dispatches of runs you created."
      elsif dispatch.nil?
        flash[:alert] = "No failed dispatch for that cell."
      else
        dispatch.retry!
        flash[:notice] = "Dispatch to #{dispatch.cell_id} re-enqueued."
      end

      redirect_to backfill_run_path(@backfill_run)
    end

    def updates
      @backfill_run = DataDrip::BackfillRun.find(params[:id])
      load_cell_fanout(@backfill_run)

      batches =
        @backfill_run.batches.order(created_at: :desc).limit(20)

      cells_html =
        if @dispatches.any?
          render_to_string(
            partial: "data_drip/shared/cells",
            locals: {
              run: @backfill_run,
              dispatches: @dispatches
            },
            formats: [ :html ]
          )
        end

      render json: {
               status: @group.status,
               active: @cells_active,
               cells_html: cells_html,
               status_html: helpers.status_tag(@group.status),
               progress_html:
                 render_to_string(
                   partial: "progress",
                   locals: {
                     backfill_run: @backfill_run
                   },
                   formats: [ :html ]
                 ),
               batches_meta_html:
                 render_to_string(
                   partial: "batches_meta",
                   locals: {
                     backfill_run: @backfill_run,
                     batch_status: nil
                   },
                   formats: [ :html ]
                 ),
               batches_html:
                 render_to_string(
                   partial: "batches_table",
                   locals: {
                     batches: batches
                   },
                   formats: [ :html ]
                 )
             }
    end

    def set_timezone
      session[:user_timezone] = params[:timezone] if params[:timezone].present?
      respond_to do |format|
        format.json { render json: { success: true } }
        format.html { redirect_back_or_to(backfill_runs_path) }
      end
    end

    def backfill_options
      backfill_class_name = params[:backfill_class_name]

      if backfill_class_name.blank?
        render json: { html: "" }
        return
      end

      backfill_class =
        DataDrip.all.find { |klass| klass.name == backfill_class_name }

      if backfill_class.nil?
        render json: { html: "" }
        return
      end

      # Create a temporary backfill run to use with the helper
      temp_run =
        DataDrip::BackfillRun.new(
          backfill_class_name: backfill_class_name,
          options: {}
        )

      html = helpers.backfill_option_inputs(temp_run)

      # The form pre-fills the class's parallel batches limit; the operator
      # can lower or raise it for this run, or set 0 for no limit.
      render json: {
        html: html,
        max_parallel_batches: backfill_class.max_parallel_batches
      }
    end

    private

    # Stops every leg, delivered or not. Undelivered dispatches are cancelled
    # first, so they are never (re)delivered and one already in flight is
    # stopped by the dispatcher when it lands. Reading the legs back afterwards
    # catches any delivery that completed in between. A cancelled leg may still
    # have landed (a read timeout after the cell committed the run), so the
    # cell is asked what it holds for the group, as delete does.
    def stop_remote_legs(run)
      actor_id = acting_backfiller_id
      run.dispatches
        .where(status: DataDrip::CellDispatch::UNDELIVERED_STATUSES)
        .update_all(status: DataDrip::CellDispatch.statuses[:cancelled], updated_at: Time.current)
      legs = run.dispatches.to_a
      landed = Concurrent::Map.new
      stopped = Concurrent::Map.new

      result =
        fanout_to(legs) do |dispatch|
          remote_run_id = dispatch.remote_run_id.presence || landed_run_id(run, dispatch)
          next [ true, nil ] if remote_run_id.nil?

          landed[dispatch.cell_id] = remote_run_id
          response =
            cell_client.stop_backfill_run(
              cell_id: dispatch.cell_id,
              run_id: remote_run_id,
              acting_backfiller_id: actor_id
            )
          stopped[dispatch.cell_id] = response.body if response.success?
          # A cell whose leg already finished (409) has nothing left to stop.
          ok = response.success? || response.status == 409
          [ ok, ok ? nil : cell_api_error_detail(response) ]
        end

      # Recorded here rather than in the fan-out: its blocks run on pool threads.
      # A cancelled dispatch whose leg turns out to have landed is delivered
      # from here on, whatever the stop answered: it keeps being polled and its
      # card shows the leg's real state — stopped, or still running if the stop
      # did not get through — instead of claiming the run never reached that
      # cell while it runs there unseen.
      legs.each do |dispatch|
        remote_run_id = landed[dispatch.cell_id]
        next if remote_run_id.nil?

        unless dispatch.dispatched?
          dispatch.update!(status: :dispatched, remote_run_id: remote_run_id)
        end
        snapshot = stopped[dispatch.cell_id]
        dispatch.record_run!(snapshot) if snapshot
      end
      result
    end

    def stop_remote_leg(run, cell_id)
      dispatch = find_dispatched_dispatch(run, cell_id)
      if dispatch.nil?
        flash[:alert] = "No dispatched run for cell #{cell_id}."
        return
      end

      response =
        cell_client.stop_backfill_run(
          cell_id: dispatch.cell_id,
          run_id: dispatch.remote_run_id,
          acting_backfiller_id: acting_backfiller_id
        )
      if response.success?
        dispatch.record_run!(response.body)
        flash[:notice] = "Run stopped in #{cell_id}."
      else
        flash[:alert] =
          "Could not stop the run in #{cell_id}: #{cell_api_error_detail(response)}."
      end
    rescue DataDrip::CellTransport::Error => e
      flash[:alert] = "Could not reach #{cell_id}: #{e.message}"
    end

    def retry_remote_failed_batches(run, cell_id)
      dispatch = find_dispatched_dispatch(run, cell_id)
      if dispatch.nil?
        flash[:alert] = "No dispatched run for cell #{cell_id}."
        return
      end

      response =
        cell_client.retry_failed_batches(
          cell_id: dispatch.cell_id,
          run_id: dispatch.remote_run_id,
          acting_backfiller_id: acting_backfiller_id
        )
      if response.success?
        # The leg is running again. Recording that now is what resumes polling
        # it; its cached "failed" would otherwise stand until the next refresh.
        dispatch.record_run!(response.body)
        flash[:notice] = "Retried the run in #{cell_id}."
      else
        flash[:alert] =
          "Could not retry batches in #{cell_id}: #{cell_api_error_detail(response)}."
      end
    rescue DataDrip::CellTransport::Error => e
      flash[:alert] = "Could not reach #{cell_id}: #{e.message}"
    end

    def backfill_run_params
      permitted = %i[backfill_class_name batch_size start_at amount_of_elements]
      if DataDrip::BackfillRun.max_parallel_batches_supported?
        permitted << :max_parallel_batches
      end
      params.require(:backfill_run).permit(*permitted, options: {})
    end

    # "Run again" pre-fills the limit the source run has now: its override if
    # it had one, else its class's current one, as picking the class would.
    # Blank when neither has a limit; 0 only when the run lifted its class's
    # limit, since a blank field would bring the class's back. A value equal
    # to the class's is dropped on create, so an un-overridden run stays that
    # way. Without the column there is nowhere to put it.
    def copied_max_parallel_batches(source_run)
      return {} unless DataDrip::BackfillRun.max_parallel_batches_supported?

      limit = source_run.parallel_batches_limit
      limit ||= 0 unless source_run.backfill_class&.max_parallel_batches.nil?
      { max_parallel_batches: limit }
    end

    def backfill_class_names
      # compact drops anonymous backfill subclasses (nil name), which would
      # otherwise blow up the sort.
      @backfill_class_names ||= DataDrip.all.map(&:name).compact.uniq.sort
    end

    # The current user's most-recently-run classes (that still exist), surfaced
    # at the top of the class picker for quick reselection.
    def recent_backfill_class_names(limit: 6)
      available = backfill_class_names
      DataDrip::BackfillRun
        .where(backfiller: find_current_backfiller)
        .group(:backfill_class_name)
        .maximum(:created_at)
        .sort_by { |_name, run_at| -run_at.to_i }
        .map(&:first)
        .select { |name| available.include?(name) }
        .first(limit)
    end

    # Slices the source run's options down to the attributes the backfill
    # class currently declares, so a class whose options changed since the
    # source run doesn't resurrect a now-unknown attribute
    # (BackfillRun#validate_options_are_known would reject it on save).
    def copied_options(source_run)
      options_class = source_run.backfill_class&.backfill_options_class
      return {} unless options_class

      (source_run.options || {}).stringify_keys.slice(
        *options_class.attribute_types.keys
      )
    end
  end
end
