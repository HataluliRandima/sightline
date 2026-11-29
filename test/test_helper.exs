# Boots the fixture Phoenix + LiveView + Ecto app (test/support/fixture) on
# the database chosen by SIGHTLINE_DB (default: SQLite).

Application.put_env(:sightline, Fixture.Repo, Fixture.DB.repo_config(true))
Application.put_env(:sightline, Fixture.RepoNoStack, Fixture.DB.repo_config(false))

Application.put_env(:sightline, Fixture.Endpoint,
  url: [host: "localhost"],
  secret_key_base: String.duplicate("sightline-fixture-secret", 4),
  live_view: [signing_salt: "sightline-fixture-lv"],
  render_errors: [formats: [html: Fixture.ErrorHTML], layout: false],
  pubsub_server: Fixture.PubSub,
  server: false
)

Logger.configure(level: :warning)
# FR25 warnings are tested on their own; elsewhere they would only be noise
Application.put_env(:sightline, :log_findings, false)
Fixture.Seeds.setup!()

{:ok, _} =
  Supervisor.start_link(
    [
      Fixture.Repo,
      Fixture.RepoNoStack,
      {Phoenix.PubSub, name: Fixture.PubSub},
      Fixture.Endpoint
    ],
    strategy: :one_for_one,
    name: Fixture.Supervisor
  )

Fixture.Seeds.seed!()
Ecto.Adapters.SQL.Sandbox.mode(Fixture.Repo, :manual)
Ecto.Adapters.SQL.Sandbox.mode(Fixture.RepoNoStack, :manual)

ExUnit.start(exclude: [:soak, :browser, :quickstart, :bench])
