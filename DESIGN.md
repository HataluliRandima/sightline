# Sightline design decisions

Answers to the spec's blocking open questions ([SPEC.md](SPEC.md), "Open
questions"), each checked against the real package source, not memory. Package
sources were fetched with `mix hex.package fetch <pkg> <version> --unpack` on
2026-11-27. Paths below are relative to each unpacked package.

Versions read: phoenix_live_view 0.20.0 through 0.20.17 (every patch release),
1.0.0, 1.0.17, 1.1.0, 1.1.20, 1.2.15 (latest); ecto 3.9.6, 3.10.0, 3.13.0;
ecto_sql 3.9.2, 3.10.0, 3.11.0, 3.12.0, 3.13.5, 3.14.0 (latest); phoenix
1.7.0, 1.8.1; phoenix_live_reload 1.6.0.

## Summary

| Question | Answer | Consequence |
| --- | --- | --- |
| Which LiveView callbacks emit telemetry? | `mount`, `handle_params`, `handle_event` (LiveView) and `handle_event` (LiveComponent) in every version from 0.20.0 to 1.2.15. LiveComponent `update` and LiveView `render` from **0.20.2**. **No event for `handle_info`, `handle_async` or `handle_call`** in any version. | FR6 is achievable as written on 0.20.2+. `handle_info` work can only land in "Other", which FR6 already allows. |
| Which Ecto SQL version added `stacktrace`? | **Ecto 3.8.0 and Ecto SQL 3.8.0** (both 2022-04-26). | Does not constrain NFR4; the 3.10 floor stays. |
| What does the stacktrace give? | `:erlang.process_info(self(), :current_stacktrace)` taken in the calling process, so it is truncated to the VM's `backtrace_depth`, **default 8 frames**. | FR8 can fail on deep call stacks. Measure in step 1 (see "Risks found"). |
| How does the toolbar get data without the app's LiveSocket? | Server-Sent Events served by Sightline's own plug, consumed with the browser's native `EventSource` inside the shadow DOM. | No `socket` line in the endpoint, no route in the router, no dependency on the app's `phoenix.js` or LiveView JS version. |
| Is `sightline` free on Hex? | **Yes**: `mix hex.info sightline` returns "No package with name sightline". GitHub search for `sightline` in Elixir returns 0 repositories. | Claim it with a 0.0.1 placeholder when you are ready (needs your Hex account). |
| Is phoenix_profiler active again? | **No.** Latest Hex release 0.2.1 (2023-01-26); `mcrumm/phoenix_profiler` last pushed 2023-07-12. | The differentiation table stands. |

## 1. LiveView telemetry events

Emission sites, from `grep ':telemetry.span\|:telemetry.execute'` over `lib/`:

| Event (span: `:start`, `:stop`, `:exception`) | 0.20.0–0.20.1 | 0.20.2–0.20.17 | 1.0.x | 1.1.x | 1.2.15 | Emitted in |
| --- | --- | --- | --- | --- | --- | --- |
| `[:phoenix, :live_view, :mount]` | yes | yes | yes | yes | yes | `utils.ex` |
| `[:phoenix, :live_view, :handle_params]` | yes | yes | yes | yes | yes | `utils.ex` |
| `[:phoenix, :live_view, :handle_event]` | yes | yes | yes | yes | yes | `channel.ex` |
| `[:phoenix, :live_component, :handle_event]` | yes | yes | yes | yes | yes | `channel.ex` |
| `[:phoenix, :live_component, :update]` | **no** | yes (1 site) | yes (3 sites) | yes (3 sites) | yes (3 sites) | `diff.ex` |
| `[:phoenix, :live_view, :render]` | **no** | yes | yes | yes | yes (+ `diff.ex`) | `channel.ex` |
| `[:phoenix, :live_component, :destroyed]` (execute) | no | no | no | yes | yes | `channel.ex` |

0.20.0 and 0.20.1 were checked individually: they have neither the
`live_component, :update` span (`diff.ex`) nor the `live_view, :render` span
(`channel.ex`); 0.20.2 is the first release with both.

Start metadata (identical in 0.20.0 and 1.2.15):

- `mount`: `%{socket, params, session, uri}`
- `handle_params`: `%{socket, params, uri}`
- `handle_event`: `%{socket, event, params}`
- LiveComponent `handle_event`: `%{socket, component, event, params}`
- LiveComponent `update`: `%{socket, component, assigns_sockets}` (one span
  per component module per render, covering a batch of component instances)

All spans run synchronously in the process that executes the callback: the
HTTP request process for the disconnected (dead) render, the LiveView process
once connected. `socket.transport_pid` is `nil` in the dead render.

HTTP requests: Phoenix emits `[:phoenix, :router_dispatch, :start | :stop |
:exception]` itself (`phoenix/router.ex`, 1.7.0 and 1.8.1), wrapping the router
pipelines and the dispatched plug, which includes the LiveView dead render. It
does not depend on the app's `Plug.Telemetry` configuration, unlike
`[:phoenix, :endpoint, ...]`. Queries in endpoint plugs before the router are
outside it.

**Decision.** Units of work are opened and closed by these spans: request
(`router_dispatch`), LiveView `mount`, `handle_params`, `handle_event`,
LiveComponent `update` and `handle_event`. Spans nest (a dead `mount` inside a
request), so each process keeps a stack. Queries in a LiveView process outside
any span (`handle_info`, `handle_async`, `handle_call`, `terminate`) go to an
"Other" unit for that LiveView, one per gap between instrumented callbacks.

## 2. Ecto query telemetry and `stacktrace`

- `[app, :repo, :query]` (prefix = the repo's `:telemetry_prefix`) carries
  measurements `idle_time`, `queue_time`, `query_time`, `decode_time`,
  `total_time` (native units, each may be absent) and metadata `type`, `repo`,
  `result`, `params`, `cast_params`, `query`, `source`, `stacktrace`,
  `options` (`ecto/lib/ecto/repo.ex`, 3.13.0; 3.10.0 is the same apart from
  the `:telemetry_options` doc line).
- `stacktrace: true` was introduced in Ecto 3.8.0 and Ecto SQL 3.8.0
  (`ecto/CHANGELOG.md`: "[Ecto.Repo] Allow `stacktrace: true` so stacktraces
  are included in telemetry events and logs"; `ecto_sql/CHANGELOG.md`:
  "Optionally log last known call, publish stacktrace in telemetry"). Ecto SQL
  3.13.0 added `:log_stacktrace_mfa`, which affects logs only.
- Capture point: the internal `tuplet/2` function of Ecto's repo supervisor calls
  `:erlang.process_info(self(), :current_stacktrace)` in the calling process
  when the option is on (`ecto/lib/ecto/repo/supervisor.ex`, 3.9.6 through
  3.13.0).
- Parallel preloads keep the caller's stacktrace: the preloader receives the
  already-built tuplet and passes it into `Task.async_stream`
  (`ecto/lib/ecto/repo/preloader.ex`, 3.13.0). FR8 therefore works for FR7's
  parallel-preload case.
- `[:ecto, :repo, :init]` is emitted whenever a repo starts, with `repo` and
  `opts` (3.9.6, 3.10.0, 3.13.0). Sightline starts before the host app, so it
  can discover repos and their prefixes from this event; an explicit `repos:`
  option covers repos started before Sightline attached (tests).

**Decision.** Record call sites from `metadata.stacktrace`. The "app's own
modules" are the modules whose `:application.get_application/1` is one of the
host OTP apps (configurable), so dependency frames such as Ecto's and
Phoenix's are skipped.

## 3. Toolbar transport

Prior art: `Phoenix.LiveReloader` injects an iframe in `register_before_send`
and needs its own `socket "/phoenix/live_reload/socket"` line in the endpoint
(`phoenix_live_reload/lib/phoenix_live_reload/live_reloader.ex`, 1.6.0).

| Option | Extra setup lines | Shares app JS/LiveSocket | Verdict |
| --- | --- | --- | --- |
| Own Phoenix socket + channel | a `socket` line in the endpoint (breaks FR1's two lines) | needs `phoenix.js`, version coupling | rejected |
| LiveView in an iframe | a route in the router | separate page, but coupled to the app's LiveView JS version | rejected |
| **SSE from Sightline's plug** | none: the FR1 plug serves `/__sightline/*` | no: native `EventSource`, plain JS in the shadow DOM | **chosen** |

The plug (FR1, code-reloading block) injects the toolbar tag with a page token
and serves the static JS/CSS and an `text/event-stream` endpoint. The dead
render and the connected LiveView share `socket.id`, which links the page to
its LiveView process. To verify in step 4: heartbeats keep the stream open
under both Bandit and Cowboy idle timeouts, and the HTTP/1.1 six-connections-
per-host limit with many open tabs.

## 4. Capture architecture (step 1)

```mermaid
flowchart LR
  subgraph Host["Host processes (request, LiveView, Task)"]
    S["span start/stop handlers<br/>push/pop unit stack (pdict)<br/>ETS: pid -> current unit"]
    Q["repo query handler<br/>unit = ETS(self) or ETS($callers)<br/>copy small fields, phash2(params)"]
  end
  S -- "send (shed if over cap)" --> C
  Q -- "send (shed if over cap)" --> C
  C["Collector GenServer<br/>ring of 200 units<br/>1,000 queries per unit<br/>drop counters"]
```

- Attribution is decided in the querying process at query time (one ETS lookup
  for `self()`, then for each pid in `$callers`), so it does not depend on
  message order between different senders. The collector accepts a query for a
  unit it has not seen yet and fills the unit in when its start arrives.
- Handlers send only small terms: SQL (length-capped), repo, source, row
  count, times, a hash of params (for FR13 duplicates; params themselves are
  not kept, NFR5), the unit key, and the raw stacktrace (at most
  `backtrace_depth` frames). Call-site resolution runs in the collector (NFR3).
- Load shedding (NFR2): a `:counters` slot counts in-flight messages; a handler
  drops and counts instead of sending when it exceeds the cap. No
  `Process.info(collector, :message_queue_len)` from host processes.
- Every handler body is wrapped so that it cannot raise into `:telemetry`
  (FR3).

## 5. Spec decisions and measured findings

Decided with the spec owner on 2026-11-27 and accepted into the canonical
doc (rev 22):

- **NFR4:** LiveView floor raised to 0.20.2. 0.20.0 and 0.20.1 instrument
  neither LiveComponent `update` nor LiveView `render`.
- **FR6:** LiveView `render` is a unit of work. Function components or helpers
  that query from templates run inside it (fixture scenario P7).

Measured in step 1. Every item below has a test in
`test/sightline/call_site_test.exs` or `test/fixture_test.exs`.

1. **Stack depth.** Ecto's stacktrace comes from
   `process_info(self(), :current_stacktrace)` and is cut at the VM's
   `backtrace_depth`, 8 by default in dev. Ecto uses the top 2 frames
   (`tuplet/2` and the generated `MyApp.Repo` function). So at depth 8 the app
   frame survives **up to 5 non-app frames** between the app's code and the
   repo call. That is the same on every local matrix cell: Elixir
   1.15/OTP 26 with LiveView 0.20 and Ecto SQL 3.10, Elixir 1.17/OTP 27 with
   LiveView 1.0 and 1.1, and Elixir 1.20/OTP 29 with LiveView 1.2. A direct
   repo call, a `Repo.preload` and a parallel preload need 0. Wrapper-heavy
   setups (data loaders, repo wrapper modules in deps) can exceed 5; the query
   then reports `:no_app_frame`. ExUnit raises `backtrace_depth` to 20 for
   tests, so the probe sets 8 explicitly.
2. **Tail calls.** When the repo call is the last expression of a function,
   the BEAM replaces that function's frame. The reported call site is then the
   caller's line. For `def list_posts, do: Repo.all(Post)` that is the line
   that calls `list_posts/0`. The finding still points at a real line of the
   app, but not always the line containing `Repo`.
3. **Tasks.** A `Task.async(fn -> Repo.aggregate(...) end)` makes the query as
   the function's tail call, so the Task's stack has no app frame at all
   (fixture P5). Sightline then names the Task's function from its
   `$initial_call` (module and `-handle_event/3-fun-0-`-style name), without a
   line. That fallback applies only to child processes. A LiveView sets its own
   `$initial_call` to `mount/3`, which would be a wrong call site.
4. **Recursion.** The BEAM collapses consecutive frames with the same return
   address, so a recursive chain counts as one frame. This only mattered for
   the probe's design.

5. **Memory (FR9).** In a 30-minute soak (about 997,000 driven actions, 1.4
   million units dropped at the cap), Sightline's processes and table peaked
   at 4.9 MB in every quarter, with 0 shed messages and 0 handler failures. The
   VM's total grew at the same rate with Sightline detached, so that growth is
   test scaffolding. Raw output and the baseline comparison are in
   [bench/results](bench/results/README.md).

Proposed FR8 wording, for the owner to decide: "With the repo's
`stacktrace: true`, each query shows the innermost frame in the app's own
modules as file, line and function. A repo call in tail position is reported
at its caller's line. When the stacktrace holds no app frame, the query names
the child process's function without a line, or says no app frame was found."
Raising `backtrace_depth` by default is not needed for the fixture's patterns.
`skip_modules` lets apps mark their own wrapper modules.

## 6. Analysis (step 2)

FR11–FR13 run in the collector, never in the host processes (NFR3). Each unit
keeps running tallies (`lib/sightline/analysis.ex`), updated as each query arrives;
findings are read from them when units are handed out.

```mermaid
flowchart LR
  Q[query from a handler] --> C[classify SQL: statement kind + fingerprint, cached per SQL string]
  C -->|read| G["groups: {repo, fingerprint, call site} => count"]
  C -->|read| D["duplicates: {repo, SQL, params hash} => count"]
  C -->|write / transaction / other| X[not analysed]
  G -->|count reaches threshold| H[FR12 hint, worked out once]
  G --> F[findings]
  D --> F
```

**Fingerprint (FR11).** One pass over the SQL text. String, number and
boolean literals and every adapter's placeholders (`$1`, `?`, `?1`) become `?`.
Quoted identifiers are kept. Comments are dropped and whitespace collapses.
Then lists of placeholders collapse, so `IN (?,?,?)` matches `IN (?)`.
Results are cached per SQL string, since Ecto reuses its SQL strings; the cache
is cleared at 4,096 entries.

**Counting.** Every query is tallied, including those past the per-unit query
cap, so a 5,000-query loop is reported as 5,000 even though 1,000 queries are
kept (FR9). Each tally map is capped at `max_queries_per_unit` keys, and
anything past that is counted as `untracked`. The tallies stay in the
collector; units handed out carry only the findings.

### Spec decisions (2026-11-28)

Decided with the spec owner and accepted into the canonical doc (rev 32):

1. **Reads only.** Only `SELECT` and `WITH` statements can be N+1s or
   duplicates. Writes in a loop (fixture N6) are often intentional, for
   example one changeset per row, and FR12's preload hint cannot fix them.
   Transaction statements (`begin`, `commit`, savepoints) are queries in
   Ecto's telemetry too, so without this rule every loop of
   `Repo.transaction` would be flagged.
2. **An N+1 absorbs its duplicates.** P2 looks up 3 authors 10 times: the 10
   lookups are one N+1, and 7 of them also repeat an earlier lookup exactly.
   A duplicate group whose runs all come from flagged N+1 groups is not
   reported again; the N+1 finding counts those runs in `repeats`. A
   duplicate that also runs from anywhere else is still reported.
3. **No call site: group by fingerprint alone.** With no `stacktrace: true`,
   or no app frame on the stack, the query's call site is `nil`, and those
   queries are grouped by `{repo, fingerprint}`. The finding says the call
   site is unknown (`call_site: nil` and the reason in `call_site_status`).
   This keeps detection working out of the box, for example in tests, at the
   cost of grouping repeats from different lines (pagination, N3). The fixture
   covers this with P9.

### FR12 hints

For an N+1, Sightline reads the columns the `WHERE` clause compares with `=`
or `IN`, resolves each column's table through the `FROM`/`JOIN` aliases, and
looks them up in an index of every loaded schema's associations
(`lib/sightline/schemas.ex`):

| Association | Indexed by | Fixture example |
| --- | --- | --- |
| `has_many`, `has_one` | related table, related key column | `comments.post_id` → `Post.comments` (P1) |
| `belongs_to` | related table, related key column (usually `id`) | `authors.id` → `Post.author`, `Comment.author` |
| `many_to_many` | join table, owner join column | `posts_tags.post_id` → `Post.tags` |

- **One candidate:** it is named, for example "`preload(:comments)` on
  `Fixture.Post`".
- **Several candidates:** a lookup by `authors.id` fits every schema that
  belongs to `Author`. Sightline keeps the candidates whose own table was read
  earlier in the same unit, because a loop walks rows loaded before it. If
  exactly one is left, it is named: P6 reads `posts` and then each author, so
  the hint is `Post.author`.
- **Otherwise the match is uncertain:** the hint says "consider preloading"
  and names none, as FR12 asks. The candidates are kept in the finding's data.
  In the fixture this applies to P2, P3, P4, P7 and P9, whose units read only
  `authors`.
- **Repeated aggregates:** for a query such as `SELECT count(*) ... WHERE
  post_id = ?` (P5), a preload is the wrong fix. The hint suggests loading the
  association for every owner in one query grouped by the foreign key.
  FR12 doesn't mention this case.

The index covers loaded modules only (`:code.all_loaded/0`). In dev, a schema
loads the first time it is used, and the parent schema of a loop has loaded
its rows already. A hint is worked out once per N+1 group, when the group
first reaches the threshold. The index is rebuilt at most every 5 seconds, so
it follows code reloads. Modules that only look like schemas, and raise when
asked, are skipped.

## 7. Terminal warnings and test assertions (step 3)

### Terminal warnings (FR25)

The collector logs each finding as one `warning` line. The line names the
count, table, call site, unit of work and fix:

```
[warning] Sightline: N+1 query: 10 queries on "authors" from lib/my_app_web/live/post_live.ex:42 (MyAppWeb.PostLive.handle_event/3) in MyAppWeb.PostLive handle_event "load_authors". Fix: consider preloading
```

- **When a unit logs.** A unit with a span (request, LiveView or
  LiveComponent callback) logs when the span stops. Its findings are final
  then, so the line carries the full count. An "outside callbacks" or
  background unit has no end, so it logs once its queries have been quiet for
  250 ms.
- **Once per unit (FR25).** Each unit remembers the findings it has logged,
  and a finding is never logged twice for the same unit. Queries that reach
  the unit later, such as children finishing after the callback returned, can
  add new findings but do not repeat old ones.
- **Turning it off.** `log_findings: false` turns logging off. Sightline's own
  test suite does this, and its FR25 tests turn it back on.

### Test assertions (FR23)

`Sightline.Assertions.assert_max_queries/3` and `refute_n_plus_one/2` use a
separate, test-only capture (`lib/sightline/recorder.ex`), not the collector.

```mermaid
sequenceDiagram
  participant T as test process
  participant R as Recorder (GenServer)
  participant H as handlers (in LiveView, Task, ... processes)
  T->>R: start: register {test pid, ETS table}; attach handlers if first
  T->>T: fun.() (live/2, render_click/2, ...)
  H->>H: query: is self() or a $callers entry a registered test? write raw query to its table
  T->>R: stop: unregister; detach handlers if last
  T->>T: build queries, analyse per unit, pass or raise
```

- **FR2 in tests.** Handlers are attached only while at least one assertion
  runs. The recorder counts the active recordings and monitors each test
  process, so a test that dies mid-assertion still detaches them. Its handler
  ids are separate from the dev capture's, so `Sightline.detach/0` never
  removes them.
- **Isolation under `async: true`.** A query is recorded for a test only when
  its process, or a process in its `$callers` chain, is that test. Measured on
  every matrix cell: `live/2` starts the LiveView with the test in
  `$callers`, and Tasks add the LiveView in front of it. The dead render runs
  in the test process itself.
  - The test proves this with two async modules asserting exact counts at the
    same time, and with a sandbox-allowed process that queries during an
    assertion without being counted.
  - Breaking the filter on purpose makes those tests fail, with 39 and 242
    queries counted against limits of 1 and 12.
- **Units of work, as in dev.** The recorder tracks spans the way the dev
  capture does: a per-process stack in the process dictionary, with the
  current unit written into the recording's table. A child finds its parent's
  unit through `$callers`. N+1s are therefore judged per unit (FR11): one
  query in each of three `render_click/2` calls is not an N+1.
  - Queries the test process runs directly, or through children outside any
    callback, form one "test" unit.
  - A LiveView that mounted before the assertion began is recognised by its
    `$initial_call` (`{View, :mount, 3}`), so its `handle_info` queries form
    its "outside callbacks" unit.
- **What `assert_max_queries` counts.** Reads and writes, but not transaction
  statements (`begin`, `commit`, savepoints). The sandbox turns transactions
  into savepoints, so counting those statements would make limits depend on
  the test setup.
- **Failure messages (FR23).**
  - `assert_max_queries`: every query in order, grouped by unit of work, with
    its SQL and call site. The list stops after 50 queries and says how many
    more there were.
  - `refute_n_plus_one`: each N+1 as its FR25 line plus its SQL.
- **Defaults.** The repos watched are every repo running under a name
  (`Ecto.Repo.all_running/0`, since Ecto 3.6.2). The app's own modules are
  the applications of the repos that ran queries. Both can be set as options.

## 8. Toolbar (step 4)

```mermaid
sequenceDiagram
  participant B as browser
  participant P as Sightline.Plug (endpoint, before the router)
  participant C as collector
  B->>P: GET /posts
  P->>P: page id in conn.private; request unit gets it (router_dispatch)
  P-->>B: HTML + <sightline-toolbar data-page> + toolbar.js before </body>
  B->>P: GET /__sightline/events?page=..&sockets=<LiveView root ids>
  loop every 200 ms
    P->>C: changes(since, filter)
    C-->>P: changed unit summaries
    P-->>B: event: units
  end
  B->>P: GET /__sightline/units/<id> (on click)
  P-->>B: queries in order, N+1 rows collapsed
```

### Which units belong to the page (FR17)

The bar shows the request that rendered the page and every unit of the
LiveViews on it.

- **The request.** The plug gives each HTML page an id and puts it in
  `conn.private`, before the router runs. The request unit copies it from the
  `router_dispatch` metadata.
- **The LiveViews.** Every unit of a LiveView carries the LiveView's
  `socket.id`, which is the `id` of its root element in the page. Measured:
  this holds for the disconnected mount, `handle_params`, `handle_event`,
  `render`, LiveComponent `update` and `handle_event`, and "outside
  callbacks" units. The toolbar reads the ids of the page's
  `[data-phx-session]` elements and passes them to the stream. It watches
  the DOM, and when live navigation changes those ids it reconnects with the
  new ones.

FR1 used to ask for an `on_mount` hook as well. Nothing needs one (step 5's
quick-start test confirms it, section 9), and it was removed from the spec:
the page and its LiveViews are linked without it. Step 5 should confirm
this before the hook is added.

### Transport (FR18)

Server-Sent Events, served by the plug from the request process that asked
for them (section 3).

- **Polling, not subscribers.** That process asks the collector every
  200 ms for the page's units that changed since the last answer. Each change
  to a unit bumps a version counter in the collector, so an answer carries
  only what changed. The collector keeps no subscriber list, and an open
  toolbar costs one small call per poll.
- **Closed connections.** A comment line every 15 s finds a closed
  connection while nothing changes. The process ends on the first write that
  fails.
- **Summaries, then detail on demand.** The stream carries summaries only.
  A unit's queries are fetched when it is opened (`/__sightline/units/<id>`).
- **Measured.** In the browser tests, a new `handle_event` appears in the
  timeline 188–194 ms after the click (FR18 allows 1 s). That was on Chrome
  151 locally, on the run of 2026-11-28.

### Detail view and editor links (FR19, FR20)

- **Rows.** Queries appear in execution order. The queries of an N+1 collapse
  into one row at the place of the first, marked with the N+1's count
  ("× 10"). That count includes queries past the per-unit cap. The row
  expands to the queries that were kept, and duplicates are marked on their
  rows.
- **SQL layout.** One clause per line, with `AND`/`OR` indented. Quoted text
  is left alone.
- **Editor links.** They use `PLUG_EDITOR` exactly as `Plug.Debugger` does:
  `__FILE__` is the absolute path, `__RELATIVEFILE__` the path as compiled,
  and `__LINE__` the line. The variable is read on each request. Without it,
  each call site has a Copy button for `file:line`.

### Isolation (FR22)

- **CSS.** The toolbar renders in an open shadow root and adds no stylesheet
  to the page.
  - Found in the browser tests: a page rule such as
    `* { font-family: ... !important }` still matches the host element, and
    inherited properties (font, color, line height, letter spacing) flow into
    the shadow root from there.
  - So the host element only positions the toolbar, and a wrapper inside the
    shadow root sets every inherited property itself.
  - The tests compare the toolbar's computed styles under that kind of CSS
    with the plain page's. They also compare the app's styles, boxes and
    stylesheets with and without the toolbar.
- **JavaScript.** The toolbar is a separate script that defines one custom
  element and no globals. It uses its own `EventSource` and never touches the
  app's LiveSocket. Every callback is guarded, so an error shows "toolbar
  error" in the bar and goes no further.
  - The tests check that the app's LiveView keeps working in two cases: with
    a toolbar script that throws when it loads and later from a timer, and
    with garbage on the toolbar's stream. In the second case the page records
    no uncaught error at all.

### Accessibility (NFR7)

- **Keyboard.** Every control is a native button.
  - The bar sets `aria-expanded`. Opening the panel moves focus to the newest
    unit, and opening a unit moves it to Back.
  - Escape closes the detail, then the panel, and returns focus to where it
    came from.
  - New units arriving do not take the focus away.
- **Themes.** Light and dark follow `prefers-color-scheme`. The browser tests
  measure the WCAG contrast of the bar, timeline, heading and badge text in
  both themes, and require at least 4.5:1.

### Browser tests

They live in `test/sightline/browser_test.exs`, tagged `:browser` and
excluded by default.

- **Setup.** The test starts the fixture app on Bandit, with Phoenix's and
  LiveView's own JavaScript and a real LiveSocket. It then runs one Playwright
  check from `test/browser/toolbar.mjs` per ExUnit test.
- **Node.** Node and Playwright are test tooling only, pinned in
  `test/browser/package-lock.json`. CI installs the browser that matches.
  Locally, `SIGHTLINE_CHROME` can point to an installed Chromium.

## 9. Setup, safety and configuration (step 5)

### Which environment (FR1, FR2)

| Environment | On start | `attach/1` | Assertions | `Sightline.Plug` |
| --- | --- | --- | --- | --- |
| dev | attaches (unless `enabled: false`) | allowed | allowed | injects the toolbar |
| test | nothing | allowed | attach while they run | does nothing until attached |
| anything else | nothing; logs one warning | refused (`{:error, :not_in_this_environment}`) | refused (raise) | does nothing |

The environment is the app's Mix environment, read at run time (`Mix.env()`
while Mix runs: `mix phx.server`, `iex -S mix`, `mix test`). A release does
not include Mix, and counts as prod.

**Found by the quick-start test:** my first version read `Mix.env()` at
compile time, assuming dependencies are compiled in the app's environment.
They are compiled into the app's environment's `_build` directory, but Mix
compiles every dependency with `Mix.env()` set to `:prod` (the `:env` option
of a dependency, default `:prod`). The dev app built from the README then saw
`:prod` and showed no toolbar. No unit test could have caught it, because
Sightline's own suite compiles Sightline as the project, not as a dependency.

### Setup is the dependency and one plug (FR1)

`test/quickstart` is a small Phoenix app (Bandit, SQLite, one LiveView with
an N+1 in `mount` and another behind a button). `test/sightline/quickstart_test.exs`
copies it, puts in the dependency and plug lines exactly as README.md's quick
start has them, and boots it:

- **Dev, with the dependency limited to `only: [:dev, :test]`.** Chromium
  opens the page and the toolbar shows the page's 12 queries and 2 warnings.
  A click on the LiveView's button shows its event with "× 5" and
  "preload(:comments) on Quickstart.Post". The app's own terminal logs the 3
  N+1 warnings with call sites. No `on_mount` hook is used, so FR1's hook is
  removed from FR1 (accepted into the spec, rev 42).
- **Prod, with the dependency wrongly left in for every environment.** No
  handler is attached before or after `Sightline.attach([])`, which returns
  `{:error, :not_in_this_environment}`. The plug sets no page id and answers
  404 under `/__sightline`. The real page has no toolbar, the assertions
  raise, and starting logs exactly one warning.

### Failures stay inside Sightline (FR3)

| Where | What happens on an error | Test |
| --- | --- | --- |
| span, query and repo-discovery handlers (dev) | caught, counted, logged once per handler; never detached | `fault_injection_test.exs` |
| assertion handlers (test) | the same, through the same guard | `fault_injection_test.exs`, `assertions_test.exs` |
| collector, per message | caught, counted, logged once; units kept; in-flight count stays balanced | `fault_injection_test.exs` |
| collector or tables process lost | handlers drop their work; processes restart; capture resumes | `safety_test.exs`, `fault_injection_test.exs` |
| page injection, stale-request cleanup | rescued; the page or request goes on untouched | `fault_injection_test.exs`, `toolbar_test.exs` |
| start-up (`lib/sightline/setup.ex`) | logged; the app starts anyway | `setup_test.exs` |
| toolbar JavaScript | caught inside the toolbar; the app's LiveSocket keeps working | `browser_test.exs` |

**Found by the fault-injection tests: supervisor intensity.** With
`Supervisor`'s default restart intensity (3 restarts in 5 s), a few process
failures close together stopped `Sightline.Supervisor`, and with it the
`:sightline` application. In the test suite that showed up as cascades of
dozens of failures. In an app that runs Sightline as a permanent
application, it would have stopped the app. Sightline's supervisor now allows
100 restarts in 10 s. Ten full runs in a row passed afterwards.

**Stale requests.** When a router pipeline raises, Phoenix emits no end for
the request (section 10). `Sightline.Plug` runs at the start of every
request, in the connection's process. If that process still holds open
units from an earlier request, it clears them and closes them as
`:exception`, so the new request does not nest under them. The test checks
this with a planted pipeline crash, and fails when the cleanup is turned off.

### Ignoring findings (FR26)

- **Rules.**
  - `call_site:` takes a module, `{module, function}` (any arity, including
    the anonymous functions written inside it), `"file:line"` or `"file"`.
    Relative and absolute paths both match.
  - `table:` takes a table name.
  - `live_view:` takes the unit's LiveView module.
- **Effect.** A finding that matches is marked `ignored`. It leaves the
  badge's warning count, the terminal warnings and `refute_n_plus_one`, and
  stays in the detail view, marked.
- **Duplicates.** A duplicate matches when any of its call sites does.
- **Validation.** Rules are checked when the configuration is built. An
  unknown rule raises `ArgumentError`. On start that is logged and the app
  starts anyway (FR3).

## 9a. Overhead (NFR1)

Measured by `test/sightline/overhead_test.exs`. Raw results are in
`bench/results/overhead_*.txt`, with a summary in `bench/results/README.md`.

- **In the app's processes.** About 6–12 µs per query, about 22 µs per
  LiveView event (two spans), and about 15–18 µs per page for the plug and
  the toolbar's injection. NFR1's 50 µs per query is met with a wide margin.
- **5% of server time.** Met for pages and for events of a few milliseconds.
  On a quiet run, the fixture's 1-query event on SQLite (280 µs of server
  time) came to 9%. A fixed cost per event cannot fit 5% of an event shorter
  than about 400 µs, so whether that matters depends on what "typical" means
  in NFR1, which is a question for the spec owner.
- **In the collector's own process.** 9–13 µs of CPU per query message,
  down from 20–27 µs: call-site resolution caches, per module, whether the
  module is the app's own, and per-query work is no longer repeated.
- **End to end.** On the busy development machine, the slowdown measured end
  to end is larger than the costs in the app's processes, and varies widely.
  These runs cannot tell the collector's CPU apart from the machine's noise.
  That needs a quiet machine.

## 10. Known limitations

- **Pipeline exceptions without the plug.** If a router pipeline plug raises,
  Phoenix emits neither `:stop` nor `:exception` for `router_dispatch`, and
  the request's frame stays on that connection process's stack.
  `Sightline.Plug` clears it when the next request on the connection starts,
  and closes the unit as `:exception` (section 9). Without the plug in the
  endpoint, the next request on the same keep-alive connection nests under
  the stale one.
- **Ownership not inherited through `$callers`.** Work handed to processes that
  don't carry `$callers` (GenServer casts, PubSub) lands in a `:background`
  unit, as the spec's risk table expects.
- **Units outlived by children.** A unit that has already been dropped (FR9)
  drops the late queries of its children too. They are counted as
  `orphan_queries`.
- **Hints read the SQL text.** FR12 parses Ecto's generated SQL with regular
  expressions. Hand-written SQL, fragments or unusual joins can leave the
  match uncertain; they never produce an error.
- **Ambiguous belongs_to.** When several schemas belong to the same table and
  the unit read none or several of their tables first, the hint is
  "consider preloading". Five of the nine planted N+1s in the fixture get
  this hint (P2, P3, P4, P7, P9).
- **Assertions count only the test's `$callers` chain.** A process started
  another way, such as a GenServer from `setup` that was allowed into the
  sandbox, is not counted. A Task started by a LiveView that mounted before
  the assertion began, from a callback the assertion did not see, lands in
  the test's own unit.
- **A warning can be lost under load.** A span unit logs when its stop
  message arrives. If the collector sheds that message (NFR2), the unit is
  not logged.
- **Stale stack entries in other tests' processes.** The assertion handlers
  can be detached between the start and stop of a span in a process that
  belongs to a test without an assertion running. That leaves an entry on
  its stack, which is popped by matching only, so it never misattributes a
  recorded query.
- **Toolbar timeline.** It shows the units the collector still keeps (FR9).
  It hides `render`, LiveComponent `update` and `handle_params` units that
  ran no query, so the timeline is not flooded by renders. One stream event
  carries at most 200 units.
- **Pages with a strict Content Security Policy.** The toolbar's script is
  served from the app's own origin and needs no inline script or style
  outside its shadow root. A policy without `'self'` in `script-src` (for
  example nonce-only with `'strict-dynamic'`) blocks it.
- **CSS aimed at the toolbar's own element.** A page rule that targets
  `sightline-toolbar` itself, or hides every element, can still hide the
  toolbar. Isolation covers the page's general styles, not rules written
  against the toolbar.
- **A clock that steps back breaks LiveView tests (test suite only).** On
  the development machine (WSL2), the OS wall clock was measured stepping
  back by about 1.3 s twice a minute (`System.os_time/1` sampled for 60 s:
  2 backward steps of 1.29 s). Plug.Crypto signs LiveView's session tokens
  with that clock and rejects a token signed "in the future" as `:invalid`
  (the private `validate_age` in `deps/plug_crypto/lib/plug/crypto.ex`).
  - **Symptom.** A `live/2` whose dead render was signed just before a step
    fails its own session check: the test client crashes in `put_view` on
    `{:error, :invalid}`, or the join is refused as stale and the client
    follows a redirect to the same page.
  - **How it was found.** It showed up in about 1 run in 15–30, at the end of
    step 4 as well as after step 5, with or without Sightline attached.
  - **Evidence.**
    - A known-good token verified 400,000 times concurrently never failed.
    - When it failed, two test modules failed at the same moment, and both
      their tokens stayed invalid on re-verification for a while, as expected
      while the clock is behind their signing time.
  - **Fix.** Sightline's own tests use `Fixture.Live.live/2`. It retries
    exactly these two outcomes, at most twice, and prints a line for each
    retry. Sightline itself is not involved. A real browser recovers on its
    own, because LiveView's JavaScript reloads a stale page.
