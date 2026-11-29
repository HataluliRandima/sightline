defmodule Sightline.CallSite do
  @moduledoc false
  # FR8: picks the first stack frame in the app's own modules from the
  # stacktrace Ecto publishes with `stacktrace: true`. Runs in the collector,
  # never in a host process (NFR3).
  #
  # A frame is the app's when its module belongs to one of the configured OTP
  # applications and is neither the repo itself (the repo module lives in the
  # app but is not a call site), a Sightline module, nor under a configured
  # skip prefix.

  @type ctx :: %{
          otp_apps: MapSet.t(atom()),
          skip: [String.t()],
          skip_exact: MapSet.t(module()),
          verdicts: %{module() => boolean()}
        }

  @spec new_ctx([atom()], [module()]) :: ctx()
  def new_ctx(otp_apps, skip_modules) do
    %{
      otp_apps: MapSet.new(otp_apps),
      skip: ["Elixir.Sightline." | Enum.map(skip_modules, &(Atom.to_string(&1) <> "."))],
      skip_exact: MapSet.new(skip_modules),
      verdicts: %{}
    }
  end

  @doc """
  Returns `{call_site | nil, status, ctx}`; `ctx` carries a module -> app
  cache across calls.
  """
  def resolve(nil, _initial_call, _repo, ctx), do: {nil, :disabled, ctx}

  def resolve(stacktrace, initial_call, repo, ctx) when is_list(stacktrace) do
    case find_app_frame(stacktrace, repo, ctx) do
      {{mod, fun, arity, info}, ctx} ->
        {%{module: mod, function: fun, arity: arity, file: file(info), line: info[:line]}, :ok,
         ctx}

      {nil, ctx} ->
        from_initial_call(initial_call, repo, ctx)
    end
  end

  defp from_initial_call({mod, fun, arity}, repo, ctx) when is_atom(mod) do
    {app?, ctx} = app_module?(mod, repo, ctx)

    if app? do
      {%{module: mod, function: fun, arity: arity, file: nil, line: nil}, :initial_call, ctx}
    else
      {nil, :no_app_frame, ctx}
    end
  end

  defp from_initial_call(_other, _repo, ctx), do: {nil, :no_app_frame, ctx}

  defp find_app_frame([], _repo, ctx), do: {nil, ctx}

  defp find_app_frame([{mod, _fun, arity, info} = frame | rest], repo, ctx)
       when is_atom(mod) and is_integer(arity) and is_list(info) do
    case app_module?(mod, repo, ctx) do
      {true, ctx} -> {frame, ctx}
      {false, ctx} -> find_app_frame(rest, repo, ctx)
    end
  end

  # frames with arguments instead of an arity, or anything unexpected
  defp find_app_frame([{mod, fun, args, info} | rest], repo, ctx) when is_list(args) do
    find_app_frame([{mod, fun, length(args), info} | rest], repo, ctx)
  end

  defp find_app_frame([_ | rest], repo, ctx), do: find_app_frame(rest, repo, ctx)

  defp app_module?(repo, repo, ctx), do: {false, ctx}

  # The answer for a module never changes while the configuration does not:
  # it is worked out once per module and cached. Every frame of every query
  # asks, so this keeps the skip prefixes and the application lookup off the
  # per-query path (NFR1, NFR3).
  defp app_module?(mod, _repo, %{verdicts: verdicts} = ctx) do
    case verdicts do
      %{^mod => verdict} ->
        {verdict, ctx}

      _ ->
        verdict = not skipped?(mod, ctx) and MapSet.member?(ctx.otp_apps, app_of(mod))
        {verdict, %{ctx | verdicts: Map.put(verdicts, mod, verdict)}}
    end
  end

  defp skipped?(mod, ctx) do
    MapSet.member?(ctx.skip_exact, mod) or
      (
        name = Atom.to_string(mod)
        Enum.any?(ctx.skip, &String.starts_with?(name, &1))
      )
  end

  defp app_of(mod) do
    case :application.get_application(mod) do
      {:ok, app} -> app
      :undefined -> nil
    end
  end

  defp file(info) do
    case info[:file] do
      nil -> nil
      file -> List.to_string(file)
    end
  end
end
