defmodule Sightline.TestHelpers do
  @moduledoc false
  import ExUnit.Assertions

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
