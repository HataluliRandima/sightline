defmodule Sightline.ContractTest do
  # Risk "LiveView or Ecto change telemetry event names or metadata": for
  # every event Sightline relies on, assert it fires with the keys Sightline
  # reads, on whichever versions are installed. The CI matrix runs this on
  # each supported LiveView, Phoenix and Ecto SQL version (NFR4).
  use Fixture.Case

  import Sightline.TestHelpers

  setup do
    test_pid = self()
    id = {__MODULE__, make_ref()}

    events =
      Enum.flat_map(Sightline.Capture.Handlers.spans(), fn {prefix, _} ->
        [prefix ++ [:start], prefix ++ [:stop]]
      end) ++ [[:fixture, :repo, :query], [:ecto, :repo, :init]]

    :telemetry.attach_many(
      id,
      events,
      fn event, measurements, meta, _ -> send(test_pid, {:event, event, measurements, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    :ok
  end

  defp received(event) do
    collect([]) |> Enum.filter(fn {e, _, _} -> e == event end)
  end

  defp collect(acc) do
    receive do
      {:event, e, m, meta} -> collect([{e, m, meta} | acc])
    after
      100 -> Enum.reverse(acc)
    end
  end

  defp assert_socket(meta) do
    socket = Map.fetch!(meta, :socket)
    assert is_atom(Map.fetch!(socket, :view))
    assert is_binary(Map.fetch!(socket, :id))
    assert Map.has_key?(socket, :transport_pid)
  end

  defp assert_span(events, prefix, fun) do
    starts = for {e, m, meta} <- events, e == prefix ++ [:start], do: {m, meta}
    stops = for {e, m, _} <- events, e == prefix ++ [:stop], do: m
    assert starts != [], "no #{inspect(prefix ++ [:start])}"
    assert length(stops) == length(starts)
    assert Enum.all?(starts, fn {m, _} -> is_integer(m.system_time) end)
    assert Enum.all?(stops, &is_integer(&1.duration))
    Enum.each(starts, fn {_m, meta} -> fun.(meta) end)
  end

  test "[:phoenix, :router_dispatch]: conn, route, plug, plug_opts", %{conn: conn} do
    get(conn, "/plain/posts")

    assert_span(collect([]), [:phoenix, :router_dispatch], fn meta ->
      assert %Plug.Conn{method: "GET", request_path: "/plain/posts"} = meta.conn
      assert meta.route == "/plain/posts"
      assert meta.plug == Fixture.PostController
      assert meta.plug_opts == :index
    end)
  end

  test "LiveView mount and handle_params: socket", %{conn: conn} do
    {:ok, _view, _html} = live(conn, "/posts")
    events = collect([])

    assert_span(events, [:phoenix, :live_view, :mount], &assert_socket/1)
    assert_span(events, [:phoenix, :live_view, :handle_params], &assert_socket/1)
  end

  test "LiveView handle_event and render: socket, event", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/posts")
    _ = collect([])
    render_click(view, "badges", %{})
    events = collect([])

    assert_span(events, [:phoenix, :live_view, :handle_event], fn meta ->
      assert_socket(meta)
      assert meta.event == "badges"
    end)

    assert_span(events, [:phoenix, :live_view, :render], &assert_socket/1)
  end

  test "LiveComponent update and handle_event: socket, component, assigns_sockets, event",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/posts")
    _ = collect([])
    render_click(view, "cards", %{})

    assert_span(collect([]), [:phoenix, :live_component, :update], fn meta ->
      assert_socket(meta)
      assert meta.component == Fixture.CommentCard
      assert is_list(meta.assigns_sockets)
    end)

    view |> with_target("#card-1") |> render_click("like", %{})

    assert_span(collect([]), [:phoenix, :live_component, :handle_event], fn meta ->
      assert_socket(meta)
      assert meta.component == Fixture.CommentCard
      assert meta.event == "like"
    end)
  end

  test "[app, :repo, :query]: measurements and metadata" do
    Fixture.Repo.all(Fixture.Post)
    [{_, measurements, meta}] = received([:fixture, :repo, :query])

    assert is_integer(measurements.total_time)
    assert is_integer(measurements.query_time)

    for key <- [:query, :repo, :source, :result, :params, :stacktrace],
        do: assert(Map.has_key?(meta, key), "missing #{key}")

    assert meta.repo == Fixture.Repo
    assert {:ok, %{num_rows: _}} = meta.result
    assert [{_, _, _, _} | _] = meta.stacktrace
  end

  test "[:ecto, :repo, :init]: repo and telemetry_prefix" do
    start_supervised!({Fixture.Repo, name: nil, pool_size: 1})

    [{_, _, meta}] = eventually(fn -> nonempty(received([:ecto, :repo, :init])) end)
    assert meta.repo == Fixture.Repo
    assert Keyword.fetch!(meta.opts, :telemetry_prefix) == [:fixture, :repo]
  end

  defp nonempty([]), do: nil
  defp nonempty(list), do: list
end
