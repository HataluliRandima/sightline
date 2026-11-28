defmodule Sightline.Toolbar.JSON do
  @moduledoc false
  # What the toolbar receives: a small summary per unit of work for the bar
  # and the timeline (FR17, FR18), and the full detail of one unit on
  # demand (FR19, FR20). Plain maps, encoded with Phoenix's JSON library.

  alias Sightline.{Analysis, Finding, Format, Hint, Query, Unit}

  ## Unit ids

  @doc "A unit id as a string for URLs and the DOM."
  def id(id) when is_integer(id), do: "u#{id}"
  def id({:other, n}) when is_integer(n), do: "o#{n}"
  def id({:background, n}) when is_integer(n), do: "b#{n}"
  def id(_), do: nil

  @doc "The unit id a string from `id/1` stands for."
  def parse_id("u" <> n), do: integer(n)
  def parse_id("o" <> n), do: with({:ok, i} <- integer(n), do: {:ok, {:other, i}})
  def parse_id("b" <> n), do: with({:ok, i} <- integer(n), do: {:ok, {:background, i}})
  def parse_id(_), do: :error

  defp integer(text) do
    case Integer.parse(text) do
      {n, ""} -> {:ok, n}
      _ -> :error
    end
  end

  ## Summary (FR17, FR18)

  def summary(%Unit{} = unit) do
    # FR26: ignored findings are not counted in the badge
    shown = Enum.reject(unit.findings, & &1.ignored)
    n_plus_one = Enum.count(shown, &(&1.type == :n_plus_one))
    duplicates = Enum.count(shown, &(&1.type == :duplicate))

    %{
      id: id(unit.id),
      parent: id(unit.parent_id),
      kind: unit.kind,
      label: Format.unit(unit),
      module: module(unit.component || unit.view || unit.plug),
      event: unit.event,
      status: unit.status,
      connected: unit.connected?,
      query_count: unit.query_count,
      dropped_queries: unit.dropped_queries,
      db_time_us: unit.db_time_us,
      duration_us: unit.duration_us,
      started_at: unit.started_at,
      n_plus_one: n_plus_one,
      duplicates: duplicates,
      warnings: n_plus_one + duplicates,
      ignored: length(unit.findings) - length(shown)
    }
  end

  ## Detail (FR19, FR20)

  @doc """
  One unit with its findings and its queries in execution order. The
  queries of an N+1 collapse into one row at the place of the first, with
  the N+1's count (FR19); a query that is part of a duplicate says so.
  """
  def detail(%Unit{} = unit, editor) do
    findings = Map.new(unit.findings, &{Analysis.finding_key(&1), &1})

    {rows, _seen} =
      Enum.flat_map_reduce(unit.queries, MapSet.new(), fn query, seen ->
        {n1_key, dup_key} = Analysis.query_keys(query)

        case findings do
          %{^n1_key => finding} ->
            if MapSet.member?(seen, n1_key) do
              {[], seen}
            else
              group = Enum.filter(unit.queries, &(Analysis.group_key(&1) == elem(n1_key, 1)))
              {[n_plus_one_row(finding, group, editor)], MapSet.put(seen, n1_key)}
            end

          _ ->
            {[query_row(query, Map.get(findings, dup_key), editor)], seen}
        end
      end)

    unit
    |> summary()
    |> Map.merge(%{
      path: unit.path,
      method: unit.method,
      findings: Enum.map(unit.findings, &finding(&1, unit, editor)),
      rows: rows
    })
  end

  defp n_plus_one_row(%Finding{} = finding, group, editor) do
    first = hd(group)

    %{
      type: "n_plus_one",
      ignored: finding.ignored,
      count: finding.count,
      kept: length(group),
      sql: Sightline.Toolbar.SQL.format(first.sql),
      source: first.source,
      total_us: group |> Enum.map(&(&1.total_us || 0)) |> Enum.sum(),
      hint: Hint.text(finding.hint),
      call_site: call_site(first, editor),
      queries: Enum.map(group, &query_row(&1, nil, editor))
    }
  end

  defp query_row(%Query{} = q, duplicate, editor) do
    %{
      type: "query",
      seq: q.seq,
      sql: Sightline.Toolbar.SQL.format(q.sql),
      sql_truncated: q.sql_truncated?,
      statement: q.statement,
      source: q.source,
      num_rows: q.num_rows,
      result: q.result,
      queue_us: q.queue_us,
      query_us: q.query_us,
      decode_us: q.decode_us,
      total_us: q.total_us,
      duplicate: duplicate && duplicate.count,
      call_site: call_site(q, editor)
    }
  end

  defp finding(%Finding{} = f, unit, editor) do
    %{
      type: f.type,
      ignored: f.ignored,
      count: f.count,
      source: f.source,
      text: Format.finding(f, unit),
      hint: if(f.type == :n_plus_one, do: Hint.text(f.hint)),
      call_sites:
        Enum.map(f.call_sites, fn site ->
          call_site(
            %{call_site: site, call_site_status: f.call_site_status, repo: f.repo},
            editor
          )
        end)
    }
  end

  # FR8, FR20: where the query came from, with an editor link when
  # PLUG_EDITOR is set, else the text to copy
  defp call_site(%{call_site: nil, call_site_status: status, repo: repo}, _editor) do
    %{text: Format.call_site(nil, status, repo), status: status}
  end

  defp call_site(%{call_site: site, call_site_status: status, repo: repo}, editor) do
    file = site[:file]
    line = site[:line]

    %{
      text: Format.call_site(site, status, repo),
      status: status,
      file: file,
      line: line,
      copy: if(file && line, do: "#{file}:#{line}", else: file),
      editor_url: Sightline.Toolbar.Editor.url(editor, file, line)
    }
  end

  defp module(nil), do: nil
  defp module(module) when is_atom(module), do: inspect(module)
  defp module(other), do: inspect(other)
end
