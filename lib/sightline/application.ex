defmodule Sightline.Application do
  @moduledoc false
  use Application

  # Only the collector and the tables it shares with the handlers start here.
  # No telemetry handler is attached until Sightline.attach/1 is called;
  # attaching automatically in dev only (FR2) is build-order step 5.
  @impl true
  def start(_type, _args) do
    children = [
      Sightline.Capture.Tables,
      Sightline.Collector,
      # attaches handlers only while a test assertion runs (FR2, FR23)
      Sightline.Recorder
    ]

    # rest_for_one: the collector and the recorder use the tables
    Supervisor.start_link(children, strategy: :rest_for_one, name: Sightline.Supervisor)
  end
end
