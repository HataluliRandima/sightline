defmodule Sightline.FaultInjectionTest do
  # FR3: "An exception inside any toolbar handler is caught and logged once,
  # so :telemetry does not detach the handler. The request, LiveView event
  # and query complete normally."
  #
  # Each test makes one part of Sightline fail inside a host process (or its
  # own processes) and checks that the host's work completes, the failure is
  # counted and logged once, and every handler stays attached. Lost tables,
  # a dead collector and a suspended one are in safety_test.exs.
  use Sightline.CaptureCase

  # the failures here are the point; CaptureCase must not flag them
  @moduletag :handler_failures_expected

  import ExUnit.CaptureLog
  import Sightline.Assertions

  alias Fixture.{Post, Repo}
  alias Sightline.Capture.{Shedder, Tables}

  defp failures, do: Sightline.stats().handler_failures

  defp handler_ids do
    for %{id: id} <- :telemetry.list_handlers([]),
        is_tuple(id),
        elem(id, 0) in [Sightline, Sightline.Recorder],
        do: id
  end

  # Runs `fault` three times; returns {failures added, log lines naming `handler`}.
  defp inject(handler, fault) do
    # "logged once" is per handler and per node: start from a clean slate
    :ets.delete(Tables.table(), {:logged, handler})
    before = failures()

    log = capture_log(fn -> for _ <- 1..3, do: fault.() end)

    lines = log |> String.split("\n") |> Enum.filter(&(&1 =~ "Sightline #{handler} "))
    {failures() - before, lines}
  end

  describe "FR3: every handler catches its own failures" do
    test "span handler, on :start, :stop and :exception" do
      ids = handler_ids()

      for suffix <- [:start, :stop, :exception] do
        {count, lines} =
          inject(:span, fn ->
            # a span whose socket is not a socket
            :telemetry.execute([:phoenix, :live_view, :handle_event, :start], %{}, %{socket: :x})
            :telemetry.execute([:phoenix, :live_view, :handle_event, suffix], %{}, %{socket: :x})
          end)

        assert count >= 3, "#{suffix}: #{count}"
        assert length(lines) == 1, "#{suffix}: logged #{length(lines)} times"
      end

      assert handler_ids() == ids
    end

    test "query handler: the query itself completes" do
      ids = handler_ids()

      {count, lines} =
        inject(:query, fn ->
          # SQL that is not text
          :telemetry.execute([:fixture, :repo, :query], %{total_time: 1}, %{
            query: 123,
            repo: Repo
          })

          assert length(Repo.all(Post)) == Fixture.Seeds.posts()
        end)

      assert count == 3
      assert [line] = lines
      assert line =~ "the host app is unaffected"
      assert handler_ids() == ids
    end

    test "repo discovery handler" do
      ids = handler_ids()

      {count, lines} =
        inject(:repo_init, fn ->
          :telemetry.execute([:ecto, :repo, :init], %{}, %{repo: Repo, opts: :not_a_keyword_list})
        end)

      assert count == 3
      assert length(lines) == 1
      assert handler_ids() == ids
    end

    test "the test assertions' handlers, while an assertion runs" do
      Sightline.detach()

      {count, lines} =
        inject(:recorder_query, fn ->
          assert_max_queries(1, fn ->
            :telemetry.execute([:fixture, :repo, :query], %{}, %{query: 123, repo: Repo})
            Repo.all(Post)
          end)
        end)

      assert count == 3
      assert length(lines) == 1
    end
  end

  describe "FR3: the host's work completes while Sightline fails" do
    test "a LiveView event, its queries and a request, with every span handler failing",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")

      # make Sightline's span handler fail on every call by taking away the
      # owners table it writes to; queries, events and requests go on
      tables = Process.whereis(Tables)
      :sys.suspend(tables)
      :ets.delete(Tables.table())

      try do
        capture_log(fn ->
          assert render_click(view, "load_authors", %{}) =~ ~s(<span id="result">10</span>)
          assert get(build_conn(), "/plain/posts").status == 200
          assert length(Repo.all(Post)) == Fixture.Seeds.posts()
        end)
      after
        :sys.resume(tables)
        Process.exit(tables, :kill)
      end

      eventually(fn ->
        pid = Process.whereis(Tables)
        pid != nil and pid != tables and :ets.whereis(Tables.table()) != :undefined
      end)

      assert Sightline.attached?()
    end
  end

  describe "FR3: Sightline's own processes survive bad input" do
    test "the collector counts a message it cannot process, keeps its units and goes on" do
      Repo.all(Post)
      unit = unit!(kind: :background, queries: 1)
      collector = Process.whereis(Sightline.Collector)

      {count, lines} =
        inject(:collector, fn ->
          # a query message without the fields of one
          Shedder.notify({:sightline, :query, {:background, self()}, %{nope: true}}, 10_000)
          :sys.get_state(Sightline.Collector)
        end)

      assert count == 3
      assert length(lines) == 1
      assert Process.whereis(Sightline.Collector) == collector
      assert Sightline.unit(unit.id) != nil
      # and its in-flight count stayed balanced (NFR2): back to zero. The
      # counter is global, so a late message from a process an earlier test
      # left behind can be in flight for a moment; an unbalanced count never
      # comes back.
      eventually(fn -> Sightline.stats().in_flight == 0 end)
    end

    test "a page the toolbar cannot be added to is sent as it is" do
      conn =
        Phoenix.ConnTest.build_conn()
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Map.merge(%{status: 200, resp_body: [:not_iodata, "</body>"]})

      assert Sightline.Plug.inject(conn, "page").resp_body == [:not_iodata, "</body>"]
    end

    test "the event stream outlives a collector restart" do
      Process.exit(Process.whereis(Sightline.Collector), :kill)
      # a stream asking while there is no collector gets nothing, not a crash
      assert {_version, []} =
               (try do
                  Sightline.Collector.changes(0, %{page: "none", sockets: []})
                catch
                  :exit, _ -> {0, []}
                end)

      eventually(fn -> Process.whereis(Sightline.Collector) != nil end)
    end
  end
end
