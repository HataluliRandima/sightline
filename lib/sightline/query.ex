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
    * `:not_recorded` - the repo has `stacktrace: true`, but Ecto recorded
      no stacktrace for this query (raw SQL such as `Repo.query/3`)

  `statement` is the kind of SQL statement (`:read`, `:lock` for a read that
  locks rows, `:write`, `:transaction` or `:other`); only plain reads are
  analysed (FR11, FR13).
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
          statement: :read | :lock | :write | :transaction | :other,
          fingerprint: non_neg_integer(),
          pid: pid(),
          via: :self | :callers | :none,
          call_site: call_site() | nil,
          call_site_status: :ok | :initial_call | :no_app_frame | :disabled | :not_recorded,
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

  @doc false
  # Builds a query from a handler's raw copy (Sightline.Capture.Handlers),
  # resolving its call site (FR8). `classified` is `{statement, fingerprint}`
  # (Sightline.Fingerprint); the collector caches it per SQL string.
  def build(raw, seq, call_site_ctx, {statement, fingerprint}) do
    # The initial call names the code a child process (a Task) was started
    # with. In the unit's own process it does not: a LiveView sets it to its
    # mount/3, a request process to the web server's handler.
    initial_call = if raw.via == :self, do: nil, else: raw.initial_call

    {call_site, status, ctx} =
      Sightline.CallSite.resolve(raw.stacktrace, initial_call, raw.repo, call_site_ctx)

    query = %__MODULE__{
      seq: seq,
      sql: raw.sql,
      sql_truncated?: raw.sql_truncated?,
      repo: raw.repo,
      source: raw.source,
      num_rows: raw.num_rows,
      result: raw.result,
      queue_us: to_us(raw.times[:queue_time]),
      query_us: to_us(raw.times[:query_time]),
      decode_us: to_us(raw.times[:decode_time]),
      total_us: to_us(raw.times[:total_time]),
      params_hash: raw.params_hash,
      statement: statement,
      fingerprint: fingerprint,
      pid: raw.pid,
      via: raw.via,
      call_site: call_site,
      call_site_status: status,
      stack_frames: if(is_list(raw.stacktrace), do: length(raw.stacktrace), else: 0)
    }

    {query, ctx}
  end

  # the :erlang built-in: System.convert_time_unit/3 normalises its units
  # first, which showed in the collector's profile (four calls per query)
  defp to_us(native) when is_integer(native),
    do: :erlang.convert_time_unit(native, :native, :microsecond)

  defp to_us(_), do: nil
end
