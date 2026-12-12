defmodule Sightline.Hint do
  @moduledoc false
  # FR12: the fix suggested for an N+1, inferred from the foreign key the
  # repeated query filters on and the schemas' associations
  # (Sightline.Schemas).
  #
  #   1. Find the columns the WHERE clause compares with `=` or `IN`, and the
  #      table each belongs to, through the FROM/JOIN aliases.
  #   2. Look up the associations that load rows by that table and column.
  #   3. One candidate: name it. Several (Post and Comment both belong_to
  #      Author, and a lookup by authors.id fits both): keep those whose own
  #      table was read earlier in the same unit of work, since the loop
  #      walks rows loaded before it. One left: name it.
  #   4. Otherwise the match is uncertain: "consider preloading", naming
  #      none (the candidates stay in the data, not in the text).
  #
  # Only a query shaped like an association load names an association: its
  # WHERE clause is the one foreign-key condition a preload would use, and
  # it selects rows. An existence check (`SELECT 1 ...`) or a lookup with
  # more conditions (`WHERE source_id = ? AND worker = ?`) is not what a
  # preload would run, so naming one would be wrong (real-app trial, FR12).
  #
  # A repeated aggregate (`SELECT count(*) ... WHERE post_id = ?`) is fixed by
  # one grouped query rather than a preload; its hint says so.

  @type t :: %{
          kind: :preload | :aggregate | :uncertain,
          schema: module() | nil,
          association: atom() | nil,
          foreign_key: String.t() | nil,
          candidates: [{module(), atom()}]
        }

  @ident ~S{[`"]?(\w+)[`"]?}
  @table_alias Regex.compile!(
                 ~S{\b(?:FROM|JOIN)\s+(?:[`"]?\w+[`"]?\.)?} <> @ident <> ~S{\s+AS\s+} <> @ident,
                 "i"
               )
  @predicate Regex.compile!(@ident <> ~S{\.} <> @ident <> ~S{\s*(?:=|\bIN\b)}, "i")
  @aggregate ~r/\A\s*SELECT\s+(?:count|sum|avg|min|max)\s*\(/i
  @existence ~r/\A\s*SELECT\s+(?:1|TRUE|EXISTS)\b/i
  # the WHERE clause, up to the clause after it
  @where ~r/\bWHERE\b(.*?)(?:\bORDER\s+BY\b|\bGROUP\s+BY\b|\bHAVING\b|\bLIMIT\b|\bOFFSET\b|\bFOR\s+(?:UPDATE|SHARE|NO|KEY)\b|\z)/is

  @doc """
  The hint for a repeated query `sql` reading `source`, given the tables read
  earlier in the same unit (`sources_before`) and a schema index.
  """
  @spec suggest(String.t(), String.t() | nil, MapSet.t() | [String.t()], Sightline.Schemas.t()) ::
          t()
  def suggest(sql, source, sources_before, index) do
    candidates = candidates(sql, source, index)

    picked =
      case if(association_load?(sql), do: candidates, else: []) do
        [one] ->
          one

        [_, _ | _] ->
          case Enum.filter(candidates, &(&1.owner_source in sources_before)) do
            [one] -> one
            _ -> nil
          end

        [] ->
          nil
      end

    listed = Enum.map(candidates, &{&1.owner, &1.association})

    case picked do
      nil ->
        %{kind: :uncertain, schema: nil, association: nil, foreign_key: nil, candidates: listed}

      %{} = c ->
        %{
          kind: if(Regex.match?(@aggregate, sql), do: :aggregate, else: :preload),
          schema: c.owner,
          association: c.association,
          foreign_key: c.column,
          candidates: listed
        }
    end
  end

  @doc "The hint as one line of text."
  @spec text(t() | nil) :: String.t()
  def text(%{kind: :preload, schema: schema, association: assoc}),
    do: "preload(#{inspect(assoc)}) on #{inspect(schema)}"

  def text(%{kind: :aggregate, schema: schema, association: assoc, foreign_key: fk}),
    do: "load #{inspect(assoc)} for every #{inspect(schema)} in one query grouped by #{fk}"

  def text(_), do: "consider preloading"

  defp association_load?(sql) do
    not Regex.match?(@existence, sql) and
      case Regex.run(@where, sql, capture: :all_but_first) do
        [where] -> not Regex.match?(~r/\b(?:AND|OR)\b/i, where)
        nil -> false
      end
  end

  defp candidates(sql, source, index) do
    aliases =
      for [_, table, alias_name] <- Regex.scan(@table_alias, sql),
          into: %{},
          do: {alias_name, table}

    where =
      case Regex.run(~r/\bWHERE\b/i, sql, return: :index) do
        [{pos, _}] -> binary_part(sql, pos, byte_size(sql) - pos)
        nil -> ""
      end

    for [_, alias_name, column] <- Regex.scan(@predicate, where),
        table = Map.get(aliases, alias_name),
        table != nil,
        candidate <- Map.get(index, {table, column}, []),
        source == nil or candidate.related_source == source,
        uniq: true,
        do: Map.put(candidate, :column, column)
  end
end
