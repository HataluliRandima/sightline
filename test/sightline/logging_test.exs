defmodule Sightline.LoggingTest do
  # FR25: each finding logs one warning line with its call site; a repeated
  # N+1 logs once per unit of work, not once per query.
  use Sightline.CaptureCase

  import ExUnit.CaptureLog

  alias Fixture.{Post, Repo}

  @opts [repos: [Fixture.Repo, Fixture.RepoNoStack], otp_apps: [:sightline]]

  setup do
    :ok = Sightline.attach([log_findings: true] ++ @opts)
    :ok
  end

  defp at(id), do: "test/support/fixture/web.ex:#{Expectations.line(id)}"

  defp sightline_lines(log) do
    log |> String.split("\n") |> Enum.filter(&(&1 =~ "Sightline: "))
  end

  # mounts with logging off, so the page's own N+1 (P1) is not logged
  defp posts_view(conn) do
    :ok = Sightline.attach([log_findings: false] ++ @opts)
    {:ok, view, _html} = live(conn, "/posts")
    eventually(fn -> unit!(kind: :mount, connected?: true).status != :running end)
    :sys.get_state(Sightline.Collector)
    :ok = Sightline.attach([log_findings: true] ++ @opts)
    view
  end

  # Runs `fun`, waits for the collector to handle what it caused, and returns
  # the Sightline warning lines it logged.
  defp logged(fun, wait_for \\ []) do
    log =
      capture_log(fn ->
        fun.()
        if wait_for != [], do: eventually(fn -> unit!(wait_for).status != :running end)
        # an "outside callbacks" unit logs once its queries are quiet
        Process.sleep(400)
        :sys.get_state(Sightline.Collector)
      end)

    sightline_lines(log)
  end

  describe "FR25: one warning line per finding, with its call site" do
    test "P2: ten queries, one line naming the count, call site, unit and fix", %{conn: conn} do
      view = posts_view(conn)
      Sightline.reset()

      lines =
        logged(
          fn -> render_click(view, "load_authors", %{}) end,
          kind: :handle_event,
          event: "load_authors"
        )

      assert [line] = lines
      assert line =~ "[warning]"

      assert line =~
               ~s(N+1 query: 10 queries on "authors" from #{at("P2")} ) <>
                 ~s{(Fixture.PostsLive.handle_event/3) } <>
                 ~s(in Fixture.PostsLive handle_event "load_authors". Fix: consider preloading)
    end

    test "P1: the fix names the association", %{conn: conn} do
      [line] = logged(fn -> live(conn, "/posts") end, kind: :mount, connected?: true)
      assert line =~ "from #{at("P1")}"
      assert line =~ "in Fixture.PostsLive mount. Fix: preload(:comments) on Fixture.Post"
    end

    test "N5: a duplicate names both call sites", %{conn: conn} do
      view = posts_view(conn)
      Sightline.reset()

      [line] = logged(fn -> render_click(view, "dup", %{}) end, kind: :handle_event, event: "dup")
      assert line =~ ~s(Duplicate query: the same query on "posts" ran 2 times from #{at("N5a")})
      assert line =~ "and #{at("N5b")}"
    end

    test "P9: without stacktrace the line says how to get the call site", %{conn: conn} do
      view = posts_view(conn)
      Sightline.reset()

      [line] =
        logged(fn -> render_click(view, "no_stack_loop", %{}) end,
          kind: :handle_event,
          event: "no_stack_loop"
        )

      assert line =~
               "from an unknown call site (set stacktrace: true on Fixture.RepoNoStack to see it)"
    end

    test "P4: queries outside callbacks are logged once they are quiet", %{conn: conn} do
      view = posts_view(conn)
      Sightline.reset()

      [line] =
        logged(fn ->
          send(view.pid, :refresh)
          render(view)
        end)

      assert line =~ "from #{at("P4")}"
      assert line =~ "in Fixture.PostsLive outside callbacks"
    end

    test "true negatives log nothing (N1, N2, X1)", %{conn: conn} do
      assert logged(fn -> live(conn, "/preloaded") end, kind: :mount, view: Fixture.PreloadedLive) ==
               []

      view = posts_view(conn)
      Sightline.reset()
      id = hd(Repo.all(Post)).id

      assert logged(fn ->
               render_click(view, "preload_all", %{})
               render_click(view, "save", %{"id" => id})
             end) == []
    end
  end

  describe "FR25: a repeated N+1 logs once per unit of work" do
    test "each event is its own unit: two clicks, two lines", %{conn: conn} do
      view = posts_view(conn)
      Sightline.reset()

      lines =
        logged(fn ->
          render_click(view, "load_authors", %{})
          render_click(view, "load_authors", %{})
        end)

      assert length(lines) == 2
    end

    test "late queries after the unit was logged do not log it again" do
      # through the shedder, as the handlers send, so its in-flight count
      # stays balanced (NFR2)
      notify = &Sightline.Capture.Shedder.notify(&1, 10_000)
      id = System.unique_integer([:positive])
      pid = self()

      raw = fn seq ->
        %{
          sql: ~s{SELECT a0."id" FROM "authors" AS a0 WHERE (a0."id" = ?)},
          sql_truncated?: false,
          repo: Repo,
          source: "authors",
          num_rows: 1,
          result: :ok,
          times: %{},
          params_hash: seq,
          pid: pid,
          via: :self,
          stacktrace: nil,
          initial_call: nil
        }
      end

      lines =
        logged(fn ->
          notify.({:sightline, :start, id, pid, %{kind: :handle_event, event: "e"}})
          for i <- 1..3, do: notify.({:sightline, :query, id, raw.(i)})
          notify.({:sightline, :stop, id, 0, :ok})
          # children finishing after the unit stopped
          for i <- 4..6, do: notify.({:sightline, :query, id, raw.(i)})
        end)

      assert [line] = lines
      assert line =~ "N+1 query: 3 queries"
      assert Sightline.unit(id).query_count == 6
    end
  end

  describe "configuration" do
    test "log_findings: false logs nothing", %{conn: conn} do
      view = posts_view(conn)
      :ok = Sightline.attach([log_findings: false] ++ @opts)

      assert logged(fn -> render_click(view, "load_authors", %{}) end,
               kind: :handle_event,
               event: "load_authors"
             ) == []
    end

    test "log_findings must be a boolean" do
      assert_raise ArgumentError, fn -> Sightline.Config.build(log_findings: :yes) end
    end
  end

  describe "FR25: background work is logged only with log_background: true" do
    # an N+1 in the test process: outside any request or LiveView
    defp background_n_plus_one do
      for id <- 1..3, do: Repo.get(Fixture.Author, id)
    end

    test "by default its findings are found but not logged" do
      assert logged(&background_n_plus_one/0) == []
      assert [%Sightline.Finding{type: :n_plus_one}] = unit!(kind: :background).findings
    end

    test "log_background: true logs them" do
      :ok = Sightline.attach([log_findings: true, log_background: true] ++ @opts)
      assert [line] = logged(&background_n_plus_one/0)
      assert line =~ ~s(N+1 query: 3 queries on "authors")
      assert line =~ "in background process"
    end

    test "requests and LiveView callbacks are logged as before", %{conn: conn} do
      assert [_line] = logged(fn -> get(conn, "/plain/posts") end, kind: :request)
    end

    test "log_background must be a boolean" do
      assert Sightline.Config.build().log_background == false
      assert_raise ArgumentError, fn -> Sightline.Config.build(log_background: :yes) end
    end
  end
end
