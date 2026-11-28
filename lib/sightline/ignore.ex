defmodule Sightline.Ignore do
  @moduledoc false
  # FR26: findings the developer has accepted. An ignored finding is left
  # out of the toolbar's badge and the terminal warnings, and stays visible,
  # marked, in the detail view. See Sightline.Config's `:ignore`.
  #
  # Rules:
  #
  #   call_site: Module                  any call site in the module
  #   call_site: {Module, :function}     a function, any arity; an anonymous
  #                                      function counts as the function it
  #                                      is written in
  #   call_site: "path/to/file.ex:42"    a file and line
  #   call_site: "path/to/file.ex"       a whole file
  #   table: "audit_logs"
  #   live_view: MyAppWeb.SomeLive       findings in that LiveView's units
  #
  # A finding with several call sites (a duplicate) is ignored when any of
  # them matches.

  alias Sightline.Finding

  @type rule ::
          {:call_site, module() | {module(), atom()} | String.t()}
          | {:table, String.t()}
          | {:live_view, module()}
  @type rules :: [rule()]

  @doc "Raises ArgumentError on a rule it does not know."
  def validate!(rules) when is_list(rules) do
    Enum.each(rules, fn rule ->
      unless valid?(rule) do
        raise ArgumentError,
              "unknown :ignore rule #{inspect(rule)}; expected call_site: Module, " <>
                ~s|call_site: {Module, :function}, call_site: "file.ex:line", | <>
                ~s|table: "name" or live_view: Module|
      end
    end)

    rules
  end

  def validate!(other), do: raise(ArgumentError, ":ignore must be a list, got: #{inspect(other)}")

  defp valid?({:call_site, module}) when is_atom(module) and module != nil, do: true
  defp valid?({:call_site, {module, fun}}) when is_atom(module) and is_atom(fun), do: true
  defp valid?({:call_site, path}) when is_binary(path) and path != "", do: true
  defp valid?({:table, table}) when is_binary(table), do: true
  defp valid?({:live_view, module}) when is_atom(module) and module != nil, do: true
  defp valid?(_), do: false

  @doc "Whether `finding`, found in `unit`, matches one of `rules`."
  def ignored?(_finding, _unit, []), do: false

  def ignored?(%Finding{} = finding, unit, rules) do
    Enum.any?(rules, &rule_matches?(&1, finding, unit))
  end

  @doc "Marks each finding's `ignored` field."
  def mark(findings, _unit, []), do: findings

  def mark(findings, unit, rules) do
    Enum.map(findings, &%{&1 | ignored: ignored?(&1, unit, rules)})
  end

  defp rule_matches?({:table, table}, %Finding{source: source}, _unit), do: source == table

  defp rule_matches?({:live_view, view}, _finding, unit), do: Map.get(unit, :view) == view

  defp rule_matches?({:call_site, target}, %Finding{} = finding, _unit) do
    sites = Enum.reject([finding.call_site | finding.call_sites], &is_nil/1)
    Enum.any?(sites, &site_matches?(target, &1))
  end

  defp site_matches?(module, %{module: m}) when is_atom(module), do: module == m

  defp site_matches?({module, fun}, %{module: m, function: f}),
    do: module == m and (fun == f or enclosing(f) == Atom.to_string(fun))

  defp site_matches?(path, %{file: file} = site) when is_binary(path) and is_binary(file) do
    case Regex.run(~r/\A(.+):(\d+)\z/, path) do
      [_, file_part, line] ->
        same_file?(file_part, file) and Integer.to_string(site[:line] || -1) == line

      nil ->
        same_file?(path, file)
    end
  end

  defp site_matches?(_target, _site), do: false

  defp same_file?(a, b), do: a == b or Path.expand(a) == Path.expand(b)

  # "-handle_event/3-fun-0-" is written in handle_event
  defp enclosing(fun) when is_atom(fun) do
    case Regex.run(~r/\A-(.+)\/\d+-/, Atom.to_string(fun)) do
      [_, name] -> name
      nil -> nil
    end
  end
end
