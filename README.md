# DataDrip

DataDrip is a Rails engine that provides a robust framework for running data backfills and migrations in your Rails application. It offers a web interface to monitor, schedule and manage batch processing jobs with built-in error handling and progress tracking.

## Features

- 🔄 **Batch Processing**: Process large datasets in configurable batches to avoid memory issues
- 📊 **Web Interface**: Monitor backfill progress with a built-in dashboard
- ⏰ **Scheduled Execution**: Schedule backfills to run at specific times
- 🛡️ **Error Handling**: Comprehensive error tracking and recovery
- 🔧 **Flexible Processing**: Choose between batch-level or element-level processing
- 📈 **Progress Tracking**: Real-time progress updates and batch monitoring
- 🎯 **Scoped Processing**: Define custom scopes for targeted data processing

## Installation

Add DataDrip to your application's Gemfile:

```ruby
gem 'data_drip'
```

Then execute:

```bash
bundle install
```

Run the installation generator:

```bash
rails generate data_drip:install
```

This will:

- Mount the DataDrip engine at `/data_drip` in your routes
- Create the `app/backfills` directory
- Generate and run migrations for `data_drip_backfill_runs` and `data_drip_backfill_run_batches` tables

### Upgrading

If you installed DataDrip before the `backfiller_name` column existed, add it with:

```bash
rails generate data_drip:add_backfiller_name
```

This snapshots the backfiller's display name onto each run so it is preserved even if the backfiller record is later deleted.

To record failure details (exception class, backtrace, failing record) and the `log` output of each batch on an older install:

```bash
rails generate data_drip:add_batch_diagnostics
```

Until it runs, batches keep working and show only the error message, and `log` lines go to the Rails log.

To choose the parallel batches limit per run in the new-run form on an older install:

```bash
rails generate data_drip:add_max_parallel_batches
```

Until it runs, the field is hidden and every run uses its class's `max_parallel_batches`. After it runs, nothing changes for a run unless someone sets a different limit for it in the form: the column stays empty, and an empty column means the class's limit, read live as before.

To add the performance indexes to an older install (composite indexes on the runs list and per-run batch queries):

```bash
rails generate data_drip:add_performance_indexes
```

If your scripts hit `Data too long for column 'output'` on MySQL, widen the script run log column (the original migration created a 64KB `TEXT`):

```bash
rails generate data_drip:widen_script_run_output
```

## Requirements

- **Ruby**: >= 3.1.0
- **Rails**: >= 7.1
- **Dependencies**:
  - `importmap-rails` >= 1.2.1
  - `stimulus-rails` >= 1.0
  - `turbo-rails`

## Configuration

DataDrip can be configured to work with your application's authentication and authorization system. While the gem works out of the box with standard Rails conventions, you may need to customize these settings to match your application's architecture.

### Setting Up the Initializer (Optional)

Create a DataDrip initializer file to customize the gem's behavior:

```ruby
# config/initializers/data_drip.rb

Rails.application.configure do
  # The model class that represents users who can run backfills
  DataDrip.backfiller_class = 'Access'  # default: "::User"

  # The attribute on the backfiller model to display the user's name
  DataDrip.backfiller_name_attribute = 'first_name'  # default: :name

  # The controller method that returns the current authenticated user
  DataDrip.current_backfiller_method = :current_access  # default: :current_user

  # The base controller class that DataDrip controllers should inherit from
  DataDrip.base_controller_class = 'ApiController'  # default: "::ApplicationController"

  # The base job class that DataDrip jobs should inherit from
  DataDrip.base_job_class = '::ApplicationJob'  # default: "ActiveJob::Base"

  # The Active Job queue for the parent Dripper job (default: ENV["DATA_DRIP_QUEUE"] or :data_drip)
  DataDrip.queue_name = :backfills

  # The Active Job queue for the child DripperChild job (default: ENV["DATA_DRIP_CHILD_QUEUE"] or :data_drip_child)
  DataDrip.child_queue_name = :backfills_child

  # The class that handles lifecycle hooks for backfill runs and batches
  DataDrip.hooks_handler_class_name = 'HookHandler'  # default: nil

  # Optional: Sleep time between batches in seconds (default: 5)
  DataDrip.sleep_time = 0.5
end
```

### Configuration Options Explained

- **`backfiller_class`**: The ActiveRecord model that represents the user running backfills. This model will be referenced in the `data_drip_backfill_runs` table to track who initiated each backfill.

- **`backfiller_name_attribute`**: The attribute on your backfiller model that contains the user's display name. This is used in the web interface to show who is running or has run backfills.

- **`current_backfiller_method`**: The method name that your base controller uses to get the currently authenticated user. DataDrip controllers will call this method to determine who is creating backfills.

- **`base_controller_class`**: The controller class that DataDrip's controllers should inherit from. This is crucial for ensuring that DataDrip controllers have access to your application's authentication, authorization, and other controller concerns.

- **`base_job_class`**: The base job class that DataDrip's job classes (`Dripper` and `DripperChild`) should inherit from. This allows you to use a custom job class instead of the default `ActiveJob::Base`. Useful if your application has a custom job base class with additional functionality or configuration. The class must be a subclass of `ActiveJob::Base`.

- **`queue_name`**: The Active Job queue for the parent `Dripper` job. Defaults to `ENV["DATA_DRIP_QUEUE"]` if set, otherwise `:data_drip`. Resolved dynamically at enqueue time, so changes take effect immediately without restarting workers. Can also be configured via the `DATA_DRIP_QUEUE` environment variable.

- **`child_queue_name`**: The Active Job queue for the `DripperChild` batch job. Defaults to `ENV["DATA_DRIP_CHILD_QUEUE"]` if set, otherwise `:data_drip_child`. This is separate from `queue_name` so you can route parent and child jobs to different queues for priority or resource management.

- **`hooks_handler_class_name`**: The name of the class that handles lifecycle hooks for backfill runs and batches. When configured, this class will receive callbacks when backfills change status (e.g., `on_run_completed`, `on_batch_failed`). This is useful for sending notifications, tracking metrics, or integrating with external systems. See the [Hooks](#hooks) section for more details.

This configuration is particularly useful when your application uses custom authentication systems, non-standard naming conventions, or when you need DataDrip to integrate with existing API controllers or admin interfaces.

## How a run is planned

The `Dripper` job turns a run into batches by paging through the scope's primary keys, 10,000 ids per query (`SELECT id … WHERE id > <last planned id> ORDER BY id LIMIT 10000`), and cutting each page into batches of `batch_size`. Each page is committed on its own, so its children are enqueued while the rest of the scope is still being planned.

- **Exact batches.** Each batch covers the ids of `batch_size` records that matched the scope, so sparse scopes (one company out of a large table) never produce empty batches, and `total_count` is the exact number of planned records.
- **Restart-safe.** If the worker dies mid-planning (a deploy restarting the queue), the retried job resumes after the last planned batch instead of leaving the run in `running` with no batches. A run is still planning while it is `running` without a `total_count`; it does not settle until planning has finished, even if every batch created so far is done.
- **`amount_of_elements`** caps the number of planned records, i.e. the first N matching ids.

## Limiting parallelism

Every batch of a run is enqueued as soon as the dripper creates it, so a run with 200 batches occupies up to 200 worker threads at once. When batches serialize on one shared resource anyway (a global lock, a single external system), declare how many may be in flight:

```ruby
class RebuildSearchIndex < DataDrip::Backfill
  # Children run one at a time; the finishing child enqueues the next pending batch.
  def self.max_parallel_batches
    1
  end
end
```

The default (`nil`) keeps the unlimited behaviour. "Retry failed batches" respects the limit too.

The new-run form has a **Maximum parallel batches** field, pre-filled with the class's `max_parallel_batches` when you pick a backfill. Change it to use a different limit for that run, or enter `0` to run without one. A blank field uses the class's limit. Only a limit that differs from the class's is stored on the run, and "Run again" copies it. Every other run, including runs created in code, follows its class's `max_parallel_batches` live, so changing it (in a deploy, or through config the method reads) applies to runs in flight as it always has.

## Hooks

DataDrip provides a powerful hooks system that allows you to respond to lifecycle events during backfill execution. Hooks are triggered when backfill runs or batches change status, enabling you to integrate with external systems, send notifications, track metrics, or perform any custom logic.

### Setting Up a Global Hook Handler

The recommended approach is to create a global hook handler class that responds to lifecycle events across all backfills.

First, configure the hook handler in your initializer:

```ruby
# config/initializers/data_drip.rb
DataDrip.hooks_handler_class_name = 'HookHandler'
```

Then create your hook handler class:

```ruby
# app/services/hook_handler.rb
class HookHandler
  # Run hooks - triggered when a BackfillRun changes status
  def self.on_run_pending(run)
    # Called when a run is created
  end

  def self.on_run_enqueued(run)
    # Called when a run is enqueued for execution
    # Example: Track metrics
    Metrics.increment('backfill.enqueued', tags: { backfill: run.backfill_class_name })
  end

  def self.on_run_running(run)
    # Called when a run starts processing
  end

  def self.on_run_completed(run)
    # Called when a run completes successfully
    # Example: Send notification
    SlackNotifier.notify("Backfill #{run.backfill_class_name} completed!")
  end

  def self.on_run_failed(run)
    # Called when a run fails
    # Example: Send error alert
    ErrorTracker.notify("Backfill failed: #{run.error_message}")
  end

  def self.on_run_stopped(run)
    # Called when a run is manually stopped
  end

  # Batch hooks - triggered when a BackfillRunBatch changes status
  def self.on_batch_pending(batch)
    # Called when a batch is created
  end

  def self.on_batch_enqueued(batch)
    # Called when a batch is enqueued
  end

  def self.on_batch_running(batch)
    # Called when a batch starts processing
  end

  def self.on_batch_completed(batch)
    # Called when a batch completes
    # Example: Update progress tracking
    ProgressTracker.update(batch.backfill_run_id, batch.id)
  end

  def self.on_batch_failed(batch)
    # Called when a batch fails
  end

  def self.on_batch_stopped(batch)
    # Called when a batch is stopped
  end
end
```

**Note:** You can implement any logic inside these hooks, such as sending Slack messages, tracking metrics in DataDog, updating external systems, or logging to custom services.

### Available Hooks

DataDrip provides hooks for both backfill runs (entire backfill execution) and batches (individual batch processing):

#### Run Hooks

These hooks receive a `BackfillRun` object as a parameter:

| Hook               | Triggered When                    |
| ------------------ | --------------------------------- |
| `on_run_pending`   | Run is created                    |
| `on_run_enqueued`  | Run is enqueued for execution     |
| `on_run_running`   | Run starts processing batches     |
| `on_run_completed` | All batches complete successfully |
| `on_run_failed`    | Run encounters an error           |
| `on_run_stopped`   | Run is manually stopped           |

#### Batch Hooks

These hooks receive a `BackfillRunBatch` object as a parameter:

| Hook                 | Triggered When                   |
| -------------------- | -------------------------------- |
| `on_batch_pending`   | Batch is created                 |
| `on_batch_enqueued`  | Batch is enqueued for processing |
| `on_batch_running`   | Batch starts processing records  |
| `on_batch_completed` | Batch completes successfully     |
| `on_batch_failed`    | Batch encounters an error        |
| `on_batch_stopped`   | Batch is stopped                 |

### Per-Backfill Hooks

You can also define hooks directly in your backfill classes for backfill-specific behavior. These hooks take precedence over the global handler:

```ruby
class SendWelcomeEmails < DataDrip::Backfill
  def scope
    User.where(welcome_email_sent: false)
  end

  def process_batch(batch)
    batch.each { |user| WelcomeMailer.send_welcome(user).deliver_later }
    batch.update_all(welcome_email_sent: true)
  end

  # Backfill-specific hook
  def self.on_run_completed(run)
    AdminMailer.backfill_summary(run).deliver_now
  end

  def self.on_batch_completed(batch)
    # Track progress for this specific backfill
    Rails.logger.info("Sent #{batch.batch_size} welcome emails")
  end
end
```

### Hook Precedence

When a status change occurs, DataDrip checks for hooks in the following order:

1. **Backfill class hooks** - If the backfill class defines the hook method, it will be called
2. **Global handler hooks** - If the backfill class doesn't define the hook and a global handler is configured, the handler's method will be called

This allows you to provide default behavior in the global handler while still allowing individual backfills to override specific hooks when needed.

## Creating Backfills

Generate a new backfill:

```bash
rails generate data_drip:backfill FixUserEmails
```

You can add the --sorbet flag to implement sorbet in your backfills.

This creates a backfill class in `app/backfills/fix_user_emails.rb`:

```ruby
class FixUserEmails < DataDrip::Backfill
  # Define the scope of records to process
  def scope
    User.where(email_verified: false)
  end

  # Option 1: Process entire batches (recommended for simple updates)
  def process_batch(batch)
    batch.update_all(email_verified: true)
  end

  # Option 2: Process individual elements (for complex logic)
  def process_element(element)
    element.update!(email_verified: true)
  end
end
```

### Adding Options to Backfills

You can make your backfills configurable by adding attributes that users can set when creating a backfill run. This allows for dynamic filtering and lets you customize your backfill runs:

```ruby
class AddRoleToEmployee < DataDrip::Backfill
  # Define configurable attributes
  attribute :age, :integer
  attribute :name, :string
  attribute :department, :string, required: true
  attribute :active_only, :boolean, default: true

  def scope
    scope = Employee.where(role: nil)

    # Now you can use the attributes to filter the scope dynamically
    scope = scope.where(age: age) if age.present?
    scope = scope.where(name: name) if name.present?
    scope = scope.where(department: department) if department.present?
    scope = scope.where(active: true) if active_only

    scope
  end

  def process_batch(batch)
    batch.update_all(role: 'intern')
  end
end
```

When creating a backfill run through the form in the UI, you will see form fields for each attribute, allowing you to customize the backfill's behavior without modifying code.
This way, it's easy to create a backfill run for different scenarios with different scopes.

#### Required Options

By default every option is optional. Pass `required: true` to make an option mandatory:

```ruby
attribute :department, :string, required: true
```

A run cannot be created while a required option is blank — the form marks the field as required (both visually and with the native `required` attribute), and the server rejects the run with a validation error, so runs created programmatically are covered too. For `:boolean` attributes, `false` counts as answered; only a missing value is rejected.

#### Supported Attribute Types

DataDrip supports various attribute types that automatically generate appropriate form fields:

- **`:string`** - Text input field
- **`:integer`** - Number input (whole numbers)
- **`:decimal`** / **`:float`** - Number input with decimal support
- **`:boolean`** - Checkbox
- **`:date`** - Date picker
- **`:time`** - Time picker
- **`:datetime`** - Date and time picker
- **`:enum`** - Searchable checkbox list of the given `values:` (an array, or a lambda that returns one); the attribute holds the ticked values as a comma-separated string. A fresh form ticks the values of its `default:` (a comma-separated string), or all of them when it declares none. Pass `multiple: false` for a dropdown that picks a single value:

```ruby
attribute :regions, :enum, values: %w[eu us apac]
attribute :statuses, :enum, values: %w[open in_review closed], default: "open,in_review"
attribute :mode, :enum, values: %w[dry_run apply], multiple: false, required: true, default: "dry_run"
```

A single-choice option offers a blank choice when it is optional, or when it is required and its current value is not one of the choices (no `default:`, a mistyped one, or a stale value brought by **Run again**), so nobody runs the first value without picking it. An optional one left blank arrives as `""`, and its `default:` does not re-apply.

### Backfill Structure

Every backfill must inherit from `DataDrip::Backfill` and implement:

1. **`scope`** - Returns an ActiveRecord relation of records to process
2. **Either `process_batch` OR `process_element`** (not both):
   - `process_batch(batch)` - Processes entire batches at once (more efficient)
   - `process_element(element)` - Processes individual records (more flexible)

### Errors and output

Batches are **fail-fast**: the first exception stops the batch, and the records after it in that batch are left unprocessed until the batch is retried (a retry runs the whole batch again, so keep backfills idempotent). Other batches of the run keep going.

The run page shows each failed batch's error right under it: the message, the exception class, the backtrace and, for backfills that implement `process_element`, the id of the record that raised. A backfill that overrides `process_batch` handles the batch as a whole, so only its record range is known.

Call `log` from a backfill to write to the output of the batch being processed. Each batch's output is shown under it on the run page (opened by default next to an error), whether the batch failed or not, and is capped at 1MB per batch:

```ruby
def process_element(company)
  checks = company.missing_default_checks
  log("company ##{company.id}: creating #{checks.size} checks")
  checks.each(&:save!)
end
```

### Examples

#### Simple Update (Batch Processing)

```ruby
class AddDefaultRoleToUsers < DataDrip::Backfill
  def scope
    User.where(role: nil)
  end

  def process_batch(batch)
    batch.update_all(role: 'member')
  end
end
```

## Using DataDrip

### Web Interface

Navigate to `/data_drip/backfill_runs` in your application to access the DataDrip dashboard where you can:

- View all available backfills
- Create new backfill runs with configurable options
- Monitor progress live (progress bars, throughput, estimated time remaining)
- Filter runs by class name and status
- Inspect each failed batch's error (message, class, backtrace, failing record), each batch's logged output, and retry failed batches
- Stop running backfills
- Schedule backfills for future execution

When creating a new backfill run, the interface dynamically generates form fields based on the attributes defined in your backfill class, making it easy to customize each run without code changes.

The interface supports light and dark mode (following the OS preference) and ships as precompiled CSS inside the gem — host applications need no Node, Tailwind, or any other frontend tooling.

The compiled stylesheet is served directly by the engine (`GET /data_drip/tailwind.css`, handled by `DataDrip::AssetsController`) and is deliberately **not** routed through the host's asset pipeline. Tailwind v4 output uses modern CSS (cascade layers, `oklch()`, media query range syntax) that a libsass/SassC-based Sprockets pipeline cannot parse — and such hosts recompress every CSS asset through SassC — so keeping the CSS out of the pipeline makes DataDrip work identically under Sprockets, Propshaft, or no asset pipeline at all. No `config.assets.precompile` entry is required on the host.

## Development

The UI is styled with Tailwind CSS v4, compiled at development time and checked in as `app/assets/stylesheets/data_drip/tailwind.css`:

```bash
bin/tailwind                     # watch mode while working on views
bundle exec rake data_drip:css   # one-shot build
```

Both commands install the pinned toolchain from `package.json` on first use (Node is only needed to develop the gem itself). CI fails if the compiled CSS is out of date with the views.

To play with the UI locally, boot the dummy app and visit `http://localhost:3000/data_drip/backfill_runs`:

```bash
bin/dev
```

To exercise [multi-cell runs](#multi-cell-deployments), boot the dummy app as several cells instead. Each cell is its own server with its own database, and they reach each other through the Cell API on localhost:

```bash
bin/dev-cells                   # cell-a on :3000, cell-b on :3001, cell-c on :3002
CELL_IDS=eu,us bin/dev-cells    # choose the cells (and CELLS_BASE_PORT the first port)
```

Each cell seeds a user with an id from its own range and one employee only it has, so a run's results differ per cell.

## Scripts

Besides backfills, DataDrip can run **scripts**: arbitrary one-shot pieces of code with typed inputs, triggered from the web UI. Unlike backfills there is no collection to iterate — a script runs once, in a background job, and everything it logs is stored and shown live in the UI.

Every script run is recorded permanently in the `data_drip_script_runs` table: who triggered it, the inputs given, the full log output, any error (message and backtrace), and created/started/finished timestamps.

### Installing

Fresh installs of DataDrip get everything through `rails generate data_drip:install`. If you installed DataDrip before scripts existed, run the upgrade generator:

```bash
rails generate data_drip:install_scripts
```

This creates the `app/scripts` directory and the `data_drip_script_runs` migration.

### Output size

Everything a script logs is appended to `data_drip_script_runs.output`, a `MEDIUMTEXT` column on MySQL (16MB) and unbounded `text` elsewhere. DataDrip caps a single run's log at 1MB: past that, further lines are dropped and the log ends with `[output truncated: ...]`. Installs created before the column was widened should run `rails generate data_drip:widen_script_run_output`, otherwise MySQL rejects the write at 64KB with `Data too long for column 'output'`.

### Creating Scripts

Generate a new script:

```bash
rails generate data_drip:script BackfillCompanyTimezones
```

A script declares its inputs with the `input` DSL and implements a single `call` method:

```ruby
# app/scripts/backfill_company_timezones.rb
class BackfillCompanyTimezones < DataDrip::Script
  description "Recomputes the timezone of a company from its address."

  input :company_id, :integer, required: true
  input :mode, :enum, values: %w[fast thorough], required: true
  input :dry_run, :boolean, default: true
  input :effective_date, :date

  def call
    company = Company.find(company_id)
    log "Recomputing timezone for #{company.name} (mode: #{mode})"

    timezone = TimezoneResolver.call(company.address, mode: mode)

    if dry_run
      log "[dry run] would set timezone to #{timezone}"
    else
      company.update!(timezone: timezone)
      log "Timezone updated to #{timezone}"
    end
  end
end
```

- **`description`** is shown in the UI so other developers know what the script does.
- **`input name, type, default:, required:`** declares a typed input. The UI form is generated automatically from these declarations, values are coerced to the declared type, and `required: true` inputs are validated before the run is created (required booleans accept `false` but not missing). Supported types are the same as backfill attributes: `:string`, `:integer`, `:decimal`, `:float`, `:boolean`, `:date`, `:time`, `:datetime` and `:enum`.
- **`log(message)`** appends a timestamped line to the run's output, persisted immediately and streamed to the show page. Note each `log` call issues one database update — log sparsely inside hot loops.

### Running Scripts

Navigate to `/data_drip/script_runs`, pick a script, fill in its inputs and trigger it — immediately or scheduled for later. The show page displays live status, output, and the error with backtrace if the script failed. Runs can only be deleted while they are still enqueued; anything that executed stays in the history.

### Script Hooks

Scripts fire lifecycle hooks with the same precedence rules as backfills (script class first, then the global handler): `on_script_run_pending`, `on_script_run_enqueued`, `on_script_run_running`, `on_script_run_completed`, `on_script_run_failed`. Each receives the `ScriptRun`.

### Notes

- Script runs are enqueued on the shared `DataDrip.queue_name` queue (default: `ENV["DATA_DRIP_QUEUE"]` or `:data_drip`), the same one backfills use — make sure your worker processes it.
- Datetime inputs are interpreted without timezone conversion (only the run's top-level "start at" field is converted from your browser timezone).
- If your `base_job_class` retries on errors, a failed script will re-run from scratch. Make scripts idempotent, or configure `discard_on` in your base job class.

## Multi-cell deployments

If your application runs as several independent copies ("cells") — each with its own database, job queue, and workers — DataDrip can coordinate the same backfill or script across all of them: a developer triggers it **once**, from any cell's UI, and DataDrip creates and executes an independent copy of the run in every cell.

Execution stays strictly cell-local (each cell's own workers process each cell's own data); only control traffic crosses cells over HTTPS. Everything is opt-in — without the configuration below, nothing changes.

### How it works

- Running in several cells is a choice made per run: the new-run form's **Run this in multiple cells** box, ticked by default with every cell picked. **Run again** starts from the cells the source run was sent to instead, linked cells included; a cell that is no longer configured is dropped, and a run that arrived from another cell starts from the defaults, because only its coordinator knows where it went. Untick the box to run in this cell only. An unticked run is a single-cell run: no group, no dispatch records, and nothing it does reaches another cell.
- With the box ticked, any of the cells can be picked, this one included, as long as at least one is. Picking only this cell is the same single-cell run. A run that leaves this cell out is still created here, with the status `skipped`: it never executes in this cell, but it holds the group, so this is where the run is followed, stopped or deleted from. Its status is the other cells' alone, and it can be deleted until any of them has started it.
- The cell whose UI created the run is the **coordinator**: it holds the `local` run plus one *dispatch* record per target cell, and delivers each one through a background job (`POST` to that cell's **Cell API**).
- Runs are correlated by a `group_uuid`, and creation is idempotent per `(group_uuid, cell_id)` — duplicate deliveries and retries are safe.
- The coordinator's show page renders one card per cell with that cell's own status, progress, errors, and (for scripts) the tail of its log. Cells that may still change are polled concurrently against one shared deadline; a cell whose run reached a terminal state is served from the snapshot cached on its dispatch record, so a finished group costs nothing to view and stays readable after those cells are gone.
- A run's status in the lists and page headers is the **group's** status — the worst of the coordinator's own run and every leg. A run that completed here is not reported as completed while another cell is still working, or failed.
- A cell that can't be reached shows as "unreachable" without blocking anything; a dispatch the target cell rejected shows the error with a **Retry dispatch** button. A cell that rejects a run only because it does not know its class, or one of its options or inputs, is most likely still deploying it: that dispatch stays pending and is retried on its own (see [When a cell's deploy is behind](#when-a-cells-deploy-is-behind)).
- Stopping or deleting a coordinator run fans the action out to the other cells, which re-apply the usual rules (owner-only, runs that already executed are kept as history). A stop also reaches legs that have not started yet, and dispatches not delivered yet are cancelled; one that lands anyway is stopped as it arrives. A delete is refused unless every cell acknowledges: the coordinator's dispatch records are the only place a remote leg can be seen or stopped from, so they are never discarded while a leg is still scheduled somewhere.
- In the cell *executing* a fanned-in run, any operator may stop or delete it. Backfiller ids are cell-scoped, so the coordinator's author matches nobody there and an ownership check would leave the run unstoppable from the one cell that can actually stop it.

### Requirements

Multi-cell mode makes two assumptions about your deployment. Both hold in most cell
architectures, but they are worth checking before you turn it on:

1. **Backfiller ids are not reused between cells.** A fanned-out run stores the creator's id
   verbatim in every cell, and that id is what a cell's Cell API compares its own runs against.
   If two cells can both have a user `42`, a run created by cell A's user 42 will appear under
   cell B's user 42's "My runs". Deployments that shard the id space per cell (per-cell
   `AUTO_INCREMENT` offsets, UUIDs, snowflake ids) satisfy this automatically. The creator's
   record itself only has to exist in the coordinator's cell — other cells display the name
   snapshot taken at creation.
2. **A cell can reach the other cells' Cell API, and runs a background queue.** Dispatch and
   status refreshes are jobs on `DataDrip.cell_queue_name` (default: `DataDrip.queue_name`); the UI itself never makes a cross-cell
   call (see [How statuses are refreshed](#how-statuses-are-refreshed)).

Each cell also validates a fanned-out run's options against its own copy of the class. An
`enum` option whose `values:` is a callable reading data (ids or names loaded from the
database) can therefore offer different values in each cell: a value picked in the coordinator's form is rejected
where it does not exist, and that cell's card shows "Dispatch failed" with the validation
error. Keep such options free-form, or run those classes in one cell at a time.

### Configuration

```ruby
# config/initializers/data_drip.rb

# This deployment's own cell id. nil (the default) => single-cell mode.
DataDrip.current_cell_id = -> { ENV["CELL_ID"] }

# All cell ids, including this one.
DataDrip.cell_ids = -> { ENV.fetch("CELL_IDS", "").split(",") }

# Token(s) this cell accepts on its own Cell API (array supports rotation).
DataDrip.cell_api_tokens = -> { [ENV["DATA_DRIP_CELL_SECRET"]].compact }

# How to reach the other cells' Cell API. The built-in HTTP transport sends
# JSON over HTTPS; `url`, `query` and `headers` accept values or callables.
DataDrip.cell_transport = DataDrip::CellTransport::Http.new(
  url: ->(cell_id) { "https://api.#{cell_id}.example.com/data_drip/cell_api" },
  headers: -> { { "Authorization" => "Bearer #{ENV["DATA_DRIP_CELL_SECRET"]}" } }
)

# Optional: lets the UI deep-link into other cells' DataDrip UIs.
DataDrip.cell_ui_url = ->(cell_id, path) {
  "https://api.#{cell_id}.example.com/data_drip#{path}"
}
```

Any transport object responding to `call(cell_id:, method:, path:, body: nil)` and returning a `DataDrip::CellTransport::Response`-like object works — swap in your own if your infrastructure routes between cells differently (e.g. a routing query parameter on a single shared hostname). A transport should raise `DataDrip::CellTransport::Error` for anything that makes a cell unusable — unreachable, but also "not in my registry" or "I refuse to send a secret over plaintext" — and the built-in HTTP transport converts errors raised by your `url` callable into exactly that. DataDrip then treats it as *that cell* failing: a retriable dispatch failure, not a crash.

Optional tuning (defaults shown). Each accepts a value or a callable:

```ruby
DataDrip.cell_fanout_concurrency = 8       # cells talked to at once
DataDrip.cell_fanout_deadline = 5          # seconds for a whole fan-out, however many cells
DataDrip.cell_status_refresh_interval = 3  # seconds a cached per-cell status stays fresh
DataDrip.script_output_tail_bytes = 4_096  # log tail carried in a cross-cell snapshot
DataDrip.cell_queue_name = nil             # queue for dispatch/refresh jobs; nil => queue_name
```

Dispatch and status-refresh jobs share `queue_name` with `Dripper` and `ScriptRunner` unless
`cell_queue_name` says otherwise. A long script holding that queue's workers delays them, and
with them how fresh the per-cell cards are; give them their own queue if that matters to you.

Keep your transport's timeouts near `cell_fanout_deadline`: work the fan-out has given up on
keeps running until its socket times out.

### How statuses are refreshed

The coordinator does not query the other cells while rendering a page. Each dispatch record
caches the last status its cell reported, the page renders from that cache, and a
`CellStatusRefreshJob` catches up any leg that has gone stale — so the page returns immediately,
never blocks on another cell, and never writes during a `GET` (hosts commonly route reads to a
replica where writing is forbidden). A status is therefore at most
`cell_status_refresh_interval` old.

A leg whose run completed (or was deleted in its own cell) is never polled again: there is
nothing left to learn, and a finished group stays readable long after those cells are gone. A
failed or stopped backfill leg is asked about once more each time someone opens the group's page,
because retrying its failed batches, from either cell, brings it back to running; the page polls
until that answer has landed and then stops, rather than re-asking on every poll. A cell that stops
answering keeps rendering what it last reported, flagged as stale, rather than blanking out, and is
asked again at a longer interval (ten freshness windows) so a dead cell does not cost a fan-out
every few seconds.

When several people watch the same run, one request claims the refresh through `Rails.cache` and
the job releases the claim once it has reported. With no shared cache store configured this simply
stops deduplicating.

### Linked cells

Some deployments are not cells of the same application but still need to stay in step with it — a staging copy, or a sales demo running the same code against its own data. `linked_cells` offers each one on the new-run form as a box of its own, independent of **Run this in multiple cells**:

```ruby
DataDrip.linked_cells = -> {
  { "demo-eu" => { label: "Demo", default_for: %i[backfill] } }
}
```

- `label` names the cell on the form ("Also run in Demo") and on its card on the run page. Defaults to the id.
- `default_for` lists the run types (`:backfill`, `:script`) whose fresh form starts with the box ticked. Defaults to none. A form shown again after a failed create keeps what was submitted.
- A linked cell is reached through `cell_transport`, like any other cell. `url` and `headers` receive the cell id, so a linked cell can live on another host and use its own secret:

  ```ruby
  headers: ->(cell_id) {
    secret = cell_id == "demo-eu" ? ENV["DATA_DRIP_DEMO_SECRET"] : ENV["DATA_DRIP_CELL_SECRET"]
    { "Authorization" => "Bearer #{secret}" }
  }
  ```

- The linked cell itself needs only its `current_cell_id`, the Cell API mounted, and the token in `cell_api_tokens`. It needs no `cell_ids` or transport: it receives runs, it never sends them. Give it a token of its own, which the other cells never accept, so a linked cell can never act on them.
- Once dispatched, a linked cell's leg is like any other: it can be stopped, retried and deleted from the coordinator, and it counts in the group's status.
- Linked cells work in a deployment with no other cells of its own (`cell_ids` empty or just this cell). An id that is also in `cell_ids`, or is this cell, is ignored.

The [requirements](#requirements) still apply. If the linked cell's ids overlap with this cell's, an option naming a record (a company id, say) names a different record there: untick the box for such runs.

### When a cell's deploy is behind

When a new class ships, the cells rarely deploy it at the same instant. A cell asked to run a class, option or input its code does not have yet answers with `code: "unknown_here"`, and the coordinator keeps that dispatch pending, says why on its card, and asks again every `cell_deploy_lag_retry_interval` until `cell_deploy_lag_retry_window` has passed since the run was created. Only then is the dispatch marked failed, for a human to retry. Stopping the group cancels a dispatch that is still waiting.

```ruby
DataDrip.cell_deploy_lag_retry_window = 24.hours    # 0 or nil: fail straight away
DataDrip.cell_deploy_lag_retry_interval = 15.minutes
```

### Mounting the Cell API

The Cell API is a separate engine so it can live outside whatever staff/admin gate protects the human UI (machine-to-machine calls carry only the bearer token, no user session):

```ruby
# config/routes.rb
mount DataDrip::Engine => "/data_drip"                    # human UI (behind your admin auth)
mount DataDrip::CellApi::Engine => "/data_drip/cell_api"  # cell-to-cell API (token auth only)
```

With no `cell_api_tokens` configured the Cell API rejects every request, so mounting it in a single-cell app is harmless.

### Upgrading an existing install

```bash
rails generate data_drip:add_multi_cell
```

This adds the multi-cell columns (`group_uuid`, `cell_id`, `origin`, `origin_cell_id`, and `backfiller_name` on script runs) and the `data_drip_cell_dispatches` table. Fresh installs get everything from `data_drip:install`.

### Notes

- The "no identical active run" guard stays local to each cell; cross-cell duplicates of the same trigger are prevented by the `(group_uuid, cell_id)` unique index instead.
- Deleting a coordinator run is refused unless every cell acknowledges. Its dispatch records are the only place a remote leg can be seen or stopped from, so they are never discarded while a leg is still scheduled somewhere.
- In the cell *executing* a fanned-in run, any operator who can reach the UI may stop or delete it. Such a run has no owner there — the id it carries belongs to a record in the coordinator's cell — and requiring ownership would leave it unstoppable from the one cell that can stop it.
- A status a cell reports that this version of DataDrip does not recognise (a cell on a newer release) is shown as-is and never counted as finished.
- Scheduled runs are dispatched immediately with their `start_at`; each cell honors the schedule on its own, so a coordinator outage doesn't delay the other cells.

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/factorialco/data_drip.

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).
