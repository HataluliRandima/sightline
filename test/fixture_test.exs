defmodule FixtureTest do
  # Self-test of the fixture app, independent of Sightline: a raw :telemetry
  # handler counts queries per marked call site, so the manifest's query
  # counts are ground truth that the capture tests can rely on.
  use Fixture.Case

  alias Fixture.Expectations

  setup do
    test_pid = self()
    id = {__MODULE__, make_ref()}

    :telemetry.attach_many(
      id,
      [[:fixture, :repo, :query], [:fixture, :repo_no_stack, :query]],
      fn _event, _measurements, meta, _ ->
        send(test_pid, {:query, Map.put(meta, :callers, Process.get(:"$callers", []))})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    :ok
  end

  # one count per query: several frames can sit on the same line (a fn and
  # the Enum.map that calls it)
  defp lines_queried(modules \\ [Fixture.PostsLive]) do
    collect([])
    |> Enum.flat_map(fn meta ->
      for {mod, _f, _a, info} <- meta.stacktrace || [],
          mod in modules,
          uniq: true,
          do: info[:line]
    end)
    |> Enum.frequencies()
  end

  defp collect(acc) do
    receive do
      {:query, meta} -> collect([meta | acc])
    after
      100 -> Enum.reverse(acc)
    end
  end

  defp count(id), do: Map.get(lines_queried(), Expectations.line(id), 0)

  test "the database is seeded" do
    assert Fixture.Repo.aggregate(Fixture.Post, :count) == Fixture.Seeds.posts()
  end

  test "P1: connected mount queries comments once per post", %{conn: conn} do
    {:ok, _view, _html} = live(conn, "/posts")
    assert count("P1") == Expectations.scenario("P1").queries
  end

  for {id, event} <- [{"P2", "load_authors"}, {"N4", "twice"}] do
    test "#{id}: #{event} issues the planted number of queries", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      _ = collect([])
      render_click(view, unquote(event), %{})
      assert count(unquote(id)) == Expectations.scenario(unquote(id)).queries
    end
  end

  # The query is the anonymous function's tail call, so the BEAM drops that
  # frame: the Task's stacktrace holds no app frame (DESIGN.md section 5).
  test "P5: stats runs one query per post in Task children of the LiveView", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/posts")
    _ = collect([])
    render_click(view, "stats", %{})
    metas = Enum.filter(collect([]), &String.contains?(&1.query, "count("))
    assert length(metas) == Expectations.scenario("P5").queries
    assert Enum.all?(metas, &(hd(&1.callers) == view.pid))

    assert Enum.all?(metas, fn m ->
             not Enum.any?(m.stacktrace, &(elem(&1, 0) == Fixture.PostsLive))
           end)
  end

  test "N5: the same query twice from two call sites", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/posts")
    _ = collect([])
    render_click(view, "dup", %{})
    lines = lines_queried()
    assert lines[Expectations.line("N5a")] == 1
    assert lines[Expectations.line("N5b")] == 1
  end

  test "N3: three pages from three call sites", %{conn: conn} do
    {:ok, _view, _html} = live(conn, "/posts?view=paged")
    lines = lines_queried()
    # handle_params runs in the dead render and again once connected
    for id <- ~w(N3a N3b N3c), do: assert(lines[Expectations.line(id)] == 2)
  end

  test "P4: handle_info runs its planted queries", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/posts")
    _ = collect([])
    send(view.pid, :refresh)
    render(view)
    assert count("P4") == 10
  end

  test "P7 and P3: render-time function component and LiveComponent update", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/posts")
    _ = collect([])
    render_click(view, "badges", %{})
    assert lines_queried()[Expectations.line("P7")] == 10

    render_click(view, "cards", %{})
    assert lines_queried([Fixture.CommentCard])[Expectations.line("P3")] == 10
  end

  test "P6: the controller action", %{conn: conn} do
    conn = get(conn, "/plain/posts")
    assert conn.status == 200

    assert lines_queried([Fixture.PostController])[Expectations.line("P6")] == 10
  end
end
