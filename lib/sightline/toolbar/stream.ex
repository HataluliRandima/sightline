defmodule Sightline.Toolbar.Stream do
  @moduledoc false
  # The toolbar's live feed (FR18): a Server-Sent Events response from the
  # request process that asked for it (DESIGN.md section 3). It asks the
  # collector every @poll_ms for the units of its page that changed since the
  # last answer and sends their summaries as one `units` event, so a new
  # unit reaches the browser well within FR18's second.
  #
  # Polling keeps the collector free of subscribers: an open toolbar costs
  # one small call per poll, and a closed one costs nothing once its next
  # write fails. A comment line every @ping_ms finds closed connections
  # while nothing changes.

  import Plug.Conn

  alias Sightline.Collector
  alias Sightline.Toolbar.JSON

  @poll_ms 200
  @ping_ms 15_000
  # units per event; the rest follow in the next poll
  @max_units 200

  def run(conn, filter, opts \\ []) do
    conn =
      conn
      |> put_resp_header("content-type", "text/event-stream")
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("x-accel-buffering", "no")
      |> send_chunked(200)

    timing = {Keyword.get(opts, :poll_ms, @poll_ms), Keyword.get(opts, :ping_ms, @ping_ms)}

    case chunk(conn, "retry: 1000\n\n") do
      {:ok, conn} -> loop(conn, filter, 0, now(), timing)
      {:error, _} -> conn
    end
  end

  defp loop(conn, filter, since, last_write, {poll_ms, ping_ms} = timing) do
    {version, units} = changes(since, filter)

    result =
      cond do
        units != [] ->
          data = units |> Enum.take(@max_units) |> Enum.map(&JSON.summary/1)
          payload = Phoenix.json_library().encode_to_iodata!(%{units: data})
          chunk(conn, ["event: units\ndata: ", payload, "\n\n"])

        now() - last_write >= ping_ms ->
          chunk(conn, ": ping\n\n")

        true ->
          :idle
      end

    case result do
      {:ok, conn} ->
        Process.sleep(poll_ms)
        loop(conn, filter, version, now(), timing)

      :idle ->
        Process.sleep(poll_ms)
        loop(conn, filter, version, last_write, timing)

      {:error, _closed} ->
        conn
    end
  end

  defp changes(since, filter) do
    Collector.changes(since, filter)
  catch
    # the collector is restarting: try again on the next poll
    :exit, _ -> {since, []}
  end

  defp now, do: System.monotonic_time(:millisecond)
end
