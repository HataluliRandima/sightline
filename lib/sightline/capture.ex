defmodule Sightline.Capture do
  @moduledoc false
  # Attaches and detaches Sightline's telemetry handlers. Every handler id is
  # a tuple starting with Sightline, so detach/0 finds them all.

  alias Sightline.{Collector, Config}
  alias Sightline.Capture.Handlers

  @spans_id {Sightline, :spans}
  @repo_init_id {Sightline, :repo_init}

  def attach(opts) do
    if Sightline.Setup.attach_allowed?() do
      do_attach(opts)
    else
      # FR2: never in prod, even when asked
      {:error, :not_in_this_environment}
    end
  end

  defp do_attach(opts) do
    config = Config.build(opts)
    detach()
    otp_apps = Enum.uniq(config.otp_apps || Enum.flat_map(config.repos, &app_of/1))
    # kept for a collector that restarts; attach/1 is rare, so the global GC
    # a persistent_term update triggers is acceptable
    :persistent_term.put({Sightline, :attach_config}, {config, otp_apps})
    :ok = Collector.configure(config, otp_apps)

    handler_config = %{
      max_in_flight: config.max_in_flight,
      max_sql_bytes: config.max_sql_bytes,
      derive_otp_apps?: config.otp_apps == nil
    }

    :ok =
      :telemetry.attach_many(
        @spans_id,
        Handlers.span_events(),
        &Handlers.handle_span/4,
        handler_config
      )

    :ok =
      :telemetry.attach(
        @repo_init_id,
        [:ecto, :repo, :init],
        &Handlers.handle_repo_init/4,
        handler_config
      )

    for repo <- config.repos, do: attach_repo_prefix(repo_prefix(repo), handler_config)
    :ok
  end

  def detach do
    for %{id: id} <- :telemetry.list_handlers([]), sightline_id?(id), do: :telemetry.detach(id)
    _ = :persistent_term.erase({Sightline, :attach_config})
    :ok
  end

  # attach/1 writes the configuration before attaching and detach/0 erases
  # it, so its presence says whether Sightline is attached. Sightline.Plug
  # asks on every request: this is a lookup, where listing :telemetry's
  # handlers cost about 20 µs (NFR1, test/sightline/overhead_test.exs).
  def attached? do
    :persistent_term.get({Sightline, :attach_config}, nil) != nil
  end

  @doc false
  def attach_repo_prefix(prefix, handler_config) do
    case :telemetry.attach(
           {Sightline, :query, prefix},
           prefix ++ [:query],
           &Handlers.handle_query/4,
           handler_config
         ) do
      :ok -> :ok
      {:error, :already_exists} -> :ok
    end
  end

  @doc false
  # A repo started after attach/1: when otp_apps was not configured, its
  # application joins the app's own modules for call sites (FR8).
  def repo_started(repo) when is_atom(repo) do
    case Enum.find(:telemetry.list_handlers([]), &(&1.id == @spans_id)) do
      %{config: %{derive_otp_apps?: true}} -> Collector.add_otp_apps(app_of(repo))
      _ -> :ok
    end
  end

  def repo_started(_repo), do: :ok

  @doc false
  def repo_prefix(repo) do
    case repo.config()[:telemetry_prefix] do
      prefix when is_list(prefix) -> prefix
      _ -> repo |> Module.split() |> Enum.map(&(&1 |> Macro.underscore() |> String.to_atom()))
    end
  end

  defp app_of(module) do
    case :application.get_application(module) do
      {:ok, app} -> [app]
      :undefined -> []
    end
  end

  defp sightline_id?(id) when is_tuple(id) and tuple_size(id) >= 2, do: elem(id, 0) == Sightline
  defp sightline_id?(_), do: false
end
