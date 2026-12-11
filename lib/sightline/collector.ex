defmodule Sightline.Collector do
  @moduledoc false
  # Receives capture messages from the telemetry handlers and keeps the last
  # `max_units` units of work with at most `max_queries_per_unit` queries each
  # (FR9). Everything older is dropped and counted. All per-query work that is
  # not a copy of small data (call-site resolution, time conversion) happens
  # here, outside the host processes (NFR3).
  #
  # Each unit also carries running analysis tallies (Sightline.Analysis,
  # FR11-FR13). Every query is tallied, including those past the per-unit
  # cap; findings are read from the tallies when units are handed out. The
  # FR12 hint of an N+1 is worked out once, when its group first reaches the
  # threshold.
  #
  # FR25: each finding is logged once per unit, as one warning line. A unit
  # with a span logs when the span stops; an "outside callbacks" or
  # background unit has no end, so it logs once its queries have been quiet
  # for a moment. Queries that reach a unit after that (children finishing
  # late) can add findings; those already logged are not logged again.
  #
  # Messages (sent through Sightline.Capture.Shedder):
  #
  #   {:sightline, :start, id, pid, attrs}
  #   {:sightline, :stop, id, duration_native, status}
  #   {:sightline, :query, owner, raw_query}
  #
  # where owner is a unit id (integer), {:other, gap_id, pid, view, socket_id}
  # for a LiveView process between callbacks, or {:background, pid}.

  use GenServer

  require Logger

  alias Sightline.{Analysis, CallSite, Fingerprint, Format, Query, Schemas, Unit}
  alias Sightline.Capture.{Shedder, Tables}

  defstruct units: %{},
            order: :queue.new(),
            config: nil,
            otp_apps: [],
            call_site_ctx: nil,
            monitors: %{},
            background: %{},
            last_evicted: 0,
            dropped_units: 0,
            dropped_queries: 0,
            orphan_queries: 0,
            seq: 0,
            # bumped on every change to a unit; the toolbar asks for changes
            # since the version it last saw (FR18)
            version: 0,
            # SQL => {statement, fingerprint}; cleared when full
            fingerprints: %{},
            # Sightline.Schemas index for FR12 hints, rebuilt when stale
            schemas: nil,
            schemas_at: nil,
            # unit id => timer of its pending FR25 log
            log_timers: %{}

  ## API

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Applies a `Sightline.Config` map; `otp_apps` is the resolved list."
  def configure(config, otp_apps), do: GenServer.call(__MODULE__, {:configure, config, otp_apps})

  @doc "Adds applications whose modules count as the app's own (FR8)."
  def add_otp_apps(apps), do: GenServer.cast(__MODULE__, {:add_otp_apps, apps})

  @doc "Units of work, newest first."
  def units, do: GenServer.call(__MODULE__, :units)

  def unit(id), do: GenServer.call(__MODULE__, {:unit, id})

  def stats, do: GenServer.call(__MODULE__, :stats)

  @doc """
  Units changed after `since` (a version from an earlier call), newest
  first and without their queries, with the current version:
  `{version, units}`. `filter` keeps units
  of one page: `%{page: id, sockets: [socket_id]}` matches the request that
  rendered the page and every unit of its LiveViews (FR17, FR18).
  """
  def changes(since, filter \\ :all), do: GenServer.call(__MODULE__, {:changes, since, filter})

  def reset, do: GenServer.call(__MODULE__, :reset)

  ## Callbacks

  @impl true
  def init(_opts) do
    # anything sent to a previous incarnation is gone
    Shedder.reset_in_flight()
    # large bursts stay off the process heap (NFR2)
    Process.flag(:message_queue_data, :off_heap)
    # after a crash, come back with the configuration of the last attach/1
    {config, otp_apps} =
      :persistent_term.get({Sightline, :attach_config}, nil) ||
        (
          config = Sightline.Config.build()
          {config, config.otp_apps || []}
        )

    {:ok, configure_state(%__MODULE__{}, config, otp_apps)}
  end

  @impl true
  def handle_call({:configure, config, otp_apps}, _from, state) do
    {:reply, :ok, state |> configure_state(config, otp_apps) |> enforce_unit_cap()}
  end

  def handle_call({:changes, since, filter}, _from, state) do
    units =
      state.order
      |> :queue.to_list()
      |> Enum.reverse()
      |> Enum.flat_map(fn id ->
        case state.units do
          %{^id => %Unit{version: v} = unit} when v > since ->
            # summaries only: the queries stay here until a unit's detail is asked for
            if matches?(unit, filter), do: [%{finalize(unit, state) | queries: []}], else: []

          _ ->
            []
        end
      end)

    {:reply, {state.version, units}, state}
  end

  def handle_call(:units, _from, state) do
    units =
      state.order
      |> :queue.to_list()
      |> Enum.reverse()
      |> Enum.flat_map(fn id ->
        case state.units do
          %{^id => unit} -> [finalize(unit, state)]
          _ -> []
        end
      end)

    {:reply, units, state}
  end

  def handle_call({:unit, id}, _from, state) do
    {:reply, state.units |> Map.get(id) |> finalize(state), state}
  end

  def handle_call(:stats, _from, state) do
    counters = Tables.counters()

    stats = %{
      units: map_size(state.units),
      dropped_units: state.dropped_units,
      dropped_queries: state.dropped_queries,
      orphan_queries: state.orphan_queries,
      shed_messages: :counters.get(counters, Tables.shed_slot()),
      in_flight: :counters.get(counters, Tables.in_flight_slot()),
      handler_failures: :counters.get(counters, Tables.failures_slot()),
      max_units: state.config.max_units,
      max_queries_per_unit: state.config.max_queries_per_unit
    }

    {:reply, stats, state}
  end

  def handle_call(:reset, _from, state) do
    # handler failures are a health signal and survive a reset
    :counters.put(Tables.counters(), Tables.shed_slot(), 0)

    {:reply, :ok,
     %{
       state
       | units: %{},
         order: :queue.new(),
         background: %{},
         dropped_units: 0,
         dropped_queries: 0,
         orphan_queries: 0
     }}
  end

  @impl true
  def handle_cast({:add_otp_apps, apps}, state) do
    {:noreply, configure_state(state, state.config, Enum.uniq(state.otp_apps ++ apps))}
  end

  @impl true
  # Capture messages, each processed under a guard (FR3): a message that
  # fails is counted and logged once, and the collector keeps its units
  # instead of crashing and losing them.
  def handle_info(message, state)
      when is_tuple(message) and elem(message, 0) == :sightline and tuple_size(message) in [4, 5] do
    # balanced first, whatever happens to the message (NFR2)
    Shedder.handled()

    try do
      process(message, state)
    catch
      kind, reason ->
        Sightline.Capture.Handlers.failure(:collector, kind, reason, __STACKTRACE__)
        {:noreply, state}
    end
  end

  def handle_info({:sightline_log, id, ref}, state) do
    case state.log_timers do
      # only the latest timer of a unit counts; a cancelled one may already
      # have been queued
      %{^id => {_timer, ^ref}} ->
        {:noreply, log_now(%{state | log_timers: Map.delete(state.log_timers, id)}, id)}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    # a process that died without closing its spans (killed, or a crash that
    # skipped telemetry's :exception event) must not leave an owners row
    :ets.delete(Tables.table(), pid)
    {:noreply, %{state | monitors: Map.delete(state.monitors, pid)}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp process({:sightline, :start, id, pid, attrs}, state) do
    state = monitor(state, pid)

    state =
      case state.units do
        %{^id => unit} ->
          # a query for this unit arrived before its start (different senders)
          put_in(state.units[id], struct(unit, Map.put(attrs, :pid, pid)))

        _ ->
          insert_unit(state, struct(%Unit{id: id, pid: pid}, attrs))
      end

    {:noreply, bump(state, id)}
  end

  defp process({:sightline, :stop, id, duration, status}, state) do
    state =
      case state.units do
        %{^id => unit} ->
          duration_us = :erlang.convert_time_unit(duration, :native, :microsecond)

          put_in(state.units[id], %{unit | status: status, duration_us: duration_us})
          |> log_now(id)
          |> bump(id)

        _ ->
          state
      end

    {:noreply, state}
  end

  defp process({:sightline, :query, owner, raw}, state) do
    {state, unit_id} = owner_unit(state, owner)
    {:noreply, state |> add_query(unit_id, raw) |> bump(unit_id)}
  end

  ## Units

  defp configure_state(state, config, otp_apps) do
    %{
      state
      | config: config,
        otp_apps: otp_apps,
        call_site_ctx: CallSite.new_ctx(otp_apps, config.skip_modules)
    }
  end

  defp monitor(state, pid) when is_pid(pid) do
    if Map.has_key?(state.monitors, pid) do
      state
    else
      %{state | monitors: Map.put(state.monitors, pid, Process.monitor(pid))}
    end
  end

  defp monitor(state, _), do: state

  defp insert_unit(state, %Unit{id: id} = unit) do
    %{state | units: Map.put(state.units, id, unit), order: :queue.in(id, state.order)}
    |> enforce_unit_cap()
  end

  # FR9: keep the newest max_units units; count what is dropped
  defp enforce_unit_cap(state) do
    if map_size(state.units) > state.config.max_units do
      {{:value, id}, order} = :queue.out(state.order)
      {unit, units} = Map.pop(state.units, id)

      state = %{
        state
        | order: order,
          units: units,
          dropped_units: state.dropped_units + if(unit, do: 1, else: 0),
          last_evicted: max_id(state.last_evicted, id),
          background: drop_background(state.background, unit)
      }

      enforce_unit_cap(state)
    else
      state
    end
  end

  defp max_id(current, id) when is_integer(id), do: max(current, id)
  defp max_id(current, _id), do: current

  defp drop_background(background, %Unit{kind: :background, pid: pid, id: id}) do
    case background do
      %{^pid => {^id, _last}} -> Map.delete(background, pid)
      _ -> background
    end
  end

  defp drop_background(background, _unit), do: background

  # Resolves the unit a query belongs to, creating it when needed.
  defp owner_unit(state, id) when is_integer(id) do
    cond do
      Map.has_key?(state.units, id) ->
        {state, id}

      id <= state.last_evicted ->
        # the unit was already dropped (FR9); so is the query
        {state, :evicted}

      true ->
        # the query overtook its unit's start message
        {insert_unit(state, %Unit{id: id}), id}
    end
  end

  defp owner_unit(state, {:other, gap, pid, view, socket_id}) do
    id = {:other, gap}

    if Map.has_key?(state.units, id) do
      {state, id}
    else
      unit = %Unit{
        id: id,
        kind: :other,
        status: :ok,
        pid: pid,
        view: view,
        socket_id: socket_id,
        connected?: true,
        started_at: System.system_time(:microsecond)
      }

      {insert_unit(state, unit), id}
    end
  end

  defp owner_unit(state, {:background, pid}) do
    now = System.monotonic_time(:millisecond)
    idle = state.config.background_idle_ms

    case state.background do
      %{^pid => {id, last}} when now - last <= idle and is_map_key(state.units, id) ->
        {%{state | background: Map.put(state.background, pid, {id, now})}, id}

      _ ->
        id = {:background, System.unique_integer([:positive, :monotonic])}

        unit = %Unit{
          id: id,
          kind: :background,
          pid: pid,
          status: :ok,
          started_at: System.system_time(:microsecond)
        }

        state = insert_unit(state, unit)
        {%{state | background: Map.put(state.background, pid, {id, now})}, id}
    end
  end

  ## Queries

  defp add_query(state, :evicted, _raw) do
    %{state | orphan_queries: state.orphan_queries + 1}
  end

  defp add_query(state, unit_id, raw) do
    case state.units do
      %{^unit_id => unit} ->
        {query, state} = build_query(state, raw)
        max = state.config.max_queries_per_unit

        unit = %{
          unit
          | query_count: unit.query_count + 1,
            db_time_us: unit.db_time_us + (query.total_us || 0),
            analysis: Analysis.add(unit.analysis || Analysis.new(), query, max)
        }

        {unit, state} = maybe_hint(unit, query, state)

        if length_ok?(unit, max) do
          put_in(state.units[unit_id], %{unit | queries: [query | unit.queries]})
          |> log_later(unit)
        else
          state =
            put_in(state.units[unit_id], %{unit | dropped_queries: unit.dropped_queries + 1})

          %{state | dropped_queries: state.dropped_queries + 1}
        end

      _ ->
        # the unit was evicted while this query was being placed
        %{state | orphan_queries: state.orphan_queries + 1}
    end
  end

  # FR12: when a query's group first becomes an N+1 (at the threshold, with
  # queries that vary), work out its hint while the unit's tallies say which
  # tables were read before it.
  defp maybe_hint(%Unit{analysis: acc} = unit, %Query{statement: :read} = query, state) do
    key = Analysis.group_key(query)

    case Analysis.group(acc, key) do
      %{count: count, hint: nil, varied: true} = group
      when count >= state.config.n_plus_one_threshold ->
        state = fresh_schemas(state)
        hint = Analysis.hint(acc, group, state.schemas)
        {%{unit | analysis: Analysis.put_hint(acc, key, hint)}, state}

      _ ->
        {unit, state}
    end
  end

  defp maybe_hint(unit, _query, state), do: {unit, state}

  # In dev, schemas load on first use and change on code reload, so the
  # index is rebuilt when it is older than this. It is only needed when a
  # new N+1 appears.
  @schemas_max_age_ms 5_000

  defp fresh_schemas(state) do
    now = System.monotonic_time(:millisecond)

    if state.schemas != nil and now - state.schemas_at < @schemas_max_age_ms do
      state
    else
      %{state | schemas: Schemas.build(), schemas_at: now}
    end
  end

  defp length_ok?(%Unit{query_count: count, dropped_queries: dropped}, max),
    do: count - dropped <= max

  defp build_query(state, raw) do
    {classified, state} = classify(state, raw.sql)
    {query, ctx} = Query.build(raw, state.seq, state.call_site_ctx, classified)
    {query, %{state | seq: state.seq + 1, call_site_ctx: ctx}}
  end

  # Ecto caches its SQL, so the same strings come back again and again
  @max_fingerprints 4_096

  defp classify(state, sql) do
    case state.fingerprints do
      %{^sql => classified} ->
        {classified, state}

      cache ->
        classified = {Fingerprint.statement(sql), Fingerprint.fingerprint(sql)}
        cache = if map_size(cache) >= @max_fingerprints, do: %{}, else: cache
        {classified, %{state | fingerprints: Map.put(cache, sql, classified)}}
    end
  end

  defp bump(state, id) do
    case state.units do
      %{^id => unit} ->
        version = state.version + 1
        %{state | version: version, units: Map.put(state.units, id, %{unit | version: version})}

      _ ->
        state
    end
  end

  defp matches?(_unit, :all), do: true

  defp matches?(%Unit{} = unit, %{} = filter) do
    page = Map.get(filter, :page)
    (page != nil and unit.page == page) or unit.socket_id in Map.get(filter, :sockets, [])
  end

  defp findings(%Unit{analysis: nil}, _state), do: []

  defp findings(%Unit{analysis: acc} = unit, state) do
    acc
    |> Analysis.findings(state.config.n_plus_one_threshold, fn acc, group ->
      # a group flagged after the threshold was lowered
      Analysis.hint(acc, group, state.schemas || Schemas.build())
    end)
    |> Sightline.Ignore.mark(unit, state.config.ignore)
  end

  defp finalize(nil, _state), do: nil

  defp finalize(%Unit{} = unit, state) do
    findings = findings(unit, state)
    %{unit | queries: Enum.reverse(unit.queries), findings: findings, analysis: nil}
  end

  ## Terminal warnings (FR25)

  @log_quiet_ms 250

  # a query for a unit whose span is over, or that has none
  defp log_later(state, %Unit{status: :running}), do: state
  defp log_later(%{config: %{log_findings: false}} = state, _unit), do: state
  defp log_later(%{config: %{log_background: false}} = state, %Unit{kind: :background}), do: state

  defp log_later(state, %Unit{id: id}) do
    case state.log_timers do
      %{^id => {timer, _ref}} -> Process.cancel_timer(timer)
      _ -> :ok
    end

    ref = make_ref()
    timer = Process.send_after(self(), {:sightline_log, id, ref}, @log_quiet_ms)
    %{state | log_timers: Map.put(state.log_timers, id, {timer, ref})}
  end

  defp log_now(%{config: %{log_findings: false}} = state, _id), do: state

  defp log_now(state, id) do
    with %{^id => %Unit{analysis: %Analysis{} = acc} = unit} <- state.units,
         # FR25: background work is logged only with log_background: true
         true <- unit.kind != :background or state.config.log_background,
         new when new != [] <-
           Enum.reject(
             findings(unit, state),
             # FR26: ignored findings are not logged
             &(&1.ignored or MapSet.member?(acc.logged, log_key(&1)))
           ) do
      for finding <- new, do: Logger.warning("Sightline: " <> Format.finding(finding, unit))
      logged = Enum.reduce(new, acc.logged, &MapSet.put(&2, log_key(&1)))
      put_in(state.units[id], %{unit | analysis: %{acc | logged: logged}})
    else
      _ -> state
    end
  rescue
    # a warning is never worth the collector
    _ -> state
  end

  defp log_key(finding), do: {finding.type, finding.first_seq}
end
