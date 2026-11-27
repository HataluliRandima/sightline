defmodule Sightline.AttributionTest do
  # FR6 and FR7 against the fixture app: each query lands under the unit of
  # work that caused it.
  use Sightline.CaptureCase

  import ExUnit.CaptureLog

  alias Fixture.{CommentCard, PostsLive}

  defp sqls(unit), do: Enum.map(unit.queries, & &1.sql)

  describe "FR6: a query inside handle_event appears under that event" do
    test "X1: handle_event(\"save\") with the LiveView module and event name", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      [first | _] = Fixture.Repo.all(Fixture.Post)
      Sightline.reset()

      render_click(view, "save", %{"id" => first.id})

      unit = unit!(kind: :handle_event, event: "save", queries: 1)
      assert unit.view == PostsLive
      assert unit.connected? == true
      assert unit.status == :ok
      assert [query] = unit.queries
      assert line(query) == Expectations.line("X1")

      # not under the page request, nor anywhere else
      assert units_where(kind: :request) == []
      assert Enum.sum(Enum.map(Sightline.units(), & &1.query_count)) == 1
    end
  end

  describe "FR6: units of work" do
    test "the disconnected mount nests under its HTTP request; the connected mount stands alone",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")

      request = unit!(kind: :request, path: "/posts")
      assert request.method == "GET"
      assert request.route == "/posts"

      dead = unit!(kind: :mount, connected?: false)
      assert dead.parent_id == request.id
      assert dead.view == PostsLive
      assert [%{} = mount_query] = dead.queries
      assert line(mount_query) == Expectations.line("MOUNT")

      # MOUNT + P1 (one comments query per post)
      connected = unit!(kind: :mount, connected?: true, queries: 1 + Fixture.Seeds.posts())
      assert connected.parent_id == nil
      assert connected.pid == view.pid
      p1 = Enum.filter(connected.queries, &(line(&1) == Expectations.line("P1")))
      assert length(p1) == Expectations.scenario("P1").queries
    end

    test "handle_params", %{conn: conn} do
      {:ok, _view, _html} = live(conn, "/posts?view=paged")

      unit = unit!(kind: :handle_params, connected?: true, queries: 3)
      lines = Enum.map(unit.queries, &line/1)
      assert lines == Enum.map(~w(N3a N3b N3c), &Expectations.line/1)
    end

    test "render: a function component querying per row (P7)", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      Sightline.reset()

      render_click(view, "badges", %{})

      render = unit!(kind: :render, queries: 10)
      assert render.view == PostsLive
      assert Enum.all?(render.queries, &(line(&1) == Expectations.line("P7")))
      assert unit!(kind: :handle_event, event: "badges").query_count == 0
    end

    test "LiveComponent update (P3) nests under render", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      Sightline.reset()

      render_click(view, "cards", %{})

      update = unit!(kind: :lc_update, component: CommentCard, queries: 10)
      assert update.components == 10
      assert update.view == PostsLive
      assert Sightline.unit(update.parent_id).kind == :render
      assert Enum.all?(update.queries, &(line(&1) == Expectations.line("P3")))
    end

    test "LiveComponent handle_event (P8)", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      render_click(view, "cards", %{})
      Sightline.reset()

      view |> with_target("#card-1") |> render_click("like", %{})

      unit = unit!(kind: :lc_handle_event, event: "like", queries: 4)
      assert unit.component == CommentCard
      p8 = Enum.filter(unit.queries, &(line(&1) == Expectations.line("P8")))
      assert length(p8) == Expectations.scenario("P8").queries
    end

    test "P6: a controller action's queries belong to its HTTP request", %{conn: conn} do
      conn = get(conn, "/plain/posts")
      assert conn.status == 200

      unit = unit!(kind: :request, path: "/plain/posts", queries: 11)
      assert unit.plug == Fixture.PostController
      assert unit.action == :index
      assert unit.status == :ok
    end

    test "P4: queries in handle_info are grouped under Other, never dropped", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      Sightline.reset()

      send(view.pid, :refresh)
      render(view)

      other = unit!(kind: :other, queries: 10)
      assert other.view == PostsLive
      assert other.pid == view.pid
      assert Enum.all?(other.queries, &(line(&1) == Expectations.line("P4")))
    end

    test "each gap between callbacks gets its own Other unit", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      Sightline.reset()

      send(view.pid, :refresh)
      render(view)
      render_click(view, "badges", %{})
      send(view.pid, :refresh)
      render(view)

      eventually(fn -> length(units_where(kind: :other)) == 2 end)
      assert Enum.all?(units_where(kind: :other), &(&1.query_count == 10))
    end

    test "a callback that raises still closes its unit, with status :exception", %{conn: conn} do
      Process.flag(:trap_exit, true)
      {:ok, view, _html} = live(conn, "/posts")
      Sightline.reset()

      capture_log(fn -> catch_exit(render_click(view, "crash", %{})) end)

      unit = unit!(kind: :handle_event, event: "crash", queries: 1)
      assert unit.status == :exception
      assert line(hd(unit.queries)) == Expectations.line("CRASH")
      # the dead LiveView's owners row is cleaned up
      eventually(fn -> :ets.lookup(:sightline_owners, view.pid) == [] end)
    end

    test "a query outside any request or LiveView is grouped as background" do
      task = Task.async(fn -> Fixture.Repo.all(Fixture.Post) end)
      Task.await(task)
      # Task.async from the test process: the test process owns no unit
      spawn_pid =
        spawn(fn ->
          Fixture.Repo.all(Fixture.Tag)
        end)

      unit = unit!(kind: :background, pid: spawn_pid, queries: 1)
      assert hd(unit.queries).via == :none
    end
  end

  describe "FR7: queries in child processes are credited to the parent unit" do
    test "P5: Task.async inside an event", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      Sightline.reset()

      render_click(view, "stats", %{})

      unit = unit!(kind: :handle_event, event: "stats", queries: 10)
      assert Enum.all?(unit.queries, &(&1.via == :callers))
      assert Enum.all?(unit.queries, &(&1.pid != view.pid))
      assert Enum.all?(sqls(unit), &(&1 =~ "count("))
    end

    test "N2: a parallel Repo.preload inside an event", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      Sightline.reset()

      render_click(view, "preload_all", %{})

      unit = unit!(kind: :handle_event, event: "preload_all", queries: 2)
      # both association queries ran in Ecto's preloader tasks, not the LiveView
      assert Enum.all?(unit.queries, &(&1.via == :callers and &1.pid != view.pid))
      assert Enum.map(unit.queries, & &1.source) |> Enum.sort() == ["comments", "tags"]
    end
  end
end
