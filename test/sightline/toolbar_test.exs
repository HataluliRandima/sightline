defmodule Sightline.ToolbarTest do
  # The toolbar's server side (FR17-FR20): injection into pages, the event
  # stream, unit details and editor links. What the browser does with them is
  # tested in a real browser (test/sightline/browser_test.exs).
  use Sightline.CaptureCase

  alias Sightline.Toolbar.{Editor, JSON, SQL, Stream}

  # A connection adapter that hands every chunk of a stream to the test and
  # reports the connection closed once the test says so.
  defmodule StreamAdapter do
    @moduledoc false
    def send_chunked(state, _status, _headers), do: {:ok, nil, state}

    def chunk(%{test: test, closed: closed}, body) do
      if :atomics.get(closed, 1) == 1 do
        {:error, :closed}
      else
        send(test, {:chunk, IO.iodata_to_binary(body)})
        {:ok, nil, %{test: test, closed: closed}}
      end
    end
  end

  defp stream(filter) do
    test = self()
    closed = :atomics.new(1, [])

    conn = %{
      Plug.Test.conn(:get, "/__sightline/events")
      | adapter: {StreamAdapter, %{test: test, closed: closed}}
    }

    task = Task.async(fn -> Stream.run(conn, filter, poll_ms: 50, ping_ms: 200) end)
    {task, closed}
  end

  defp stop_stream({task, closed}) do
    :atomics.put(closed, 1, 1)
    Task.await(task, 2_000)
  end

  # the summaries of the next `units` event
  defp next_units(timeout) do
    receive do
      {:chunk, "event: units\ndata: " <> data} ->
        data |> String.trim() |> Jason.decode!() |> Map.fetch!("units")

      {:chunk, _other} ->
        next_units(timeout)
    after
      timeout -> flunk("no units event within #{timeout} ms")
    end
  end

  defp detail(id) do
    conn = get(build_conn(), "/__sightline/units/#{JSON.id(id)}")
    {conn.status, Jason.decode!(conn.resp_body)}
  end

  defp at(id), do: "test/support/fixture/web.ex:#{Expectations.line(id)}"

  describe "FR17: the toolbar is put on every HTML page" do
    test "before </body>, with a page id that links the page to its request", %{conn: conn} do
      html = conn |> get("/posts") |> html_response(200)

      [_, page] =
        Regex.run(~r/<sightline-toolbar data-page="([^"]+)" data-base="\/__sightline">/, html)

      assert html =~ ~r{<script src="/__sightline/toolbar.js\?v=[\w-]+" defer></script>\s*</body>}

      request = unit!(kind: :request, path: "/posts")
      assert request.page == page
    end

    test "each page gets its own id", %{conn: conn} do
      ids =
        for _ <- 1..2 do
          html = conn |> get("/posts") |> html_response(200)
          Regex.run(~r/data-page="([^"]+)"/, html, capture: :all_but_first)
        end

      assert length(Enum.uniq(ids)) == 2
    end

    test "other responses are left alone", %{conn: conn} do
      body = conn |> get("/plain/posts") |> text_response(200)
      refute body =~ "sightline-toolbar"
    end

    test "nothing is injected or served while Sightline is detached", %{conn: conn} do
      Sightline.detach()
      refute conn |> get("/posts") |> html_response(200) =~ "sightline-toolbar"
      assert get(build_conn(), "/__sightline/toolbar.js").status == 404
    end

    test "the script is served from the package, without a build step (NFR6)" do
      conn = get(build_conn(), "/__sightline/toolbar.js")
      assert conn.status == 200
      assert [content_type] = Plug.Conn.get_resp_header(conn, "content-type")
      assert content_type =~ "text/javascript"
      assert conn.resp_body == File.read!("priv/static/sightline/toolbar.js")
    end

    test "unknown paths under /__sightline answer 404" do
      assert get(build_conn(), "/__sightline/nope").status == 404
      assert get(build_conn(), "/__sightline/units/nope").status == 404
      assert get(build_conn(), "/__sightline/units/u0").status == 404
    end
  end

  describe "NFR5: the toolbar is shown only to this machine by default" do
    defp from(ip), do: %{build_conn() | remote_ip: ip}

    # the plug alone, on a page the test renders, with the given options
    defp page_through_plug(ip, opts) do
      Plug.Test.conn(:get, "/page")
      |> Map.put(:remote_ip, ip)
      |> Sightline.Plug.call(Sightline.Plug.init(opts))
      |> Plug.Conn.put_resp_content_type("text/html")
      |> Plug.Conn.send_resp(200, "<html><body><p>page</p></body></html>")
    end

    test "loopback clients, IPv4, IPv6 and IPv4-mapped, get the toolbar" do
      for ip <- [
            {127, 0, 0, 1},
            {127, 1, 2, 3},
            {0, 0, 0, 0, 0, 0, 0, 1},
            {0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 1}
          ] do
        assert Sightline.Plug.loopback?(ip), inspect(ip)
        assert get(from(ip), "/__sightline/toolbar.js").status == 200
        assert from(ip) |> get("/posts") |> html_response(200) =~ "sightline-toolbar"
      end
    end

    test "other clients get the page without the toolbar, and 403 under /__sightline" do
      for ip <- [
            {192, 168, 1, 5},
            {10, 0, 0, 2},
            {172, 17, 0, 1},
            {0, 0, 0, 0, 0, 0xFFFF, 0xC0A8, 0x0105},
            {0x2001, 0xDB8, 0, 0, 0, 0, 0, 1}
          ] do
        refute Sightline.Plug.loopback?(ip), inspect(ip)

        html = from(ip) |> get("/posts") |> html_response(200)
        refute html =~ "sightline-toolbar"

        for path <- ["/__sightline/toolbar.js", "/__sightline/events", "/__sightline/units/u0"] do
          conn = get(from(ip), path)
          assert conn.status == 403, "#{path} from #{inspect(ip)}"
          assert conn.resp_body =~ "allow_remote: true"
        end
      end
    end

    test "queries from other clients are still captured" do
      assert from({192, 168, 1, 5}) |> get("/plain/posts") |> text_response(200)
      assert unit!(kind: :request, path: "/plain/posts").query_count > 0
    end

    test "allow_remote: true shows the toolbar to every client" do
      assert page_through_plug({192, 168, 1, 5}, []).resp_body =~ "<p>page</p>"
      refute page_through_plug({192, 168, 1, 5}, []).resp_body =~ "sightline-toolbar"

      assert page_through_plug({192, 168, 1, 5}, allow_remote: true).resp_body =~
               "sightline-toolbar"

      conn =
        Plug.Test.conn(:get, "/__sightline/toolbar.js")
        |> Map.put(:remote_ip, {192, 168, 1, 5})
        |> Sightline.Plug.call(Sightline.Plug.init(allow_remote: true))

      assert conn.status == 200
    end

    test "unknown options are refused when the endpoint compiles" do
      assert_raise ArgumentError, fn -> Sightline.Plug.init(allow_remot: true) end
    end
  end

  describe "FR22: the page's CSP nonce goes on the toolbar's script" do
    defp script_tag(html),
      do: Regex.run(~r{<script src="/__sightline/toolbar\.js[^>]*>}, html) |> hd()

    test "from conn.assigns.csp_nonce by default, matching the page's policy", %{conn: conn} do
      conn = get(conn, "/csp/posts")
      [policy] = Plug.Conn.get_resp_header(conn, "content-security-policy")
      [_, nonce] = Regex.run(~r/'nonce-([^']+)'/, policy)

      assert script_tag(html_response(conn, 200)) =~ ~s( nonce="#{nonce}")
    end

    test "no nonce assign, no nonce attribute", %{conn: conn} do
      refute conn |> get("/csp/posts?nonce=0") |> html_response(200) |> script_tag() =~ "nonce"
    end

    test "from the assign named by csp_nonce_assign, HTML-escaped" do
      conn =
        Plug.Test.conn(:get, "/page")
        |> Plug.Conn.assign(:my_nonce, ~s(a"b<c))
        |> Sightline.Plug.call(Sightline.Plug.init(csp_nonce_assign: :my_nonce))
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Plug.Conn.send_resp(200, "<html><body></body></html>")

      assert script_tag(conn.resp_body) =~ ~s( nonce="a&quot;b&lt;c")
    end
  end

  describe "a request whose router pipeline raised" do
    test "is closed as failed by the next request on the connection, which stands alone",
         %{conn: conn} do
      # ConnTest runs requests in the test process, like one connection
      catch_error(get(conn, "/boom"))
      stale = unit!(kind: :request, path: "/boom")
      assert stale.status == :running

      assert get(build_conn(), "/plain/posts").status == 200
      next = unit!(kind: :request, path: "/plain/posts", queries: 11)
      assert next.parent_id == nil

      eventually(fn -> Sightline.unit(stale.id).status == :exception end)
    end
  end

  describe "FR18: the event stream" do
    test "a new LiveView event reaches the stream within a second, with its summary",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      s = stream(%{page: nil, sockets: [view.id]})

      # first answer: what the page already ran (mounts)
      first = next_units(1_000)
      assert Enum.any?(first, &(&1["kind"] == "mount"))

      started = System.monotonic_time(:millisecond)
      render_click(view, "load_authors", %{})

      unit =
        Enum.find_value(1..10, fn _ ->
          Enum.find(next_units(1_000), &(&1["event"] == "load_authors" and &1["status"] == "ok"))
        end)

      assert System.monotonic_time(:millisecond) - started < 1_000

      assert unit["label"] == ~s(Fixture.PostsLive handle_event "load_authors")
      assert unit["module"] == "Fixture.PostsLive"
      assert unit["query_count"] == 10
      assert unit["db_time_us"] > 0
      assert unit["n_plus_one"] == 1
      assert unit["warnings"] == 1

      stop_stream(s)
    end

    test "only the page's units: its request and its LiveViews", %{conn: conn} do
      html = conn |> get("/posts") |> html_response(200)
      [page] = Regex.run(~r/data-page="([^"]+)"/, html, capture: :all_but_first)
      {:ok, view, _html} = live(build_conn(), "/posts")
      # another page's request, not in the filter
      get(build_conn(), "/plain/posts")
      unit!(kind: :request, path: "/plain/posts", queries: 11)

      s = stream(%{page: page, sockets: [view.id]})
      units = next_units(1_000)

      assert Enum.any?(units, &(&1["kind"] == "request"))
      refute Enum.any?(units, &(&1["label"] == "GET /plain/posts"))
      assert units |> Enum.reject(&(&1["kind"] == "request")) |> Enum.all?(&(&1["kind"] != nil))

      stop_stream(s)
    end

    test "the stream ends when the browser goes away" do
      {task, closed} = stream(%{page: "none", sockets: []})
      assert_receive {:chunk, "retry: " <> _}, 1_000
      :atomics.put(closed, 1, 1)
      # the next write fails: a ping while nothing changes
      assert %Plug.Conn{} = Task.await(task, 2_000)
    end
  end

  describe "FR19: the detail of a unit" do
    test "queries in execution order, an N+1 collapsed into one row with its count", %{conn: conn} do
      assert get(conn, "/plain/posts").status == 200
      unit = unit!(kind: :request, path: "/plain/posts", queries: 11)

      {200, detail} = detail(unit.id)

      assert detail["label"] == "GET /plain/posts"
      assert [first, group] = detail["rows"]

      assert first["type"] == "query"
      assert first["sql"] =~ ~r/SELECT .*\nFROM [`"]posts[`"]/s
      assert first["num_rows"] == Fixture.Seeds.posts()
      assert is_integer(first["query_us"])
      assert first["call_site"]["text"] =~ "Fixture.PostController.index/2"

      assert group["type"] == "n_plus_one"
      assert group["count"] == 10
      assert group["kept"] == 10
      assert group["hint"] == "preload(:author) on Fixture.Post"
      assert group["call_site"]["copy"] == at("P6")
      assert length(group["queries"]) == 10

      assert [%{"type" => "n_plus_one", "text" => text}] = detail["findings"]
      assert text =~ "N+1 query: 10 queries"
    end

    test "duplicates are marked on their rows (N5)", %{conn: conn} do
      {:ok, view, _html} = live(conn, "/posts")
      render_click(view, "dup", %{})
      unit = unit!(kind: :handle_event, event: "dup", queries: 2)

      {200, detail} = detail(unit.id)
      assert Enum.map(detail["rows"], & &1["duplicate"]) == [2, 2]
    end

    test "an N+1 past the per-unit cap shows its full count", %{conn: conn} do
      :ok =
        Sightline.attach(
          repos: [Fixture.Repo, Fixture.RepoNoStack],
          otp_apps: [:sightline],
          max_queries_per_unit: 4
        )

      assert get(conn, "/plain/posts").status == 200
      unit = unit!(kind: :request, path: "/plain/posts", queries: 11)

      {200, detail} = detail(unit.id)
      assert [_first, %{"count" => 10, "kept" => 3}] = detail["rows"]
      assert detail["dropped_queries"] == 7
    end

    test "SQL is laid out one clause per line; quoted text is untouched" do
      assert SQL.format(
               ~s{SELECT a FROM "t" AS t0 INNER JOIN "u" AS u1 ON t0.id = u1.t_id WHERE (t0.a = $1) AND (t0.b = 'x FROM y') ORDER BY t0.a LIMIT 5}
             ) ==
               ~s{SELECT a\nFROM "t" AS t0\nINNER JOIN "u" AS u1 ON t0.id = u1.t_id\nWHERE (t0.a = $1)\n  AND (t0.b = 'x FROM y')\nORDER BY t0.a\nLIMIT 5}
    end
  end

  describe "FR20: call sites open in the editor (PLUG_EDITOR)" do
    test "with PLUG_EDITOR, a link; without, the file and line to copy", %{conn: conn} do
      assert get(conn, "/plain/posts").status == 200
      unit = unit!(kind: :request, path: "/plain/posts", queries: 11)

      System.delete_env("PLUG_EDITOR")
      {200, plain} = detail(unit.id)
      [_, group] = plain["rows"]
      assert group["call_site"]["editor_url"] == nil
      assert group["call_site"]["copy"] == at("P6")

      System.put_env("PLUG_EDITOR", "vscode://file/__FILE__:__LINE__")

      try do
        {200, linked} = detail(unit.id)
        [_, group] = linked["rows"]
        absolute = Path.expand("test/support/fixture/web.ex")

        assert group["call_site"]["editor_url"] ==
                 "vscode://file/#{absolute}:#{Expectations.line("P6")}"
      after
        System.delete_env("PLUG_EDITOR")
      end
    end

    test "the placeholders follow Plug.Debugger" do
      assert Editor.url(nil, "lib/a.ex", 3) == nil
      assert Editor.url("x://__FILE__:__LINE__", nil, 3) == nil

      assert Editor.url("txmt://open/?url=file://__FILE__&line=__LINE__", "lib/my app.ex", 7) ==
               "txmt://open/?url=file://#{URI.encode(Path.expand("lib/my app.ex"))}&line=7"

      assert Editor.url("x:///project/__RELATIVEFILE__:__LINE__", "lib/a.ex", 9) ==
               "x:///project/lib/a.ex:9"
    end
  end

  test "unit ids round-trip through their string form" do
    for id <- [42, {:other, 7}, {:background, 9}] do
      assert {:ok, ^id} = id |> JSON.id() |> JSON.parse_id()
    end

    assert JSON.parse_id("x1") == :error
    assert JSON.parse_id("u1x") == :error
  end
end
