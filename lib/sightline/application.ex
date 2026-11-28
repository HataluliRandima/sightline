defmodule Sightline.Application do
  @moduledoc false
  use Application

  # The collector, the tables it shares with the handlers, and the test
  # recorder start in every environment; they attach nothing themselves.
  # Sightline.Setup then decides by environment (FR1, FR2): attach in dev,
  # nothing in test (assertions attach their own), a warning elsewhere.
  @impl true
  def start(_type, _args) do
    children = [
      Sightline.Capture.Tables,
      Sightline.Collector,
      # attaches handlers only while a test assertion runs (FR2, FR23)
      Sightline.Recorder
    ]

    # rest_for_one: the collector and the recorder use the tables
    # FR3: Sightline restarts its own processes rather than give up. With
    # the default intensity (3 restarts in 5 s) a burst of failures would
    # stop the :sightline application; when an app runs it as a permanent
    # application, that would stop the app too.
    opts = [
      strategy: :rest_for_one,
      name: Sightline.Supervisor,
      max_restarts: 100,
      max_seconds: 10
    ]

    with {:ok, pid} <- Supervisor.start_link(children, opts) do
      Sightline.Setup.run()
      {:ok, pid}
    end
  end
end
