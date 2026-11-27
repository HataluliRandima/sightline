# Changelog

## Unreleased

- Query capture and attribution engine (FR5–FR9): every Ecto query is
  recorded and attached to the HTTP request, LiveView callback or LiveComponent
  callback that caused it, including queries from child processes; memory is
  bounded.
