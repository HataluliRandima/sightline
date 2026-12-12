defmodule Sightline.HintTest do
  # FR12 on SQL the current adapter really generates (SIGHTLINE_DB: SQLite
  # locally, Postgres and MySQL in CI) and on fixed samples of each dialect.
  use Fixture.Case

  alias Fixture.{Author, Comment, Post, Repo}
  alias Sightline.{Hint, Schemas}

  defmodule BrokenSchema do
    @moduledoc false
    # looks like a schema, raises when asked
    def __schema__(_), do: raise("broken")
    def __schema__(_, _), do: raise("broken")
  end

  setup_all do
    Code.ensure_loaded!(BrokenSchema)
    %{index: Schemas.build()}
  end

  # the SQL `fun` sends to the fixture repo
  defp sql_of(fun) do
    test_pid = self()
    id = {__MODULE__, make_ref()}

    :telemetry.attach(
      id,
      [:fixture, :repo, :query],
      fn _, _, meta, _ ->
        send(test_pid, {:sql, meta.query, meta.source})
      end,
      nil
    )

    try do
      fun.()
    after
      :telemetry.detach(id)
    end

    receive do
      {:sql, sql, source} -> {sql, source}
    after
      1_000 -> flunk("no query")
    end
  end

  defp suggest({sql, source}, index, before \\ []), do: Hint.suggest(sql, source, before, index)

  describe "FR12: the association is inferred from the foreign key and the schemas" do
    test "has_many: comments loaded per post suggest preload(:comments) on Post", %{index: index} do
      post = Repo.all(Post) |> hd()
      hint = suggest(sql_of(fn -> Repo.preload(post, :comments) end), index)

      assert %{kind: :preload, schema: Post, association: :comments, foreign_key: "post_id"} =
               hint

      assert Hint.text(hint) == "preload(:comments) on Fixture.Post"
    end

    test "many_to_many: tags loaded per post, through the join table", %{index: index} do
      post = Repo.all(Post) |> hd()
      hint = suggest(sql_of(fn -> Repo.preload(post, :tags) end), index)

      assert %{kind: :preload, schema: Post, association: :tags} = hint
    end

    test "has_many with the owner's other key: posts loaded per author", %{index: index} do
      author = Repo.all(Author) |> hd()
      hint = suggest(sql_of(fn -> Repo.preload(author, :posts) end), index)

      assert %{kind: :preload, schema: Author, association: :posts} = hint
    end

    test "an aggregate per row suggests one grouped query", %{index: index} do
      import Ecto.Query
      sql = sql_of(fn -> Repo.aggregate(from(c in Comment, where: c.post_id == 1), :count) end)

      hint = suggest(sql, index)
      assert %{kind: :aggregate, schema: Post, association: :comments} = hint

      assert Hint.text(hint) ==
               "load :comments for every Fixture.Post in one query grouped by post_id"
    end

    test "belongs_to: a lookup by id that fits several schemas is narrowed by the tables read before it",
         %{index: index} do
      sql = sql_of(fn -> Repo.get(Author, 1) end)

      # Post and Comment both belong_to Author
      uncertain = suggest(sql, index)
      assert %{kind: :uncertain, schema: nil} = uncertain
      assert Enum.sort(uncertain.candidates) == [{Comment, :author}, {Post, :author}]
      assert Hint.text(uncertain) == "consider preloading"

      assert %{kind: :preload, schema: Post, association: :author} =
               suggest(sql, index, MapSet.new(["posts"]))

      assert %{kind: :preload, schema: Comment, association: :author} =
               suggest(sql, index, MapSet.new(["comments"]))

      # both read before: still uncertain
      assert %{kind: :uncertain} = suggest(sql, index, MapSet.new(["posts", "comments"]))
    end

    test "no matching association: uncertain, naming none", %{index: index} do
      import Ecto.Query
      sql = sql_of(fn -> Repo.all(from(p in Post, where: p.title == "x")) end)
      assert %{kind: :uncertain, candidates: []} = suggest(sql, index)
      assert %{kind: :uncertain, candidates: []} = suggest({"SELECT 1", nil}, index)
      assert %{kind: :uncertain, candidates: []} = suggest({"SELECT * FROM posts", "posts"}, %{})
    end

    # shapes from the real-app trial whose named hints were wrong: only a
    # query a preload would run names an association
    test "an existence check names no association", %{index: index} do
      import Ecto.Query

      sql =
        sql_of(fn ->
          Repo.exists?(
            from(c in Comment, join: p in Post, on: p.id == c.post_id, where: c.post_id == 1)
          )
        end)

      assert %{kind: :uncertain} = hint = suggest(sql, index)
      assert Hint.text(hint) == "consider preloading"
    end

    test "a lookup by the foreign key and another condition names no association",
         %{index: index} do
      import Ecto.Query

      sql =
        sql_of(fn -> Repo.all(from(c in Comment, where: c.post_id == 1 and c.body == "x")) end)

      assert %{kind: :uncertain} = hint = suggest(sql, index)
      # the candidates stay in the data
      assert {Post, :comments} in hint.candidates
    end

    test "a lock or an ORDER BY after the one condition still names it", %{index: index} do
      for tail <- [~s{ ORDER BY c0."post_id"}, " LIMIT 10", " FOR UPDATE"] do
        sql = ~s{SELECT c0."id" FROM "comments" AS c0 WHERE (c0."post_id" = $1)} <> tail
        assert %{kind: :preload, association: :comments} = suggest({sql, "comments"}, index), tail
      end
    end

    test "each adapter's dialect", %{index: index} do
      dialects = [
        # Postgres: $n placeholders, = ANY($1) for a list
        {~s{SELECT c0."id", c0."post_id" FROM "comments" AS c0 WHERE (c0."post_id" = $1) ORDER BY c0."post_id"},
         "comments", {Post, :comments}},
        {~s{SELECT c0."id", c0."post_id" FROM "comments" AS c0 WHERE (c0."post_id" = ANY($1))},
         "comments", {Post, :comments}},
        # MySQL: backticks
        {"SELECT c0.`id`, c0.`post_id` FROM `comments` AS c0 WHERE (c0.`post_id` = ?) ORDER BY c0.`post_id`",
         "comments", {Post, :comments}},
        {"SELECT t0.`id`, t0.`name`, p1.`post_id` FROM `tags` AS t0 INNER JOIN `posts_tags` AS p1 ON t0.`id` = p1.`tag_id` WHERE (p1.`post_id` = ?)",
         "tags", {Post, :tags}},
        # SQLite: IN lists
        {~s{SELECT c0."id" FROM "comments" AS c0 WHERE (c0."post_id" IN (?,?))}, "comments",
         {Post, :comments}},
        # a schema prefix
        {~s{SELECT c0."id" FROM "public"."comments" AS c0 WHERE (c0."post_id" = $1)}, "comments",
         {Post, :comments}}
      ]

      for {sql, source, {schema, assoc}} <- dialects do
        assert %{kind: :preload, schema: ^schema, association: ^assoc} =
                 Hint.suggest(sql, source, [], index),
               sql
      end
    end
  end

  describe "the schema index" do
    test "indexes loaded schemas by table and column, and skips modules that raise", %{
      index: index
    } do
      assert [%{owner: Post, association: :comments, owner_source: "posts"}] =
               index[{"comments", "post_id"}]

      assert [%{owner: Post, association: :tags, related_source: "tags"}] =
               index[{"posts_tags", "post_id"}]

      refute Enum.any?(Map.values(index), fn candidates ->
               Enum.any?(candidates, &(&1.owner == BrokenSchema))
             end)
    end
  end
end
