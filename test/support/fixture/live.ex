defmodule Fixture.Live do
  @moduledoc false
  # Phoenix.LiveViewTest.live/2, retried when the machine's clock stepped back.
  #
  # Plug.Crypto signs LiveView's session tokens with the OS clock and rejects
  # a token signed "in the future" as :invalid. Some machines step their
  # clock back: WSL2 was measured stepping it back by about 1.3 s twice a
  # minute (DESIGN.md section 10). A dead render signed just before such a
  # step then fails its own verification, either in the test client
  # (`put_view` crashes on {:error, :invalid}) or in the LiveView's join
  # (the client follows a "stale" redirect to the same page).
  #
  # Only those two outcomes are retried, at most twice, and each retry is
  # printed. Anything else is returned or raised as LiveViewTest would.

  defmacro live(conn, path) do
    quote do
      Fixture.Live.retry(unquote(path), fn ->
        Phoenix.LiveViewTest.live(unquote(conn), unquote(path))
      end)
    end
  end

  @doc "Runs `fun` (a live/2 call), retrying it after a clock step."
  def retry(path, fun, attempts \\ 3) do
    trapping = Process.flag(:trap_exit, true)

    result =
      try do
        {:returned, fun.()}
      catch
        :exit, reason -> {:exited, reason}
      after
        Process.flag(:trap_exit, trapping)
        # a test that traps exits itself keeps its messages
        unless trapping, do: flush_exits()
      end

    cond do
      attempts > 1 and clock_step?(result, path) ->
        IO.puts("[Fixture.Live] live(#{inspect(path)}) retried: its session token was rejected")
        retry(path, fun, attempts - 1)

      true ->
        case result do
          {:returned, value} -> value
          {:exited, reason} -> exit(reason)
        end
    end
  end

  # the test client's own check of the session failed. The exit carries the
  # raw Erlang error ({:badmatch, ...}); Elixir only turns it into a
  # %MatchError{} when it formats it, so both forms are accepted.
  defp clock_step?({:exited, {{{:badmatch, {:error, :invalid}}, _stack}, _call}}, _path),
    do: true

  defp clock_step?({:exited, {{%MatchError{term: {:error, :invalid}}, _stack}, _call}}, _path),
    do: true

  # the LiveView's join refused the session as stale: a redirect to the page itself
  defp clock_step?({:returned, {:error, {:redirect, %{to: to}}}}, path),
    do: URI.parse(to).path == URI.parse(path).path

  defp clock_step?(_result, _path), do: false

  defp flush_exits do
    receive do
      {:EXIT, _pid, _reason} -> flush_exits()
    after
      0 -> :ok
    end
  end
end
