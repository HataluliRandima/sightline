defmodule Sightline.Config do
  @moduledoc """
  Runtime configuration.

  Options can be given to `Sightline.attach/1` or set in the application
  environment (`config :sightline, max_units: 500`); options win.

    * `:max_units` - units of work kept, oldest dropped first (FR9). Default 200.
    * `:max_queries_per_unit` - queries kept per unit; later ones are dropped
      and counted (FR9). Default 1,000.
    * `:max_in_flight` - capture messages allowed in flight to the collector
      before handlers shed load (NFR2). Default 10,000.
    * `:max_sql_bytes` - longer SQL is truncated. Default 8,192.
    * `:repos` - repos to watch from the start. Repos that start after
      `attach/1` are discovered from `[:ecto, :repo, :init]` (DESIGN.md
      section 2).
    * `:otp_apps` - the applications whose modules count as "the app's own"
      for call sites (FR8). Default: the applications of the watched repos.
    * `:skip_modules` - module prefixes that never count as a call site, such
      as the app's own repo wrapper modules.
    * `:n_plus_one_threshold` - runs of the same read query from the same
      call site in one unit of work that make an N+1 (FR11). Default 3;
      at least 2.
    * `:log_findings` - log each N+1 and duplicate query to the terminal, once
      per unit of work (FR25). Default `true`.
    * `:background_idle_ms` - queries from processes outside any request or
      LiveView are grouped per process; a new group starts after this much
      idle time. Default 1,000.
  """

  @defaults [
    max_units: 200,
    max_queries_per_unit: 1_000,
    max_in_flight: 10_000,
    max_sql_bytes: 8_192,
    repos: [],
    otp_apps: nil,
    skip_modules: [],
    background_idle_ms: 1_000,
    n_plus_one_threshold: 3,
    log_findings: true
  ]

  @type t :: %{
          max_units: pos_integer(),
          max_queries_per_unit: pos_integer(),
          max_in_flight: pos_integer(),
          max_sql_bytes: pos_integer(),
          repos: [module()],
          otp_apps: [atom()] | nil,
          skip_modules: [module()],
          background_idle_ms: non_neg_integer(),
          n_plus_one_threshold: pos_integer(),
          log_findings: boolean()
        }

  @doc "Merges `opts` over the application environment and the defaults."
  @spec build(keyword()) :: t()
  def build(opts \\ []) do
    env = Application.get_all_env(:sightline) |> Keyword.take(Keyword.keys(@defaults))

    config =
      @defaults
      |> Keyword.merge(env)
      |> Keyword.merge(Keyword.take(opts, Keyword.keys(@defaults)))
      |> Map.new()

    for key <- [:max_units, :max_queries_per_unit, :max_in_flight, :max_sql_bytes] do
      value = Map.fetch!(config, key)

      unless is_integer(value) and value > 0 do
        raise ArgumentError, "#{inspect(key)} must be a positive integer, got: #{inspect(value)}"
      end
    end

    threshold = config.n_plus_one_threshold

    unless is_integer(threshold) and threshold >= 2 do
      raise ArgumentError,
            ":n_plus_one_threshold must be an integer of at least 2, got: #{inspect(threshold)}"
    end

    unless is_boolean(config.log_findings) do
      raise ArgumentError, ":log_findings must be a boolean, got: #{inspect(config.log_findings)}"
    end

    config
  end

  @doc false
  def defaults, do: @defaults
end
