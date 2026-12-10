# Review Summary: t260247 v5

**Important:** none
**Idea verdict:** ENDORSED (basis: list) -- Masahiko Sawada endorsed fixing this in v19, combined the patches, and plans to push barring objections
**Design verdict:** OPEN_QUESTIONS -- v1's REPACK regression (F001) and minimality objection are resolved; unlocked lockGroupLeader read (F003, FYI) remains open (same idiom as procarray.c)
**Readiness:** no code defects found (unlocked lockGroupLeader read F003 and user-manag.sgml doc omission F004 tracked as FYI); checked: full consumer audit, behaviour probe matrix on patched/master, F001/F002 fixed, v5 TAP test failing on master, GCC -O0/-O2 disassembly; not checked: native Windows/SSPI, EXEC_BACKEND, REL_19_STABLE directly, docs SGML build

## What was checked

- Full consumer audit over `pg_signal_backend()` callers, all `BecomeLockGroupLeader`/`BecomeLockGroupMember` sites, `PGPROC.backendType`/`roleId` writers, sibling signaling paths (`TerminateOtherDBBackends`, `pg_log_backend_memory_contexts`), documentation, and test build files.
- Behaviour probe (`tests/checks/probe_signal_matrix.sh`) executed on both patched `debug-meson` (`0e902cbe7a8`) and master `debug-meson`: parallel autovacuum workers on plain (non-superuser-owned), partition-leaf, and unlogged tables (`pg_cancel_backend`, `pg_terminate_backend` with timeout and `debug_discard_caches=1`, `NOINHERIT` + `SET ROLE`, bulk termination), non-superuser/superuser/no-user-bgworker `VACUUM (PARALLEL 1)` workers, autovacuum launcher, and edge-case PIDs/timeout.
- Carried reproducers and regression check: `tests/F001.sh` and `tests/F002.sh` both OK (`repro: 0`, fixed) in `rerun.json`; v5 `001_parallel_autovacuum.pl` run directly against `builds/master/debug-meson` (fails on Test 5 as expected); GCC 13.3 `-O0` and `-O2` disassembly checked for F003; non-ASCII check clean.
- Builds: `postgres/builds/t260247/debug-meson` (397 OK, 0 failed) and `debug-autoconf` (head `0e902cbe7a8`), `postgres/builds/master/debug-meson`.
- Not checked: native Windows/SSPI and `EXEC_BACKEND`, `REL_19_STABLE` branch directly, docs SGML build (`xmllint` unavailable).

## Other findings

- F003: RISKY pg_signal_backend() reads lockGroupLeader and leader fields without holding ProcArrayLock or preventing reloads (src/backend/storage/ipc/signalfuncs.c:92-100)
- F004: NITPICK Predefined role documentation for pg_signal_autovacuum_worker does not mention parallel workers (doc/src/sgml/user-manag.sgml:769-778)
