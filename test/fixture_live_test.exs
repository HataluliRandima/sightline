defmodule FixtureLiveTest do
  # Fixture.Live retries live/2 when the machine's clock stepped back and
  # LiveView rejected its own session (DESIGN.md section 10). Its first
  # version matched only the formatted %MatchError{}, never the raw exit, and
  # so never retried that case: these tests pin both outcomes it must retry,
  # and that anything else is left alone.
  use ExUnit.Case, async: true

  defmodule RejectedSession do
    @moduledoc false
    use GenServer

    # what LiveViewTest's client does when verify_session/4 says :invalid
    @impl true
    def init(result), do: {:ok, _} = result
  end

  # the exit live/2 raises when its client process fails to start
  defp rejected_session_exit do
    Process.flag(:trap_exit, true)
    {:error, reason} = GenServer.start_link(RejectedSession, {:error, :invalid})
    Process.flag(:trap_exit, false)
    exit({reason, {Phoenix.LiveViewTest, :live, ["/posts"]}})
  end

  defp attempts(outcomes) do
    agent = start_supervised!({Agent, fn -> outcomes end})

    fn ->
      case Agent.get_and_update(agent, fn [next | rest] -> {next, rest} end) do
        :rejected -> rejected_session_exit()
        other -> other
      end
    end
  end

  import ExUnit.CaptureIO

  test "a session rejected by the test client is retried" do
    fun = attempts([:rejected, {:ok, :view, "html"}])

    output =
      capture_io(fn -> assert Fixture.Live.retry("/posts", fun) == {:ok, :view, "html"} end)

    assert output =~ ~s{live("/posts") retried}
  end

  test "a stale redirect to the same page is retried" do
    fun = attempts([{:error, {:redirect, %{to: "http://www.example.com/posts"}}}, {:ok, :v, "h"}])
    capture_io(fn -> assert Fixture.Live.retry("/posts", fun) == {:ok, :v, "h"} end)
  end

  test "at most two retries, then the failure is the test's" do
    fun = attempts([:rejected, :rejected, :rejected, {:ok, :v, "h"}])

    capture_io(fn ->
      assert {{{:badmatch, {:error, :invalid}}, _}, _} =
               catch_exit(Fixture.Live.retry("/posts", fun))
    end)
  end

  test "other outcomes are returned or raised untouched" do
    redirect = {:error, {:redirect, %{to: "/login"}}}
    assert Fixture.Live.retry("/posts", attempts([redirect, {:ok, :v, "h"}])) == redirect
    assert catch_exit(Fixture.Live.retry("/posts", fn -> exit(:other) end)) == :other
  end
end
