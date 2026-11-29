# Results

Raw output of the measurements quoted in [DESIGN.md](../../DESIGN.md). Each file
names the script that produced it in its header. Machine: Linux 6.6 (WSL2),
12 schedulers, 7 GB RAM.

## Soak test (FR9, NFR2)

Produced by `test/sightline/soak_test.exs` (see its moduledoc for the command).
Load: 4 LiveViews handling events, `handle_info` refreshes and controller
requests, continuously, on SQLite.

| File | Duration | Sightline | Actions driven | Sightline memory | VM memory |
| --- | --- | --- | --- | --- | --- |
| `soak_30min_sqlite_otp26.txt` | 1,800 s | attached | 997,026 | peak 4.9 MB in every quarter | 63 → 474 MB |
| `soak_180s_attached_sqlite_otp26.txt` | 180 s | attached | 133,149 | 1.6 → 4.8 MB | 66 → 142 MB |
| `soak_180s_baseline_sqlite_otp26.txt` | 180 s | detached | 144,606 | about 0.1 MB (idle) | 65 → 137 MB |
| `soak_180s_attached_step2_sqlite_otp26.txt` | 180 s | attached, with analysis (step 2) | 63,831 | 1.5 → 5.7 MB, flat | 63 → 109 MB |

Sightline's memory (its processes and its table) stays flat: the collector
holds at most 200 units, and over 30 minutes 1,395,082 older units were
dropped and counted. No messages were shed and no handler failed.

The VM's total grows in both the attached and the detached runs at the same
rate, in process memory: that growth is the test scaffolding (LiveViewTest
client proxies and test processes), not Sightline. The baseline run exists to
show this.

### Step 2 (analysis)

With FR11–FR13 running in the collector, Sightline's memory stays flat. The
collector peaks at 5.7 MB, against 4.9 MB in step 1, because each unit also
holds its tallies. No messages were shed and no handler failed.

The "actions driven" column is not a measure of overhead. The step-2 run
drove fewer actions, but in A/B probes taken right after it, the throughput
of the same build swung between 2,157 and 12,522 actions per 20 s, with or
without analysis. During those runs the editor's language server used about
40% CPU and the machine was swapping. The handlers that run in the app's
processes are byte-for-byte the same as in step 1, and the collector's
message queue stayed at 0 throughout. Overhead (NFR1) gets its own
benchmark, on a quiet machine.

## Overhead (NFR1)

Produced by `test/sightline/overhead_test.exs` (its moduledoc has the method
and the commands). NFR1: under 50 µs per query, and under 5% of a typical page
or event's server time, in dev.

| File | Database | What it shows |
| --- | --- | --- |
| `overhead_sqlite_otp26.txt` | SQLite | the measurement |
| `overhead_sqlite_aa_otp26.txt` | SQLite | A/A run: Sightline detached in both arms, the noise floor of the end-to-end rows |
| `overhead_postgres_otp26.txt` | Postgres 16 (Docker) | the measurement |

**In the app's processes**, measured directly in tight loops on real data
(medians, both databases):

| Cost | µs |
| --- | --- |
| query handler, per query | 5.2–6.7 |
| span handlers, per LiveView event (two spans) | 18–21 |
| `Sightline.Plug.call`, per request | 6–8 |
| toolbar injection, per page | 7–14 |

The NFR1 verdict from those costs:

| Scenario | SQLite | Postgres |
| --- | --- | --- |
| per query (50 µs) | 5.2 µs | 6.7 µs |
| page: `GET /posts` | 4.5% | 2.2% |
| event: `save`, 1 query | **9.2% (misses)**, 280 µs server time | 1.9% |
| event: `preload_all`, 2 queries | 1.7% | 0.8% |
| event: `load_authors`, an N+1 of 10 queries | 2.5% | 0.5% |

Sightline's cost per LiveView event is fixed (about 20 µs for the two spans),
so the 5% budget fails for events shorter than about 400 µs. The fixture's
1-query event on SQLite takes 200–500 µs.

**End to end** (paired batches, detached and attached), the slowdown is larger
than those costs: on SQLite the page is 650 µs slower and the 10-query event
990 µs slower, against A/A noise floors of 140 and 215 µs. On Postgres it is
8–10% of server time, with an interquartile range that reaches below zero.
The likely cause is the collector, which spends 16–66 µs of CPU per query
message (measured by draining a queued batch) on a machine that was busy:
load average 3–7, with the editor's language servers recompiling. That cost
falls outside the app's processes, as NFR3 asks, but it still takes CPU from
them when there is little to spare.

**Found while building the benchmark:**

- `Sightline.attached?/0`, called by the plug on every request, listed
  every `:telemetry` handler: about 20 µs per request. It is now a
  `:persistent_term` lookup (0.1 µs); the plug costs 6–8 µs per request.
- Switching handlers between batches has a cost an app never pays.
  `:telemetry` keeps its handler table in a `:persistent_term`, and so does
  `Sightline.attach/1` for its configuration. Each change makes the runtime
  schedule garbage collection across every process, and the batch after a
  switch took up to three times as long. The benchmark therefore attaches
  once and switches a gate (an `:atomics` flag) around Sightline's handlers.
- Running the collector at low process priority was tried. It made no
  difference beyond the noise, and was not kept.
