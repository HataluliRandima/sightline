# Quick start

Sightline needs two lines in a Phoenix app.

1. Add the dependency to `mix.exs`, for dev and test:

   ```elixir
   {:sightline, "~> 0.1", only: [:dev, :test]}
   ```

2. Add the plug to your endpoint, inside the `if code_reloading? do` block:

   ```elixir
   plug Sightline.Plug
   ```

Run `mix deps.get` and `mix phx.server`, then open any page. The toolbar
appears at the bottom left.

## Call sites

To see the line of code that ran each query, turn on Ecto's stack traces for
your repo in `config/dev.exs`:

```elixir
config :my_app, MyApp.Repo, stacktrace: true
```

Without it, Sightline still counts and groups queries. Call sites then show
as unknown, with a reminder to turn stack traces on.

## What you see

- **The bar.** It shows the number of queries the page ran, their total
  database time, and a warning count. The page here means the HTTP request
  that rendered it plus every LiveView on it.
- **The timeline.** Click the bar to see each unit of work as it happens: the
  request, each LiveView `mount`, `handle_params`, `handle_event` and
  `render`, LiveComponent `update` and `handle_event`, and queries that ran
  outside any callback, such as in `handle_info`.
- **The detail.** Click a unit to see its queries in order, with formatted
  SQL, timings, row counts and the line each one came from. An N+1 shows as
  one row with its count, such as "× 10".
- **The terminal.** Each N+1 and duplicate query is logged once per unit of
  work:

  ```
  [warning] Sightline: N+1 query: 10 queries on "comments" from lib/my_app_web/live/post_live.ex:14 (MyAppWeb.PostLive.mount/3) in MyAppWeb.PostLive mount. Fix: preload(:comments) on MyApp.Blog.Post
  ```

## Opening call sites in your editor

Set `PLUG_EDITOR`, as for Phoenix's error page, and call sites become links:

```sh
export PLUG_EDITOR="vscode://file/__FILE__:__LINE__"
```

Without it, each call site has a Copy button for `file:line`.

## Where Sightline runs

| Environment | What Sightline does |
| --- | --- |
| dev | Attaches when the app starts and shows the toolbar. |
| test | Attaches nothing, except while one of its [assertions](test-assertions.md) runs. |
| anything else | Attaches nothing, shows nothing, and logs one warning when it starts. |

The environment is your app's Mix environment. A release has no Mix and
counts as production.

Next: [Test assertions](test-assertions.md) · [Configuration](configuration.md)
