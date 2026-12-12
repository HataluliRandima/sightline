<!--
  A copy of Sightline's product spec, exported from the canonical version
  (kept privately by the project owner) at revision 60 on 2026-12-12. If they
  disagree, the canonical version wins: spec changes are made there and
  exported here again.
-->

> **Product spec.** A copy of the canonical spec, which the project owner keeps privately, exported at revision 60 on 2026-12-12.

# Sightline: Product Spec

Nov 27, 2026 · @Hataluli

## Overview

Sightline is an open-source, dev-only Phoenix toolbar that shows the Ecto queries behind every LiveView event and flags N+1 queries with the exact line to fix. The pitch in one line: **Bullet for Phoenix, built for LiveView, with a toolbar and test assertions.** It ships on Hex as `sightline`, with the top-level module `Sightline`.

**The problem.** In a LiveView app the page makes one HTTP request, and most work then happens in `mount`, `handle_event` and `handle_info` over the websocket. Each of these can run queries in a loop without anyone noticing. Developers find out from a slow page in production or a paid APM, not while writing the code.

**What it does.**

- Records every Ecto query and attaches it to the request or LiveView event that caused it.
- Detects N+1 and duplicate queries and points at the call site, with a likely `preload` fix.
- Shows this live in a toolbar on the page, and in tests through assertions such as `refute_n_plus_one`.

It is built entirely on `:telemetry` events that Ecto, Phoenix and LiveView already emit, so it needs no changes to application code beyond setup.

## Goals and non-goals

Version 0.1 succeeds if a Phoenix developer can add it in under five minutes and see their first N+1, with its call site, on the first page they open.

**Goals**

1. Make every query visible per request and per LiveView event, live, while developing.
2. Detect N+1 and duplicate queries with few false positives, and say exactly where to fix them.
3. Let teams stop regressions in CI with test assertions.
4. Be safe to install: dev-only, bounded memory, unable to crash the host app.

**Non-goals**

- Production monitoring or alerting. That is the job of APMs and Phoenix LiveDashboard.
- Persisting data across restarts or sharing it between developers.
- Databases not accessed through Ecto.
- Metrics, charts or dashboards over time.
- Rewriting queries automatically. The tool suggests a fix; the developer makes it.

## Users and user stories

The primary user is a developer working on a Phoenix + Ecto app, usually with LiveView. The secondary user is a tech lead who wants query regressions caught in CI.

| ID | As a… | I want to… | So that… | Requirements |
| --- | --- | --- | --- | --- |
| US1 | Developer | see how many queries each click on a LiveView page runs | I notice expensive events while I build them | FR6, FR17, FR18 |
| US2 | Developer | be told when a list renders with an N+1, and on which line | I fix it before it reaches review | FR8, FR11, FR12, FR20 |
| US3 | Developer | open a query's call site in my editor with one click | I don't search the codebase for it | FR20 |
| US4 | Developer | see why a query is slow | I can add an index or rewrite it | FR14, FR16 |
| US5 | Developer | see warnings in my terminal without opening the toolbar | I notice problems even when I'm not looking at the page | FR25 |
| US6 | Tech lead | fail a test when an event runs too many queries | regressions don't merge | FR23, FR24 |
| US7 | Developer | silence a known, accepted N+1 | the warnings I see stay meaningful | FR26 |
| US8 | Developer | add the tool without worrying about production | it can never ship or slow down real users | FR1, FR2, FR3 |

## Functional requirements

The MVP is 19 of the 26 requirements below; the other 7 are marked Later. Each acceptance criterion should become at least one automated test.

### Setup and safety

| ID | Requirement | Priority | Acceptance criteria |
| --- | --- | --- | --- |
| FR1 | Install as a dev and test dependency with at most two lines of setup | MVP | Adding the dependency and one plug in the endpoint's code-reloading block shows the toolbar on the next page load. The README quick start covers it in under five minutes. |
| FR2 | Do nothing outside `dev` | MVP | In `prod`, no telemetry handler is attached and no HTML is injected, and starting it logs one warning. In `test`, only the assertion helpers (FR23) attach handlers, and only while an assertion runs. |
| FR3 | A toolbar failure never affects the host app | MVP | An exception inside any toolbar handler is caught and logged once, so `:telemetry` does not detach the handler. The request, LiveView event and query complete normally. Fault-injection tests cover this. |
| FR4 | Turn the toolbar on and off at runtime | Later | A config flag and a keyboard shortcut hide the toolbar and stop capture. The choice survives a page reload. |

### Capture

| ID | Requirement | Priority | Acceptance criteria |
| --- | --- | --- | --- |
| FR5 | Record every Ecto query from Ecto's telemetry events | MVP | Each query records SQL, repo, source table, row count and queue, query and decode times. Works with the Postgres, MySQL and SQLite adapters. |
| FR6 | Attach each query to the unit of work that caused it: an HTTP request, a LiveView `mount`, `handle_params`, `handle_event` or `render`, or a LiveComponent `update` or `handle_event` | MVP | A query run inside `handle_event("save", ...)` appears under that event, with the LiveView module and event name, not under the page request. Queries in a LiveView process outside an instrumented callback are grouped under "Other", never dropped. |
| FR7 | Credit queries run in child processes to the parent unit of work | MVP | Queries from `Task.async` and from parallel `Repo.preload` inside an event appear under that event, using `$callers`. |
| FR8 | Record the call site of each query | MVP | With the repo's `stacktrace: true` option, each query shows the first frame in the app's own modules as file, line and function. Without it, the toolbar shows a one-line hint on how to enable it. |
| FR9 | Keep memory bounded | MVP | Keeps the last 200 units of work and at most 1,000 queries per unit, both configurable. Older data is dropped and the drop is counted. Memory stays flat in a 30-minute load test. |
| FR10 | Hide parameters by default | Later | Query parameters are hidden until a config option shows them. LiveView event params mask keys containing password, token or secret. |

### Analysis

| ID | Requirement | Priority | Acceptance criteria |
| --- | --- | --- | --- |
| FR11 | Detect N+1 queries | MVP | SQL is normalised into a fingerprint with literals and placeholders removed. A read query's fingerprint repeated at least 3 times (configurable) from the same call site in one unit of work is flagged. A run whose queries all have the same parameters is one query repeated, not an N+1: it is reported as a duplicate (FR13). A query with no call site is grouped by its fingerprint alone, and the finding says the call site is unknown. Writes, locking reads (`SELECT … FOR UPDATE`, `FOR SHARE` and the like) and transaction statements are not flagged. A fixture listing 10 posts with their comments gives one finding with count 10; the preloaded version gives none. |
| FR12 | Suggest a fix for each N+1 | MVP | The association is inferred from the foreign key in the SQL and the schema's associations, for example "`preload(:comments)` on `Post`". When the match is uncertain, the hint says "consider preloading" without naming one. |
| FR13 | Detect duplicate queries | MVP | The same read query with the same parameters run twice or more in one unit of work is flagged separately from N+1, with its count. A write to a table the read uses (the one it reads from or one it joins) between two runs starts the count again, since the later read can return different data. Locking reads are not flagged (FR11). Repeats that all belong to an N+1 finding are counted in that finding instead. |
| FR14 | Flag slow queries | Later | Queries above a threshold, 100 ms by default, are marked in the list and counted in the badge. |
| FR15 | Warn when a unit of work exceeds a query budget | Later | A configurable maximum query count and DB time per unit; exceeding either shows a warning on that unit. |
| FR16 | Run EXPLAIN on demand | Later | One click runs `EXPLAIN` on Postgres first. `EXPLAIN ANALYZE` runs only for `SELECT`, after a confirmation, inside a transaction that is rolled back. |

### User interface

| ID | Requirement | Priority | Acceptance criteria |
| --- | --- | --- | --- |
| FR17 | Show a collapsed bar on every page | MVP | The bar shows query count, total DB time and a warning badge for the current page and LiveView session. |
| FR18 | Show a live timeline of units of work | MVP | A new LiveView event appears within 1 second, with no page reload, showing its name, module, query count, DB time and warnings. |
| FR19 | Show a detail view per unit of work | MVP | Queries appear in execution order with formatted SQL, timings, row count and call site. An N+1 group collapses into one row marked with its count, for example "× 25". |
| FR20 | Open call sites in the developer's editor | MVP | Links follow the `PLUG_EDITOR` convention used by Phoenix's error page. When it is unset, the file and line can be copied. |
| FR21 | Filter, search and copy | Later | Filter units by LiveView, event or warning; search SQL; copy a query with its parameters filled in. |
| FR22 | Keep the toolbar and the app isolated | MVP | The toolbar renders in a shadow DOM. The app's CSS does not change the toolbar and the toolbar's CSS does not change the app. A toolbar JavaScript error does not affect the app's LiveSocket. The toolbar works under a Content Security Policy that uses nonces: given the page's nonce, the plug puts it on the toolbar's script, and the toolbar's styles need no `'unsafe-inline'`. Its requests go to the app's own origin. |

### Tests and CI

| ID | Requirement | Priority | Acceptance criteria |
| --- | --- | --- | --- |
| FR23 | Provide ExUnit assertions `assert_max_queries(n, fun)` and `refute_n_plus_one(fun)` | MVP | They work around `LiveViewTest` calls such as `live/2` and `render_click/2`. In `async: true` tests, queries from other tests are never counted. A failure message lists the queries and their call sites. |
| FR24 | Offer a strict mode for tests | Later | With strict mode on, any N+1 detected during the test run fails the test that caused it, like Bullet's raise option. |
| FR25 | Log findings to the terminal | MVP | Each finding logs one warning line with its call site. A repeated N+1 logs once per unit of work, not once per query. Findings from background work (queries outside any request or LiveView, grouped until the process is idle) are not logged by default: one such unit can span several messages of a long-lived process, so its findings are often wrong. The test assertions still check them and `Sightline.units/0` still lists them; `log_background: true` logs them too. |

### Configuration

| ID | Requirement | Priority | Acceptance criteria |
| --- | --- | --- | --- |
| FR26 | Configure thresholds, watched repos and an ignore list | MVP | Findings can be ignored by call site (module, function or file and line), by table or by LiveView module. Ignored findings are hidden from the badge and the log but remain visible in the detail view. |

## Non-functional requirements

The tool must be invisible when it is off and cheap when it is on; the targets below are starting budgets to confirm with benchmarks.

| ID | Area | Requirement |
| --- | --- | --- |
| NFR1 | Overhead | Adds under 50 µs per query and under 5% to a typical page or event's server time in `dev`. Measured with a benchmark in the repo. |
| NFR2 | Memory | Bounded by FR9 caps; the collector process cannot grow its mailbox without limit and sheds load if it falls behind. |
| NFR3 | Isolation | All capture work runs outside the request and LiveView processes where possible; handlers only copy small data and send it on. |
| NFR4 | Compatibility | Elixir 1.15+, OTP 26+, Phoenix 1.7+, LiveView 0.20.2+ and 1.x, Ecto SQL 3.10+. CI runs a version matrix. |
| NFR5 | Privacy | Parameters hidden by default (FR10); nothing is written to disk or sent over the network beyond the local toolbar. The toolbar is shown only to requests from a loopback address; other clients get pages without it, and its endpoints answer them 403, unless the app opts in with `plug Sightline.Plug, allow_remote: true`. |
| NFR6 | Packaging | No required runtime dependency beyond Phoenix, LiveView, Ecto and `:telemetry`; the toolbar's JS and CSS ship inside the package with no build step for users. |
| NFR7 | Accessibility | The toolbar is keyboard-navigable and readable in light and dark themes. |
| NFR8 | Documentation | HexDocs with a quick start, a page per finding type explaining causes and fixes, and a known-limitations page. |

## Differentiation

No free tool we found combines a LiveView-aware toolbar, N+1 detection with a fix location, and test assertions; each existing tool covers at most one of the three. This comparison is based on each project's README or published description, not a hands-on audit.

| Tool | Kind | Per LiveView event | N+1 detection | UI | Test assertions |
| --- | --- | --- | --- | --- | --- |
| [ex\_debug\_toolbar](https://readme.hex.pm/ex_debug_toolbar/0.4.4) | Open-source toolbar | Not described; organised around page requests | Not described | Yes, includes an Ecto queries panel | Not described |
| [phoenix\_profiler](https://readme.hex.pm/phoenix_profiler/0.2.0) | Open-source toolbar on LiveView | Not described | Not described | Yes | Not described |
| [one\_plus\_n\_detector](https://repo.hex.pm/preview/one_plus_n_detector/0.1.1/README.md) | Open-source detector | No | Yes, from the query log | No | Not described |
| [n\_one](https://hex.pm/packages/n_one/0.1.0/files) | Detector (0.1.0) | Named code paths | Yes | No | Dev and test use |
| [ecto\_n\_plus\_one](https://readme.hex.pm/ecto_n_plus_one/0.1.0) | Detector (0.1.0) | Not described | Yes, with a callback | No | Not described |
| [Scout APM](https://www.scoutapm.com/blog/elixir-ecto-n1-queries-guide) and [AppSignal](https://blog.appsignal.com/2024/10/08/find-and-fix-n-plus-1-queries-using-appsignal-for-a-phoenix-app-in-elixir.html) | Paid hosted APMs | Not compared | Yes, with code location | Hosted dashboard | No, production monitoring |
| **Sightline** | Open-source, dev-only | Yes, every event | Yes, with call site and fix hint | Live toolbar | Yes |

Notes: phoenix\_profiler listed Ecto query inspection as "Coming soon" in the version reviewed. one\_plus\_n\_detector was last pushed in December 2022 ([ecosyste.ms](https://awesome.ecosyste.ms/projects/github.com%2Fsan650%2Fone_plus_n_detector)).

**What sets it apart**

1. **Built around LiveView.** Each `mount`, `handle_params` and `handle_event` is its own unit of work, so queries sent over the websocket are not lost under a single page request.
2. **Detects and shows.** Detection and a UI in one tool, where existing options offer one or the other.
3. **Says what to fix.** The exact line and the likely `preload`, not only "possible N+1".
4. **Same checks in tests and CI.** `refute_n_plus_one` in LiveView tests stops regressions before they merge, for free and locally.
5. **Correct attribution across processes.** Queries from `Task.async` and parallel preloads are credited to the event that started them.
6. **Safe by design.** Dev-only, bounded memory, parameters hidden by default, and unable to take the app down.

## Release plan

Ship 0.1 with the 19 MVP requirements, built engine-first so the terminal warnings and test assertions are useful before the toolbar UI exists.

**Build order for 0.1**

1. Capture and attribution: FR5–FR9, with tests for LiveView events and child processes.
2. Analysis: FR11–FR13, against a fixture app with known N+1s and known true negatives.
3. Terminal warnings and test assertions: FR25 and FR23. The tool is already usable here.
4. Toolbar UI: FR17–FR20 and FR22.
5. Setup, safety and configuration: FR1–FR3 and FR26, then docs and a demo GIF for the README.

**Exit criteria for 0.1**

- Every MVP acceptance criterion is covered by an automated test.
- On the fixture app, every planted N+1 is found and no true negative is flagged.
- Runs on at least two open-source Phoenix LiveView apps without crashes; findings there are reviewed by hand and false positives are fixed or documented.
- Overhead is within NFR1, measured by a benchmark in the repo.
- CI is green on the NFR4 version matrix.
- Published on Hex with HexDocs and a README demo.

**Later milestones**

| Milestone | Scope |
| --- | --- |
| 0.2: deeper analysis | Slow queries (FR14), query budgets (FR15), parameter display with masking (FR10), filter and search (FR21), strict test mode (FR24) |
| 0.3: investigation | EXPLAIN on demand (FR16), runtime toggle (FR4), EXPLAIN for MySQL and SQLite |

## Open questions and risks

The biggest risk is false-positive N+1 warnings, because a noisy tool gets uninstalled; most questions below are facts to verify before building.

**Open questions**

- [ ] Claim sightline on Hex with a 0.0.1 placeholder, and check GitHub for projects with the same name.
- [ ] Is phoenix\_profiler active again, and has it added Ecto query support? Check before starting.
- [ ] Which LiveView versions emit telemetry for LiveComponent `update`, and is there any event for `handle_info`? This decides how much of FR6 is possible.
- [ ] Which Ecto SQL version introduced the repo `stacktrace` option? This sets the minimum version in NFR4.
- [ ] How does the toolbar receive data: its own socket, or a LiveView in an iframe? It must not share or disturb the app's LiveSocket.
- [ ] Should setup ship as an Igniter installer so FR1 becomes one command?

**Risks**

| Risk | Impact | Mitigation |
| --- | --- | --- |
| False-positive N+1 warnings on legitimate loops, such as batch jobs or pagination | Users stop trusting the warnings and uninstall | Same-call-site rule, configurable threshold, ignore list, and true-negative fixtures in CI |
| LiveView or Ecto change telemetry event names or metadata | Attribution or capture breaks silently | Version matrix in CI and contract tests for every event used |
| Work handed to processes without `$callers`, such as GenServer casts or PubSub | Queries credited to the wrong unit of work | Group them under "Other" and document the limitation |
| Stacktrace collection is expensive | Overhead above NFR1 | Use Ecto's opt-in option, benchmark it, and document the cost |
| Toolbar JavaScript conflicts with the app's LiveView version | Breaks the developer's page | Separate socket, shadow DOM, and tests across LiveView versions |
| Scope grows toward an APM | Slower releases and an unfocused tool | Hold to the non-goals; revisit only after 0.3 |

## Sources

- [ex\_debug\_toolbar README](https://readme.hex.pm/ex_debug_toolbar/0.4.4)
- [phoenix\_profiler README](https://readme.hex.pm/phoenix_profiler/0.2.0)
- [one\_plus\_n\_detector README](https://repo.hex.pm/preview/one_plus_n_detector/0.1.1/README.md) and [ecosyste.ms entry](https://awesome.ecosyste.ms/projects/github.com%2Fsan650%2Fone_plus_n_detector)
- [n\_one on Hex](https://hex.pm/packages/n_one/0.1.0/files)
- [ecto\_n\_plus\_one README](https://readme.hex.pm/ecto_n_plus_one/0.1.0)
- [Scout APM: Ecto N+1 guide](https://www.scoutapm.com/blog/elixir-ecto-n1-queries-guide)
- [AppSignal: N+1 queries in Phoenix](https://blog.appsignal.com/2024/10/08/find-and-fix-n-plus-1-queries-using-appsignal-for-a-phoenix-app-in-elixir.html)
