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

| File | Database | Conditions |
| --- | --- | --- |
| `overhead_sqlite_otp26.txt` | SQLite | load average 5–7 (the editor's language servers were recompiling) |
| `overhead_sqlite_aa_otp26.txt` | SQLite | A/A run: Sightline detached in both arms; the noise floor of the end-to-end rows (taken before the collector was made cheaper, which a detached run does not involve) |
| `overhead_postgres_otp26.txt` | Postgres 16 (Docker) | load average 3–8 |

**In the app's processes**, measured directly in tight loops on real data
(medians of the two runs):

| Cost | µs |
| --- | --- |
| query handler, per query | 6–12 |
| span handlers, per LiveView event (two spans) | 22 |
| `Sightline.Plug.call`, per request | 7–10 |
| toolbar injection, per page | 8 |

**The NFR1 verdict from those costs.** Every scenario meets it in both files.
This needs a caveat: the machine was busy during these runs, which made the
server's own times two to three times longer than on a quieter run of the
same benchmark. On that quieter SQLite run, the 1-query `save` event took
280 µs of server time, and Sightline's 26 µs for it came to 9.2%, missing the
budget. A fixed cost per event (about 20 µs for the two spans) cannot fit 5%
of an event shorter than about 400 µs. That is a question about what
"typical" means in NFR1, for the spec owner.

**In the collector's own process** (NFR3: off the app's processes): CPU per
query message, measured by queuing 1,000 real query messages while it is
suspended and timing how long it takes to handle them.

| Version | Reductions per message | µs per message (median) |
| --- | --- | --- |
| before | 377 | 20–27 |
| after | 153 | 9–13 |

The changes, each measured in reductions (the BEAM's count of work, which
does not depend on the machine's load) because wall time was too noisy to
compare them one by one:

- Call sites: whether a module counts as the app's own code is worked out
  once per module and cached. Before, every frame of every query turned the
  module name into a string and compared it with the skip prefixes and the
  app's applications. 377 down to 177 reductions.
- The N+1 group key is computed once per query instead of three times, and
  times are converted with the `:erlang` built-in instead of
  `System.convert_time_unit/3`, which normalises its units first. 177 down
  to 153 reductions.

**End to end** (paired batches, detached and attached), the slowdown is
larger than the costs in the app's processes and varies widely. On the
busy machine it was 0.7 ms for a page and up to 1.7 ms for the 10-query
event on SQLite, and 8–15% of server time on Postgres, with interquartile
ranges that reach below zero. Together with an A/A noise floor of about
±200 µs per event, these runs cannot say how much of the slowdown is the
collector's CPU and how much is the machine.

**Found while building the benchmark:**

- `Sightline.attached?/0`, called by the plug on every request, listed every
  `:telemetry` handler: about 20 µs per request. It is now a
  `:persistent_term` lookup (0.1 µs).
- Switching handlers between batches has a cost an app never pays:
  `:telemetry` keeps its handler table in a `:persistent_term`, and each
  change makes the runtime schedule garbage collection across every process
  (the batch after a switch took up to three times as long). The benchmark
  attaches once and switches a gate (an `:atomics` flag) around Sightline's
  handlers.
- Running the collector at low process priority was tried, made no
  difference beyond the noise, and was not kept.
