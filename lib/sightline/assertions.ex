defmodule Sightline.Assertions do
  @moduledoc """
  ExUnit assertions on the queries a piece of code runs (FR23).

      defmodule MyAppWeb.PostLiveTest do
        use MyAppWeb.ConnCase, async: true
        import Sightline.Assertions

        test "listing posts runs no N+1", %{conn: conn} do
          {:ok, view, _html} = refute_n_plus_one(fn -> live(conn, ~p"/posts") end)
          assert_max_queries(2, fn -> render_click(view, "load_more") end)
        end
      end

  Both run the function and return its result, so they can wrap
  `Phoenix.LiveViewTest` calls such as `live/2` and `render_click/2`.

  ## What is counted

  Only the calling test's queries: those run by the test process, or by a
  process that has the test in its `$callers` chain. That covers the
  LiveViews `live/2` starts, the Tasks they start with `Task.async`, and
  Ecto's parallel preloads. Queries of other tests, running at the same time
  with `async: true`, are never counted. A process started some other way,
  such as a GenServer started in `setup` and allowed with
  `Ecto.Adapters.SQL.Sandbox.allow/3`, is not counted either.

  N+1 queries are found per unit of work, as in the toolbar: a query repeated
  across three `render_click/2` calls runs in three separate units and is
  not an N+1. Queries the test process runs directly, or through children
  that are not in a LiveView callback, form one unit.

  Telemetry handlers are attached only while an assertion runs (FR2).

  ## Options

    * `:repos` - the repos to watch. Default: every repo running under a name.
    * `:n_plus_one_threshold`, `:otp_apps`, `:skip_modules`, `:ignore` - as
      in `Sightline.Config`. An N+1 that matches the `:ignore` rules does not
      fail `refute_n_plus_one/2` (FR26). `:otp_apps` defaults to the applications of the
      repos that ran queries.

  Options not given here are read from the application environment, as for
  `Sightline.attach/1`.
  """

  alias Sightline.{Analysis, CallSite, Config, Fingerprint, Format, Query, Recorder, Schemas}

  @max_listed 50

  @doc """
  Fails when `fun` runs more than `max` queries.

  Transaction statements (`begin`, `commit`, savepoints) are not counted:
  the sandbox turns transactions into savepoints, so their number differs
  between tests and production. The failure message lists every query with
  its call site, grouped by unit of work.
  """
  @spec assert_max_queries(non_neg_integer(), (-> result), keyword()) :: result when result: var
  def assert_max_queries(max, fun, opts \\ [])
      when is_integer(max) and max >= 0 and is_function(fun, 0) and is_list(opts) do
    {result, run} = run(fun, opts)
    counted = Enum.reject(run.queries, &(&1.statement == :transaction))

    if length(counted) > max do
      raise ExUnit.AssertionError,
        message:
          "Expected at most #{max} #{queries(max)}, got #{length(counted)} " <>
            "(transaction statements are not counted):\n\n" <> list_queries(run.units)
    end

    result
  end

  @doc """
  Fails when `fun` runs an N+1 query (FR11): the same read query at least
  `n_plus_one_threshold` times (default 3) from the same call site in one
  unit of work.

  The failure message names each N+1 with its count, call site, unit of work,
  suggested fix (FR12) and SQL.
  """
  @spec refute_n_plus_one((-> result), keyword()) :: result when result: var
  def refute_n_plus_one(fun, opts \\ []) when is_function(fun, 0) and is_list(opts) do
    {result, run} = run(fun, opts)

    found =
      for unit <- run.units,
          finding <- unit.findings,
          finding.type == :n_plus_one,
          not finding.ignored,
          do: {unit, finding}

    if found != [] do
      details =
        Enum.map_join(found, "\n\n", fn {unit, finding} ->
          Format.finding(finding, unit.attrs) <> "\n  " <> Format.sql(finding.sql, 500)
        end)

      raise ExUnit.AssertionError,
        message: "Expected no N+1 queries, found #{length(found)}:\n\n" <> details
    end

    result
  end

  ## Recording

  defp run(fun, opts) do
    recording = Recorder.start(opts)

    outcome =
      try do
        {:ok, fun.()}
      catch
        kind, reason -> {:error, kind, reason, __STACKTRACE__}
      end

    data = Recorder.stop(recording)

    case outcome do
      {:ok, result} -> {result, analyze(data, opts)}
      {:error, kind, reason, stacktrace} -> :erlang.raise(kind, reason, stacktrace)
    end
  end

  defp analyze(%{queries: rows, units: units}, opts) do
    config = Config.build(opts)
    repos = rows |> Enum.map(fn {_, _, raw} -> raw.repo end) |> Enum.uniq()
    otp_apps = config.otp_apps || Enum.flat_map(repos, &app_of/1)
    ctx = CallSite.new_ctx(otp_apps, config.skip_modules)

    {queries, _ctx} =
      rows
      |> Enum.with_index()
      |> Enum.map_reduce(ctx, fn {{_seq, unit, raw}, i}, ctx ->
        classified = {Fingerprint.statement(raw.sql), Fingerprint.fingerprint(raw.sql)}
        {query, ctx} = Query.build(raw, i, ctx, classified)
        {{unit, query}, ctx}
      end)

    schemas = lazy_schemas()

    grouped =
      queries
      |> Enum.group_by(fn {unit, _q} -> unit end, fn {_unit, q} -> q end)
      |> Enum.map(fn {unit_id, unit_queries} ->
        %{
          attrs: Map.get(units, unit_id) || unit_attrs(unit_id),
          queries: unit_queries,
          findings:
            unit_queries
            |> Analysis.analyze(
              n_plus_one_threshold: config.n_plus_one_threshold,
              schemas: schemas
            )
            |> Sightline.Ignore.mark(Map.get(units, unit_id) || %{}, config.ignore)
        }
      end)
      |> Enum.sort_by(&hd(&1.queries).seq)

    %{queries: Enum.map(queries, &elem(&1, 1)), units: grouped}
  end

  defp unit_attrs({:other, pid}), do: %{kind: :other, pid: pid}
  defp unit_attrs(_), do: %{kind: :test, pid: self()}

  # the schema index is built only if an N+1 needs a hint, once per assertion
  defp lazy_schemas do
    key = {__MODULE__, make_ref()}

    fn ->
      case Process.get(key) do
        nil ->
          index = Schemas.build()
          Process.put(key, index)
          index

        index ->
          index
      end
    end
  end

  defp app_of(module) do
    case :application.get_application(module) do
      {:ok, app} -> [app]
      :undefined -> []
    end
  end

  ## Messages

  defp list_queries(units) do
    {lines, _n} =
      Enum.flat_map_reduce(units, 0, fn unit, n ->
        header =
          "#{Format.unit(unit.attrs)}: #{length(unit.queries)} #{queries(length(unit.queries))}"

        {items, n} =
          Enum.map_reduce(unit.queries, n, fn q, n ->
            n = n + 1

            item =
              if n <= @max_listed do
                "  #{n}. #{Format.sql(q.sql)}\n     from #{Format.call_site(q)}"
              end

            {item, n}
          end)

        {[header | Enum.reject(items, &is_nil/1)], n}
      end)

    total = Enum.sum(Enum.map(units, &length(&1.queries)))
    more = if total > @max_listed, do: "\n... and #{total - @max_listed} more", else: ""
    Enum.join(lines, "\n") <> more
  end

  defp queries(1), do: "query"
  defp queries(_), do: "queries"
end
