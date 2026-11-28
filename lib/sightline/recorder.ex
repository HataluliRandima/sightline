defmodule Sightline.Recorder do
  @moduledoc false
  # Capture for the test assertions (FR23). Separate from the dev capture
  # (Sightline.Capture): no collector, no caps shared with the toolbar, and
  # handlers attached only while at least one assertion runs (FR2).
  #
  # An assertion calls start/1 in the test process. That creates an ETS
  # table for the recording, registers it under the test's pid in the
  # recordings table, and attaches the handlers if no other assertion has.
  # stop/1 unregisters it, detaches the handlers when it was the last one,
  # and returns what was recorded.
  #
  # The handlers run in the host processes. A query or span belongs to a
  # recording when its process, or a process in its `$callers` chain, is the
  # test that started it: a LiveView started by `live/2` has the test in
  # `$callers`, and so do the Tasks it starts. Queries of other tests, which
  # may run at the same time with `async: true`, are never recorded.
  #
  # Units of work are tracked as in dev: each process keeps a stack of open
  # spans in its dictionary, and the recording's table maps each process to
  # its current unit, so a child process finds its parent's unit through
  # `$callers` (FR6, FR7).
  #
  # Table rows:
  #
  #   {{:q, seq}, unit_id | nil, raw_query}
  #   {{:unit, id}, attrs}
  #   {{:owner, pid}, unit_id}
  #
  # The handlers catch everything (FR3) through Sightline.Capture.Handlers.

  use GenServer

  alias Sightline.Capture.{Handlers, Tables}

  @stack {__MODULE__, :stack}
  @spans_id {Sightline.Recorder, :spans}

  @type recording :: %{owner: pid(), table: :ets.tid()}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Starts a recording for the calling process."
  @spec start(keyword()) :: recording()
  def start(opts) do
    # FR2: no handler outside dev and test, not even for an assertion
    unless Sightline.Setup.attach_allowed?() do
      raise "Sightline's assertions run in dev and test only, not in #{inspect(Sightline.Setup.env())}"
    end

    config = Sightline.Config.build(opts)
    prefixes = Enum.map(repos(config), &Sightline.Capture.repo_prefix/1)
    table = :ets.new(:sightline_recording, [:ordered_set, :public])
    owner = self()
    :ok = GenServer.call(__MODULE__, {:start, owner, table, prefixes, config.max_sql_bytes})
    %{owner: owner, table: table}
  end

  @doc """
  Ends a recording: `%{queries: [{seq, unit_id | nil, raw}], units: %{id => attrs}}`,
  queries in the order they ran.
  """
  def stop(%{owner: owner, table: table}) do
    :ok = GenServer.call(__MODULE__, {:stop, owner, table})
    rows = :ets.tab2list(table)
    :ets.delete(table)

    Enum.reduce(rows, %{queries: [], units: %{}}, fn
      {{:q, seq}, unit, raw}, acc -> %{acc | queries: [{seq, unit, raw} | acc.queries]}
      {{:unit, id}, attrs}, acc -> %{acc | units: Map.put(acc.units, id, attrs)}
      _, acc -> acc
    end)
    |> Map.update!(:queries, &Enum.reverse/1)
  end

  # Configured repos, else every running repo started by name.
  defp repos(%{repos: [_ | _] = repos}), do: repos
  defp repos(_config), do: Enum.filter(Ecto.Repo.all_running(), &is_atom/1)

  ## Server: attaches while recordings exist

  @impl true
  def init(_opts) do
    # after a restart: nothing is recording any more
    for %{id: id} <- :telemetry.list_handlers([]),
        match?({Sightline.Recorder, :spans}, id) or match?({Sightline.Recorder, :query, _}, id),
        do: :telemetry.detach(id)

    :ets.delete_all_objects(Tables.recordings())
    {:ok, %{recordings: %{}, prefixes: MapSet.new()}}
  end

  @impl true
  def handle_call({:start, owner, table, prefixes, max_sql_bytes}, _from, state) do
    :ets.insert(Tables.recordings(), {owner, table})
    ref = Process.monitor(owner)
    state = %{state | recordings: Map.put(state.recordings, table, {owner, ref})}

    if map_size(state.recordings) == 1 do
      :telemetry.attach_many(@spans_id, Handlers.span_events(), &__MODULE__.handle_span/4, nil)
    end

    new = prefixes |> MapSet.new() |> MapSet.difference(state.prefixes)

    for prefix <- new do
      :telemetry.attach(
        {Sightline.Recorder, :query, prefix},
        prefix ++ [:query],
        &__MODULE__.handle_query/4,
        %{max_sql_bytes: max_sql_bytes}
      )
    end

    {:reply, :ok, %{state | prefixes: MapSet.union(state.prefixes, new)}}
  end

  def handle_call({:stop, owner, table}, _from, state) do
    {:reply, :ok, remove(state, owner, table)}
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, owner, _reason}, state) do
    # a test that died during its assertion
    tables = for {table, {^owner, _}} <- state.recordings, do: table
    {:noreply, Enum.reduce(tables, state, &remove(&2, owner, &1))}
  end

  defp remove(state, owner, table) do
    case Map.pop(state.recordings, table) do
      {nil, _} ->
        state

      {{^owner, ref}, recordings} ->
        Process.demonitor(ref, [:flush])
        :ets.delete_object(Tables.recordings(), {owner, table})

        if map_size(recordings) == 0 do
          :telemetry.detach(@spans_id)

          for prefix <- state.prefixes,
              do: :telemetry.detach({Sightline.Recorder, :query, prefix})

          %{state | recordings: recordings, prefixes: MapSet.new()}
        else
          %{state | recordings: recordings}
        end
    end
  end

  ## Handlers (run in host processes)

  # The recordings this process works for: its own, or those of the nearest
  # process in its `$callers` chain that has any.
  defp tables do
    Enum.find_value([self() | Process.get(:"$callers", [])], [], fn pid ->
      case :ets.lookup(Tables.recordings(), pid) do
        [] -> nil
        rows -> Enum.map(rows, &elem(&1, 1))
      end
    end)
  end

  @doc false
  def handle_span(event, measurements, metadata, _config) do
    Handlers.safe(:recorder_span, fn ->
      {prefix, [suffix]} = Enum.split(event, -1)

      case suffix do
        :start -> span_start(prefix, measurements, metadata)
        _ -> span_stop(prefix, suffix, metadata)
      end
    end)
  end

  defp span_start(prefix, _measurements, metadata) do
    case tables() do
      [] ->
        :ok

      tables ->
        kind = Handlers.span_kind(prefix)
        id = System.unique_integer([:positive, :monotonic])
        stack = Process.get(@stack, [])
        parent = parent_id(stack)
        Process.put(@stack, [{id, prefix} | stack])

        attrs =
          metadata
          |> Handlers.span_attrs(kind)
          |> Map.merge(%{kind: kind, parent_id: parent, pid: self(), status: :running})

        for table <- tables do
          :ets.insert(table, [{{:unit, id}, attrs}, {{:owner, self()}, id}])
        end

        :ok
    end
  end

  defp parent_id([{parent, _prefix} | _]), do: parent
  defp parent_id([]), do: nil

  defp span_stop(prefix, suffix, metadata) do
    case Process.get(@stack, []) do
      [{id, ^prefix} | rest] ->
        Process.put(@stack, rest)
        status = if suffix == :exception, do: :exception, else: :ok

        for table <- tables() do
          with [{key, attrs}] <- :ets.lookup(table, {:unit, id}),
               do: :ets.insert(table, {key, %{attrs | status: status}})

          case rest do
            [{parent, _} | _] ->
              if :ets.member(table, {:unit, parent}),
                do: :ets.insert(table, {{:owner, self()}, parent}),
                else: :ets.delete(table, {:owner, self()})

            [] ->
              after_callbacks(table, metadata)
          end
        end

        :ok

      _ ->
        # a span that started before any recording did
        :ok
    end
  end

  # A connected LiveView between callbacks (handle_info, ...): its queries,
  # and those of its children, form one "outside callbacks" unit, as in dev
  # (FR6). Any other process owns nothing after its last span.
  defp after_callbacks(table, %{socket: socket}) when is_map(socket) do
    if Map.get(socket, :transport_pid) != nil do
      id = {:other, self()}
      attrs = %{kind: :other, view: Map.get(socket, :view), pid: self(), status: :ok}
      :ets.insert_new(table, {{:unit, id}, attrs})
      :ets.insert(table, {{:owner, self()}, id})
    else
      :ets.delete(table, {:owner, self()})
    end
  end

  defp after_callbacks(table, _metadata), do: :ets.delete(table, {:owner, self()})

  @doc false
  def handle_query(_event, measurements, metadata, config) do
    Handlers.safe(:recorder_query, fn ->
      case tables() do
        [] ->
          :ok

        tables ->
          for table <- tables do
            {unit, via} = owner(table)
            raw = Handlers.raw_query(measurements, metadata, config.max_sql_bytes, via)
            :ets.insert(table, {{:q, System.unique_integer([:monotonic])}, unit, raw})
          end

          :ok
      end
    end)
  end

  defp owner(table) do
    case :ets.lookup(table, {:owner, self()}) do
      [{_, id}] ->
        {id, :self}

      [] ->
        case live_view() do
          nil ->
            Enum.find_value(Process.get(:"$callers", []), {nil, :none}, fn pid ->
              case :ets.lookup(table, {:owner, pid}) do
                [{_, id}] -> {id, :callers}
                [] -> nil
              end
            end)

          view ->
            # a LiveView between callbacks that the recording never saw a
            # callback of (mounted before the assertion began)
            id = {:other, self()}
            attrs = %{kind: :other, view: view, pid: self(), status: :ok}
            :ets.insert_new(table, {{:unit, id}, attrs})
            :ets.insert(table, {{:owner, self()}, id})
            {id, :self}
        end
    end
  end

  # LiveView sets a LiveView process's initial call to the view's mount/3
  defp live_view do
    with {view, :mount, 3} when is_atom(view) <- Process.get(:"$initial_call"),
         true <- function_exported?(view, :__live__, 0) do
      view
    else
      _ -> nil
    end
  end
end
