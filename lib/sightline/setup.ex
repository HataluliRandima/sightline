defmodule Sightline.Setup do
  @moduledoc false
  # FR1, FR2: what Sightline does when it starts, by environment.
  #
  # The environment is the app's Mix environment, read at run time: under
  # `mix phx.server`, `iex -S mix` or `mix test`, Mix is running and
  # Mix.env() is the app's. A release does not include Mix, and counts as
  # :prod. (Read at compile time, Mix.env() would not do: Mix compiles every
  # dependency with Mix.env() set to :prod, whatever the app's environment.)
  #
  #   :dev   attach the capture handlers on start (unless `enabled: false`),
  #          so adding the dependency and the plug is the whole setup (FR1)
  #   :test  attach nothing; the assertions attach their own handlers while
  #          they run (FR2, Sightline.Assertions)
  #   other  attach nothing, inject nothing, refuse attach/1, and log one
  #          warning (FR2)

  require Logger

  @doc "The app's environment: its Mix environment, or `:prod` without Mix."
  def env do
    if Code.ensure_loaded?(Mix) and function_exported?(Mix, :env, 0) and
         Process.whereis(Mix.State) != nil do
      Mix.env()
    else
      :prod
    end
  end

  @doc "What to do on start in `env` with `config`: `:attach`, `:idle` or `:refuse`."
  def decide(env, config) do
    case env do
      :dev -> if config.enabled, do: :attach, else: :idle
      :test -> :idle
      _ -> :refuse
    end
  end

  @doc "Called when the application starts."
  def run(env \\ env()) do
    config = Sightline.Config.build()

    case decide(env, config) do
      :attach ->
        :ok = Sightline.Capture.attach([])

      :idle ->
        :ok

      :refuse ->
        Logger.warning(
          "Sightline is a development tool and does nothing in #{inspect(env)}: " <>
            "no telemetry handler is attached and no toolbar is shown. " <>
            ~s|Add it with only: [:dev, :test] to keep it out of this environment.|
        )

        :ok
    end
  rescue
    error ->
      # starting Sightline must never stop the app from starting (FR3)
      Logger.error("Sightline could not start its capture: " <> Exception.message(error))
      :ok
  end

  @doc "Whether attach/1 may attach in `env` (FR2)."
  def attach_allowed?(env \\ env()), do: env in [:dev, :test]
end
