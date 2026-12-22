# Measuring the solver

How the research measurements were made, what can go wrong, and which rules came out
of the mistakes. How to run the individual tools is in
[tests/research/README.md](../../tests/research/README.md); test setup is in
[CONTRIBUTOR.md](../../CONTRIBUTOR.md).

## The corpus

Most numbers in these documents come from one set of 1,678 problems.

- Source: the chain explorer (`tests/chain_explorer.lua`, started by
  `tests/explore_chains.ps1`) on a pyanodon mod set, seeds 1 to 150, 12
  configurations.
- Each problem is a random connected chain of recipes with one or more *equal*
  targets. It is saved *before* `create_problem` runs, so a changed solver can be
  tested on identical input without starting Factorio.
- Smaller sets of 309 (pyanodon), 330 (Space Age) and 360 (Space Age) problems were
  used in some experiments. Counts of 1,677 or 1,676 mean that one or two problems
  were skipped by that probe.

**The data is not in this repository.** The corpus and the raw logs exist only on the
maintainer's machine. The tooling reads the location from `FS_CORPUS_DIR`. A new
corpus can be generated, but it will differ: generation is deterministic only for a
given mod set, seed, configuration *and* code version. Dumps from before `e2db530`
cannot be regenerated.

### Limits of the corpus

- Random chains are not factories that people build. The composition reflects the
  generator. For example, almost every necessary elastic in it sits on a
  self-loop, while a real nuclear factory needs one at a multi-output recipe.
- There are no upper or lower limits, only *equal* targets.
- The generator rarely produces the trap where a loop only loses material. A finding
  of "robust" is about convergence and usable answers. Optimality was not checked.

Use the corpus together with real player factories, such as the 16 shared problems.

## Isolated runs

Every in-game launcher makes its own workspace with separate mods and write folders
(`19f9388`), so runs can be parallel and never touch the user's Factorio data.
`FS_RUN_ROOT` moves the workspaces. Put it on the same drive as the mods folder, so
that mod archives are linked instead of copied.

The workspace contains a directory junction to the checkout. Do not delete a
leftover workspace with a tool that follows junctions, because it would delete the
checkout's files.

## Comparing two versions

1. Keep one fixed set of problem dumps.
2. Solve all of them with version A and with version B, one result line per problem.
3. Join by problem name and look at individual changes, not only totals.
4. Run version A twice. The difference between the two runs is the noise floor.

Step 4 is necessary. Lua randomizes string hashing per process, so `pairs` order,
row order and the path of the solver change from run to run. Problems with several
equally good answers can then return a different one. Differences of a few problems
mean nothing. Factorio's own Lua does not have this problem.

`tests/bundle_solutions.lua` can pack solved results into a share string for viewing
in the game (`120cbd6`).

## Traps

| Trap | Effect |
| --- | --- |
| `xargs -I{}` with Windows paths | It removes backslashes. Every worker fails at once, and the run looks very fast. |
| Discarding error output while timing | Hides the case above. Check that output lines exist before quoting a time. |
| Stopping a batch run | Child processes can survive and slow the next measurement by about 25%. |
| Always testing in the same order | Heat and caches favour one side. Alternate. |
| PowerShell logs | The default is UTF-16, which `grep` cannot search. |
| Small seeds in `create_random_generator` | Neighbouring seeds give the same sequence. Mix the seed with a multiplicative hash first. |
| A speedup measured in stock Lua | It may not exist inside Factorio. |
| A probe that copies a state machine by hand | It tests the copy. Drive the shipped one. |
| Test recipes in the data stage | They can change generated recipes, such as quality recycling, and corrupt every result. |
| Joining logs from two corpora | Problem names repeat between corpora. Aggregate one at a time. |

## Rules for metrics

Each of these was learned from a conclusion that had to be withdrawn.

1. **Read a solution before inventing a metric.** Look at the actual recipe rates,
   imports and dumps of at least one problem.
2. **Use physical amounts.** Solver variables are scaled, so 1 does not mean one item
   per second.
3. **Do not use distance to the reference as quality.** The reference is optimal in
   its own measure by construction.
4. **Watch the denominator.** One share rose from 0.61 to 0.92, which looked like a
   failure. The amount of failing imports had not grown; everything else had shrunk.
5. **Classify by role, not by variable name.** Counting `shortage_source` and
   `surplus_sink` alone misses imports and dumps through free ports, and counts some
   legitimate ones.
6. **Do not decide thresholds or categories first.** Report raw values, then choose.
7. **Where a definition exists, use it.** "Fewer machines, so more efficient" was
   concluded twice about answers that the definition rejects.
8. **Machine count is not quality.** Importing everything needs no machines.
9. **Judge an unfinished method by its direction.** Ask how far it moved and what is
   left, not whether it already beats the finished one.
10. **No regressions in a small sample proves little.** A run of 35 without a failure
    is compatible with a failure rate of 8%.
11. **Fewer active violations is a diagnostic, not a goal** (`a940f77`). All 29
    collapsed problems compared had *fewer* violations, because they built nothing.
