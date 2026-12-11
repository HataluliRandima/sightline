# Sightline

**Bullet for Phoenix, built for LiveView, with a toolbar and test assertions.**

Sightline is a dev-only Phoenix toolbar that shows the Ecto queries behind every
LiveView event and flags N+1 queries with the exact line to fix, plus ExUnit
assertions (`assert_max_queries`, `refute_n_plus_one`).

![Sightline in a LiveView app: the bar, the live timeline, and an N+1 shown as one row with its line of code and fix](docs/images/demo.gif)

<sub>Recorded from the quick-start app (`test/quickstart`) with `scripts/demo.sh`.</sub>

> **Status: beta.** 0.1 is the first release. Detection was checked on two
> open-source LiveView apps; what it still gets wrong is listed in
> [known limitations](guides/known-limitations.md).

- Product spec: [SPEC.md](SPEC.md) (copy of the canonical spec)
- Design decisions and evidence: [DESIGN.md](DESIGN.md)

## Quick start

<!-- The quick-start test (test/sightline/quickstart_test.exs) builds an app
     from the two code blocks marked below. -->

1. Add the dependency to `mix.exs`, for dev and test:

<!-- quickstart:dep -->
```elixir
{:sightline, "~> 0.1", only: [:dev, :test]}
```

2. Add the plug to your endpoint, inside the `if code_reloading? do` block:

<!-- quickstart:plug -->
```elixir
plug Sightline.Plug
```

3. Run `mix deps.get` and `mix phx.server`, and open any page.

The toolbar appears at the bottom left of every page. Each N+1 is also logged
in the terminal, once per request or LiveView event. To see the line of each
query, turn on Ecto's stack traces for your repo in `config/dev.exs`:

```elixir
config :my_app, MyApp.Repo, stacktrace: true
```

Sightline only attaches in dev. In test, only the assertions below attach,
and only while they run. Anywhere else it does nothing and logs one warning.

The toolbar is shown only to requests from your own machine. If you open the
app through Docker's port mapping and the toolbar doesn't appear, see
[Who sees the toolbar](guides/configuration.md#who-sees-the-toolbar).

## Test assertions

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

Only the calling test's queries are counted, also with `async: true`. A
failure lists the queries with their call sites:

```
Expected no N+1 queries, found 1:

N+1 query: 10 queries on "comments" from lib/my_app_web/live/post_live.ex:14 (MyAppWeb.PostLive.mount/3) in MyAppWeb.PostLive mount. Fix: preload(:comments) on MyApp.Blog.Post
  SELECT c0."id", c0."body", c0."post_id" FROM "comments" AS c0 WHERE (c0."post_id" = $1) ORDER BY c0."post_id"
```

Set `stacktrace: true` in the repo's config to get call sites. The
assertions need Sightline in the test environment too:
`{:sightline, "~> 0.1", only: [:dev, :test]}`.

## Development

```sh
mix deps.get
mix test                          # SQLite, no services needed
scripts/db.sh up                  # Postgres and MySQL in Docker
SIGHTLINE_DB=postgres mix test
SIGHTLINE_DB=mysql mix test
scripts/matrix.sh                 # every locally installed Elixir/OTP pairing

# the toolbar in a real browser (Node is test tooling only)
npm ci --prefix test/browser
(cd test/browser && npx playwright install chromium)
mix test --only browser           # SIGHTLINE_CHROME=/path/to/chrome to use your own

# the README quick start, built as a real app and booted in dev and prod
mix test --only quickstart
scripts/demo.sh                   # re-records docs/images/demo.gif from that app
```

Version pins for the compatibility matrix (NFR4): `SIGHTLINE_LV=0.20|1.0|1.1|1.2`,
`SIGHTLINE_ECTO_SQL=3.10`. Remove `mix.lock` (or use a separate build root)
when pinning.

## License

MIT
