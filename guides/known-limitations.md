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
- **Hints read the SQL.** The suggested fix comes from the query's text. Hand-written
  SQL, fragments or unusual joins can leave it at "consider preloading".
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
