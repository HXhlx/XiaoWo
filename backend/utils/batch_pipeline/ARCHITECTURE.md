# Batch pipeline package

Record-side intake for the phone-mic capture: WAL-ordered audio samples
enter here and are admitted to the serving pipeline with honest outcomes.
Every module keeps custody explicit — who owns a row, when it transfers,
and what a dropped or refused frame means — so no stage silently loses
audio or invents completion.

| Module | Responsibility |
| --- | --- |
| `record_wal_sample.py` / `record_wal_source.py` | Append-capture audio sample rows into the capture WAL and read them back as the replay source. |
| `record_wal_sink.py` | WAL sink side of the replay; the source and sink never touch each other's row set. |
| `overflow_pump.py` | Pumps WAL overflow past the intake back-pressure instead of dropping it. |
| `commit_wake.py` / `commit_wake_sender.py` | A commit tells the serving backend which owner to project; owner wakes are coalesced per owner, not per row. |
| `projection_outbox.py` | Durable outbox of projection work owed after a commit lands. |
| `projection_block_reasons.py` | Named reasons a projection is blocked, so silence is never the signal. |
| `upload_entitlement.py` | Whether a capture may upload and under which entitlement tier. |
| `frame_outcomes.py` | Honest per-frame outcome records (admitted, refused, dropped) for capture telemetry. |
| `capture_latency.py` | Capture-intake latency accounting. |
| `fresh_class.py` | Freshness class of a capture row for intake ordering. |
| `live_ready.py` | Live-readiness gate a row must pass before projection sees it. |
| `merge_wait.py` | Merge-wait custody for rows that a later owner may absorb. |
| `end_priority.py` | End-of-capture priority ordering at intake. |
| `allowance_legacy_release.py` | Legacy allowance release for pre-v3 rows. |
| `language_decision_reuse.py` | Reuses an earlier language decision instead of re-deriving per batch. |

See `tests/` siblings under `backend/tests/` for the behavioral contracts.
