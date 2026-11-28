defmodule Sightline.IgnoreTest do
  # FR26: findings can be ignored by call site (module, function, or file and
  # line), by table or by LiveView module. Ignored findings are hidden from
  # the badge and the log but remain visible in the detail view.
  use Sightline.CaptureCase

  import ExUnit.CaptureLog
  import Sightline.Assertions

  alias Sightline.{Config, Finding}
  alias Sightline.Toolbar.JSON

  @base [repos: [Fixture.Repo, Fixture.RepoNoStack], otp_apps: [:sightline]]

  defp at(id), do: "test/support/fixture/web.ex:#{Expectations.line(id)}"

  # P2 (an N+1 in PostsLive.handle_event "load_authors") under `rules`:
  # the unit, its summary, its detail and what was logged
  defp p2_with(rules, conn) do
    :ok = Sightline.attach(@base)
    {:ok, view, _html} = live(conn, "/posts")
    # the page's own N+1 (P1) is handled before logging is turned on
    eventually(fn -> unit!(kind: :mount, connected?: true).status != :running end)
    :sys.get_state(Sightline.Collector)
    :ok = Sightline.attach(@base ++ [ignore: rules, log_findings: true])
    Sightline.reset()

    log =
      capture_log(fn ->
        render_click(view, "load_authors", %{})
        eventually(fn -> unit!(kind: :handle_event, event: "load_authors").status == :ok end)
        :sys.get_state(Sightline.Collector)
      end)

    unit = unit!(kind: :handle_event, event: "load_authors", queries: 10)
    %{unit: unit, summary: JSON.summary(unit), detail: JSON.detail(unit, nil), log: log}
  end

  defp hidden?(%{unit: unit, summary: summary, detail: detail, log: log}) do
    [finding] = unit.findings

    finding.ignored and summary.warnings == 0 and summary.ignored == 1 and
      not (log =~ "Sightline: N+1") and
      match?([%{type: :n_plus_one, ignored: true}], detail.findings) and
      Enum.any?(detail.rows, &(&1.type == "n_plus_one" and &1.ignored))
  end

  describe "FR26: ignored findings leave the badge and the log, not the detail view" do
    test "by call site: the module", %{conn: conn} do
      assert hidden?(p2_with([call_site: Fixture.PostsLive], conn))
    end

    test "by call site: the function, counting the anonymous functions written in it",
         %{conn: conn} do
      assert hidden?(p2_with([call_site: {Fixture.PostsLive, :handle_event}], conn))
    end

    test "by call site: the file and line", %{conn: conn} do
      assert hidden?(p2_with([call_site: at("P2")], conn))
      assert hidden?(p2_with([call_site: Path.expand(at("P2"))], conn))
    end

    test "by call site: the whole file", %{conn: conn} do
      assert hidden?(p2_with([call_site: "test/support/fixture/web.ex"], conn))
    end

    test "by table", %{conn: conn} do
      assert hidden?(p2_with([table: "authors"], conn))
    end

    test "by LiveView module", %{conn: conn} do
      assert hidden?(p2_with([live_view: Fixture.PostsLive], conn))
    end

    test "rules that do not match leave the finding shown and logged", %{conn: conn} do
      for rules <- [
            [call_site: Fixture.PostController],
            [call_site: {Fixture.PostsLive, :mount}],
            [call_site: at("P1")],
            [table: "comments"],
            [live_view: Fixture.PreloadedLive]
          ] do
        result = p2_with(rules, conn)
        refute hidden?(result), inspect(rules)
        assert result.summary.warnings == 1
        assert result.log =~ "Sightline: N+1 query: 10 queries"
      end
    end

    test "other findings stay counted: only the matching one is hidden", %{conn: conn} do
      :ok = Sightline.attach(@base ++ [ignore: [table: "authors"]])
      {:ok, view, _html} = live(conn, "/posts")
      render_click(view, "load_authors", %{})

      # P1 (comments) in the connected mount is still a warning
      mount = unit!(kind: :mount, connected?: true, queries: 11)
      assert JSON.summary(mount).warnings == 1

      event = unit!(kind: :handle_event, event: "load_authors", queries: 10)
      assert JSON.summary(event).warnings == 0
    end
  end

  describe "FR26: the assertions honour the ignore list" do
    test "refute_n_plus_one passes over an ignored N+1 and fails without the rule",
         %{conn: conn} do
      Sightline.detach()
      {:ok, view, _html} = live(conn, "/posts")

      refute_n_plus_one(fn -> render_click(view, "load_authors") end,
        ignore: [call_site: {Fixture.PostsLive, :handle_event}]
      )

      assert_raise ExUnit.AssertionError, fn ->
        refute_n_plus_one(fn -> render_click(view, "load_authors") end)
      end
    end
  end

  describe "FR26: rules are checked when configured" do
    test "known shapes pass, anything else raises" do
      assert Config.build(
               ignore: [
                 call_site: Fixture.PostsLive,
                 call_site: {Fixture.PostsLive, :handle_event},
                 call_site: "lib/a.ex:3",
                 table: "authors",
                 live_view: Fixture.PostsLive
               ]
             ).ignore != []

      for bad <- [:all, [call_site: 42], [table: :authors], [view: Fixture.PostsLive], [{:foo}]] do
        assert_raise ArgumentError, fn -> Config.build(ignore: bad) end
      end
    end

    test "matching works on findings without call sites" do
      finding = %Finding{type: :n_plus_one, source: "authors", call_site: nil, call_sites: [nil]}
      refute Sightline.Ignore.ignored?(finding, %{}, call_site: Fixture.PostsLive)
      assert Sightline.Ignore.ignored?(finding, %{}, table: "authors")
    end
  end
end
