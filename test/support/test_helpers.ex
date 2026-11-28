defmodule Sightline.TestHelpers do
  @moduledoc false
  import ExUnit.Assertions

  @doc """
  Waits until Sightline's processes all run and answer: tests that kill
  them (FR3) leave restarts behind for the next test.
  """
  def await_sightline do
    eventually(
      fn ->
        Enum.all?([Sightline.Capture.Tables, Sightline.Collector, Sightline.Recorder], fn name ->
          pid = Process.whereis(name)

          pid != nil and
            match?(
              {:status, _, _, _},
              try do
                :sys.get_status(pid, 1_000)
              catch
                :exit, _ -> nil
              end
            )
        end)
      end,
      5_000
    )
  end

  @doc "Polls `fun` every 10 ms until it returns truthy; fails after `timeout` ms."
  def eventually(fun, timeout \\ 1_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    poll(fun, deadline)
  end

  defp poll(fun, deadline) do
    cond do
      result = fun.() ->
        result

      System.monotonic_time(:millisecond) > deadline ->
        flunk("condition not met before the timeout")

      true ->
        Process.sleep(10)
        poll(fun, deadline)
    end
  end
end
