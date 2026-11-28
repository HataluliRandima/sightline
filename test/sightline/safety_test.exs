defmodule Sightline.SafetyTest do
  # FR3 (early part; full fault injection is build-order step 5): a failure
  # inside Sightline never affects the host app, and :telemetry never
  # detaches its handlers.
  use Fixture.Case

  import ExUnit.CaptureLog
  import Sightline.TestHelpers

  alias Fixture.{Post, Repo}

  setup do
    :ok = Sightline.attach(repos: [Repo, Fixture.RepoNoStack], otp_apps: [:sightline])
    Sightline.reset()

    on_exit(fn ->
      Sightline.detach()
      Sightline.reset()
    end)

    :ok
  end

  defp attached_ids do
    for %{id: id} <- :telemetry.list_handlers([]), is_tuple(id), elem(id, 0) == Sightline, do: id
  end

  defp failures, do: Sightline.stats().handler_failures

  test "malformed metadata is caught, counted, logged once, and the handler stays attached" do
    ids = attached_ids()
    before = failures()
    # "logged once" is per node: forget an earlier test's span failure
    :ets.delete(Sightline.Capture.Tables.table(), {:logged, :span})

    log =
      capture_log(fn ->
        for _ <- 1..3 do
          :telemetry.execute([:phoenix, :live_view, :handle_event, :start], %{}, %{socket: :oops})
        end
      end)

    assert failures() - before == 3
    assert length(String.split(log, "Sightline span handler failed")) == 2
    assert attached_ids() == ids
  end

  test "queries complete normally while the collector is down", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/posts")
    collector = Process.whereis(Sightline.Collector)
    :sys.suspend(collector)

    try do
      # the collector cannot answer; the host app must not notice
      assert render_click(view, "load_authors", %{}) =~ "10"
      assert length(Repo.all(Post)) == Fixture.Seeds.posts()
    after
      :sys.resume(collector)
    end

    Process.exit(collector, :kill)
    assert length(Repo.all(Post)) == Fixture.Seeds.posts()
    assert render_click(view, "load_authors", %{}) =~ "10"
    assert Sightline.attached?()
  end

  test "losing the shared tables does not break the host app; capture resumes after restart",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/posts")
    tables = Process.whereis(Sightline.Capture.Tables)

    capture_log(fn ->
      Process.exit(tables, :kill)
      # handlers raise inside (no ETS table) and catch it
      assert length(Repo.all(Post)) == Fixture.Seeds.posts()
      assert render_click(view, "load_authors", %{}) =~ "10"
    end)

    eventually(fn ->
      pid = Process.whereis(Sightline.Capture.Tables)
      pid != nil and pid != tables and Process.whereis(Sightline.Collector) != nil
    end)

    assert Sightline.attached?()
    # the restarted collector keeps the attach/1 configuration (call sites
    # still resolve to the app's modules)
    render_click(view, "load_authors", %{})

    unit =
      eventually(fn ->
        Enum.find(Sightline.units(), &(&1.event == "load_authors" and &1.query_count == 10))
      end)

    assert hd(unit.queries).call_site.module == Fixture.PostsLive
  end
end
