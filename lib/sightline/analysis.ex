defmodule Sightline.Analysis do
  @moduledoc false
  # FR11-FR13: per-unit tallies, updated query by query, from which the
  # findings are read. The collector keeps one in each unit; every query is
  # tallied, including those past the per-unit query cap, so counts stay
  # exact (FR9 drops the query, not its count).
  #
  #   groups      {repo, fingerprint, call site} =>
  #                 %{count, first_seq, first, hint, varied}
  #   duplicates  {repo, sql, params_hash} => %{count, first_seq, first, group_keys}
  #   dup_tables  table (or nil, unknown) => set of keys in `duplicates` whose
  #               read uses it: reads from it or joins it
  #   closed      duplicate runs (count >= 2) that a write ended
  #   sources     table => seq of the first read from it (for FR12)
  #
  # Only plain reads are tallied: writes, locking reads and transaction
  # statements are never findings (FR11). A group is an N+1 only if its
  # queries vary (`varied`): the same query with the same parameters every
  # time is a duplicate (FR13). A write to a table ends the duplicate runs of
  # the reads that use it, the table they read from or one they join, since a
  # later read can return different data (FR13).
  # Each map holds at most `max_keys` keys; queries that would add a key past
  # that are counted in `untracked` (FR9, NFR2).

  alias Sightline.{Finding, Hint, Query}

  # `logged`: findings already logged to the terminal, as {type, first_seq}
  # (FR25, Sightline.Collector)
  defstruct groups: %{},
            duplicates: %{},
            dup_tables: %{},
            closed: [],
            sources: %{},
            untracked: 0,
            logged: MapSet.new()

  @type t :: %__MODULE__{}

  # call sites remembered per duplicate; a duplicate run from more sites
  # than this is reported, never absorbed into an N+1
  @max_dup_sites 16

  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "Analyses a list of queries in one go (tests, assertions)."
  @spec analyze([Query.t()], keyword()) :: [Finding.t()]
  def analyze(queries, opts \\ []) do
    max_keys = Keyword.get(opts, :max_keys, 10_000)
    threshold = Keyword.get(opts, :n_plus_one_threshold, 3)
    # a schema index, or a function that builds one when a hint needs it
    schemas = Keyword.get(opts, :schemas, &Sightline.Schemas.build/0)
    index = fn -> if is_function(schemas, 0), do: schemas.(), else: schemas end

    queries
    |> Enum.reduce(new(), &add(&2, &1, max_keys))
    |> findings(threshold, &hint(&1, &2, index.()))
  end

  @doc "The key of the N+1 group a query belongs to."
  def group_key(%Query{repo: repo, fingerprint: fp, call_site: site}),
    do: {repo, fp, site_key(site)}

  @doc "The key of the queries a finding stands for (FR19 groups rows by it)."
  def finding_key(%Finding{type: :n_plus_one, repo: r, fingerprint: fp, call_site: site}),
    do: {:n_plus_one, {r, fp, site_key(site)}}

  def finding_key(%Finding{type: :duplicate, repo: r, sql: sql, params_hash: h}),
    do: {:duplicate, {r, sql, h}}

  @doc "The keys a query has in each kind of finding."
  def query_keys(%Query{} = q),
    do: {{:n_plus_one, group_key(q)}, {:duplicate, {q.repo, q.sql, q.params_hash}}}

  defp site_key(nil), do: nil

  defp site_key(%{module: m, function: f, arity: a} = site),
    do: {m, f, a, Map.get(site, :file), Map.get(site, :line)}

  @spec add(t(), Query.t(), pos_integer()) :: t()
  def add(%__MODULE__{} = acc, %Query{statement: :read} = query, max_keys) do
    key = group_key(query)

    acc
    |> track_source(query, max_keys)
    |> add_group(query, key, max_keys)
    |> add_duplicate(query, key, max_keys)
  end

  def add(%__MODULE__{} = acc, %Query{statement: :write, source: table}, max_keys),
    do: close_runs(acc, table, max_keys)

  def add(%__MODULE__{} = acc, %Query{}, _max_keys), do: acc

  defp track_source(acc, %Query{source: source, seq: seq}, max_keys) when is_binary(source) do
    cond do
      Map.has_key?(acc.sources, source) -> acc
      map_size(acc.sources) >= max_keys -> acc
      true -> %{acc | sources: Map.put(acc.sources, source, seq)}
    end
  end

  defp track_source(acc, _query, _max_keys), do: acc

  defp add_group(acc, query, key, max_keys) do
    case acc.groups do
      %{^key => group} ->
        varied = group.varied or not same_query?(query, group.first)
        group = %{group | count: group.count + 1, varied: varied}
        %{acc | groups: Map.put(acc.groups, key, group)}

      groups when map_size(groups) >= max_keys ->
        %{acc | untracked: acc.untracked + 1}

      groups ->
        group = %{count: 1, first_seq: query.seq, first: query, hint: nil, varied: false}
        %{acc | groups: Map.put(groups, key, group)}
    end
  end

  defp add_duplicate(acc, query, group_key, max_keys) do
    key = {query.repo, query.sql, query.params_hash}

    case acc.duplicates do
      %{^key => dup} ->
        group_keys =
          cond do
            dup.group_keys == :overflow -> :overflow
            group_key in dup.group_keys -> dup.group_keys
            length(dup.group_keys) >= @max_dup_sites -> :overflow
            true -> dup.group_keys ++ [group_key]
          end

        dup = %{dup | count: dup.count + 1, group_keys: group_keys}
        %{acc | duplicates: Map.put(acc.duplicates, key, dup)}

      dups when map_size(dups) >= max_keys ->
        %{acc | untracked: acc.untracked + 1}

      dups ->
        tables = read_tables(query)

        dup = %{
          count: 1,
          first_seq: query.seq,
          first: query,
          group_keys: [group_key],
          tables: tables
        }

        index =
          Enum.reduce(tables, acc.dup_tables, fn table, index ->
            Map.update(index, table, MapSet.new([key]), &MapSet.put(&1, key))
          end)

        %{acc | duplicates: Map.put(dups, key, dup), dup_tables: index}
    end
  end

  # the tables a read uses: the one Ecto names as its source (nil for raw
  # SQL) and every table after a FROM or JOIN in its SQL, joins and
  # subqueries included
  @read_table ~r/\b(?:FROM|JOIN)\s+(?:[`"]?\w+[`"]?\.)?[`"]?(\w+)[`"]?/i

  defp read_tables(%Query{source: source, sql: sql}) do
    named = for [_, table] <- Regex.scan(@read_table, sql), do: table
    Enum.uniq([source | named])
  end

  # the same SQL text with the same parameters: one query, repeated
  defp same_query?(%Query{} = a, %Query{} = b),
    do: a.sql == b.sql and a.params_hash == b.params_hash

  # A write to `table` ends the runs of the reads that use it, and of the
  # reads whose table is unknown (raw SQL); a write to an unknown table ends
  # every run. Runs already flagged are kept, the rest are forgotten.
  defp close_runs(%__MODULE__{dup_tables: tables} = acc, _table, _max_keys)
       when map_size(tables) == 0,
       do: acc

  defp close_runs(acc, table, max_keys) do
    keys =
      case table do
        nil ->
          Map.keys(acc.duplicates)

        table ->
          empty = MapSet.new()
          MapSet.union(Map.get(acc.dup_tables, table, empty), Map.get(acc.dup_tables, nil, empty))
      end

    {ended, duplicates} = Map.split(acc.duplicates, Enum.to_list(keys))

    # forget the ended runs under every table they were listed by
    index =
      Enum.reduce(ended, acc.dup_tables, fn {key, dup}, index ->
        Enum.reduce(dup.tables, index, fn table, index ->
          case Map.fetch(index, table) do
            {:ok, keys} ->
              keys = MapSet.delete(keys, key)

              if MapSet.size(keys) == 0,
                do: Map.delete(index, table),
                else: Map.put(index, table, keys)

            :error ->
              index
          end
        end)
      end)

    Enum.reduce(ended, %{acc | duplicates: duplicates, dup_tables: index}, fn
      {_key, %{count: count} = dup}, acc when count >= 2 ->
        if length(acc.closed) < max_keys,
          do: %{acc | closed: [dup | acc.closed]},
          else: %{acc | untracked: acc.untracked + dup.count}

      _single, acc ->
        acc
    end)
  end

  @doc "The group, or nil."
  def group(%__MODULE__{groups: groups}, key), do: Map.get(groups, key)

  @doc "Stores the FR12 hint of a group, computed once when it is first flagged."
  def put_hint(%__MODULE__{} = acc, key, hint) do
    case acc.groups do
      %{^key => group} -> %{acc | groups: Map.put(acc.groups, key, %{group | hint: hint})}
      _ -> acc
    end
  end

  @doc "Tables read before `seq` in this unit (FR12 narrowing)."
  def sources_before(%__MODULE__{sources: sources}, seq),
    do: for({source, first} <- sources, first < seq, into: MapSet.new(), do: source)

  @doc "The FR12 hint of a group, from a schema index."
  def hint(acc, group, index) do
    first = group.first
    Hint.suggest(first.sql, first.source, sources_before(acc, group.first_seq), index)
  end

  @doc """
  The findings, ordered by their first query. `hint_fun.(acc, group)` gives
  the hint of a flagged group that has none stored yet.
  """
  @spec findings(t(), pos_integer(), (t(), map() -> Hint.t())) :: [Finding.t()]
  def findings(%__MODULE__{} = acc, threshold, hint_fun) do
    flagged =
      for {key, %{count: count, varied: true} = g} <- acc.groups,
          count >= threshold,
          into: %{},
          do: {key, g}

    {absorbed, reported} =
      acc.duplicates
      |> Map.values()
      |> Kernel.++(acc.closed)
      |> Enum.filter(fn dup -> dup.count >= 2 end)
      |> Enum.split_with(fn dup ->
        is_list(dup.group_keys) and Enum.all?(dup.group_keys, &Map.has_key?(flagged, &1))
      end)

    repeats =
      Enum.reduce(absorbed, %{}, fn dup, acc ->
        Map.update(acc, hd(dup.group_keys), dup.count - 1, &(&1 + dup.count - 1))
      end)

    n_plus_one =
      for {key, group} <- flagged do
        first = group.first

        %Finding{
          type: :n_plus_one,
          count: group.count,
          repo: first.repo,
          source: first.source,
          sql: first.sql,
          fingerprint: first.fingerprint,
          call_site: first.call_site,
          call_site_status: first.call_site_status,
          call_sites: [first.call_site],
          first_seq: group.first_seq,
          hint: group.hint || hint_fun.(acc, group),
          repeats: Map.get(repeats, key, 0)
        }
      end

    duplicates =
      for %{first: first} = dup <- reported do
        sites =
          case dup.group_keys do
            keys when is_list(keys) ->
              for key <- keys,
                  group = Map.get(acc.groups, key),
                  group != nil,
                  do: group.first.call_site

            :overflow ->
              []
          end

        %Finding{
          type: :duplicate,
          count: dup.count,
          repo: first.repo,
          source: first.source,
          sql: first.sql,
          fingerprint: first.fingerprint,
          call_site: first.call_site,
          call_site_status: first.call_site_status,
          call_sites: if(sites == [], do: [first.call_site], else: sites),
          first_seq: dup.first_seq,
          params_hash: first.params_hash
        }
      end

    # an N+1 before a duplicate that starts at the same query
    Enum.sort_by(n_plus_one ++ duplicates, &{&1.first_seq, &1.type == :duplicate})
  end
end
