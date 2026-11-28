defmodule Sightline.Toolbar.SQL do
  @moduledoc false
  # FR19: SQL laid out for reading. Ecto writes its keywords in upper case on
  # one line; each main clause starts a new line, and AND/OR in a WHERE are
  # indented under it. Quoted text is never touched.

  @clauses [
    "FROM",
    "WHERE",
    "GROUP BY",
    "HAVING",
    "ORDER BY",
    "LIMIT",
    "OFFSET",
    "RETURNING",
    "VALUES",
    "SET",
    "UNION",
    "INNER JOIN",
    "LEFT OUTER JOIN",
    "LEFT JOIN",
    "RIGHT OUTER JOIN",
    "RIGHT JOIN",
    "FULL OUTER JOIN",
    "CROSS JOIN",
    "ON CONFLICT"
  ]

  @clause Regex.compile!(
            " (" <> Enum.join(@clauses, "|") <> "|(?<!INNER|OUTER|LEFT|RIGHT|CROSS) JOIN)\\b"
          )
  @logic ~r/ (AND|OR) /

  @spec format(String.t()) :: String.t()
  def format(sql) when is_binary(sql) do
    sql
    |> split_quoted()
    |> Enum.map_join(fn
      {:quoted, text} ->
        text

      {:plain, text} ->
        text |> String.replace(@clause, "\n\\1") |> String.replace(@logic, "\n  \\1 ")
    end)
  end

  # plain and quoted ('...', "...", `...`) parts, in order
  defp split_quoted(sql) do
    ~r/('(?:[^']|'')*'|"[^"]*"|`[^`]*`)/
    |> Regex.split(sql, include_captures: true, trim: true)
    |> Enum.map(fn part ->
      if String.starts_with?(part, ["'", "\"", "`"]), do: {:quoted, part}, else: {:plain, part}
    end)
  end
end
