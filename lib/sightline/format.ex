defmodule Sightline.Format do
  @moduledoc false
  # Text for the terminal warnings (FR25) and the assertion failure messages
  # (FR23), so both name units, call sites and fixes the same way.

  alias Sightline.{Finding, Hint, Unit}

  @doc ~S|The unit of work, such as `MyAppWeb.PostLive handle_event "save"`.|
  def unit(%Unit{} = unit), do: unit(Map.from_struct(unit))

  def unit(%{kind: :request} = u) do
    [u[:method], u[:path]] |> Enum.reject(&is_nil/1) |> Enum.join(" ") |> fallback("HTTP request")
  end

  def unit(%{kind: kind} = u) when kind in [:lc_update, :lc_handle_event] do
    callback = if kind == :lc_update, do: "update", else: "handle_event"
    component = mod(u[:component]) || "LiveComponent"
    in_view = if u[:view], do: " in #{mod(u[:view])}", else: ""
    "#{component} #{callback}#{event(u)}#{in_view}"
  end

  def unit(%{kind: kind} = u) when kind in [:mount, :handle_params, :handle_event, :render] do
    dead = if u[:connected?] == false, do: " (disconnected)", else: ""
    "#{mod(u[:view]) || "LiveView"} #{kind}#{event(u)}#{dead}"
  end

  def unit(%{kind: :other} = u), do: "#{mod(u[:view]) || "LiveView"} outside callbacks"
  def unit(%{kind: :background, pid: pid}), do: "background process #{inspect(pid)}"
  def unit(%{kind: :test, pid: pid}), do: "the test process #{inspect(pid)} and its children"
  def unit(%{kind: :none, pid: pid}), do: "process #{inspect(pid)} outside callbacks"
  def unit(_), do: "unknown unit of work"

  defp event(%{event: event}) when is_binary(event), do: " #{inspect(event)}"
  defp event(_), do: ""

  defp fallback("", default), do: default
  defp fallback(text, _default), do: text

  defp mod(nil), do: nil
  defp mod(module) when is_atom(module), do: inspect(module)
  defp mod(other), do: inspect(other)

  @doc """
  A call site as `path:line (function)`, or why there is none (FR8).
  """
  def call_site(nil, :disabled, repo),
    do: "an unknown call site (set stacktrace: true on #{mod(repo) || "the repo"} to see it)"

  def call_site(nil, :not_recorded, _repo),
    do: "an unknown call site (Ecto records no stack trace for raw SQL)"

  def call_site(nil, _status, _repo), do: "an unknown call site (no app frame on the stack)"

  def call_site(%{module: m, function: f, arity: a} = site, _status, _repo) do
    mfa = Exception.format_mfa(m, f, a)

    case site do
      %{file: file, line: line} when is_binary(file) and is_integer(line) ->
        "#{file}:#{line} (#{mfa})"

      _ ->
        mfa
    end
  end

  def call_site(%Sightline.Query{} = q), do: call_site(q.call_site, q.call_site_status, q.repo)

  @doc "One line per finding (FR25)."
  def finding(%Finding{type: :n_plus_one} = f, unit) do
    "N+1 query: #{f.count} queries on #{table(f)} from " <>
      call_site(f.call_site, f.call_site_status, f.repo) <>
      " in #{unit(unit)}. Fix: #{Hint.text(f.hint)}"
  end

  def finding(%Finding{type: :duplicate} = f, unit) do
    sites =
      f.call_sites
      |> Enum.map(&call_site(&1, f.call_site_status, f.repo))
      |> Enum.uniq()
      |> Enum.join(" and ")

    "Duplicate query: the same query on #{table(f)} ran #{f.count} times from #{sites} " <>
      "in #{unit(unit)}"
  end

  defp table(%Finding{source: source}) when is_binary(source), do: inspect(source)
  defp table(_), do: "an unknown table"

  @doc "SQL on one line, cut to `max` characters."
  def sql(sql, max \\ 200) do
    sql = sql |> String.replace(~r/\s+/, " ") |> String.trim()
    if String.length(sql) > max, do: String.slice(sql, 0, max) <> "...", else: sql
  end
end
