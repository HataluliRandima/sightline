defmodule Sightline.AssertionsAsyncTest do
  # FR23: "In async: true tests, queries from other tests are never counted."
  # The two modules below run at the same time (async: true), each asserting
  # exact counts again and again: a query of the other module counted by
  # mistake would push a count over its limit.

  defmodule Exact do
    @moduledoc false
    import ExUnit.Assertions
    import Phoenix.ConnTest
    import Phoenix.LiveViewTest
    import Sightline.Assertions

    @endpoint Fixture.Endpoint

    # passes at `n` and fails at `n - 1`: exactly `n` queries were counted
    def exactly(n, fun) do
      result = assert_max_queries(n, fun)
      assert_raise ExUnit.AssertionError, ~r/got #{n} /, fn -> assert_max_queries(n - 1, fun) end
      result
    end

    def rounds(conn, rounds) do
      for _ <- 1..rounds do
        # dead mount (1) + connected mount (MOUNT + P1's 10); live/2 runs twice
        # inside exactly/2, so the view of the first run is kept
        # a dead render whose token the clock invalidated is retried as a
        # whole, so a retry never adds to a count (Fixture.Live)
        {:ok, view, _html} =
          Fixture.Live.retry("/posts", fn -> exactly(12, fn -> live(conn, "/posts") end) end)

        exactly(10, fn -> render_click(view, "load_authors", %{}) end)
        exactly(10, fn -> render_click(view, "stats", %{}) end)
        exactly(2, fn -> render_click(view, "preload_all", %{}) end)
      end

      :ok
    end
  end

  defmodule A do
    use Fixture.Case, async: true

    alias Ecto.Adapters.SQL.Sandbox
    alias Fixture.{Post, Repo}

    test "FR23: counts stay exact while the other async module runs", %{conn: conn} do
      Exact.rounds(conn, 15)
    end

    test "FR23: an allowed process outside the test's $callers is never counted" do
      test_pid = self()

      # like another test's process, or a GenServer allowed into the sandbox
      noise =
        spawn_link(fn ->
          receive do: (:go -> :ok)
          Stream.repeatedly(fn -> Repo.all(Post) end) |> Stream.run()
        end)

      Sandbox.allow(Repo, test_pid, noise)
      send(noise, :go)

      Exact.exactly(1, fn ->
        Process.sleep(50)
        Repo.all(Post)
      end)

      Process.unlink(noise)
      Process.exit(noise, :kill)
    end
  end

  defmodule B do
    use Fixture.Case, async: true

    test "FR23: counts stay exact while the other async module runs", %{conn: conn} do
      Sightline.AssertionsAsyncTest.Exact.rounds(conn, 15)
    end
  end
end
