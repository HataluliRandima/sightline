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
