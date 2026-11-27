defmodule Sightline.Capture.Shedder do
  @moduledoc false
  # NFR2: handlers never let the collector's mailbox grow without limit. A
  # shared counter tracks messages in flight; above the cap, a handler drops
  # its message and counts the drop instead of sending. Reading the
  # collector's message_queue_len from a host process would need a signal
  # round trip to the collector, so the count is kept here instead.

  alias Sightline.Capture.Tables

  @collector Sightline.Collector

  @doc "Sends `msg` to the collector unless it is over the in-flight cap."
  @spec notify(term(), pos_integer()) :: :sent | :shed
  def notify(msg, max_in_flight) do
    counters = Tables.counters()

    with pid when is_pid(pid) <- Process.whereis(@collector),
         true <- :counters.get(counters, Tables.in_flight_slot()) < max_in_flight do
      :counters.add(counters, Tables.in_flight_slot(), 1)
      send(pid, msg)
      :sent
    else
      _ ->
        :counters.add(counters, Tables.shed_slot(), 1)
        :shed
    end
  end

  @doc "Called by the collector for every capture message it handles."
  def handled do
    :counters.sub(Tables.counters(), Tables.in_flight_slot(), 1)
  end

  @doc "Called by the collector when it (re)starts: nothing is in flight to it."
  def reset_in_flight do
    :counters.put(Tables.counters(), Tables.in_flight_slot(), 0)
  end
end
