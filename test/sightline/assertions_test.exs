defmodule Sightline.AssertionsTest do
  # FR23 against the fixture app, and FR2's rule for the test environment:
  # handlers are attached only while an assertion runs. Isolation between
  # async tests is in assertions_async_test.exs.
  use Fixture.Case

  import ExUnit.CaptureLog
  import Sightline.Assertions

  alias Fixture.{Expectations, Post, Repo}

  defp recorder_handlers do
    for %{id: id} <- :telemetry.list_handlers([]),
        is_tuple(id),
        elem(id, 0) == Sightline.Recorder,
        do: id
  end

  defp posts_view(conn) do
    {:ok, view, _html} = live(conn, "/posts")
    view
  end

  defp failure(fun) do
    error = assert_raise ExUnit.AssertionError, fun
    error.message
  end

  defp at(id), do: "test/support/fixture/web.ex:#{Expectations.line(id)}"

  describe "FR23: assert_max_queries/2" do
    test "counts the queries of live/2 and render_click/2 and returns their result",
         %{conn: conn} do
      # dead mount (1) + connected mount (MOUNT + P1's 10)
      assert {:ok, view, html} = assert_max_queries(12, fn -> live(conn, "/posts") end)
      assert html =~ "post-1"

      html = assert_max_queries(10, fn -> render_click(view, "load_authors", %{}) end)
      assert html =~ ~s(<span id="result">10</span>)

      message =
        failure(fn -> assert_max_queries(9, fn -> render_click(view, "load_authors") end) end)

      assert message =~ "Expected at most 9 queries, got 10"
      assert message =~ ~s(Fixture.PostsLive handle_event "load_authors": 10 queries)
      assert message =~ ~r/FROM [`"]authors[`"]/
      # every query with its call site
      assert length(String.split(message, "from #{at("P2")}")) == 11
    end

    test "fails on one query too many, lists the units in order", %{conn: conn} do
      message = failure(fn -> assert_max_queries(11, fn -> live(conn, "/posts") end) end)

      assert message =~ "got 12"
      # the dead render's mount (nested in the GET request), then the connected one
      assert message =~
               ~r/Fixture.PostsLive mount \(disconnected\): 1 query.*Fixture.PostsLive mount: 11 queries/s

      assert message =~ "from #{at("MOUNT")}"
      assert message =~ "from #{at("P1")}"
    end

    test "queries in Task children of a LiveView are counted (FR7)", %{conn: conn} do
      view = posts_view(conn)
      assert_max_queries(10, fn -> render_click(view, "stats", %{}) end)

      assert failure(fn -> assert_max_queries(9, fn -> render_click(view, "stats") end) end) =~
               "got 10"
    end

    test "transaction statements are not counted (N6: begin, 5 inserts, commit)", %{conn: conn} do
      view = posts_view(conn)
      assert_max_queries(5, fn -> render_click(view, "bulk_insert", %{}) end)
    end

    test "queries the test process runs itself are counted" do
      assert_max_queries(1, fn -> Repo.all(Post) end)
      assert failure(fn -> assert_max_queries(0, fn -> Repo.all(Post) end) end) =~ "got 1"
    end

    test "only the configured repos are watched" do
      assert_max_queries(0, fn -> Repo.all(Post) end, repos: [Fixture.RepoNoStack])
      assert_max_queries(1, fn -> Repo.all(Post) end, repos: [Repo])
    end

    test "long lists are cut" do
      message =
        failure(fn ->
          assert_max_queries(0, fn -> for _ <- 1..60, do: Repo.get(Post, 1) end)
        end)

      assert message =~ "  50. SELECT"
      refute message =~ "  51. SELECT"
      assert message =~ "... and 10 more"
    end
  end

  describe "FR23: refute_n_plus_one/1" do
    test "passes on the preloaded page (N1) and returns the result", %{conn: conn} do
      assert {:ok, _view, html} = refute_n_plus_one(fn -> live(conn, "/preloaded") end)
      assert html =~ "count"
    end

    test "fails on live/2 with the N+1 of the connected mount (P1)", %{conn: conn} do
      message = failure(fn -> refute_n_plus_one(fn -> live(conn, "/posts") end) end)

      assert message =~ "Expected no N+1 queries, found 1"
      assert message =~ ~s(N+1 query: 10 queries on "comments" from #{at("P1")})
      assert message =~ "in Fixture.PostsLive mount"
      assert message =~ "Fix: preload(:comments) on Fixture.Post"
      assert message =~ ~r/FROM [`"]comments[`"]/
    end

    test "fails on render_click/2 (P2), naming the call site and the fix", %{conn: conn} do
      view = posts_view(conn)

      message = failure(fn -> refute_n_plus_one(fn -> render_click(view, "load_authors") end) end)

      assert message =~ ~s(N+1 query: 10 queries on "authors" from #{at("P2")})
      assert message =~ ~s(in Fixture.PostsLive handle_event "load_authors")
      assert message =~ "Fix: consider preloading"
    end

    test "finds N+1s in Task children (P5), handle_info (P4) and LiveComponents (P3)",
         %{conn: conn} do
      view = posts_view(conn)

      assert failure(fn -> refute_n_plus_one(fn -> render_click(view, "stats") end) end) =~
               "Fix: load :comments for every Fixture.Post in one query grouped by post_id"

      message =
        failure(fn ->
          refute_n_plus_one(fn ->
            send(view.pid, :refresh)
            render(view)
          end)
        end)

      assert message =~ "in Fixture.PostsLive outside callbacks"

      assert failure(fn -> refute_n_plus_one(fn -> render_click(view, "cards") end) end) =~
               "in Fixture.CommentCard update in Fixture.PostsLive"
    end

    test "true negatives pass: N2, N4, N5, N6 and X1", %{conn: conn} do
      view = posts_view(conn)

      for event <- ~w(preload_all twice dup bulk_insert) do
        refute_n_plus_one(fn -> render_click(view, event, %{}) end)
      end

      refute_n_plus_one(fn -> render_click(view, "save", %{"id" => hd(Repo.all(Post)).id}) end)
    end

    test "N+1s are found per unit of work: one query in each of three events is not one",
         %{conn: conn} do
      view = posts_view(conn)
      id = hd(Repo.all(Post)).id

      refute_n_plus_one(fn ->
        for _ <- 1..3, do: render_click(view, "save", %{"id" => id})
      end)
    end

    test "a loop in the test process itself is one unit; with no app frame it groups by SQL" do
      posts = Repo.all(Post)

      message =
        failure(fn ->
          refute_n_plus_one(fn -> Enum.each(posts, &Repo.preload(&1, :comments)) end)
        end)

      assert message =~ "N+1 query: 10 queries on \"comments\" from an unknown call site"
      assert message =~ "Fix: preload(:comments) on Fixture.Post"
    end

    test "the threshold option applies", %{conn: conn} do
      view = posts_view(conn)
      refute_n_plus_one(fn -> render_click(view, "load_authors") end, n_plus_one_threshold: 11)

      assert failure(fn ->
               refute_n_plus_one(fn -> render_click(view, "twice") end, n_plus_one_threshold: 2)
             end) =~ "2 queries"
    end
  end

  describe "FR2: in tests, handlers are attached only while an assertion runs" do
    test "attached during the assertion, detached after" do
      assert recorder_handlers() == []

      assert_max_queries(1, fn ->
        assert {Sightline.Recorder, :spans} in recorder_handlers()
        assert {Sightline.Recorder, :query, [:fixture, :repo]} in recorder_handlers()
        Repo.all(Post)
      end)

      assert recorder_handlers() == []
      # the dev capture is not attached in tests either
      refute Sightline.attached?()
    end

    test "detached when the function raises, and the error reaches the test" do
      assert_raise RuntimeError, "boom", fn ->
        refute_n_plus_one(fn -> raise "boom" end)
      end

      assert recorder_handlers() == []
    end

    test "detached when the test process dies during its assertion" do
      {pid, ref} =
        spawn_monitor(fn ->
          assert_max_queries(10, fn -> Process.exit(self(), :kill) end)
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
      Sightline.TestHelpers.eventually(fn -> recorder_handlers() == [] end)
      assert :ets.lookup(:sightline_recordings, pid) == []
    end

    test "nested assertions both count, and handlers stay until the outer one ends" do
      assert_max_queries(2, fn ->
        refute_n_plus_one(fn -> Repo.all(Post) end)
        assert recorder_handlers() != []
        Repo.all(Post)
      end)

      assert recorder_handlers() == []
    end
  end

  describe "FR3: an assertion's handlers never break the code under test" do
    test "malformed metadata is caught, counted and logged once; queries go on" do
      before = Sightline.stats().handler_failures

      log =
        capture_log(fn ->
          assert_max_queries(1, fn ->
            # a span stop whose metadata holds no socket for a live stack entry
            :telemetry.execute([:phoenix, :live_view, :mount, :start], %{}, %{socket: :oops})
            Repo.all(Post)
          end)
        end)

      assert Sightline.stats().handler_failures - before >= 1
      assert log =~ "Sightline recorder_span handler failed"
    end
  end
end
