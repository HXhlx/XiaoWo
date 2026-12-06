# Conversations package

Post-intake custody of a conversation row: end-of-capture checkpoints,
historical projections, and the v3 processing lane. The rule across the
package is that a projection or summary must state what it is derived from
and when it was settled — no silent re-derivation, no quiet row replacement.

| Module | Responsibility |
| --- | --- |
| `end_checkpoint.py` / `end_checkpoint_receipt.py` | End-of-capture checkpoint and its receipt; the receipt is proof the checkpoint landed. |
| `final_pass_split.py` | Splits the final pass over a capture into ordered stages. |
| `historical_minimum.py` | The minimum historical row a projection is allowed to regress to. |
| `historical_projection.py` | Projecting a capture's historical fields without losing settled state. |
| `historical_summary.py` | Summary derivation from settled rows only. |
| `list_page_headers.py` | List-page header shapes the wire serves. |
| `processing_steps.py` | The ordered processing steps a finalized capture runs through. |
| `terminal_settled.py` | Terminal-settled detection: once settled, no stage may reopen the row. |
| `v3/` | The v3 processing lane: `v3/live.py` (live append), `v3/finish_landing.py` (finish landing), `v3/rederive_plan.py` and `v3/refinement.py` (rederivation), `v3/locked_append.py` (locked append under custody), `v3/silent_finish.py` (silent-finish detection), `v3/memory.py` (memory extraction), `v3/end_record.py` / `v3/end_sides.py` / `v3/end_answer.py` / `v3/end_title.py` (end artifacts). |

Behavioral contracts live under `backend/tests/`.
