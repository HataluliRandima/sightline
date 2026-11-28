defmodule Sightline.CollectorTest do
  # The collector is a node-wide process: these tests cannot be async.
  use ExUnit.Case, async: false

  alias Sightline.{Collector, Config}
  alias Sightline.Capture.{Shedder, Tables}

  import Sightline.TestHelpers

  setup do
    Sightline.TestHelpers.await_sightline()

    on_exit(fn ->
      Collector.configure(Config.build(), [])
      Collector.reset()
    end)

    # earlier test modules may have left another configuration
    Collector.configure(Config.build(), [])
    Collector.reset()
    :ok
  end

  defp configure(opts), do: :ok = Collector.configure(Config.build(opts), [:sightline])

  defp notify(msg, max \\ 10_000), do: Shedder.notify(msg, max)

  defp start_unit(id, attrs \\ %{kind: :handle_event, event: "e"}),
    do: notify({:sightline, :start, id, self(), attrs})

  defp raw_query(overrides \\ %{}) do
    Map.merge(
      %{
        sql: "SELECT 1",
        sql_truncated?: false,
        repo: Fixture.Repo,
        source: "posts",
        num_rows: 1,
        result: :ok,
        times: %{total_time: System.convert_time_unit(250, :microsecond, :native)},
        params_hash: 0,
        pid: self(),
        via: :self,
        stacktrace: nil,
        initial_call: nil
      },
      overrides
    )
  end

  defp query(owner, overrides \\ %{}),
    do: notify({:sightline, :query, owner, raw_query(overrides)})

  defp unit_id, do: System.unique_integer([:positive, :monotonic])

  describe "FR9: bounded memory" do
    test "defaults are 200 units and 1,000 queries per unit" do
      config = Config.build()
      assert config.max_units == 200
      assert config.max_queries_per_unit == 1_000
    end

    test "caps are configurable through the application environment and options" do
      Application.put_env(:sightline, :max_units, 7)
      on_exit(fn -> Application.delete_env(:sightline, :max_units) end)

      assert Config.build().max_units == 7
      assert Config.build(max_units: 9).max_units == 9
    end

    test "invalid caps are rejected" do
      assert_raise ArgumentError, ~r/max_units/, fn -> Config.build(max_units: 0) end

      assert_raise ArgumentError, ~r/max_queries_per_unit/, fn ->
        Config.build(max_queries_per_unit: :x)
      end
    end

    test "keeps the newest units, drops the oldest and counts the drop" do
      configure(max_units: 5)
      ids = for _ <- 1..8, do: unit_id()
      Enum.each(ids, &start_unit/1)

      units = Collector.units()
      assert Enum.map(units, & &1.id) == ids |> Enum.take(-5) |> Enum.reverse()
      assert Collector.stats().dropped_units == 3
    end

    test "keeps the first queries of a unit up to the cap and counts the rest" do
      configure(max_queries_per_unit: 3)
      id = unit_id()
      start_unit(id)
      for i <- 1..5, do: query(id, %{sql: "SELECT #{i}"})

      unit = Collector.unit(id)
      assert Enum.map(unit.queries, & &1.sql) == ["SELECT 1", "SELECT 2", "SELECT 3"]
      assert unit.query_count == 5
      assert unit.dropped_queries == 2
      assert unit.db_time_us == 5 * 250
      assert Collector.stats().dropped_queries == 2
    end

    test "lowering the cap at runtime evicts down to the new size" do
      for _ <- 1..10, do: start_unit(unit_id())
      configure(max_units: 4)
      assert length(Collector.units()) == 4
      assert Collector.stats().dropped_units == 6
    end

    test "a query for an already dropped unit is dropped and counted" do
      configure(max_units: 1)
      old = unit_id()
      start_unit(old)
      start_unit(unit_id())
      query(old)

      assert Collector.unit(old) == nil
      assert Collector.stats().orphan_queries == 1
    end
  end

  describe "NFR2: the collector sheds load instead of growing its mailbox" do
    test "over the in-flight cap, handlers drop and count instead of sending" do
      collector = Process.whereis(Collector)
      :sys.suspend(collector)

      {results, queued} =
        try do
          results =
            for _ <- 1..1_000,
                do: notify({:sightline, :query, {:background, self()}, raw_query()}, 100)

          # capture messages only: monitor and timer messages are not sent
          # by handlers and do not count against the in-flight cap
          {:messages, messages} = Process.info(collector, :messages)
          {results, Enum.count(messages, &match?({:sightline, _, _, _}, &1))}
        after
          # never leave the collector suspended for the tests that follow
          :sys.resume(collector)
        end

      assert queued <= 100

      assert Enum.count(results, &(&1 == :sent)) == 100
      assert Enum.count(results, &(&1 == :shed)) == 900

      stats = Collector.stats()
      assert stats.shed_messages == 900
      assert stats.in_flight == 0
    end

    test "with no collector running, handlers shed instead of failing" do
      collector = Process.whereis(Collector)
      ref = Process.monitor(collector)
      Process.exit(collector, :kill)
      assert_receive {:DOWN, ^ref, :process, _, :killed}

      # the supervisor restarts it; in between, notify must not raise
      assert notify({:sightline, :start, unit_id(), self(), %{}}) in [:sent, :shed]

      eventually(fn -> is_pid(Process.whereis(Collector)) end)
      assert Collector.stats().in_flight >= 0
    end
  end

  describe "message ordering" do
    test "a query that arrives before its unit's start is kept and the unit filled in" do
      id = unit_id()
      query(id)
      start_unit(id, %{kind: :handle_event, event: "save", view: SomeLive})
      notify({:sightline, :stop, id, System.convert_time_unit(2, :millisecond, :native), :ok})

      unit = Collector.unit(id)
      assert unit.kind == :handle_event
      assert unit.event == "save"
      assert unit.status == :ok
      assert unit.duration_us == 2_000
      assert [%{sql: "SELECT 1"}] = unit.queries
    end

    test "a stop for an unknown unit is ignored" do
      notify({:sightline, :stop, unit_id(), 1, :ok})
      assert Collector.units() == []
    end
  end

  describe "FR6: Other and background units" do
    test "queries in a LiveView between callbacks group per gap" do
      query({:other, 1, self(), SomeLive, "phx-1"})
      query({:other, 1, self(), SomeLive, "phx-1"})
      query({:other, 2, self(), SomeLive, "phx-1"})

      [second, first] = Collector.units()
      assert first.kind == :other and first.view == SomeLive and first.query_count == 2
      assert second.kind == :other and second.query_count == 1
    end

    test "queries outside any unit group per process until it is idle" do
      configure(background_idle_ms: 50)
      query({:background, self()})
      query({:background, self()})
      Process.sleep(80)
      query({:background, self()})

      assert [%{kind: :background, query_count: 1}, %{kind: :background, query_count: 2}] =
               Collector.units()
    end
  end

  test "a monitored process that dies loses its owners row" do
    pid = spawn(fn -> receive do: (:stop -> :ok) end)
    :ets.insert(Tables.table(), {pid, 123})
    notify({:sightline, :start, unit_id(), pid, %{kind: :mount}})
    Collector.stats()
    send(pid, :stop)

    eventually(fn -> :ets.lookup(Tables.table(), pid) == [] end)
  end
end
