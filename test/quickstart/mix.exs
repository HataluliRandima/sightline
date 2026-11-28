# The quick-start app (FR1, FR2). test/sightline/quickstart_test.exs copies
# this directory, puts in the dependency and the plug lines from README.md,
# and boots it in dev and in prod. It shares Sightline's deps and lock file,
# so it needs no network.
defmodule Quickstart.MixProject do
  use Mix.Project

  def project do
    [
      app: :quickstart,
      version: "0.1.0",
      elixir: "~> 1.15",
      deps: deps(),
      deps_path: System.fetch_env!("QUICKSTART_DEPS"),
      lockfile: System.fetch_env!("QUICKSTART_LOCK")
    ]
  end

  def application, do: [mod: {Quickstart.Application, []}, extra_applications: [:logger]]

  defp deps do
    [
      {:phoenix, ">= 1.7.0"},
      {:phoenix_live_view, ">= 0.20.2"},
      {:ecto_sql, ">= 3.10.0"},
      {:ecto_sqlite3, ">= 0.0.0"},
      {:bandit, ">= 1.0.0"},
      {:jason, ">= 1.0.0"},
      # from README.md
      __SIGHTLINE_DEP__
    ]
  end
end
