defmodule Sightline.Capture.Tables do
  @moduledoc false
  # Owns the shared state that telemetry handlers touch from host processes,
  # so it survives a collector crash:
  #
  #   * the owners table, pid -> current unit of work (DESIGN.md section 4)
  #   * the recordings table, test pid -> the ETS table of each assertion it
  #     is running (FR23, Sightline.Recorder)
  #   * a :counters array: in-flight messages, shed messages, handler
  #     failures (NFR2, FR3)
  #
  # It does nothing else, so it has no reason to crash.

  use GenServer

  @table :sightline_owners
  @recordings :sightline_recordings

  @in_flight 1
  @shed 2
  @failures 3

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The counters array (created once per node)."
  def counters, do: :persistent_term.get({__MODULE__, :counters})

  def table, do: @table
  def recordings, do: @recordings

  def in_flight_slot, do: @in_flight
  def shed_slot, do: @shed
  def failures_slot, do: @failures

  @impl true
  def init(_opts) do
    :ets.new(@table, [
      :set,
      :public,
      :named_table,
      read_concurrency: true,
      write_concurrency: true
    ])

    :ets.new(@recordings, [:bag, :public, :named_table, read_concurrency: true])

    # persistent_term is written once per node: a later put of the same key
    # would trigger a global GC, so an existing array is reused after a
    # restart of this process.
    counters =
      case :persistent_term.get({__MODULE__, :counters}, nil) do
        nil ->
          ref = :counters.new(3, [:write_concurrency])
          :persistent_term.put({__MODULE__, :counters}, ref)
          ref

        ref ->
          ref
      end

    {:ok, counters}
  end
end
