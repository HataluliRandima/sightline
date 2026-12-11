defmodule Sightline.MixProject do
  use Mix.Project

  @version "0.1.0-dev"
  @source_url "https://github.com/HataluliRandima/sightline"

  def project do
    [
      app: :sightline,
      version: @version,
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      # test/quickstart is an app of its own (FR1); test/tmp holds generated files
      test_ignore_filters: [
        &String.starts_with?(&1, "test/support"),
        &String.starts_with?(&1, "test/quickstart"),
        &String.starts_with?(&1, "test/tmp")
      ],
      deps: deps(),
      # scripts/matrix.sh keeps one lock file per pinned version combination
      lockfile: System.get_env("SIGHTLINE_LOCKFILE", "mix.lock"),
      description:
        "Dev-only Phoenix toolbar that shows the Ecto queries behind every LiveView event, " <>
          "flags N+1 queries with the line to fix, and ships ExUnit query assertions.",
      package: package(),
      docs: docs(),
      source_url: @source_url,
      homepage_url: @source_url
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {Sightline.Application, []}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # NFR4/NFR6: Phoenix, LiveView, Ecto SQL and :telemetry are the only runtime
  # dependencies. The SIGHTLINE_* environment variables pin versions for the
  # CI matrix; with none set, the newest compatible versions are used.
  defp deps do
    [
      {:telemetry, "~> 1.0"},
      {:phoenix, phoenix_requirement()},
      {:phoenix_live_view, live_view_requirement()},
      {:ecto_sql, ecto_sql_requirement()},

      # fixture app (test only): database adapters and the HTML parser that
      # Phoenix.LiveViewTest needs (floki up to LiveView 1.0, lazy_html from 1.1)
      {:ecto_sqlite3, ">= 0.0.0", only: :test},
      {:postgrex, ">= 0.0.0", only: :test},
      {:myxql, ">= 0.0.0", only: :test},
      {:floki, ">= 0.30.0", only: :test},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:jason, "~> 1.0", only: :test},
      # a real HTTP server for the browser tests (test/browser)
      {:bandit, "~> 1.0", only: :test},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false}
    ]
  end

  # LiveView 0.20.2 is the first release with LiveComponent update and render
  # telemetry (DESIGN.md section 1).
  defp live_view_requirement do
    case pin("SIGHTLINE_LV") do
      nil -> "~> 0.20.2 or ~> 1.0"
      "0.20" -> "~> 0.20.2"
      minor -> "~> #{minor}.0"
    end
  end

  defp phoenix_requirement do
    case pin("SIGHTLINE_LV") do
      "0.20" -> "~> 1.7.0"
      _ -> "~> 1.7"
    end
  end

  defp ecto_sql_requirement do
    case pin("SIGHTLINE_ECTO_SQL") do
      nil -> "~> 3.10"
      minor -> "~> #{minor}.0"
    end
  end

  # A CI matrix cell without a value sets the variable to "", which means
  # "not pinned", not "~> .0".
  defp pin(name) do
    case String.trim(System.get_env(name, "")) do
      "" -> nil
      value -> value
    end
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      # priv holds the toolbar's script (NFR6: no build step for users)
      files: ~w(lib priv mix.exs README.md LICENSE CHANGELOG.md .formatter.exs)
    ]
  end

  # NFR8: a quick start, a page per finding type, a known-limitations page
  defp docs do
    [
      main: "readme",
      source_ref: "v#{@version}",
      # the README's demo GIF
      assets: %{"docs/images" => "docs/images"},
      extras: [
        "README.md",
        "guides/quick-start.md",
        "guides/n-plus-one.md",
        "guides/duplicate-queries.md",
        "guides/test-assertions.md",
        "guides/configuration.md",
        "guides/known-limitations.md",
        "CHANGELOG.md",
        "DESIGN.md",
        "SPEC.md"
      ],
      groups_for_extras: [
        Guides: [
          "guides/quick-start.md",
          "guides/test-assertions.md",
          "guides/configuration.md",
          "guides/known-limitations.md"
        ],
        Findings: ["guides/n-plus-one.md", "guides/duplicate-queries.md"],
        Project: ["CHANGELOG.md", "DESIGN.md", "SPEC.md"]
      ],
      groups_for_modules: [
        Setup: [Sightline, Sightline.Plug, Sightline.Config],
        Tests: [Sightline.Assertions],
        Data: [Sightline.Unit, Sightline.Query, Sightline.Finding]
      ]
    ]
  end
end
