defmodule Sightline.Unit do
  @moduledoc """
  A unit of work: what caused a group of queries (FR6).

  Kinds:

    * `:request` - an HTTP request through the Phoenix router
    * `:mount`, `:handle_params`, `:handle_event`, `:render` - LiveView callbacks
    * `:lc_update`, `:lc_handle_event` - LiveComponent callbacks
    * `:other` - queries in a LiveView process outside any instrumented
      callback, such as `handle_info`; one unit per gap between callbacks
    * `:background` - queries from a process outside any request or LiveView

  Units nest: a disconnected `mount` runs inside its `:request`, and
  LiveComponent updates run inside `:render`. `parent_id` points at the
  enclosing unit in the same process.

  `findings` are the N+1 and duplicate queries found in the unit (FR11-FR13),
  ordered by their first query; see `Sightline.Finding`. They cover every
  query the unit ran, including those dropped past the per-unit cap.
  """

  @type kind ::
          :request
          | :mount
          | :handle_params
          | :handle_event
          | :render
          | :lc_update
          | :lc_handle_event
          | :other
          | :background

  @type t :: %__MODULE__{
          id: term(),
          kind: kind() | nil,
          status: :running | :ok | :exception,
          pid: pid() | nil,
          parent_id: term() | nil,
          view: module() | nil,
          component: module() | nil,
          event: String.t() | nil,
          socket_id: String.t() | nil,
          connected?: boolean() | nil,
          method: String.t() | nil,
          path: String.t() | nil,
          page: String.t() | nil,
          route: String.t() | nil,
          plug: module() | nil,
          action: atom() | nil,
          components: non_neg_integer() | nil,
          started_at: integer() | nil,
          duration_us: non_neg_integer() | nil,
          queries: [Sightline.Query.t()],
          query_count: non_neg_integer(),
          dropped_queries: non_neg_integer(),
          db_time_us: non_neg_integer(),
          findings: [Sightline.Finding.t()]
        }

  defstruct [
    :id,
    :kind,
    :pid,
    :parent_id,
    :view,
    :component,
    :event,
    :socket_id,
    :connected?,
    :method,
    :path,
    # the toolbar's id for the page this request rendered (Sightline.Plug)
    :page,
    :route,
    :plug,
    :action,
    :components,
    :started_at,
    :duration_us,
    status: :running,
    queries: [],
    query_count: 0,
    dropped_queries: 0,
    db_time_us: 0,
    findings: [],
    # the collector's change counter when this unit last changed (toolbar)
    version: 0,
    # the collector's running tallies (Sightline.Analysis); nil in the
    # units it hands out
    analysis: nil
  ]
end
