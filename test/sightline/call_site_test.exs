defmodule Sightline.CallSiteTest do
  # FR8: with the repo's `stacktrace: true`, each query shows the first frame
  # in the app's own modules as file, line and function. Without it, the
  # query says so (the toolbar's hint, build-order step 4, reads this).
  use Sightline.CaptureCase

  alias Fixture.PostsLive

  @web "test/support/fixture/web.ex"

  setup %{conn: conn} do
    {:ok, view, _html} = live(conn, "/posts")
    Sightline.reset()
    {:ok, view: view}
  end

  defp event_queries(view, event, params \\ %{}, count) do
    render_click(view, event, params)
    unit!(kind: :handle_event, event: event, queries: count).queries
  end

  describe "FR8: call sites with stacktrace: true" do
    test "file, line and function of the app frame that ran the query", %{view: view} do
      [first | _] = Fixture.Repo.all(Fixture.Post)
      [query] = event_queries(view, "save", %{"id" => first.id}, 1)

      assert query.call_site_status == :ok

      assert query.call_site == %{
               module: PostsLive,
               function: :handle_event,
               arity: 3,
               file: @web,
               line: Expectations.line("X1")
             }
    end

    test "P2: a query inside an anonymous function points at its line", %{view: view} do
      queries = event_queries(view, "load_authors", 10)
      assert Enum.all?(queries, &(&1.call_site.module == PostsLive))
      assert Enum.all?(queries, &(line(&1) == Expectations.line("P2")))
    end

    test "N2: a parallel preload keeps the caller's call site", %{view: view} do
      queries = event_queries(view, "preload_all", 2)
      # the queries ran in preloader tasks, the stacktrace is the caller's
      assert Enum.all?(queries, &(&1.via == :callers))
      assert Enum.all?(queries, &(line(&1) == Expectations.line("N2")))
    end

    test "the repo module itself is never the call site" do
      # Fixture.Repo belongs to the app (:sightline) but is not a call site
      stack = [
        {Ecto.Repo.Supervisor, :tuplet, 2, [file: ~c"lib/ecto/repo/supervisor.ex", line: 1]},
        {Fixture.Repo, :all, 2, [file: ~c"test/support/fixture/repo.ex", line: 5]},
        {Sightline.Collector, :fake, 0, [file: ~c"lib/sightline/collector.ex", line: 1]},
        {PostsLive, :mount, 3, [file: ~c"#{@web}", line: 42]}
      ]

      ctx = Sightline.CallSite.new_ctx([:sightline], [])
      {site, :ok, _ctx} = Sightline.CallSite.resolve(stack, nil, Fixture.Repo, ctx)
      assert %{module: PostsLive, function: :mount, arity: 3, line: 42} = site
    end

    test "a repo call in tail position is reported at its caller's line", %{view: view} do
      # Fixture.Helpers.inner/0 is `do: Repo.all(Post)`: the BEAM drops its
      # frame, so the innermost app frame is middle/0 (DESIGN.md section 5)
      [query] = event_queries(view, "helpers", 1)
      assert query.call_site.module == Fixture.Helpers
      assert query.call_site.function == :middle
      assert line(query) == Expectations.line("HELPERS_CALLER")
    end

    test "P5: no app frame in a Task, the Task's function is used without a line",
         %{view: view} do
      queries = event_queries(view, "stats", 10)

      for query <- queries do
        assert query.call_site_status == :initial_call
        assert %{module: PostsLive, file: nil, line: nil, function: fun} = query.call_site
        # the anonymous function defined in handle_event/3
        assert Atom.to_string(fun) =~ "handle_event/3-fun-"
      end
    end

    test "modules in skip_modules are not call sites", %{view: view} do
      :ok =
        Sightline.attach(
          repos: [Fixture.Repo, Fixture.RepoNoStack],
          otp_apps: [:sightline],
          skip_modules: [Fixture.Helpers]
        )

      [query] = event_queries(view, "helpers", 1)
      assert query.call_site.module == PostsLive
      assert query.call_site.function == :handle_event
    end
  end

  describe "FR8: without stacktrace: true" do
    test "the query has no call site and says why", %{view: view} do
      [query] = event_queries(view, "no_stack", 1)
      assert query.call_site == nil
      assert query.call_site_status == :disabled
      assert query.stack_frames == 0
    end

    test "the message says how to turn stack traces on" do
      Fixture.RepoNoStack.query!("SELECT 1")
      [query] = unit!(kind: :background, queries: 1).queries

      assert query.call_site_status == :disabled

      assert Sightline.Format.call_site(query) ==
               "an unknown call site (set stacktrace: true on Fixture.RepoNoStack to see it)"
    end
  end

  describe "FR8: raw SQL, which Ecto records no stack trace for" do
    test "with stacktrace: true on, the message does not ask to turn it on" do
      Fixture.Repo.query!("SELECT 1")
      [query] = unit!(kind: :background, queries: 1).queries

      assert query.call_site == nil
      assert query.call_site_status == :not_recorded

      assert Sightline.Format.call_site(query) ==
               "an unknown call site (Ecto records no stack trace for raw SQL)"
    end

    test "a raw-SQL finding names an unknown table, not none" do
      for _ <- 1..2, do: Fixture.Repo.query!("SELECT name FROM authors WHERE id = 1")
      [finding] = unit!(kind: :background, queries: 2).findings

      assert Sightline.Format.finding(finding, %{kind: :background, pid: self()}) =~
               "the same query on an unknown table ran 2 times from an unknown call site " <>
                 "(Ecto records no stack trace for raw SQL)"
    end
  end

  describe "FR8: stack depth (DESIGN.md section 5)" do
    # Ecto's stacktrace comes from process_info(:current_stacktrace), cut at
    # the VM's backtrace_depth: 8 by default in dev (ExUnit raises it for
    # tests, so the probe sets it explicitly). `n` frames that do not count as
    # the app's sit between the app's call and the repo.
    @tag :depth_probe
    test "the app frame survives up to a measured number of library frames", %{view: view} do
      :ok =
        Sightline.attach(
          repos: [Fixture.Repo, Fixture.RepoNoStack],
          otp_apps: [:sightline],
          skip_modules: [Fixture.LibChain]
        )

      previous = :erlang.system_flag(:backtrace_depth, 8)

      results =
        try do
          for n <- 0..10 do
            Sightline.reset()
            [query] = event_queries(view, "lib_chain", %{"n" => n}, 1)
            {n, query.stack_frames, query.call_site_status, line(query)}
          end
        after
          :erlang.system_flag(:backtrace_depth, previous)
        end

      expected_line = Expectations.line("LIB_CHAIN")
      resolved = for {n, _frames, :ok, ^expected_line} <- results, do: n
      max_resolved = Enum.max(resolved)

      # resolution is monotonic: everything up to the boundary resolves, and
      # past it the query says there is no app frame (a LiveView's initial
      # call is its mount/3, which would be a wrong call site)
      assert resolved == Enum.to_list(0..max_resolved)

      for {n, _frames, status, _line} <- results,
          n > max_resolved,
          do: assert(status == :no_app_frame)

      # regression guard on the measured boundary (5 on Ecto 3.14 / OTP 26)
      assert max_resolved >= 4
      assert Enum.all?(results, fn {_n, frames, _status, _line} -> frames <= 8 end)

      report =
        Enum.map_join(results, "\n", fn {n, frames, status, line} ->
          "library_frames=#{n} stack_frames=#{frames} status=#{status} line=#{inspect(line)}"
        end)

      if path = System.get_env("SIGHTLINE_DEPTH_REPORT") do
        File.write!(path, report <> "\n")
      end
    end
  end
end
