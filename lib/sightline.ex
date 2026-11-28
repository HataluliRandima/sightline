defmodule Sightline do
  @moduledoc """
  Dev-only Phoenix toolbar that shows the Ecto queries behind every LiveView
  event and flags N+1 queries with the line to fix.

  This version contains the capture engine (FR5–FR9), the analysis
  (FR11–FR13), terminal warnings (FR25), the test assertions (FR23, see
  `Sightline.Assertions`) and the toolbar (FR17–FR20, FR22, see
  `Sightline.Plug`). Every Ecto query is recorded and attached to the
  unit of work that caused it, and each unit lists its N+1 and duplicate
  queries, with a suggested fix for each N+1. Each finding is also logged as
  one warning line. See `Sightline.Unit`, `Sightline.Query` and
  `Sightline.Finding` for what is recorded, and `Sightline.Config` for the
  options.

      Sightline.attach(repos: [MyApp.Repo])
      # ... use the app ...
      for unit <- Sightline.units(), finding <- unit.findings do
        {unit.view, unit.event, finding.type, finding.count, finding.call_site,
         Sightline.Finding.hint_text(finding)}
      end

  Turn on `stacktrace: true` in the repo's config to get call sites (FR8).
  """

  alias Sightline.{Capture, Collector}

  @doc """
  Attaches the telemetry handlers. See `Sightline.Config` for `opts`.
  Calling it again replaces the previous attachment and configuration.

  In dev, Sightline attaches on its own when it starts; call this to attach
  with other options. Outside dev and test it attaches nothing and returns
  `{:error, :not_in_this_environment}` (FR2).
  """
  @spec attach(keyword()) :: :ok | {:error, :not_in_this_environment}
  defdelegate attach(opts \\ []), to: Capture

  @doc "Detaches every Sightline telemetry handler."
  @spec detach() :: :ok
  defdelegate detach(), to: Capture

  @doc "Whether the handlers are attached."
  @spec attached?() :: boolean()
  defdelegate attached?(), to: Capture

  @doc """
  The kept units of work, newest first, each with its queries in order and
  its findings.
  """
  @spec units() :: [Sightline.Unit.t()]
  defdelegate units(), to: Collector

  @doc "One unit of work by id, or `nil` once it has been dropped."
  @spec unit(term()) :: Sightline.Unit.t() | nil
  defdelegate unit(id), to: Collector

  @doc """
  Counters: kept units, dropped units and queries (FR9), shed messages
  (NFR2), handler failures (FR3).
  """
  @spec stats() :: map()
  defdelegate stats(), to: Collector

  @doc """
  Forgets every captured unit and resets the drop and shed counters. The
  handler failure count is kept: it describes Sightline's health, not the
  captured data.
  """
  @spec reset() :: :ok
  defdelegate reset(), to: Collector
end
