# Sightline

**Bullet for Phoenix, built for LiveView, with a toolbar and test assertions.**

Sightline is a dev-only Phoenix toolbar that shows the Ecto queries behind every
LiveView event and flags N+1 queries with the exact line to fix, plus ExUnit
assertions (`assert_max_queries`, `refute_n_plus_one`).

> **Status: pre-release, under construction.** Query capture and attribution
> work; detection, terminal warnings, assertions and the toolbar are not built
> yet. Not on Hex yet.

- Product spec: [SPEC.md](SPEC.md) (copy of the canonical spec)
- Design decisions and evidence: [DESIGN.md](DESIGN.md)

## Development

```sh
mix deps.get
mix test                          # SQLite, no services needed
scripts/db.sh up                  # Postgres and MySQL in Docker
SIGHTLINE_DB=postgres mix test
SIGHTLINE_DB=mysql mix test
scripts/matrix.sh                 # every locally installed Elixir/OTP pairing
```

Version pins for the compatibility matrix (NFR4): `SIGHTLINE_LV=0.20|1.0|1.1|1.2`,
`SIGHTLINE_ECTO_SQL=3.10`. Remove `mix.lock` (or use a separate build root)
when pinning.

## License

MIT
