defmodule Sightline.SoakTest do
  # FR9: "Memory stays flat in a 30-minute load test." Excluded from the
  # default run; run it with
  #
  #     SIGHTLINE_SOAK_SECONDS=1800 SIGHTLINE_SOAK_REPORT=bench/results/soak.txt \
  #       mix test --only soak
  #
  # CI runs a short version. Load: a fixed pool of LiveViews (a fixed set of
  # processes, so their own memory does not grow) handling events, plus
  # controller requests, continuously. Sampled every second: the collector's
  # process memory and kept units, and the owners table's size.
  use Sightline.CaptureCase

  @moduletag :soak
  @moduletag timeout: :infinity
  @moduletag ownership_timeout: :infinity

  @live_views 4

  test "collector memory stays flat under continuous load", %{conn: conn} do
    seconds = String.to_integer(System.get_env("SIGHTLINE_SOAK_SECONDS", "20"))
    # SIGHTLINE_SOAK_BASELINE=1 drives the same load with Sightline detached,
    # to tell its memory apart from the test scaffolding's
    baseline? = System.get_env("SIGHTLINE_SOAK_BASELINE") == "1"
    if baseline?, do: Sightline.detach()
    collector = Process.whereis(Sightline.Collector)
    views = for _ <- 1..@live_views, do: elem(live(conn, "/posts"), 1)

    deadline = System.monotonic_time(:millisecond) + seconds * 1_000
    sampler = Task.async(fn -> sample(collector, deadline, []) end)

    load =
      for view <- views do
        Task.async(fn -> drive(view, conn, deadline, 0) end)
      end

    events = load |> Task.await_many(:infinity) |> Enum.sum()
    samples = Task.await(sampler, :infinity)
    stats = Sightline.stats()

    report = report(seconds, events, samples, stats, baseline?)
    IO.puts(report)

    if path = System.get_env("SIGHTLINE_SOAK_REPORT") do
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, report)
    end

    if not baseline?, do: assert_flat(samples, stats)
  end

  defp assert_flat(samples, stats) do
    # bounded: never more units than the cap
    assert Enum.all?(samples, &(&1.units <= stats.max_units))

    # flat: after the warm-up (first quarter), the peak of the last half is
    # within 25% (+1 MB for GC timing) of the peak of the second quarter
    n = length(samples)
    warm = Enum.slice(samples, div(n, 4), div(n, 4))
    late = Enum.slice(samples, div(n, 2), n)
    warm_peak = warm |> Enum.map(& &1.collector_bytes) |> Enum.max()
    late_peak = late |> Enum.map(& &1.collector_bytes) |> Enum.max()
    assert late_peak <= warm_peak * 1.25 + 1_048_576

    # the owners table holds one row per live process at most
    assert Enum.all?(samples, &(&1.owners <= @live_views + 10))
  end

  defp drive(view, conn, deadline, count) do
    if System.monotonic_time(:millisecond) < deadline do
      render_click(
        view,
        Enum.random(["load_authors", "stats", "dup", "twice", "preload_all"]),
        %{}
      )

      send(view.pid, :refresh)
      get(conn, "/plain/posts")
      drive(view, conn, deadline, count + 3)
    else
      count
    end
  end

  defp sample(collector, deadline, acc) do
    if System.monotonic_time(:millisecond) < deadline do
      {:memory, bytes} = Process.info(collector, :memory)

      sample = %{
        t: length(acc),
        collector_bytes: bytes,
        units: Sightline.stats().units,
        owners: :ets.info(:sightline_owners, :size),
        # everything Sightline owns: its processes and its table
        sightline_bytes: sightline_bytes(),
        # the whole VM, test scaffolding (LiveViewTest proxies, sandbox) included
        vm_bytes: :erlang.memory(:total),
        vm_processes_bytes: :erlang.memory(:processes),
        vm_binary_bytes: :erlang.memory(:binary),
        vm_ets_bytes: :erlang.memory(:ets)
      }

      Process.sleep(1_000)
      sample(collector, deadline, [sample | acc])
    else
      Enum.reverse(acc)
    end
  end

  defp sightline_bytes do
    processes =
      for name <- [Sightline.Collector, Sightline.Capture.Tables, Sightline.Supervisor],
          pid = Process.whereis(name),
          {:memory, bytes} <- [Process.info(pid, :memory)],
          do: bytes

    Enum.sum(processes) + :ets.info(:sightline_owners, :memory) * :erlang.system_info(:wordsize)
  end

  defp report(seconds, events, samples, stats, baseline?) do
    header = """
    Sightline soak test (FR9, NFR2)
    date: #{Date.utc_today()}  duration: #{seconds}s  live views: #{@live_views}
    elixir: #{System.version()}  otp: #{System.otp_release()}  db: #{Fixture.DB.kind()}
    sightline: #{if baseline?, do: "detached (baseline run)", else: "attached"}
    actions driven: #{events}
    final stats: #{inspect(stats)}

    t(s)  collector_kb  sightline_kb  units  owners  vm_mb  procs_mb  binary_mb  ets_mb
    """

    rows =
      Enum.map_join(samples, "\n", fn s ->
        :io_lib.format("~5w ~13w ~13w ~6w ~7w ~6w ~9w ~10w ~7w", [
          s.t,
          div(s.collector_bytes, 1024),
          div(s.sightline_bytes, 1024),
          s.units,
          s.owners,
          div(s.vm_bytes, 1_048_576),
          div(s.vm_processes_bytes, 1_048_576),
          div(s.vm_binary_bytes, 1_048_576),
          div(s.vm_ets_bytes, 1_048_576)
        ])
        |> IO.iodata_to_binary()
      end)

    header <> rows <> "\n"
  end
end
