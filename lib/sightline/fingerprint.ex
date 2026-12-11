defmodule Sightline.Fingerprint do
  @moduledoc false
  # FR11: SQL normalised so that queries that differ only in literal values
  # or placeholders share a fingerprint, and the kind of statement, so that
  # only reads are analysed (spec decision, DESIGN.md section 6). A locking
  # read (SELECT ... FOR UPDATE) is not analysed either: each one takes a row
  # lock, usually one per transaction, so repeats are not waste (FR11).
  #
  # A single pass over the SQL text:
  #
  #   * string literals ('...', with '' escapes), numbers and TRUE/FALSE
  #     become `?`
  #   * placeholders ($1 on Postgres, ? on MySQL, ?1 on SQLite) become `?`
  #   * quoted identifiers ("posts", `posts`) are kept as they are
  #   * comments are dropped and whitespace runs collapse to one space
  #
  # Then lists of placeholders collapse, so `IN (?,?,?)` and `IN (?)` match.
  # Words are consumed whole, so the digits in an alias such as `c0` stay.

  @type statement :: :read | :lock | :write | :transaction | :other

  # Postgres: FOR UPDATE, FOR NO KEY UPDATE, FOR SHARE, FOR KEY SHARE;
  # MySQL: FOR UPDATE, FOR SHARE, LOCK IN SHARE MODE
  @locking ~r/\bFOR\s+(?:NO\s+KEY\s+)?UPDATE\b|\bFOR\s+(?:KEY\s+)?SHARE\b|\bLOCK\s+IN\s+SHARE\s+MODE\b/i

  @doc "The normalised SQL."
  @spec normalize(String.t()) :: String.t()
  def normalize(sql) when is_binary(sql) do
    sql
    |> scan(<<>>)
    |> String.trim_trailing()
    |> collapse_lists()
  end

  @doc "A 32-bit hash of the normalised SQL."
  @spec fingerprint(String.t()) :: non_neg_integer()
  def fingerprint(sql) when is_binary(sql), do: :erlang.phash2(normalize(sql), 4_294_967_296)

  @doc """
  The kind of statement, from its first keyword: `:read` (SELECT, WITH),
  `:lock` (a SELECT that locks rows: FOR UPDATE, FOR SHARE, LOCK IN SHARE
  MODE), `:write` (INSERT, UPDATE, DELETE, ...), `:transaction` (BEGIN,
  COMMIT, ...) or `:other` (DDL, EXPLAIN, PRAGMA, ...).
  """
  @spec statement(String.t()) :: statement()
  def statement(sql) when is_binary(sql) do
    case first_keyword(sql) do
      word when word in ["select", "with"] ->
        if Regex.match?(@locking, sql), do: :lock, else: :read

      word when word in ["insert", "update", "delete", "merge", "replace", "upsert"] ->
        :write

      word when word in ["begin", "commit", "rollback", "savepoint", "release", "start"] ->
        :transaction

      _ ->
        :other
    end
  end

  ## Scanner

  defp scan(<<>>, acc), do: acc

  defp scan(<<?', rest::binary>>, acc), do: rest |> skip_string() |> scan(<<acc::binary, ??>>)

  defp scan(<<q, rest::binary>>, acc) when q in [?", ?`] do
    {ident, rest} = take_until(rest, q, <<>>)
    scan(rest, <<acc::binary, q, ident::binary, q>>)
  end

  defp scan(<<"/*", rest::binary>>, acc), do: rest |> skip_block_comment() |> scan(space(acc))
  defp scan(<<"--", rest::binary>>, acc), do: rest |> skip_line() |> scan(space(acc))

  defp scan(<<?$, d, rest::binary>>, acc) when d in ?0..?9,
    do: rest |> skip_digits() |> scan(<<acc::binary, ??>>)

  defp scan(<<??, rest::binary>>, acc), do: rest |> skip_digits() |> scan(<<acc::binary, ??>>)

  defp scan(<<c, rest::binary>>, acc) when c in [?\s, ?\t, ?\n, ?\r], do: scan(rest, space(acc))

  defp scan(<<c, _::binary>> = bin, acc) when c in ?a..?z or c in ?A..?Z or c == ?_ do
    {word, rest} = take_word(bin, <<>>)
    word = if String.downcase(word) in ["true", "false"], do: "?", else: word
    scan(rest, <<acc::binary, word::binary>>)
  end

  defp scan(<<d, _::binary>> = bin, acc) when d in ?0..?9,
    do: bin |> skip_number() |> scan(<<acc::binary, ??>>)

  defp scan(<<c, rest::binary>>, acc), do: scan(rest, <<acc::binary, c>>)

  defp space(<<>>), do: <<>>

  defp space(acc) do
    if :binary.last(acc) == ?\s, do: acc, else: <<acc::binary, ?\s>>
  end

  defp skip_string(<<?', ?', rest::binary>>), do: skip_string(rest)
  defp skip_string(<<?', rest::binary>>), do: rest
  defp skip_string(<<_, rest::binary>>), do: skip_string(rest)
  defp skip_string(<<>>), do: <<>>

  defp take_until(<<q, rest::binary>>, q, acc), do: {acc, rest}
  defp take_until(<<c, rest::binary>>, q, acc), do: take_until(rest, q, <<acc::binary, c>>)
  defp take_until(<<>>, _q, acc), do: {acc, <<>>}

  defp skip_block_comment(<<"*/", rest::binary>>), do: rest
  defp skip_block_comment(<<_, rest::binary>>), do: skip_block_comment(rest)
  defp skip_block_comment(<<>>), do: <<>>

  defp skip_line(<<?\n, rest::binary>>), do: rest
  defp skip_line(<<_, rest::binary>>), do: skip_line(rest)
  defp skip_line(<<>>), do: <<>>

  defp skip_digits(<<d, rest::binary>>) when d in ?0..?9, do: skip_digits(rest)
  defp skip_digits(rest), do: rest

  defp skip_number(bin) do
    case skip_digits(bin) do
      <<?., d, rest::binary>> when d in ?0..?9 -> rest |> skip_digits() |> skip_exponent()
      rest -> skip_exponent(rest)
    end
  end

  defp skip_exponent(<<e, s, d, rest::binary>>)
       when e in [?e, ?E] and s in [?+, ?-] and d in ?0..?9,
       do: skip_digits(rest)

  defp skip_exponent(<<e, d, rest::binary>>) when e in [?e, ?E] and d in ?0..?9,
    do: skip_digits(rest)

  defp skip_exponent(rest), do: rest

  defp take_word(<<c, rest::binary>>, acc)
       when c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c in [?_, ?$],
       do: take_word(rest, <<acc::binary, c>>)

  defp take_word(rest, acc), do: {acc, rest}

  # (?, ?, ?) -> (?), then (?), (?) -> (?)
  defp collapse_lists(sql) do
    sql
    |> String.replace(~r/\(\s*\?(?:\s*,\s*\?)+\s*\)/, "(?)")
    |> String.replace(~r/\(\?\)(?:\s*,\s*\(\?\))+/, "(?)")
  end

  defp first_keyword(sql) do
    case Regex.run(~r/\A(?:\s|\(|\/\*.*?\*\/|--[^\n]*\n)*([A-Za-z]+)/s, sql) do
      [_, word] -> String.downcase(word)
      _ -> nil
    end
  end
end
