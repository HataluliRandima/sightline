defmodule Sightline.QuickstartTest do
  # FR1 and FR2 in a real app. test/quickstart is a small Phoenix app; this
  # test copies it to test/tmp, puts in the dependency and the plug lines
  # exactly as README.md's quick start has them, and boots it:
  #
  #   * in dev: the toolbar shows on the first page load with nothing else
  #     set up (no on_mount hook), LiveView events appear in it, and N+1s are
  #     logged in the terminal (FR1, FR25)
  #   * in prod, with the dependency wrongly included there: no handler is
  #     attached, no HTML is injected, attach/1 is refused, and starting logs
  #     one warning (FR2)
  #
  # Excluded from the default run: it compiles a second app (the first run
  # takes a few minutes) and drives a browser like browser_test.exs:
  #
  #     mix test --only quickstart
  use ExUnit.Case, async: false

  @moduletag :quickstart
  @moduletag timeout: 1_200_000

  @root Path.expand("../..", __DIR__)
  @template Path.join(@root, "test/quickstart")
  @browser Path.join(@root, "test/browser")

  # the code inside the ```elixir block that follows `<!-- quickstart:name -->`
  defp readme_block(name) do
    readme = File.read!(Path.join(@root, "README.md"))
    [_, block] = Regex.run(~r/<!-- quickstart:#{name} -->\s*```elixir\n(.*?)\n```/s, readme)
    String.trim(block)
  end

  # A copy of the template with the README's lines in it. Files are only
  # rewritten when they change, so _build stays warm between runs.
  defp build_app(name, dep_line) do
    dir = Path.join(@root, "test/tmp/#{name}")

    for source <- Path.wildcard(Path.join(@template, "**/*"), match_dot: true),
        File.regular?(source) do
      target = Path.join(dir, Path.relative_to(source, @template))

      content =
        source
        |> File.read!()
        |> String.replace("__SIGHTLINE_DEP__", dep_line)
        |> String.replace("__SIGHTLINE_PLUG__", readme_block("plug"))

      File.mkdir_p!(Path.dirname(target))
      if File.read(target) != {:ok, content}, do: File.write!(target, content)
    end

    dir
  end

  defp env(dir, mix_env) do
    [
      {"MIX_ENV", mix_env},
      {"QUICKSTART_DEPS", Path.join(@root, "deps")},
      {"QUICKSTART_LOCK", Path.join(@root, "mix.lock")},
      {"QUICKSTART_DB", Path.join(dir, "quickstart_#{mix_env}.db")},
      # nothing from this test run or the matrix script leaks in
      {"MIX_BUILD_ROOT", nil},
      {"MIX_DEPS_PATH", nil},
      {"SIGHTLINE_LOCKFILE", nil},
      {"PLUG_EDITOR", nil}
    ]
  end

  defp mix!(dir, mix_env, args) do
    {output, status} =
      System.cmd("mix", args, cd: dir, env: env(dir, mix_env), stderr_to_stdout: true)

    assert status == 0, "mix #{Enum.join(args, " ")} (#{mix_env}) failed:\n" <> output
    output
  end

  describe "FR1: the dependency and one plug show the toolbar on the next page load" do
    test "in dev, with the README's two lines and nothing else" do
      dep = String.replace(readme_block("dep"), ~r/"~> [\d.]+"/, ~s(path: "#{@root}"))
      assert dep =~ "only: [:dev, :test]"
      dir = build_app("quickstart_dev", dep)
      mix!(dir, "dev", ["compile"])

      port =
        Port.open({:spawn_executable, System.find_executable("mix")}, [
          :binary,
          :exit_status,
          :stderr_to_stdout,
          {:line, 10_000},
          args: ["run", "--no-halt"],
          cd: dir,
          # false unsets a variable for a port
          env:
            for(
              {k, v} <- env(dir, "dev"),
              do: {to_charlist(k), if(v, do: to_charlist(v), else: false)}
            )
        ])

      {:os_pid, os_pid} = Port.info(port, :os_pid)

      try do
        {app_port, _} = await_line(port, ~r/QUICKSTART_PORT=(\d+)/, [], 120_000)

        expect = Jason.encode!(%{file: "lib/quickstart.ex"})

        {output, status} =
          System.cmd("node", [Path.join(@browser, "toolbar.mjs"), "quickstart"],
            cd: @browser,
            env: [{"SIGHTLINE_URL", "http://127.0.0.1:#{app_port}"}, {"SIGHTLINE_EXPECT", expect}],
            stderr_to_stdout: true
          )

        assert status == 0, "browser check failed:\n" <> output

        # FR25 in the app's own terminal: the mount's N+1 (dead and connected
        # render) and the event's, once per unit
        logs = drain(port, [])
        warnings = Enum.filter(logs, &(&1 =~ "Sightline: N+1 query"))
        assert length(warnings) == 3, Enum.join(logs, "\n")
        assert Enum.all?(warnings, &(&1 =~ "lib/quickstart.ex:"))
      after
        System.cmd("kill", ["#{os_pid}"])
      end
    end
  end

  describe "FR2: do nothing outside dev" do
    test "in prod: no handler, no HTML, attach refused, one warning" do
      # the dependency wrongly left in for every environment
      dep =
        readme_block("dep")
        |> String.replace(~r/"~> [\d.]+"/, ~s(path: "#{@root}"))
        |> String.replace(~r/,\s*only: \[[^\]]*\]/, "")

      refute dep =~ "only:"
      dir = build_app("quickstart_prod", dep)
      mix!(dir, "prod", ["compile"])

      script = ~S"""
      ids = fn ->
        for %{id: id} <- :telemetry.list_handlers([]),
            is_tuple(id), elem(id, 0) in [Sightline, Sightline.Recorder], do: id
      end
      IO.puts("HANDLERS=#{inspect(ids.())}")
      IO.puts("ATTACH=#{inspect(Sightline.attach([]))}")
      IO.puts("HANDLERS_AFTER=#{inspect(ids.())}")

      # the plug, called directly (in prod it is not even in the endpoint)
      conn = Plug.Test.conn(:get, "/") |> Sightline.Plug.call([])
      IO.puts("PLUG_PAGE=#{inspect(conn.private[:sightline_page])}")
      asset = Plug.Test.conn(:get, "/__sightline/toolbar.js") |> Sightline.Plug.call([])
      IO.puts("ASSET_STATUS=#{asset.status}")

      # and the real page
      {:ok, {_ip, port}} = QuickstartWeb.Endpoint.server_info(:http)
      Mix.ensure_application!(:inets)
      :inets.start()
      {:ok, {{_, 200, _}, _headers, body}} =
        :httpc.request(:get, {~c"http://127.0.0.1:#{port}/", []}, [], body_format: :binary)
      IO.puts("PAGE_HAS_TOOLBAR=#{String.contains?(body, "sightline-toolbar")}")
      assertion =
        try do
          Sightline.Assertions.assert_max_queries(10, fn -> :ok end)
          :ran
        rescue
          _ -> :refused
        end

      IO.puts("ASSERTIONS=#{assertion}")
      IO.puts("HANDLERS_END=#{inspect(ids.())}")
      """

      output = mix!(dir, "prod", ["run", "-e", script])

      assert output =~ "HANDLERS=[]\n"
      assert output =~ "ATTACH={:error, :not_in_this_environment}\n"
      assert output =~ "HANDLERS_AFTER=[]\n"
      assert output =~ "PLUG_PAGE=nil\n"
      assert output =~ "ASSET_STATUS=404\n"
      assert output =~ "PAGE_HAS_TOOLBAR=false\n"
      assert output =~ "ASSERTIONS=refused\n"
      assert output =~ "HANDLERS_END=[]\n"

      warnings =
        output |> String.split("\n") |> Enum.filter(&(&1 =~ "Sightline is a development tool"))

      assert [warning] = warnings
      assert warning =~ "[warning]"
      assert warning =~ "does nothing in :prod"
    end
  end

  defp await_line(port, regex, seen, timeout) do
    receive do
      {^port, {:data, {:eol, line}}} ->
        case Regex.run(regex, line) do
          [_, value] -> {String.to_integer(value), [line | seen]}
          nil -> await_line(port, regex, [line | seen], timeout)
        end

      {^port, {:data, {:noeol, _}}} ->
        await_line(port, regex, seen, timeout)

      {^port, {:exit_status, status}} ->
        flunk("the app exited (#{status}):\n" <> (seen |> Enum.reverse() |> Enum.join("\n")))
    after
      timeout -> flunk("the app did not start:\n" <> (seen |> Enum.reverse() |> Enum.join("\n")))
    end
  end

  defp drain(port, acc) do
    receive do
      {^port, {:data, {:eol, line}}} -> drain(port, [line | acc])
      {^port, {:data, {:noeol, line}}} -> drain(port, [line | acc])
    after
      500 -> Enum.reverse(acc)
    end
  end
end
