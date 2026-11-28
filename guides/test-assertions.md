# Test assertions

Two ExUnit assertions keep query regressions out of your main branch.

```elixir
defmodule MyAppWeb.PostLiveTest do
  use MyAppWeb.ConnCase, async: true
  import Sightline.Assertions

  test "the post list runs no N+1", %{conn: conn} do
    {:ok, view, _html} = refute_n_plus_one(fn -> live(conn, ~p"/posts") end)
    assert_max_queries(2, fn -> render_click(view, "load_more") end)
  end
end
```

Both run the function you give them and return its result, so they wrap
`live/2`, `render_click/2` or any code.

## `refute_n_plus_one/2`

Fails when the function runs an [N+1](n-plus-one.md). The message names each
N+1 with its count, call site, unit of work, suggested fix and SQL:

```
Expected no N+1 queries, found 1:

N+1 query: 10 queries on "comments" from lib/my_app_web/live/post_live.ex:14 (MyAppWeb.PostLive.mount/3) in MyAppWeb.PostLive mount. Fix: preload(:comments) on MyApp.Blog.Post
  SELECT c0."id", c0."body", c0."post_id" FROM "comments" AS c0 WHERE (c0."post_id" = $1) ORDER BY c0."post_id"
```

## `assert_max_queries/3`

Fails when the function runs more than the given number of queries. The
message lists every query in order, grouped by unit of work, with its call
site.

Transaction statements (`begin`, `commit`, savepoints) are not counted: the
test sandbox turns transactions into savepoints, so the number of those
statements depends on the test setup.

## Which queries count

Only your test's. A query counts when it runs in the test process or in a
process started from it: the LiveViews `live/2` starts, the Tasks they
start, and Ecto's parallel preloads. Tests running at the same time with
`async: true` never see each other's queries.

A process started some other way, such as a GenServer started in `setup` and
allowed into the sandbox with `Ecto.Adapters.SQL.Sandbox.allow/3`, is not
counted.

## Options

Both take the same options as the [configuration](configuration.md), such as
`repos:`, `n_plus_one_threshold:` and `ignore:`. Options not given are read
from your app's `config :sightline`. An N+1 that matches the ignore list does
not fail `refute_n_plus_one`.

```elixir
refute_n_plus_one(fn -> render_click(view, "export") end,
  ignore: [call_site: {MyApp.Reports, :build}]
)
```

The assertions attach their telemetry handlers only while they run. They run
in dev and test; anywhere else they raise.
