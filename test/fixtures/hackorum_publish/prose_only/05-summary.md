# Review Summary: t92146 v1

## Executive Summary

This patch extends PostgreSQL's `auto_explain` module to support custom EXPLAIN options registered by extensions, enabling extensions like `pg_plan_advice` and `pg_overexplain` to produce output in auto_explain's plan logging. It adds a new GUC `auto_explain.log_options`, hooks into `planner_setup_hook` for planning-time extensions, and calls `explain_per_plan_hook` in `explain_ExecutorEnd` for output-time extensions.

The code quality is generally good -- it follows PostgreSQL conventions, uses the correct APIs, and the approach is sound for the output-time path. However, the planner-time path has a confirmed bug: `explain_planner_setup()` modifies the caller's ExplainState when called during an EXPLAIN command, potentially injecting unrequested extension output (like plan_advice hints) into the user's EXPLAIN results. This is a straightforward fix (guard the option application with an `es == NULL` check).

The patch needs minor revisions to fix the ExplainState mutation bug and add test coverage, but the overall design is appropriate and the feature fills a real gap in auto_explain's capabilities. With the bug fixed, it would be ready for further review.

## Key Findings

### New Findings (not yet discussed on mailing list)

1. **[LIKELY_BUG] explain_planner_setup modifies caller's ExplainState** -- auto_explain applies its custom options to the EXPLAIN command's ExplainState when `es != NULL`
   Location: `patch: contrib/auto_explain/auto_explain.c:205-213`
   When a user runs `EXPLAIN SELECT ...` with `auto_explain.log_options = 'plan_advice'`, plan_advice output can appear in EXPLAIN even though the user didn't request it. The fix is to only apply options when `es == NULL`. Confirmed with test case.

2. **[RISKY] NULL ParseState passed to ApplyExtensionExplainOption** -- latent crash risk for future extensions
   Location: `patch: contrib/auto_explain/auto_explain.c:147`
   Current extensions don't use ParseState, but the API contract doesn't guarantee NULL safety. Should be documented or addressed.

3. **[RISKY] Missing test coverage** -- no regression tests for the new GUC
   Location: General
   The existing `test_plan_advice` test passes but doesn't specifically test auto_explain's new GUC behavior.

4. **[SUSPICIOUS] No nesting check in planner_setup_hook** -- minor optimization opportunity
   Location: `patch: contrib/auto_explain/auto_explain.c:205-207`
   Adding `(nesting_level == 0 || auto_explain_log_nested_statements)` would skip unnecessary work for nested statements.

5. **[SUSPICIOUS] GUC check hook only validates syntax** -- typos in option names are silently accepted
   Location: `patch: contrib/auto_explain/auto_explain.c:155-177`
   Consider a WARNING at apply-time when an option is not recognized.

6. **[TYPO] Trailing space in GUC description**
   Location: `patch: contrib/auto_explain/auto_explain.c:378`

### Known Issues (with our validation status)

None -- this is a brand-new patch with no mailing list discussion yet.

### Design Concerns

- **Unconditional planner-time overhead**: When `log_options` is configured, every query creates an ExplainState during planning even if the query will be fast and never logged. This is inherent to the design (can't know at planning time whether a query will be slow enough to log) and the overhead is small, but it should be documented.

- **Duplicated hook calling convention**: The `explain_per_plan_hook` call in `explain_ExecutorEnd` duplicates the pattern from `ExplainOnePlan()`. The author's own open question about a helper function is valid. A shared function would reduce future maintenance risk.

## Test Cases Written

| File | Tests | Description |
|------|-------|-------------|
| `tests/test_explain_planner_setup_modifies_es.sql` | ExplainState mutation | Demonstrates that auto_explain injects plan_advice into EXPLAIN output when `shared_preload_libraries` lists pg_plan_advice before auto_explain |

## Withdrawn Findings

None.

## Recommendations for Mailing List Response

1. **ExplainState mutation bug (most important)**: Our review identified that `explain_planner_setup()` modifies the caller's ExplainState when called during an EXPLAIN command. This causes auto_explain's configured options to leak into user-invoked EXPLAIN output. The fix is straightforward: guard the `apply_custom_options(es)` call with `es == NULL`. We have a test case demonstrating this.

2. **Test coverage**: We found no regression tests for the new `auto_explain.log_options` GUC. A TAP test under `contrib/auto_explain/t/` that loads both auto_explain and pg_plan_advice, sets `log_options`, and verifies the log output would strengthen the patch.

3. **NULL ParseState concern**: We found that `apply_custom_options()` passes NULL as the ParseState to `ApplyExtensionExplainOption()`. The patch includes an XXX comment about this. We recommend either documenting in the `RegisterExtensionExplainOption` API that handlers must tolerate NULL ParseState, or creating a minimal ParseState.

4. **Minor items**: Trailing space in the GUC description string, and the nesting level check could be added to the planner_setup_hook as a minor optimization.

5. **Author's open question**: The author asks about creating a helper function for "output explain for an already-executed query." This is a good instinct -- we agree that factoring out the `explain_per_plan_hook` calling convention would reduce duplication between `ExplainOnePlan()` and `explain_ExecutorEnd()`.

## Statistics
- Total initial findings: 6
- Confirmed after validation: 6 (1 unchanged, 1 downgraded severity)
- Withdrawn after validation: 0
- New (not on mailing list): 6
- With test cases: 1
