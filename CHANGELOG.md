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
