defmodule Sightline.Schemas do
  @moduledoc false
  # FR12: an index of the associations of every loaded Ecto schema, keyed by
  # the table and column a query for that association filters on:
  #
  #   has_many / has_one   {related table, related key column}
  #   belongs_to           {related table, related key column}, usually "id"
  #   many_to_many         {join table, owner join column}
  #
  # Only loaded modules are indexed: in dev, modules load on first use, and a
  # schema whose rows are in memory has been loaded. Through associations are
  # skipped (the query they issue is the last hop's). A module that fails to
  # answer is skipped, never raised.

  @type candidate :: %{
          owner: module(),
          owner_source: String.t(),
          association: atom(),
          related_source: String.t()
        }

  @type t :: %{{String.t(), String.t()} => [candidate()]}

  @spec build() :: t()
  def build do
    for {module, _} <- :code.all_loaded(),
        source = schema_source(module),
        source != nil,
        name <- safe(fn -> module.__schema__(:associations) end, []),
        assoc = safe(fn -> module.__schema__(:association, name) end, nil),
        {key, related_source} <- keys(assoc),
        reduce: %{} do
      index ->
        candidate = %{
          owner: module,
          owner_source: source,
          association: name,
          related_source: related_source
        }

        Map.update(index, key, [candidate], &[candidate | &1])
    end
  end

  defp schema_source(module) do
    if function_exported?(module, :__schema__, 1) and function_exported?(module, :__schema__, 2) do
      case safe(fn -> module.__schema__(:source) end, nil) do
        source when is_binary(source) -> source
        _ -> nil
      end
    end
  end

  defp keys(%{__struct__: kind, related: related} = assoc)
       when kind in [Ecto.Association.Has, Ecto.Association.BelongsTo] do
    with related_source when is_binary(related_source) <- source_of(related),
         column when is_atom(column) and column != nil <- field_source(related, assoc.related_key) do
      [{{related_source, Atom.to_string(column)}, related_source}]
    else
      _ -> []
    end
  end

  defp keys(%{__struct__: Ecto.Association.ManyToMany, related: related} = assoc) do
    with related_source when is_binary(related_source) <- source_of(related),
         join_source when is_binary(join_source) <- source_of(assoc.join_through),
         [{owner_join_column, _owner_key} | _] <- assoc.join_keys do
      [{{join_source, Atom.to_string(owner_join_column)}, related_source}]
    else
      _ -> []
    end
  end

  defp keys(_assoc), do: []

  defp source_of(table) when is_binary(table), do: table

  defp source_of(module) when is_atom(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :__schema__, 1),
      do: safe(fn -> module.__schema__(:source) end, nil)
  end

  defp source_of(_), do: nil

  defp field_source(module, field),
    do: safe(fn -> module.__schema__(:field_source, field) end, nil)

  defp safe(fun, default) do
    fun.()
  rescue
    _ -> default
  catch
    _, _ -> default
  end
end
