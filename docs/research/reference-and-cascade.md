# Reference solver and cascade

`tests/research/reference_solver.lua` executes the problem definition literally. It
is far too slow for the game, so several faster approximations were built. The most
complete one, the *cascade*, shipped for a week and was then retired. This document
records how they work and what they taught.

Read this first: **closeness to the reference measures fidelity to one
representative answer, not quality.** The reference minimizes exactly the
quantities that such a comparison scores. Evidence tags are explained in
[README.md](README.md#evidence-tags).

## The reference solver

It solves T, Vp, Vf, Vc and M in order and locks each result
([problem-definition.md](problem-definition.md)). Before that, it finds the
producible and the consumable materials, which takes most of the time.

Settings that were tuned (**Verified** in the file):

| Setting | Value | Reason |
| --- | --- | --- |
| Tolerance | 1e-7 | 1e-5 converges more often, but changed the machine total by up to 692 times. |
| Lock margin | 1e-3 relative, 1e-5 absolute | An absolute margin of 1e-6 left 15 of 1,678 problems unsolved. 1e-5 left 7 and gave no wrong answer. |
| Iteration limit | 800 per stage | |
| Recipe cost | 2^-20 | |

The convergence counts are **Measured** (2026-06-17, `probe_ref_converge.lua`, not
re-aggregated).

### Caching its answers

`tests/research/reference_cache.lua` stores one file per problem, keyed by the
problem's content. `FS_REFCACHE=on|off|refresh` controls it and `FS_REFCACHE_DIR`
sets the location.

**Caution:** the cache notices edits to five files only: the reference solver,
`create_problem`, `linear_programming`, `typed_name` and the test harness. After
editing anything deeper, such as the Cholesky code in `csr_matrix.lua`, use
`refresh`.

## The cascade

`solver/cascade.lua` follows the same tiers with cheaper classification, and only
goes as far as needed.

**Status.** It shipped as the default on 2026-06-13 (`2cb7bd9`) and was replaced by
the selectable norms on 2026-06-20 (`aeba9b8`). It is not in the UI. It is still
reachable with `solver_norm = "cascade"`, which the in-game fixtures use. Comments
that call it the shipped path are out of date. **Verified**.

### How far each stage got

**Measured** (2026-06-12, 1,678 problems, not re-aggregated): the number of problems
that tie with the reference on every tier.

| Configuration | Ties |
| --- | --- |
| Observer (soft gate, observe-price, target rescue) | 685 |
| plus Vp stage | 889 |
| plus Vf stage | 1,047 |
| plus Vc stage | 1,155 |
| plus machine polish | 1,594 (95%), at 26.4 solves on average |
| the same, with cheaper classification | 1,522 (91%), at 19.2 solves |

A later configuration reached 1,530 ties at about 20 solves (re-aggregated). On 360
Space Age problems, 349 tied (97%, not re-aggregated).

### What it taught

- **Classification is the hard part.** Given correct producible sets, the Vp stage
  removed almost every loss at that tier. Reachability, sustainable loops and
  leave-one-out tests are all poor substitutes, because "producible" allows
  importing *other* non-producible materials.
- **A partial classification is worse than none.** If one producible material is
  missed, locking the others pushes the import onto it. In one problem this raised
  the import from 0.7 million to 3.5 million.
- **Shortcuts work on one side only.** Testing only the materials that currently
  flow is sound for producibility but not for consumability.
- **The polish stage has no cheap substitute.** A smaller recipe cost or tighter
  tolerance fixed only 19 to 36 of 481 machine-tier losses. One extra solve fixed
  almost all.
- **The classification cost must stay at 2^-20.** It is not a tie-break. At 2^-6 the
  test prefers importing to making and misclassifies.
- **Classification solves must start cold.** Their verdict depends on which corner
  of a flat optimum is returned.
- **Caching by recipe set does not pay.** Every edit changes the recipe set, so the
  cache misses exactly when it is needed.

Cutting off very small flows was also tried. It lost 7 to 35 ties, against a
run-to-run noise of 1, and was dropped.

## Lighter approximations

These live in `tests/research/` and never shipped.

- **Four stages without classification** (`lightweight_cascade.lua`): targets, all
  imports, all dumps, machines. It works because minimizing *all* imports already
  drives the avoidable ones to zero. Counting dumps of consumable materials that
  leave through a free port was necessary (`999b824`). **Measured** (2026-06-19, not
  re-aggregated): 1,079 problems reproduced with 4 solves.
- **Faster producibility** (`producible_fast.lua`, `ad467dc`): test all materials in
  one LP, remove the violators, repeat. It takes about 4.8 solves instead of 30.7
  and gave the same sets on all 1,678 problems (not re-aggregated).
- **The two combined** (`lightweight_vp.lua`): about 12.7 solves, 88% reproduced, and
  all 16 shared problems. It is the best trade-off known if the reference ever has
  to be approximated again.

Testing only materials whose status matters ("lazy" classification) did not help:
most remaining differences were in the Vc tier, not in Vp. Making non-consumable
dumps free as a separate step made results worse. Adding the missing dumps to the
existing step is safe.

## The 16 shared problems

`tests/fixtures/bundle16_*` holds 16 player-made factories as one share string:
quality loops, Fulgora, Gleba, fusion, rockets, oil and others. The in-game smoke
test solves them and compares target miss, imports, dumps and machines with a stored
baseline.

- The baseline is version 0.6.0, solved with every constraint set to *equal*. With
  only upper limits, version 0.6.0 and the reference disagree about what the user
  wants, so there is nothing to compare.
- Two problems have a separate baseline for Factorio 2.1, because base-game recipes
  changed.
- `BUNDLE16_KNOWN_REGRESSIONS` is empty: the cascade is expected to match all 16.
  **Verified** by reading the fixture; the in-game test was not run for this
  document.

Three defects were found this way and fixed on 2026-06-18:

1. The upper-limit slack was not counted as a missed target (`2b53c77`).
2. Consumable materials dumped through `final_sink` were not counted (`5e3c109`).
3. Classification builds depended on row order (`5e3c109`).

Quality recycling recipes generated from the debug prototypes had also corrupted
earlier measurements. `data_test.lua` now sets `auto_recycle = false`.
