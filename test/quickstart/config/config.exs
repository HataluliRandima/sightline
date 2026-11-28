import Config

config :quickstart, Quickstart.Repo,
  database: System.get_env("QUICKSTART_DB", "quickstart.db"),
  pool_size: 4,
  stacktrace: true

config :quickstart, ecto_repos: [Quickstart.Repo]

config :quickstart, QuickstartWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  http: [ip: {127, 0, 0, 1}, port: 0],
  server: true,
  check_origin: false,
  secret_key_base: String.duplicate("quickstart-secret-", 4),
  live_view: [signing_salt: "quickstart-lv"],
  render_errors: [formats: [html: QuickstartWeb.ErrorHTML], layout: false],
  pubsub_server: Quickstart.PubSub,
  # as in a generated app: the code reloader, and so the plug, in dev only
  code_reloader: config_env() == :dev

config :phoenix, :json_library, Jason
config :logger, :default_formatter, format: "[$level] $message\n"
