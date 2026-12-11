defmodule Sightline.FingerprintTest do
  use ExUnit.Case, async: true

  import Sightline.Fingerprint

  describe "FR11: SQL fingerprints remove literals and placeholders" do
    test "placeholders of every adapter normalise the same way" do
      postgres = ~s{SELECT a0."id" FROM "authors" AS a0 WHERE (a0."id" = $1)}
      mysql_sqlite = ~s{SELECT a0."id" FROM "authors" AS a0 WHERE (a0."id" = ?)}
      sqlite_numbered = ~s{SELECT a0."id" FROM "authors" AS a0 WHERE (a0."id" = ?1)}

      assert normalize(postgres) == ~s{SELECT a0."id" FROM "authors" AS a0 WHERE (a0."id" = ?)}
      assert normalize(mysql_sqlite) == normalize(postgres)
      assert normalize(sqlite_numbered) == normalize(postgres)
      assert fingerprint(postgres) == fingerprint(String.replace(postgres, "$1", "$7"))
    end

    test "number, string and boolean literals are removed" do
      assert normalize("SELECT * FROM t WHERE a = 42 AND b = 'it''s' AND c = TRUE AND d = 1.5e3") ==
               "SELECT * FROM t WHERE a = ? AND b = ? AND c = ? AND d = ?"

      assert fingerprint("SELECT * FROM t LIMIT 3 OFFSET 0") ==
               fingerprint("SELECT * FROM t LIMIT 3 OFFSET 6")

      assert fingerprint("SELECT * FROM t WHERE name = 'a'") ==
               fingerprint("SELECT * FROM t WHERE name = 'quote '' and 42'")
    end

    test "identifiers are kept, including digits in aliases and quoted names" do
      assert normalize(~s{SELECT c0."post_id" FROM "comments2" AS c0}) ==
               ~s{SELECT c0."post_id" FROM "comments2" AS c0}

      assert normalize("SELECT c0.`post_id` FROM `comments` AS c0 WHERE c0.`id` = 7") ==
               "SELECT c0.`post_id` FROM `comments` AS c0 WHERE c0.`id` = ?"

      refute fingerprint(~s{SELECT * FROM "posts"}) == fingerprint(~s{SELECT * FROM "comments"})
      refute fingerprint("SELECT a FROM t") == fingerprint("SELECT b FROM t")
    end

    test "lists of placeholders collapse, so preloads of any size match" do
      one = ~s{SELECT c0."id" FROM "comments" AS c0 WHERE (c0."post_id" IN (?))}
      many = ~s{SELECT c0."id" FROM "comments" AS c0 WHERE (c0."post_id" IN (?,?,?,?))}
      spaced = ~s{SELECT c0."id" FROM "comments" AS c0 WHERE (c0."post_id" IN ($1, $2, $3))}

      assert normalize(many) == one
      assert normalize(spaced) == one

      assert normalize("INSERT INTO t (a, b) VALUES (?, ?), (?, ?)") ==
               "INSERT INTO t (a, b) VALUES (?)"
    end

    test "comments and whitespace do not change the fingerprint" do
      plain = "SELECT p0.id FROM posts AS p0 WHERE p0.id = $1"

      assert fingerprint(
               "/* traceparent='00-abc-01' */ SELECT p0.id\n  FROM posts AS p0\tWHERE p0.id = $1"
             ) ==
               fingerprint(plain)

      assert fingerprint("SELECT p0.id FROM posts AS p0 -- by id\nWHERE p0.id = $2") ==
               fingerprint(plain)
    end

    test "unterminated input does not raise" do
      for sql <- ["SELECT 'abc", ~s{SELECT "abc}, "SELECT /* abc", "SELECT 1 --", "", "$", "?"] do
        assert is_integer(fingerprint(sql))
      end
    end
  end

  describe "statement kinds: only reads are analysed" do
    test "reads, writes, transaction statements and others" do
      for sql <- ["SELECT 1", "select 1", "  (SELECT 1)", "WITH x AS (SELECT 1) SELECT * FROM x"],
          do: assert(statement(sql) == :read, sql)

      for sql <- [
            ~s{INSERT INTO "tags" ("name") VALUES (?1) RETURNING "id"},
            "UPDATE t SET a = 1",
            "DELETE FROM t",
            "MERGE INTO t USING s ON true WHEN MATCHED THEN DELETE"
          ],
          do: assert(statement(sql) == :write, sql)

      for sql <- [
            "begin",
            "BEGIN",
            "commit",
            "rollback",
            "SAVEPOINT postgrex_savepoint",
            "RELEASE SAVEPOINT postgrex_savepoint",
            "START TRANSACTION"
          ],
          do: assert(statement(sql) == :transaction, sql)

      for sql <- ["EXPLAIN SELECT 1", "PRAGMA foreign_keys", "CREATE TABLE t (a int)", ""],
          do: assert(statement(sql) == :other, sql)

      assert statement("/* app:web */ SELECT 1") == :read
      assert statement("-- note\nINSERT INTO t VALUES (1)") == :write
    end

    test "FR11: reads that lock rows are locking reads, not reads" do
      for lock <- [
            "FOR UPDATE",
            "for update",
            "FOR NO KEY UPDATE",
            "FOR SHARE",
            "FOR KEY SHARE",
            "FOR UPDATE SKIP LOCKED",
            "FOR UPDATE OF p0 NOWAIT",
            "LOCK IN SHARE MODE"
          ] do
        sql = ~s{SELECT p0."id" FROM "posts" AS p0 WHERE (p0."id" = $1) } <> lock
        assert statement(sql) == :lock, sql
      end

      assert statement("WITH x AS (SELECT 1) SELECT * FROM x FOR UPDATE") == :lock

      # words that only look like a lock clause
      for sql <- [
            ~s{SELECT p0."for_update" FROM "posts" AS p0},
            ~s{SELECT p0."id" FROM "posts" AS p0 WHERE (p0."updated_for" = $1)},
            "SELECT 'shared' FROM t"
          ],
          do: assert(statement(sql) == :read, sql)
    end
  end
end
