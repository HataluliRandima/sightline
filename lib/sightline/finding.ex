defmodule Sightline.Finding do
  @moduledoc """
  A problem found in one unit of work.

    * `:n_plus_one` (FR11) - a read query with the same fingerprint repeated
      at least `n_plus_one_threshold` times (default 3) from the same call
      site. `hint` is the suggested fix (FR12); `repeats` counts the runs
      that were exact duplicates of another run in the group (they are not
      reported again as `:duplicate`).
    * `:duplicate` (FR13) - the same read SQL with the same parameters run
      at least twice. `call_sites` lists where it ran from.

  `ignored` is true when the finding matches the `:ignore` configuration
  (FR26): it is left out of the toolbar's badge and the terminal warnings.

  `count` counts every run, including runs past the per-unit query cap
  (FR9). `sql` is the first run's SQL; `first_seq` orders findings by when
  their first query ran. `call_site` is `nil` when the query had none (the
  repo lacks `stacktrace: true`, or no app frame was found); queries are then
  grouped by fingerprint alone, and `call_site_status` says why.
  """

  alias Sightline.Hint

  @typedoc """
  The suggested fix for an N+1 (FR12):

    * `:preload` - preload `association` on `schema`
    * `:aggregate` - the repeated query is an aggregate (such as a count);
      load it for every `schema` in one query grouped by `foreign_key`
    * `:uncertain` - no single association fits; `candidates` lists those
      that might
  """
  @type hint :: %{
          kind: :preload | :aggregate | :uncertain,
          schema: module() | nil,
          association: atom() | nil,
          foreign_key: String.t() | nil,
          candidates: [{module(), atom()}]
        }

  @type t :: %__MODULE__{
          type: :n_plus_one | :duplicate,
          count: pos_integer(),
          repo: module(),
          source: String.t() | nil,
          sql: String.t(),
          fingerprint: non_neg_integer(),
          call_site: Sightline.Query.call_site() | nil,
          call_site_status: :ok | :initial_call | :no_app_frame | :disabled | :not_recorded,
          call_sites: [Sightline.Query.call_site() | nil],
          first_seq: non_neg_integer(),
          hint: hint() | nil,
          repeats: non_neg_integer(),
          params_hash: non_neg_integer() | nil,
          ignored: boolean()
        }

  defstruct [
    :type,
    :count,
    :repo,
    :source,
    :sql,
    :fingerprint,
    :call_site,
    :call_site_status,
    :first_seq,
    :hint,
    call_sites: [],
    repeats: 0,
    # a duplicate's parameter hash (never the parameters, NFR5)
    params_hash: nil,
    # matched by the `:ignore` configuration (FR26)
    ignored: false
  ]

  @doc "The suggested fix as one line, such as `preload(:comments) on Fixture.Post`."
  @spec hint_text(t()) :: String.t() | nil
  def hint_text(%__MODULE__{type: :n_plus_one, hint: hint}), do: Hint.text(hint)
  def hint_text(%__MODULE__{}), do: nil
end
