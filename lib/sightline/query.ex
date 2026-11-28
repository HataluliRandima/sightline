defmodule Sightline.Query do
  @moduledoc """
  One captured Ecto query (FR5).

  Times are in microseconds; a time Ecto did not report is `nil`.
  Parameters are never stored: `params_hash` lets duplicate detection (FR13)
  compare them without keeping them (NFR5).

  `call_site` is the first stack frame in the app's own modules (FR8).
  `call_site_status` says how it was found:

    * `:ok` - from the repo's stacktrace
    * `:initial_call` - no app frame in the stacktrace of a child process;
      module and function come from the process's initial call (for example
      a `Task` whose function made the query as a tail call), without file
      or line
    * `:no_app_frame` - the stacktrace holds no frame in the app's modules
    * `:disabled` - the repo does not have `stacktrace: true`

  `statement` is the kind of SQL statement (`:read`, `:write`,
  `:transaction` or `:other`); only reads are analysed (FR11, FR13).
  `fingerprint` hashes the SQL with literals and placeholders removed: runs of
  the same query with different values share it (FR11).

  `via` says how the query was attributed: from its own process (`:self`),
  through a parent in `$callers` (`:callers`, FR7), or not at all (`:none`).
  """

  @type call_site :: %{
          module: module(),
          function: atom(),
          arity: non_neg_integer(),
          file: String.t() | nil,
          line: pos_integer() | nil
        }

  @type t :: %__MODULE__{
          seq: non_neg_integer(),
          sql: String.t(),
          sql_truncated?: boolean(),
          repo: module(),
          source: String.t() | nil,
          num_rows: non_neg_integer() | nil,
          result: :ok | :error,
          queue_us: non_neg_integer() | nil,
          query_us: non_neg_integer() | nil,
          decode_us: non_neg_integer() | nil,
          total_us: non_neg_integer() | nil,
          params_hash: non_neg_integer(),
          statement: :read | :write | :transaction | :other,
          fingerprint: non_neg_integer(),
          pid: pid(),
          via: :self | :callers | :none,
          call_site: call_site() | nil,
          call_site_status: :ok | :initial_call | :no_app_frame | :disabled,
          stack_frames: non_neg_integer()
        }

  defstruct [
    :seq,
    :sql,
    :repo,
    :source,
    :num_rows,
    :queue_us,
    :query_us,
    :decode_us,
    :total_us,
    :params_hash,
    :fingerprint,
    :pid,
    :call_site,
    sql_truncated?: false,
    result: :ok,
    statement: :other,
    via: :self,
    call_site_status: :disabled,
    stack_frames: 0
  ]
end
