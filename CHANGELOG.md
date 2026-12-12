# Changelog

## Unreleased

- Raw SQL (`Repo.query/3`) on a repo with `stacktrace: true` no longer
  tells you to turn stack traces on: Ecto records none for raw SQL, and the
  message now says so. Findings on raw SQL name "an unknown table" instead
  of "no table" (FR8).
- Preload hints name an association only for a query shaped like an
  association load: one foreign-key condition, selecting rows. Existence
  checks (`SELECT 1 ...`) and lookups with more conditions now say
  "consider preloading" instead of naming a wrong association (FR12).
- A write to a table a read joins (or reads in a subquery) now ends a run of
  duplicates of that read, as a write to the table it reads from already
  did (FR13).
- The toolbar works under a Content Security Policy that uses nonces:
  `Sightline.Plug` puts the page's nonce (from `conn.assigns.csp_nonce`, or
  the assign named by `csp_nonce_assign:`) on the toolbar's script, and the
  toolbar's styles are a constructable stylesheet, so `style-src` needs no
  `'unsafe-inline'` (FR22).

## 0.1.0 (2026-12-12)

First release, a beta. Detection was checked on two open-source LiveView
apps; what it still gets wrong is listed in the known-limitations guide.

- Query capture and attribution engine (FR5–FR9): every Ecto query is
  recorded and attached to the HTTP request, LiveView callback or LiveComponent
  callback that caused it, including queries from child processes; memory is
  bounded.
- Analysis (FR11–FR13): each unit of work lists its N+1 queries (the same
  read query, literals and placeholders removed, run at least 3 times from
  one call site; configurable with `:n_plus_one_threshold`) and duplicate
  queries (the same SQL and parameters run twice or more). Each N+1 suggests
  a fix inferred from the foreign key and the schemas' associations, such as
  `preload(:comments) on MyApp.Post`, or "consider preloading" when the match
  is uncertain. Counts include queries past the per-unit cap.
- Fewer false findings, from a trial on two open-source apps (FR11, FR13):
  the same query with the same parameters repeated is reported as a
  duplicate, not as an N+1 with a preload hint; reads that lock rows
  (`SELECT ... FOR UPDATE`, `FOR SHARE`) are never flagged; and a write to a
  table between two equal reads ends the run of duplicates, since the later
  read can return different data.
- Findings from background work (queries outside any request or LiveView,
  grouped until the process is idle) are no longer logged by default: one
  such unit can span several messages of a long-lived process, which caused
  most of the false findings in the trial. `log_background: true` logs them;
  the assertions check them either way (FR25).
- Terminal warnings (FR25): each N+1 and duplicate query logs one warning
  line with its count, call site, unit of work and suggested fix, once per
  unit of work. `log_findings: false` turns them off.
- Test assertions (FR23): `Sightline.Assertions.assert_max_queries/3` and
  `refute_n_plus_one/2` wrap `live/2`, `render_click/2` or any code, count
  only the calling test's queries (also with `async: true`), find N+1s per
  unit of work, and list the queries with their call sites when they fail.
  Their telemetry handlers are attached only while an assertion runs.
- Toolbar (FR17–FR20, FR22): `Sightline.Plug` puts a toolbar on every HTML
  page. A collapsed bar shows the page's query count, DB time and warnings; a
  live timeline lists its units of work as they happen; a detail view shows a
  unit's queries in order with formatted SQL, timings, rows and call sites,
  each N+1 collapsed into one row. Call sites open in the editor through
  `PLUG_EDITOR`, or can be copied. The toolbar renders in a shadow DOM, uses
  its own Server-Sent Events connection, and works from the keyboard in light
  and dark themes.
- Setup (FR1, FR2): add the dependency and `plug Sightline.Plug`; Sightline
  attaches by itself in dev. In test only the assertions attach, while they
  run. Anywhere else it attaches nothing, injects nothing, refuses
  `attach/1` and the assertions, and logs one warning.
- Ignore list (FR26): `ignore:` rules by call site, table or LiveView keep
  accepted findings out of the badge, the terminal and `refute_n_plus_one`;
  they stay visible, marked, in the detail view.
- Failure handling (FR3): the collector survives malformed messages, and
  Sightline's supervisor tolerates bursts of restarts. A request whose router
  pipeline raised is closed when the next request on its connection starts.
- Guides on HexDocs: quick start, N+1 queries, duplicate queries, test
  assertions, configuration, known limitations.
- The toolbar is shown only to requests from a loopback address; other
  clients get pages without it, and `/__sightline` answers them 403.
  `plug Sightline.Plug, allow_remote: true` shows it to every client (NFR5).
- `Sightline.Plug` checks whether Sightline is attached with a lookup
  instead of listing every telemetry handler: 6–8 µs per request instead of
  about 25 µs (NFR1, measured by `test/sightline/overhead_test.exs`).
