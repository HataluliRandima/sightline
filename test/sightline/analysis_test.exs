defmodule Sightline.AnalysisTest do
  # The detection rules on hand-built queries; test/sightline/detection_test.exs
  # runs them against the fixture app.
  use ExUnit.Case, async: true

  alias Sightline.{Analysis, Config, Finding, Fingerprint, Query}

  @site_a %{module: MyApp.Posts, function: :list, arity: 1, file: "lib/posts.ex", line: 10}
  @site_b %{module: MyApp.Posts, function: :list, arity: 1, file: "lib/posts.ex", line: 20}
  @by_id ~s{SELECT a0."id" FROM "authors" AS a0 WHERE (a0."id" = ?)}

  # one query; `params` stands for the parameter values
  defp q(seq, opts \\ []) do
    sql = Keyword.get(opts, :sql, @by_id)
    site = Keyword.get(opts, :site, @site_a)

    %Query{
      seq: seq,
      sql: sql,
      repo: Keyword.get(opts, :repo, MyApp.Repo),
      source: Keyword.get(opts, :source, "authors"),
      params_hash: :erlang.phash2(Keyword.get(opts, :params, seq)),
      statement: Fingerprint.statement(sql),
      fingerprint: Fingerprint.fingerprint(sql),
      call_site: site,
      call_site_status: if(site, do: :ok, else: :disabled)
    }
  end

  defp analyze(queries, opts \\ []),
    do: Analysis.analyze(queries, Keyword.put_new(opts, :schemas, %{}))

  describe "FR11: N+1 detection" do
    test "the same fingerprint from the same call site at least 3 times is one finding" do
      assert analyze(for i <- 1..2, do: q(i)) == []

      assert [%Finding{type: :n_plus_one, count: 3, call_site: @site_a, first_seq: 1}] =
               analyze(for i <- 1..3, do: q(i))

      assert [%Finding{count: 10}] = analyze(for i <- 1..10, do: q(i))
    end

    test "the threshold is configurable, and at least 2" do
      assert [%Finding{count: 2}] = analyze([q(1), q(2)], n_plus_one_threshold: 2)
      assert analyze(for(i <- 1..10, do: q(i)), n_plus_one_threshold: 11) == []

      assert Config.build().n_plus_one_threshold == 3
      assert Config.build(n_plus_one_threshold: 5).n_plus_one_threshold == 5

      for bad <- [1, 0, nil, "3"] do
        assert_raise ArgumentError, fn -> Config.build(n_plus_one_threshold: bad) end
      end
    end

    test "the same fingerprint from different call sites is not grouped (pagination, N3)" do
      queries = [q(1, site: @site_a), q(2, site: @site_b), q(3, site: %{@site_b | line: 30})]
      assert analyze(queries) == []
    end

    test "different SQL from the same call site is not grouped" do
      other = ~s{SELECT p0."id" FROM "posts" AS p0 WHERE (p0."id" = ?)}
      assert analyze([q(1), q(2, sql: other, source: "posts"), q(3)]) == []
    end

    test "different repos are not grouped" do
      assert analyze([q(1), q(2, repo: Other.Repo), q(3)]) == []
    end

    test "queries with no call site are grouped by fingerprint alone, marked as such" do
      assert [%Finding{call_site: nil, call_site_status: :disabled, count: 3}] =
               analyze(for i <- 1..3, do: q(i, site: nil))
    end

    test "writes and transaction statements are never findings (N6)" do
      insert = ~s{INSERT INTO "tags" ("name") VALUES (?1) RETURNING "id"}

      queries =
        [q(0, sql: "begin")] ++ for(i <- 1..5, do: q(i, sql: insert)) ++ [q(6, sql: "commit")]

      assert analyze(queries) == []

      # even with equal parameters
      assert analyze(for i <- 1..3, do: q(i, sql: "begin", params: [])) == []
      assert analyze(for i <- 1..3, do: q(i, sql: "UPDATE t SET a = 1", params: [])) == []
    end

    test "locking reads are never findings, with or without equal parameters" do
      lock = @by_id <> " FOR UPDATE"
      assert analyze(for i <- 1..5, do: q(i, sql: lock)) == []
      assert analyze(for i <- 1..5, do: q(i, sql: lock, params: [7])) == []
    end

    test "the same query with the same parameters every time is a duplicate, not an N+1" do
      assert [%Finding{type: :duplicate, count: 5, hint: nil}] =
               analyze(for i <- 1..5, do: q(i, params: [7]))
    end

    test "queries that differ only in inline literals vary, so they are an N+1" do
      queries =
        for i <- 1..3,
            do:
              q(i,
                sql: ~s{SELECT a0."id" FROM "authors" AS a0 WHERE (a0."id" = #{i})},
                params: []
              )

      assert [%Finding{type: :n_plus_one, count: 3}] = analyze(queries)
    end

    test "one query that differs makes the run an N+1, its equal lookups counted in it" do
      queries = [q(1, params: [7]), q(2, params: [7]), q(3, params: [8])]
      assert [%Finding{type: :n_plus_one, count: 3, repeats: 1}] = analyze(queries)
    end

    test "writes between the reads of an N+1 do not end it" do
      insert = ~s{INSERT INTO "authors" ("name") VALUES (?1)}

      queries =
        for i <- 1..3, query <- [q(2 * i, params: [i]), q(2 * i + 1, sql: insert)], do: query

      assert [%Finding{type: :n_plus_one, count: 3}] = analyze(queries)
    end
  end

  describe "FR13: a write to the table ends a run of duplicates" do
    @update ~s{UPDATE "authors" SET "name" = ?1}

    test "a read, a write to its table, the same read: no duplicate" do
      assert analyze([q(1, params: [7]), q(2, sql: @update), q(3, params: [7])]) == []
    end

    test "a run flagged before the write is kept, and a new run starts after it" do
      queries = [
        q(1, params: [7]),
        q(2, params: [7], site: @site_b),
        q(3, sql: @update),
        q(4, params: [7]),
        q(5, params: [7], site: @site_b)
      ]

      assert [
               %Finding{type: :duplicate, count: 2, first_seq: 1},
               %Finding{type: :duplicate, count: 2, first_seq: 4}
             ] = analyze(queries)
    end

    test "a write to another table does not end it" do
      write = q(2, sql: ~s{UPDATE "posts" SET "title" = ?1}, source: "posts")

      assert [%Finding{type: :duplicate, count: 2}] =
               analyze([q(1, params: [7]), write, q(3, params: [7], site: @site_b)])
    end

    test "a write to a table the read joins ends it too" do
      count =
        ~s{SELECT count(*) FROM "media_items" AS m0 INNER JOIN "sources" AS s1 ON s1."id" = m0."source_id"}

      write = q(2, sql: ~s{UPDATE "sources" SET "last_indexed_at" = ?1}, source: "sources")
      read = fn seq -> q(seq, sql: count, source: "media_items", params: []) end

      assert analyze([read.(1), write, read.(3)]) == []
      # without the write, a duplicate
      assert [%Finding{type: :duplicate, count: 2}] = analyze([read.(1), read.(3)])
    end

    test "and a write to a table in a subquery" do
      sql =
        ~s{SELECT a0."id" FROM "authors" AS a0 WHERE a0."id" IN (SELECT p0."author_id" FROM "posts" AS p0)}

      write = q(2, sql: ~s{DELETE FROM "posts"}, source: "posts")
      assert analyze([q(1, sql: sql, params: []), write, q(3, sql: sql, params: [])]) == []
    end

    test "an ended run is forgotten under every table it uses" do
      join =
        ~s{SELECT a0."id" FROM "authors" AS a0 INNER JOIN "posts" AS p1 ON p1."author_id" = a0."id"}

      acc =
        [q(1, sql: join, params: [7]), q(2, sql: join, params: [7]), q(3, sql: @update)]
        |> Enum.reduce(Analysis.new(), &Analysis.add(&2, &1, 100))

      assert acc.dup_tables == %{}
      assert acc.duplicates == %{}
      assert [%{count: 2}] = acc.closed
    end

    test "a write to an unknown table (raw SQL) ends every run" do
      write = q(2, sql: "UPDATE authors SET name = 'x'", source: nil)
      assert analyze([q(1, params: [7]), write, q(3, params: [7])]) == []
    end

    test "a write ends the runs of reads whose table is unknown" do
      raw = "SELECT name FROM authors WHERE id = $1"

      queries = [
        q(1, sql: raw, source: nil, params: [7]),
        q(2, sql: @update),
        q(3, sql: raw, source: nil, params: [7])
      ]

      assert analyze(queries) == []
    end
  end

  describe "FR13: duplicate detection" do
    test "the same SQL with the same parameters twice or more is flagged with its count" do
      assert [%Finding{type: :duplicate, count: 2, call_sites: [@site_a, @site_b]}] =
               analyze([q(1, params: [7]), q(2, params: [7], site: @site_b)])

      assert [%Finding{type: :duplicate, count: 3}] =
               analyze([q(1, params: [7]), q(2, params: [7], site: @site_b), q(3, params: [7])])
    end

    test "the same SQL with different parameters is not a duplicate" do
      assert analyze([q(1, params: [1]), q(2, params: [2], site: @site_b)]) == []
    end

    test "duplicates inside an N+1 are counted in it, not reported again" do
      # 10 lookups of 3 authors from one call site: 7 of them repeat a lookup
      queries = for i <- 1..10, do: q(i, params: [rem(i, 3)])

      assert [%Finding{type: :n_plus_one, count: 10, repeats: 7}] = analyze(queries)
    end

    test "a duplicate that also runs outside the N+1 is reported" do
      queries = for(i <- 1..3, do: q(i, params: [i])) ++ [q(4, params: [1], site: @site_b)]

      assert [%Finding{type: :n_plus_one, count: 3, repeats: 0}, %Finding{type: :duplicate} = dup] =
               analyze(queries)

      assert dup.count == 2
      assert dup.call_sites == [@site_a, @site_b]
    end

    test "findings are ordered by their first query" do
      later = ~s{SELECT p0."id" FROM "posts" AS p0 WHERE (p0."id" = ?)}

      queries =
        [q(1, sql: later, params: [1], source: "posts")] ++
          for(i <- 2..4, do: q(i)) ++
          [q(5, sql: later, params: [1], source: "posts", site: @site_b)]

      assert [%Finding{type: :duplicate, first_seq: 1}, %Finding{type: :n_plus_one, first_seq: 2}] =
               analyze(queries)
    end
  end

  describe "FR9: the tallies are bounded" do
    test "keys past max_keys are counted as untracked, never stored" do
      acc =
        Enum.reduce(1..50, Analysis.new(), fn i, acc ->
          Analysis.add(acc, q(i, sql: "SELECT #{i} FROM \"t#{i}\"", params: [i]), 10)
        end)

      assert map_size(acc.groups) == 10
      assert map_size(acc.duplicates) == 10
      assert map_size(acc.sources) <= 10
      assert acc.untracked == 80
    end

    test "runs ended by writes are kept up to max_keys, the rest counted as untracked" do
      update = ~s{UPDATE "authors" SET "name" = ?1}

      acc =
        Enum.reduce(1..5, Analysis.new(), fn i, acc ->
          acc
          |> Analysis.add(q(3 * i, params: [7]), 2)
          |> Analysis.add(q(3 * i + 1, params: [7]), 2)
          |> Analysis.add(q(3 * i + 2, sql: update), 2)
        end)

      assert length(acc.closed) == 2
      assert acc.duplicates == %{}
      assert acc.dup_tables == %{}
      # three runs of two queries past the cap
      assert acc.untracked == 6
    end
  end
end
