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

Sightline's memory (its processes and its table) stays flat: the collector
holds at most 200 units, and over 30 minutes 1,395,082 older units were
dropped and counted. No messages were shed and no handler failed.

The VM's total grows in both the attached and the detached runs at the same
rate, in process memory: that growth is the test scaffolding (LiveViewTest
client proxies and test processes), not Sightline. The baseline run exists to
show this.
