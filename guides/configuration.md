# Configuration

Everything is optional. Set options in `config/dev.exs` (and
`config/test.exs` for the assertions):

```elixir
config :sightline,
  n_plus_one_threshold: 3,
  ignore: [table: "audit_logs"]
```

| Option | Default | What it does |
| --- | --- | --- |
| `:repos` | every repo, found as it starts | The repos to watch. |
| `:n_plus_one_threshold` | `3` | Runs of the same query from one line that make an N+1. At least 2. |
| `:ignore` | `[]` | Findings to leave out of the badge and the terminal. See below. |
| `:log_findings` | `true` | Log each finding in the terminal. |
| `:log_background` | `false` | Also log findings from background work (queries outside any request or LiveView). Off by default: see [known limitations](known-limitations.md). |
| `:enabled` | `true` | Attach in dev when the app starts. |
| `:max_units` | `200` | Units of work kept; older ones are dropped and counted. |
| `:max_queries_per_unit` | `1000` | Queries kept per unit; findings still count every query. |
| `:skip_modules` | `[]` | Modules that never count as a call site, such as your own wrappers around the repo. |
| `:otp_apps` | the repos' applications | The applications whose modules count as your code for call sites. |

`Sightline.Config` lists every option.

## Ignoring findings

Some N+1s and duplicates are accepted, for example in a rarely used admin
page. List them under `:ignore`. An ignored finding leaves the toolbar's
badge and the terminal warnings, and doesn't fail `refute_n_plus_one`. It
stays visible, marked as ignored, in the toolbar's detail view.

```elixir
config :sightline,
  ignore: [
    call_site: MyApp.Legacy,                    # every call site in a module
    call_site: {MyApp.Reports, :build},         # one function, any arity
    call_site: "lib/my_app/reports.ex:42",      # one line
    call_site: "lib/my_app/reports.ex",         # one file
    table: "audit_logs",                        # queries on a table
    live_view: MyAppWeb.AdminLive               # everything in a LiveView
  ]
```

A function rule also covers the anonymous functions written inside it, such
as the `fn` you pass to `Enum.map/2`.

## Who sees the toolbar

The toolbar shows the SQL your app runs, so it is shown only to requests
from the same machine (a loopback address such as `127.0.0.1` or `::1`).
Other clients get your pages without the toolbar, and `/__sightline` answers
them 403. This matters when the dev server listens on every interface, as it
often does in Docker or a devcontainer.

If you open the app through a container's port mapping, requests can arrive
from the container network's gateway rather than from a loopback address,
and the toolbar doesn't appear. Allow every client that can reach the
server with a plug option:

```elixir
plug Sightline.Plug, allow_remote: true
```

Queries are still captured, logged and checked by the assertions for every
client; the option only decides who gets the toolbar.

## Content Security Policy

If your app sends a Content Security Policy with nonces, `Sightline.Plug`
puts the page's nonce on the toolbar's script. It reads it from
`conn.assigns.csp_nonce`; if your app keeps it under another name, say so:

```elixir
plug Sightline.Plug, csp_nonce_assign: :script_nonce
```

The toolbar's styles need no `'unsafe-inline'`, and its requests go to your
app's own origin, so the policy needs `'self'` in `connect-src` (or in
`default-src`).

## Turning it off

Set `enabled: false` to keep Sightline from attaching in dev. To attach later
with other options, call `Sightline.attach/1`.
