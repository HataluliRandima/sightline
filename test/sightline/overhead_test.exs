defmodule Sightline.OverheadTest do
  # NFR1: "Adds under 50 µs per query and under 5% to a typical page or
  # event's server time in dev. Measured with a benchmark in the repo."
  #
  # Excluded from the default run; run it on a quiet machine with
  #
  #     SIGHTLINE_BENCH_REPORT=bench/results/overhead_sqlite.txt mix test --only bench
  #     SIGHTLINE_DB=postgres SIGHTLINE_BENCH_REPORT=... mix test --only bench
  #
  # BENCH_PAIRS (default 40) and BENCH_SCALE (default 1.0) change the number
  # of pairs and the operations per batch.
  #
  # Method
  #
  #   * What Sightline does in the app's processes is measured directly, in
  #     tight loops fed the real data: the query handler with the metadata
  #     Ecto produced for a real query (stacktrace: true), the span handlers
  #     with the metadata LiveView produced for a real click, Sightline.Plug's
  #     call, and the toolbar's injection into the real /posts page. These are
  #     stable to a microsecond or two.
  #   * NFR1 is judged from those costs: a LiveView event runs two spans and
  #     its queries, a page runs the plug, the injection, four spans and its
  #     query. The share divides that by the server's own time for the page
  #     or event (detached).
  #   * End to end, each scenario also runs in paired batches, detached and
  #     attached, back to back in alternating order; the overhead is the
  #     median of the paired differences, with its interquartile range. This
  #     also catches costs outside the app's processes, such as CPU the
  #     collector takes from them, but is far noisier: BENCH_AA=1 runs both
  #     arms detached and shows the noise floor.
  #   * Sightline is attached once, as in dev: both fixture repos, call
  #     sites, analysis and the toolbar plug. Its telemetry handlers are
  #     wrapped in a gate, so a detached batch costs one atomics read per
  #     event (gate!/0 says why switching must not attach and detach). Pages:
  #     detached batches go through the same endpoint without Sightline.Plug.
  #   * Terminal warnings are off so the console is not flooded; they are
  #     written by the collector, not by the app's processes.
  #   * Before each batch, the collector has drained, so attached batches
  #     never take the cheaper load-shedding path (NFR2).
  use Sightline.CaptureCase

  @moduletag :bench
  @moduletag timeout: :infinity
  @moduletag ownership_timeout: :infinity

  alias Fixture.{Author, Post, Repo}
  alias Sightline.Capture.{Attribution, Tables}

  @pairs String.to_integer(System.get_env("BENCH_PAIRS", "40"))
  @scale String.to_float(System.get_env("BENCH_SCALE", "1.0"))

  @attach [
    repos: [Fixture.Repo, Fixture.RepoNoStack],
    otp_apps: [:sightline],
    log_findings: false
  ]

  defp n(base), do: max(1, round(base * @scale))

  ## Measuring

  # mean microseconds per call of `fun`, over `count` calls
  defp per_op(count, fun) do
    drain()
    {us, _} = :timer.tc(fn -> for _ <- 1..count, do: fun.() end)
    us / count
  end

  # waits until the collector has handled every message sent to it
  defp drain do
    eventually(
      fn -> :counters.get(Tables.counters(), Tables.in_flight_slot()) == 0 end,
      30_000
    )

    :sys.get_state(Sightline.Collector)
  end

  # Sightline is attached once. Its telemetry handlers are then wrapped, under
  # the same ids, in a gate that calls them only while the flag is set, so
  # switching between detached and attached is one atomics write. Switching
  # by attaching and detaching would not do: :telemetry keeps its handler
  # table in a :persistent_term, and each change makes the runtime schedule
  # garbage collection across every process (measured: the batch after a
  # switch took up to three times as long). An app attaches once, at start.
  defp gate! do
    :ok = Sightline.attach(@attach)
    flag = :atomics.new(1, [])

    sightline_handlers =
      for %{id: id} = h <- :telemetry.list_handlers([]),
          is_tuple(id) and elem(id, 0) == Sightline,
          reduce: %{} do
        acc ->
          Map.update(acc, id, {[h.event_name], h.function, h.config}, fn {events, f, c} ->
            {[h.event_name | events], f, c}
          end)
      end

    for {id, {events, fun, config}} <- sightline_handlers do
      :telemetry.detach(id)

      gated = fn event, measurements, metadata, config ->
        if :atomics.get(flag, 1) == 1, do: fun.(event, measurements, metadata, config)
      end

      :ok = :telemetry.attach_many(id, events, gated, config)
    end

    Process.put(:gate, flag)
    map_size(sightline_handlers)
  end

  # BENCH_AA=1 keeps Sightline detached in both arms: the "overhead" then
  # shows the noise floor of the machine and the method
  @aa System.get_env("BENCH_AA") == "1"

  defp attached(attach?),
    do: :atomics.put(Process.get(:gate), 1, if(attach? and not @aa, do: 1, else: 0))

  # Paired batches of `measure.()`, detached and attached, alternating order.
  defp compare(measure) do
    samples =
      for i <- 1..@pairs do
        order = if rem(i, 2) == 0, do: [false, true], else: [true, false]

        Map.new(order, fn attach? ->
          attached(attach?)
          Sightline.reset()
          {attach?, measure.(attach?)}
        end)
      end

    %{
      detached: stats(Enum.map(samples, & &1[false])),
      attached: stats(Enum.map(samples, & &1[true])),
      overhead: stats(Enum.map(samples, &(&1[true] - &1[false])))
    }
  end

  defp stats(values) do
    sorted = Enum.sort(values)
    at = fn q -> Enum.at(sorted, min(length(sorted) - 1, round(q * (length(sorted) - 1)))) end
    %{p25: at.(0.25), med: at.(0.5), p75: at.(0.75)}
  end

  ## Scenarios

  # the metadata Ecto produces for Repo.get(Author, id) with stacktrace: true
  defp real_query_event do
    me = self()
    id = {__MODULE__, make_ref()}
    author = hd(Repo.all(Author))

    :telemetry.attach(
      id,
      [:fixture, :repo, :query],
      fn _, m, md, _ -> send(me, {:event, m, md}) end,
      nil
    )

    Repo.get(Author, author.id)
    :telemetry.detach(id)

    receive do
      {:event, m, md} -> {m, md}
    after
      1_000 -> flunk("no query event")
    end
  end

  # One measurement per batch, Sightline attached throughout: costs that
  # have no detached counterpart (the plug's own work).
  defp direct(measure) do
    attached(true)
    stats(for _ <- 1..@pairs, do: measure.())
  end

  # The metadata LiveView emits for one click's spans (handle_event and
  # render, start and stop), in order
  defp real_span_events(conn, name, params) do
    {:ok, view, _html} = live(conn, "/posts")
    me = self()
    id = {__MODULE__, :spans, make_ref()}

    events =
      for span <- [:handle_event, :render],
          suffix <- [:start, :stop],
          do: [:phoenix, :live_view, span, suffix]

    :telemetry.attach_many(
      id,
      events,
      fn e, m, md, _ -> send(me, {:span_event, e, m, md}) end,
      nil
    )

    render_click(view, name, params)
    :telemetry.detach(id)
    collect_events([])
  end

  defp collect_events(acc) do
    receive do
      {:span_event, e, m, md} -> collect_events([{e, m, md} | acc])
    after
      200 -> Enum.reverse(acc)
    end
  end

  # Sightline's span handlers for one LiveView event: two spans, start and stop
  defp span_handlers(conn, post) do
    events = real_span_events(conn, "save", %{"id" => post.id})
    assert length(events) == 4

    compare(fn _attached? ->
      per_op(n(1_000), fn ->
        for {event, measurements, metadata} <- events,
            do: :telemetry.execute(event, measurements, metadata)
      end)
    end)
  end

  # Sightline.Plug's work on a page request: its call (the attached check and
  # the page id) and the toolbar's injection into the /posts page
  defp plug_call do
    conn = build_conn()
    direct(fn -> per_op(n(2_000), fn -> Sightline.Plug.call(conn, []) end) end)
  end

  defp injection(conn) do
    body = Phoenix.ConnTest.dispatch(conn, Fixture.PlainEndpoint, :get, "/posts", nil).resp_body

    page =
      conn
      |> Plug.Conn.put_resp_content_type("text/html")
      |> Map.merge(%{status: 200, resp_body: body, state: :set})

    Process.put(:page_bytes, byte_size(body))
    direct(fn -> per_op(n(2_000), fn -> Sightline.Plug.inject(page, "pageid") end) end)
  end

  # The collector's own CPU per query message (outside the app's processes,
  # NFR3): queue a batch of real query messages while it is suspended, then
  # time how long it takes to handle them. :sys.get_state/1 returns once every
  # message queued before it has been handled.
  defp collector_per_message do
    author = hd(Repo.all(Author))
    collector = Process.whereis(Sightline.Collector)
    count = n(1_000)

    direct(fn ->
      drain()
      Sightline.reset()
      :sys.suspend(collector)
      for _ <- 1..count, do: Repo.get(Author, author.id)
      {us, _} = :timer.tc(fn -> :sys.resume(collector) && :sys.get_state(collector, 60_000) end)
      us / count
    end)
  end

  defp handler_only do
    {measurements, metadata} = real_query_event()
    assert metadata.source == "authors"
    assert length(metadata.stacktrace) >= 4

    compare(fn _attached? ->
      # inside an open unit of work, as in a LiveView callback
      Attribution.push(System.unique_integer([:positive]), [:phoenix, :live_view, :handle_event])

      us =
        per_op(n(2_000), fn ->
          :telemetry.execute([:fixture, :repo, :query], measurements, metadata)
        end)

      Attribution.pop([:phoenix, :live_view, :handle_event], nil)
      us
    end)
  end

  defp real_query(repo) do
    author = hd(Repo.all(Author))
    compare(fn _attached? -> per_op(n(200), fn -> repo.get(Author, author.id) end) end)
  end

  # Ecto's stacktrace: true, Sightline detached throughout (left: false,
  # right: true)
  defp stacktrace_cost do
    author = hd(Repo.all(Author))
    attached(false)

    samples =
      for i <- 1..@pairs do
        order =
          if rem(i, 2) == 0, do: [Fixture.RepoNoStack, Repo], else: [Repo, Fixture.RepoNoStack]

        Map.new(order, fn repo ->
          {repo, per_op(n(200), fn -> repo.get(Author, author.id) end)}
        end)
      end

    %{
      detached: stats(Enum.map(samples, & &1[Fixture.RepoNoStack])),
      attached: stats(Enum.map(samples, & &1[Repo])),
      overhead: stats(Enum.map(samples, &(&1[Repo] - &1[Fixture.RepoNoStack])))
    }
  end

  # a page: the dead render of /posts through the endpoint (router, LiveView
  # mount and render, layout). Attached, through the endpoint with
  # Sightline.Plug, which adds the toolbar; detached, through the same
  # endpoint without it.
  defp page(conn) do
    result =
      compare(fn attached? ->
        endpoint = if attached?, do: Fixture.Endpoint, else: Fixture.PlainEndpoint
        per_op(n(20), fn -> Phoenix.ConnTest.dispatch(conn, endpoint, :get, "/posts", nil) end)
      end)

    Map.put(result, :server, result.detached.med)
  end

  # a LiveView event, and the server's own time for it (detached)
  defp event(conn, name, params) do
    {:ok, view, _html} = live(conn, "/posts")
    server = server_time(n(300), fn -> render_click(view, name, params) end)

    result =
      compare(fn _attached? -> per_op(n(20), fn -> render_click(view, name, params) end) end)

    Map.put(result, :server, server)
  end

  # mean µs per event in the event's handle_event and render spans
  defp server_time(count, fun) do
    me = self()
    id = {__MODULE__, :server, make_ref()}

    :telemetry.attach_many(
      id,
      [[:phoenix, :live_view, :handle_event, :stop], [:phoenix, :live_view, :render, :stop]],
      fn _, %{duration: d}, _, _ -> send(me, {:span, d}) end,
      nil
    )

    attached(false)
    for _ <- 1..count, do: fun.()
    :telemetry.detach(id)

    total = collect_spans(0)
    System.convert_time_unit(total, :native, :nanosecond) / 1_000 / count
  end

  defp collect_spans(acc) do
    receive do
      {:span, d} -> collect_spans(acc + d)
    after
      200 -> acc
    end
  end

  ## Report

  defp row(label, %{detached: d, attached: a, overhead: o} = result) do
    share =
      case result do
        %{server: server} ->
          "   #{fmt(o.med / server * 100, 2)}% of #{fmt(server, 0)} µs server time"

        _ ->
          ""
      end

    :io_lib.format("~-54s ~9s ~9s   ~9s ~9s   ~9s ~9s ~9s~s", [
      label,
      fmt(d.med),
      fmt(d.p75 - d.p25),
      fmt(a.med),
      fmt(a.p75 - a.p25),
      signed(o.p25),
      signed(o.med),
      signed(o.p75),
      share
    ])
    |> IO.iodata_to_binary()
  end

  defp fmt(value, decimals \\ 1), do: :erlang.float_to_binary(value / 1, decimals: decimals)

  defp signed(value), do: if(value >= 0, do: "+" <> fmt(value), else: fmt(value))

  defp load_average do
    case File.read("/proc/loadavg") do
      {:ok, text} -> text |> String.split() |> Enum.take(3) |> Enum.join(" ")
      _ -> "unknown"
    end
  end

  defp direct_row(label, %{p25: p25, med: med, p75: p75}) do
    :io_lib.format("~-54s ~9s ~9s   ~9s ~9s   ~9s ~9s ~9s", [
      label,
      "",
      "",
      fmt(med),
      fmt(p75 - p25),
      signed(p25),
      signed(med),
      signed(p75)
    ])
    |> IO.iodata_to_binary()
  end

  defp budget_row(label, host_us, server_us, budget_pct) do
    share = host_us / server_us * 100
    verdict = if share < budget_pct, do: "meets", else: "MISSES"

    :io_lib.format("~-46s ~12s ~14s ~10s   ~s", [
      label,
      fmt(host_us),
      fmt(server_us, 0),
      fmt(share, 2) <> "%",
      verdict
    ])
    |> IO.iodata_to_binary()
  end

  test "NFR1: Sightline's overhead per query and per page or event", %{conn: conn} do
    assert gate!() >= 3

    Application.put_env(
      :sightline,
      Fixture.PlainEndpoint,
      Application.get_env(:sightline, Fixture.Endpoint)
    )

    start_supervised!(Fixture.PlainEndpoint)
    assert conn |> get("/posts") |> html_response(200) =~ "posts"
    [post | _] = Repo.all(Post)
    load_before = load_average()

    # what Sightline does in the app's processes, measured directly
    handler = handler_only()
    spans = span_handlers(conn, post)
    plug = plug_call()
    inject = injection(conn)
    collector = collector_per_message()

    # end to end, paired
    query = real_query(Repo)
    query_no_stack = real_query(Fixture.RepoNoStack)
    stack = stacktrace_cost()
    page = page(conn)
    save = event(conn, "save", %{"id" => post.id})
    preload = event(conn, "preload_all", %{})
    n_plus_one = event(conn, "load_authors", %{})

    # NFR1 from the measured costs: an event runs two spans (handle_event,
    # render) and its queries; a page runs the plug, the injection, four spans
    # (request, mount, handle_params, render) and its query
    per_query = handler.overhead.med
    per_event = spans.overhead.med

    budget = [
      {"page: GET /posts (1 query)", plug.med + inject.med + 2 * per_event + 1 * per_query,
       page.server},
      {"event: save (1 query)", per_event + 1 * per_query, save.server},
      {"event: preload_all (2 queries)", per_event + 2 * per_query, preload.server},
      {"event: load_authors (an N+1 of 10 queries)", per_event + 10 * per_query,
       n_plus_one.server}
    ]

    columns =
      :io_lib.format("~-54s ~9s ~9s   ~9s ~9s   ~9s ~9s ~9s", [
        "",
        "median",
        "IQR",
        "median",
        "IQR",
        "p25",
        "median",
        "p75"
      ])

    report = """
    Sightline overhead benchmark (NFR1)
    date: #{Date.utc_today()}  elixir: #{System.version()}  otp: #{System.otp_release()}  schedulers: #{System.schedulers_online()}  db: #{Fixture.DB.kind()}
    pairs: #{@pairs}  scale: #{@scale}#{if @aa, do: "  A/A RUN: Sightline detached in both arms (noise floor)", else: ""}  load average before: #{load_before}  after: #{load_average()}
    produced by test/sightline/overhead_test.exs (its moduledoc has the method)

    µs per operation                                       -- detached --        -- attached --        ---- overhead (paired) ----
    #{columns}

    == What Sightline does in the app's processes, measured directly
    #{row("query handler, per query (real Ecto event, 8 frames)", handler)}
    #{row("span handlers, per LiveView event (2 spans)", spans)}
    #{direct_row("Sightline.Plug.call, per request", plug)}
    #{direct_row("toolbar injection, per page (#{div(Process.get(:page_bytes), 1024)} KB page)", inject)}

    == What the collector does, in its own process (NFR3), per query message
    #{direct_row("collector CPU per query message", collector)}

    == NFR1 from those costs                 host overhead µs   server time µs     share   verdict
    #{budget_row("per query: under 50 µs", per_query, 50, 100)}
    #{Enum.map_join(budget, "\n", fn {label, host, server} -> budget_row(label, host, server, 5) end)}

    == End to end, paired (includes CPU taken by the collector and the
    == machine's noise; BENCH_AA=1 shows the noise floor)
    #{row("real query: Repo.get, stacktrace: true", query)}
    #{row("real query: Repo.get, stacktrace: false", query_no_stack)}
    #{row("Ecto's stacktrace: false -> true (detached, not Sightline)", stack)}
    #{row("page: GET /posts (dead render, 1 query, toolbar)", page)}
    #{row("event: save (1 query)", save)}
    #{row("event: preload_all (2 queries in preloader tasks)", preload)}
    #{row("event: load_authors (an N+1 of 10 queries)", n_plus_one)}
    """

    IO.puts(report)

    if path = System.get_env("SIGHTLINE_BENCH_REPORT") do
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, report)
    end

    # NFR1's per-query budget. The 5% budget gets a verdict per scenario in
    # the report: Sightline's cost per event is fixed (two spans), so against
    # the fixture's smallest events (200-500 µs of server time, varying from
    # run to run) an assertion would pass or fail with the machine's mood.
    # That is a question for the spec, raised with the owner.
    unless @aa do
      assert per_query < 50, "query handler: #{fmt(per_query)} µs per query"
    end
  end
end
