defmodule Sightline.BrowserTest do
  # The toolbar in a real browser (FR17-FR20, FR22, NFR7): the fixture app
  # runs on a real HTTP server (Bandit) with Phoenix's and LiveView's own
  # JavaScript, and test/browser/toolbar.mjs drives Chromium with Playwright,
  # one check per test.
  #
  # Excluded from the default run; it needs Node and the test/browser
  # packages:
  #
  #     npm ci --prefix test/browser
  #     npx --prefix test/browser playwright install chromium
  #     mix test --only browser
  #
  # SIGHTLINE_CHROME can point to an installed Chromium instead.
  use Sightline.CaptureCase

  @moduletag :browser
  @moduletag timeout: 120_000

  @dir Path.expand("../browser", __DIR__)

  setup_all do
    unless File.dir?(Path.join(@dir, "node_modules/playwright")) do
      raise "browser tests need their packages: npm ci --prefix test/browser"
    end

    config =
      Application.get_env(:sightline, Fixture.Endpoint)
      |> Keyword.merge(
        adapter: Bandit.PhoenixAdapter,
        http: [ip: {127, 0, 0, 1}, port: 0],
        server: true,
        check_origin: false
      )

    Application.put_env(:sightline, Fixture.BrowserEndpoint, config)
    start_supervised!(Fixture.BrowserEndpoint)
    {:ok, {_ip, port}} = Fixture.BrowserEndpoint.server_info(:http)

    expect = %{
      file: "test/support/fixture/web.ex",
      abs_file: Path.expand("test/support/fixture/web.ex"),
      p2_line: Expectations.line("P2")
    }

    %{url: "http://127.0.0.1:#{port}", expect: Jason.encode!(expect)}
  end

  defp run_check(check, context) do
    {output, status} =
      System.cmd("node", [Path.join(@dir, "toolbar.mjs"), check],
        cd: @dir,
        env: [{"SIGHTLINE_URL", context.url}, {"SIGHTLINE_EXPECT", context.expect}],
        stderr_to_stdout: true
      )

    assert status == 0, "browser check #{check} failed:\n" <> output
    output
  end

  test "FR17: a collapsed bar with the page's query count, DB time and warnings", context do
    run_check("bar", context)
  end

  test "FR18: a new LiveView event appears in the timeline within 1 second", context do
    output = run_check("timeline", context)

    IO.puts(
      "    FR18 timeline: " <> (Regex.run(~r/appeared after \d+ ms/, output) |> List.first())
    )
  end

  test "FR19: the detail view collapses an N+1 into one row with its count", context do
    run_check("detail", context)
  end

  test "FR20: with PLUG_EDITOR, call sites are editor links", context do
    System.put_env("PLUG_EDITOR", "vscode://file/__FILE__:__LINE__")

    try do
      run_check("editor_link", context)
    after
      System.delete_env("PLUG_EDITOR")
    end
  end

  test "FR20: without PLUG_EDITOR, the file and line can be copied", context do
    System.delete_env("PLUG_EDITOR")
    run_check("copy_site", context)
  end

  test "FR22: the app's CSS does not change the toolbar", context do
    run_check("app_css_isolated", context)
  end

  test "FR22: the toolbar's CSS does not change the app", context do
    run_check("toolbar_css_isolated", context)
  end

  test "FR22: a toolbar JavaScript error does not affect the app's LiveSocket", context do
    run_check("js_errors_isolated", context)
  end

  test "FR22: the toolbar works under a nonce-based Content Security Policy", context do
    run_check("csp", context)
  end

  test "NFR7: the toolbar works from the keyboard", context do
    run_check("keyboard", context)
  end

  test "NFR7: readable in light and dark themes", context do
    run_check("themes", context)
  end
end
