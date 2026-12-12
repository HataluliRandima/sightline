# Known limitations

- **Processes that Sightline can't trace.** Work handed to a process that
  doesn't carry `$callers`, such as a GenServer cast or a PubSub message to
  another process, can't be traced back to the request or event that caused
  it. Its queries count as background work (below). In tests, they are not
  counted by the assertions.
- **Background work is grouped by idle time.** Queries outside any request or
  LiveView are grouped per process until it has been idle for 1 second
  (`:background_idle_ms`). A GenServer or state machine that handles several
  messages in a row ends up with all of them in one group, so separate
  events can look like an N+1 or a duplicate. That is why these findings are
  not logged by default (`log_background: true` logs them). The toolbar
  shows the units of the current page only, so it never shows background
  work; `Sightline.units/0` lists it.
- **No events for `handle_info`, `handle_async` or `handle_call`.** LiveView
  emits no telemetry for these callbacks. Their queries are grouped as the
  LiveView's queries "outside callbacks", one group per stretch between
  instrumented callbacks.
- **Deep call stacks.** Ecto captures 8 stack frames by default. If more than
  5 library frames sit between your code and the repo, the call site is not
  found. A function that ends with the repo call (`def list, do: Repo.all(Post)`)
  is reported at the line that called it, because the BEAM drops the frame of a
  call in tail position.
- **Hints read the SQL.** The suggested fix comes from the query's text, and
  names an association only when the query looks like one a preload would
  run: a single foreign-key condition, selecting rows. Anything else, such as
  hand-written SQL, a lookup with more conditions (including an
  association's own `where:` filter) or an existence check, says "consider
  preloading". A repeated aggregate (`count`, `MIN`) gets a grouped-query
  hint, which can be beside the point when each result depends on the
  previous write.
- **A shared helper is one call site.** The call site is the first frame in
  your code, so when a helper such as `Tasks.list_for(source, filter)` runs
  the query, every call to the helper counts as the same line. Three
  different lookups through the helper in one event can then show as an
  N+1. Add the helper to `:skip_modules` to report its callers instead.
- **Writes to joined tables.** A write ends a run of duplicate reads only
  when it writes the read's own table (`FROM`), not a table the read joins.
  Two equal counts over a join, with an update to the joined table between
  them, are still reported as a duplicate.
- **Raw SQL has no call site.** Ecto records no stack trace for
  `Repo.query/3` and other raw SQL, so these queries show an unknown call
  site and an unknown table, and N+1s on them are grouped by SQL alone.
- **Memory is bounded.** The toolbar keeps the last 200 units of work, and up
  to 1,000 queries per unit. Findings still count every query.
- **A strict Content Security Policy** without `'self'` in `script-src` blocks
  the toolbar's script.
- **CSS that targets the toolbar itself** (`sightline-toolbar { display: none }`)
  can hide it. The toolbar is shielded from your app's general styles, not
  from rules written against it.
- **Requests whose router pipeline raised.** Phoenix reports no end for such
  a request. `Sightline.Plug` closes it as failed when the next request on the
  same connection starts, so it may show as running until then.
