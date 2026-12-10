# Review Summary: t139284 v14

**Post:** yes, 1 point
**Idea verdict:** ENDORSED (basis: list) -- committer Fujii Masao prepared v5 for commit; only the backpatch scope is open
**Design verdict:** CHECKED_NO_OBJECTION -- the flush LSN is reachable by replay, durable, and the minimal SQL-level fix
**Readiness:** no defects found apart from one comment nit; checked: master/patched reproducer, consumer audit, privileges, backport diffs, pg_rewind TAP; not checked: backports built or run on 15-19

## Assessment

pg_rewind from a live primary sets the target's minRecoveryPoint to `pg_current_wal_insert_lsn()`. Right after a page or segment switch that value is "boundary + header", which no replayed record end can equal, so the rewound standby waits for new WAL from the source with no upper bound. v5 (Fujii) switches to `pg_current_wal_flush_lsn()`. We reproduced the hang on master and confirmed the fix. The only open question is backporting, which is the committer's decision.

## Postable points

### 1. Comment overstates the write-ahead guarantee (new, reproduced)

```
+			 * Source is a live primary server. Use its WAL flush location
+			 * after copying the files as the minimum recovery point. The
+			 * write-ahead rule ensures that all WAL needed for the copied
+			 * data has been flushed by then.
```

Files written through bulk_write.c do not follow that rule: `smgr_bulk_flush()` calls `log_newpages()` and then `smgrextend()` with no XLogFlush. On the patched build, in an open transaction:

```
BEGIN; CREATE TABLE b AS SELECT g AS a FROM generate_series(1,100) g; CREATE INDEX bi ON b(a);
-- pd_lsn of bi block 0 read from disk with pg_read_binary_file: 0/01783090
-- pg_current_wal_flush_lsn(): 0/0175BA40, after 3s 0/01782000
```

A file like that, copied during a rewind, has pages above the new minRecoveryPoint. As far as I can see this is harmless, because the relation is not durably committed at that LSN and replay overwrites it later. The comment could say so instead of claiming all WAL is flushed.

## What was checked

- `tests/rewind_page_boundary.sh` was run on both builds. It switches WAL, rewinds at once, then stops the source.
  - master: minRecoveryPoint `0/00B00028`, never consistent.
  - patched: `0/00C00000`, consistent in 1s.
- `tests/bulkwrite_lsn_vs_flush.sh` (the point above).
- Consumer audit: the callback has no other users; the docs match all three paths in `perform_rewind()`; `pg_current_wal_flush_lsn` is PUBLIC, like the insert variant.
- The backport attachments (v15, v16-18, v19) were diffed against the master patch. The logic is the same; v19 only differs in using `sscanf` to parse the LSN.
- pg_rewind TAP 001-011 pass on the patched debug-meson build; both build configurations are green.
- Not checked: building or running the backports; a busy source where the flush LSN lands mid-record (by reading, it is bounded by the walwriter).

## Known Issues (with our validation status)

- **Recovery-side normalization** (Kyotaro, 2026-06): not needed. The flush LSN is a reachable record end or page boundary, and our reproducer confirms it.
- **Test considered unreliable** (Surya, 2026-06-29): our script reproduces the bug deterministically within the 15s snapshot window. We record this as FYI and do not post it.

## Dropped design concerns

- Backpatch scope (objection H, OPEN): this is the committer's question. Our only facts are that the backports have the same logic and that one translatable message changes. Taking a side is not postable.

## Withdrawn Findings

None.

## Test Cases Written

| File | Tests | Description |
|------|-------|-------------|
| `tests/rewind_page_boundary.sh` | hang on master, fixed on patched | switch WAL, rewind from a live source, stop the source, check that the target reaches consistency |
| `tests/rewind_page_boundary.{master,t139284}.out` | outputs | master never consistent; patched consistent at 0/00C00000 |
| `tests/bulkwrite_lsn_vs_flush.sh` | bulk_write page LSN > flush LSN | on-disk index page LSN vs `pg_current_wal_flush_lsn()` in an open CREATE INDEX transaction |

## FYI Findings (not recommended for posting)

- (no finding) A TAP test is feasible with the switch-then-rewind-then-stop-source recipe; we noted this as a coverage wish only.
- (no finding) The changed `pg_fatal` msgid leaves the message untranslated in back branches; this is back-patch advice only.

## Statistics
- Total initial findings: 1
- Confirmed after validation: 0
- Withdrawn after validation: 0
- Trivial (skipped validation): 1
- New (not on mailing list): 1
- Carried, still unposted: 0
- With test cases: 1
- Recommended to post (POST): 0
- Minor, cheap to post (POST-MINOR): 1
- FYI: 0
