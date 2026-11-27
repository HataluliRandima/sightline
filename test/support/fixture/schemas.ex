defmodule Fixture.Author do
  @moduledoc false
  use Ecto.Schema

  schema "authors" do
    field :name, :string
    has_many :posts, Fixture.Post
  end
end

defmodule Fixture.Post do
  @moduledoc false
  use Ecto.Schema

  schema "posts" do
    field :title, :string
    belongs_to :author, Fixture.Author
    has_many :comments, Fixture.Comment
    many_to_many :tags, Fixture.Tag, join_through: "posts_tags"
  end
end

defmodule Fixture.Comment do
  @moduledoc false
  use Ecto.Schema

  schema "comments" do
    field :body, :string
    belongs_to :post, Fixture.Post
    belongs_to :author, Fixture.Author
  end
end

defmodule Fixture.Tag do
  @moduledoc false
  use Ecto.Schema

  schema "tags" do
    field :name, :string
  end
end

defmodule Fixture.Migration do
  @moduledoc false
  use Ecto.Migration

  def change do
    create table(:authors) do
      add :name, :string
    end

    create table(:posts) do
      add :title, :string
      add :author_id, references(:authors)
    end

    create table(:comments) do
      add :body, :string
      add :post_id, references(:posts)
      add :author_id, references(:authors)
    end

    create table(:tags) do
      add :name, :string
    end

    create table(:posts_tags, primary_key: false) do
      add :post_id, references(:posts)
      add :tag_id, references(:tags)
    end

    create index(:comments, [:post_id])
  end
end

defmodule Fixture.Seeds do
  @moduledoc false
  # Recreates the fixture database and seeds it: 3 authors, 10 posts with 3
  # comments each, 2 tags per post. FR11's acceptance example is "a fixture
  # listing 10 posts with their comments".

  alias Fixture.{Author, Comment, Post, Repo, Tag}

  @posts 10
  @comments_per_post 3

  def posts, do: @posts
  def comments_per_post, do: @comments_per_post

  def setup! do
    config = Repo.config()
    adapter = Fixture.DB.adapter()
    _ = adapter.storage_down(config)
    :ok = adapter.storage_up(config)

    {:ok, _, _} =
      Ecto.Migrator.with_repo(Repo, fn repo ->
        Ecto.Migrator.run(repo, [{1, Fixture.Migration}], :up, all: true, log: false)
      end)

    :ok
  end

  def seed! do
    authors = for i <- 1..3, do: Repo.insert!(%Author{name: "author-#{i}"})
    tags = for i <- 1..4, do: Repo.insert!(%Tag{name: "tag-#{i}"})

    for i <- 1..@posts do
      author = Enum.at(authors, rem(i, 3))
      post = Repo.insert!(%Post{title: "post-#{i}", author_id: author.id})

      for j <- 1..@comments_per_post do
        Repo.insert!(%Comment{
          body: "comment-#{i}-#{j}",
          post_id: post.id,
          author_id: Enum.at(authors, rem(i + j, 3)).id
        })
      end

      for tag <- Enum.take(Enum.drop(tags, rem(i, 3)), 2) do
        Repo.insert_all("posts_tags", [[post_id: post.id, tag_id: tag.id]])
      end
    end

    :ok
  end
end
