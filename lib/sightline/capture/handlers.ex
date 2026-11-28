defmodule Sightline.Capture.Handlers do
  @moduledoc false
  # The :telemetry handlers. They run inside host processes (the request, the
  # LiveView, a Task), so each one:
  #
  #   * copies only small data and sends it on to the collector (NFR3)
  #   * sheds instead of sending when the collector is behind (NFR2)
  #   * catches everything, so :telemetry never detaches it and the host's
  #     request, event or query is never affected (FR3); a failure is counted
  #     and logged once per handler

  require Logger

  alias Sightline.Capture.{Attribution, Shedder, Tables}

  # Spans that open a unit of work (DESIGN.md section 1). LiveView render is a
  # unit too, by decision on the spec (FR6).
  @spans [
    {[:phoenix, :router_dispatch], :request},
    {[:phoenix, :live_view, :mount], :mount},
    {[:phoenix, :live_view, :handle_params], :handle_params},
    {[:phoenix, :live_view, :handle_event], :handle_event},
    {[:phoenix, :live_view, :render], :render},
    {[:phoenix, :live_component, :update], :lc_update},
    {[:phoenix, :live_component, :handle_event], :lc_handle_event}
  ]

  @kinds Map.new(@spans)

  def spans, do: @spans

  @doc false
  def span_kind(prefix), do: Map.fetch!(@kinds, prefix)

  def span_events do
    for {prefix, _kind} <- @spans, suffix <- [:start, :stop, :exception], do: prefix ++ [suffix]
  end

  ## Span handler

  def handle_span(event, measurements, metadata, config) do
    safe(:span, fn ->
      {prefix, [suffix]} = Enum.split(event, -1)
      kind = Map.fetch!(@kinds, prefix)

      case suffix do
        :start -> span_start(prefix, kind, measurements, metadata, config)
        :stop -> span_stop(prefix, measurements, metadata, :ok, config)
        :exception -> span_stop(prefix, measurements, metadata, :exception, config)
      end
    end)
  end

  defp span_start(prefix, kind, measurements, metadata, config) do
    id = System.unique_integer([:positive, :monotonic])
    parent = Attribution.push(id, prefix)

    attrs =
      metadata
      |> span_attrs(kind)
      |> Map.merge(%{kind: kind, parent_id: parent, started_at: started_at(measurements)})

    Shedder.notify({:sightline, :start, id, self(), attrs}, config.max_in_flight)
  end

  defp span_stop(prefix, measurements, metadata, status, config) do
    case Attribution.pop(prefix, live_view(metadata)) do
      nil ->
        :ok

      id ->
        duration = Map.get(measurements, :duration, 0)
        Shedder.notify({:sightline, :stop, id, duration, status}, config.max_in_flight)
    end
  end

  defp started_at(%{system_time: time}) when is_integer(time),
    do: System.convert_time_unit(time, :native, :microsecond)

  defp started_at(_), do: System.system_time(:microsecond)

  @doc false
  # Small, copied fields only: never the conn, the socket or its assigns.
  def span_attrs(%{conn: conn} = metadata, :request) do
    %{
      method: Map.get(conn, :method),
      path: Map.get(conn, :request_path),
      route: Map.get(metadata, :route),
      plug: Map.get(metadata, :plug),
      action: action(Map.get(metadata, :plug_opts)),
      page: page(conn)
    }
  end

  def span_attrs(%{socket: socket} = metadata, kind) do
    attrs = %{
      view: Map.get(socket, :view),
      socket_id: Map.get(socket, :id),
      connected?: Map.get(socket, :transport_pid) != nil,
      event: event_name(Map.get(metadata, :event)),
      component: Map.get(metadata, :component)
    }

    case {kind, metadata} do
      {:lc_update, %{assigns_sockets: list}} when is_list(list) ->
        Map.put(attrs, :components, length(list))

      _ ->
        attrs
    end
  end

  def span_attrs(_metadata, _kind), do: %{}

  # set by Sightline.Plug before the router runs
  defp page(%{private: %{sightline_page: page}}) when is_binary(page), do: page
  defp page(_conn), do: nil

  defp action(action) when is_atom(action), do: action
  defp action(_), do: nil

  defp event_name(event) when is_binary(event), do: event
  defp event_name(nil), do: nil
  defp event_name(event), do: inspect(event)

  # a connected LiveView process: its later queries go to "Other"
  defp live_view(%{socket: socket}) do
    if Map.get(socket, :transport_pid) != nil do
      {Map.get(socket, :view), Map.get(socket, :id)}
    end
  end

  defp live_view(_metadata), do: nil

  ## Query handler (FR5)

  def handle_query(_event, measurements, metadata, config) do
    safe(:query, fn ->
      {owner, via} = Attribution.owner()
      raw = raw_query(measurements, metadata, config.max_sql_bytes, via)
      Shedder.notify({:sightline, :query, owner, raw}, config.max_in_flight)
    end)
  end

  @doc false
  # The small copy of a query event that leaves the host process (FR5).
  def raw_query(measurements, metadata, max_sql_bytes, via) do
    {sql, truncated?} = sql(Map.get(metadata, :query), max_sql_bytes)

    {result, num_rows} =
      case Map.get(metadata, :result) do
        {:ok, %{num_rows: rows}} -> {:ok, rows}
        {:ok, _} -> {:ok, nil}
        _ -> {:error, nil}
      end

    %{
      sql: sql,
      sql_truncated?: truncated?,
      repo: Map.get(metadata, :repo),
      source: Map.get(metadata, :source),
      num_rows: num_rows,
      result: result,
      times: Map.take(measurements, [:queue_time, :query_time, :decode_time, :total_time]),
      # FR13 compares parameters by hash; the values are never kept (NFR5)
      params_hash: :erlang.phash2(Map.get(metadata, :params)),
      pid: self(),
      via: via,
      stacktrace: Map.get(metadata, :stacktrace),
      initial_call: Process.get(:"$initial_call")
    }
  end

  defp sql(sql, max) when is_binary(sql) and byte_size(sql) > max,
    do: {:binary.copy(binary_part(sql, 0, max)), true}

  defp sql(sql, _max) when is_binary(sql), do: {sql, false}
  defp sql(nil, _max), do: {"", false}
  defp sql(iodata, max), do: iodata |> IO.iodata_to_binary() |> sql(max)

  ## Repo discovery (DESIGN.md section 2)

  def handle_repo_init(_event, _measurements, metadata, config) do
    safe(:repo_init, fn ->
      opts = Map.get(metadata, :opts, [])

      case Keyword.get(opts, :telemetry_prefix) do
        prefix when is_list(prefix) -> Sightline.Capture.attach_repo_prefix(prefix, config)
        _ -> :ok
      end

      Sightline.Capture.repo_started(Map.get(metadata, :repo))
    end)
  end

  ## Safety (FR3)

  @doc false
  def safe(handler, fun) do
    fun.()
    :ok
  catch
    kind, reason -> failure(handler, kind, reason, __STACKTRACE__)
  end

  @doc false
  def failure(handler, kind, reason, stacktrace) do
    :counters.add(Tables.counters(), Tables.failures_slot(), 1)

    if :ets.insert_new(Tables.table(), {{:logged, handler}, true}) do
      Logger.error(
        "Sightline #{handler} handler failed; the host app is unaffected and further " <>
          "failures of this handler are counted, not logged:\n" <>
          Exception.format(kind, reason, stacktrace)
      )
    end

    :ok
  catch
    # the tables themselves are gone (Sightline is shutting down)
    _, _ -> :ok
  end
end
