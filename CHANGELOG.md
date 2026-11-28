# Changelog

## Unreleased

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
- Terminal warnings (FR25): each N+1 and duplicate query logs one warning
  line with its count, call site, unit of work and suggested fix, once per
  unit of work. `log_findings: false` turns them off.
- Test assertions (FR23): `Sightline.Assertions.assert_max_queries/3` and
  `refute_n_plus_one/2` wrap `live/2`, `render_click/2` or any code, count
  only the calling test's queries (also with `async: true`), find N+1s per
  unit of work, and list the queries with their call sites when they fail.
  Their telemetry handlers are attached only while an assertion runs.
