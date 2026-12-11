# N+1 queries

An N+1 is one query to load a list, then one more query for each item in it.
Ten posts with their comments take eleven queries instead of two. Each query
is fast on its own, but together they cost a round trip each, and the cost
grows with the data.

## What Sightline flags

Sightline flags a read query that runs at least 3 times from the same line
of code within one unit of work. The threshold is configurable.

- **Same query.** Queries count as the same when they differ only in their
  values: literals and placeholders are removed before comparing, and
  `IN (?, ?, ?)` matches `IN (?)`.
- **Same line.** The repeats must come from the same call site. Three pages
  of a list loaded from three different lines are not an N+1. When there is
  no call site (stack traces off), queries are grouped by their SQL alone.
- **Unit of work.** An HTTP request, one LiveView or LiveComponent callback,
  or the queries that ran outside any callback. One query in each of three
  clicks is three units, not an N+1.
- **The values vary.** If every repeat has the same SQL and the same
  parameters, it is one query run several times, not an N+1: Sightline
  reports it as a [duplicate](duplicate-queries.md) instead.
- **Reads only.** Writes in a loop, transaction statements and reads that
  lock rows (`SELECT ... FOR UPDATE`, `FOR SHARE`) are never flagged.

## Where it happens in LiveView

| Where | Example |
| --- | --- |
| `mount` | `Enum.map(posts, &Repo.preload(&1, :comments))` |
| `handle_event` | looking up each item's author while handling a click |
| `render` | a function component that queries, used inside a `:for` |
| LiveComponent `update` | each instance of a component loading its own data |
| `handle_info` | reloading items one by one on a PubSub message |
| a `Task` | `Task.async` per item; Sightline credits the queries to the event that started the tasks |

## How to fix it

Sightline suggests a fix from the query's foreign key and your schemas'
associations.

- **"preload(:comments) on MyApp.Post"** means: load the association for the
  whole list at once.

  ```elixir
  posts = Repo.all(Post) |> Repo.preload(:comments)
  # or in the query
  posts = Repo.all(from p in Post, preload: [:comments])
  ```

- **A count or sum per item** gets the suggestion to load it for every owner
  in one query, grouped by the foreign key:

  ```elixir
  counts =
    Repo.all(
      from c in Comment,
        where: c.post_id in ^post_ids,
        group_by: c.post_id,
        select: {c.post_id, count(c.id)}
    )
    |> Map.new()
  ```

- **"consider preloading"** means several associations could be the one. A
  lookup by `authors.id` fits every schema that `belongs_to :author`. When
  the same unit of work read only one of those schemas' tables first,
  Sightline names it; otherwise it leaves the choice to you.

In LiveComponents, load data for all instances at once with
`update_many/1` (LiveView 0.20+) instead of `update/2`.

## When an N+1 is fine

Sometimes a loop of queries is what you want, for example in a rarely used
admin page. Add it to the ignore list (see
[Configuration](configuration.md#ignoring-findings)). It then leaves the
badge and the terminal but stays visible, marked as ignored, in the detail
view.
