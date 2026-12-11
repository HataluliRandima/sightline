defmodule Fixture.DB do
  @moduledoc false
  # Picks the fixture app's database adapter from SIGHTLINE_DB (FR5: the
  # suite runs on SQLite, Postgres and MySQL). The adapter is chosen at
  # compile time because `use Ecto.Repo` needs it then; the repos define
  # `__mix_recompile__?/0` so changing SIGHTLINE_DB recompiles them.

  def kind do
    case System.get_env("SIGHTLINE_DB", "sqlite") do
      "sqlite" -> :sqlite
      "postgres" -> :postgres
      "mysql" -> :mysql
      other -> raise ArgumentError, "unknown SIGHTLINE_DB #{inspect(other)}"
    end
  end

  def adapter do
    case kind() do
      :sqlite -> Ecto.Adapters.SQLite3
      :postgres -> Ecto.Adapters.Postgres
      :mysql -> Ecto.Adapters.MyXQL
    end
  end

  def repo_config(stacktrace?) do
    base = [
      pool: Ecto.Adapters.SQL.Sandbox,
      pool_size: 10,
      stacktrace: stacktrace?,
      log: false,
      # Tests share one sandbox connection between many processes (the soak
      # test drives four LiveViews and controller requests at once). On a
      # slow machine, DBConnection's defaults (50 ms target, 1 s interval)
      # drop queued checkouts and crash the caller; in tests, wait instead.
      queue_target: 1_000,
      queue_interval: 5_000
    ]

    Keyword.merge(base, connection_config(kind()))
  end

  defp connection_config(:sqlite) do
    dir = Path.expand("../../tmp", __DIR__)
    File.mkdir_p!(dir)
    # few connections and a busy timeout: concurrent connects otherwise race
    # on SQLite's journal-mode pragma ("database is locked")
    # one file per build root, so concurrent runs (scripts/matrix.sh) never
    # share or delete each other's database
    file = "fixture_#{:erlang.phash2(Mix.Project.build_path())}.db"
    [database: Path.join(dir, file), pool_size: 4, busy_timeout: 5_000]
  end

  defp connection_config(:postgres) do
    [
      hostname: System.get_env("SIGHTLINE_DB_HOST", "localhost"),
      port: String.to_integer(System.get_env("SIGHTLINE_PG_PORT", "5432")),
      username: "postgres",
      password: "postgres",
      database: "sightline_test"
    ]
  end

  defp connection_config(:mysql) do
    [
      hostname: System.get_env("SIGHTLINE_DB_HOST", "localhost"),
      port: String.to_integer(System.get_env("SIGHTLINE_MYSQL_PORT", "3306")),
      username: "root",
      password: "mysql",
      database: "sightline_test"
    ]
  end
end
