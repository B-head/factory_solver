# Interior-point method

How the numerical core behaves, which parts were tuned by experiment, and which
ideas were tried and dropped. The core is `solver/linear_programming.lua` on top
of `solver/csr_matrix.lua`, all in plain Lua.

Evidence tags are explained in [README.md](README.md#evidence-tags).

## The algorithm as shipped

All of this is **Verified** in the code.

- Long-step primal-dual path following with fixed centring `sigma = 0.1` and
  step fraction 0.99. One step runs per game tick.
- Convergence is judged on relative residuals, at tolerance 1e-7.
- The cold start is Mehrotra's: the least-norm solution of `A x = b`, shifted
  into the positive orthant (`fda4225`). The previous start used only the size of
  the right-hand side and stalled when a small target fans out into large
  internal flows. `tests/cases/lp_scale_invariance.lua` guards this.
- `P = A D^2 A^T` is factorized by a modified Cholesky with a floor on each
  pivot, relative to that pivot's own scale (`005a98c`).
- If a step still fails, it is retried with an increasing `epsilon * I` added.
- After convergence, variables that are provably zero are set to exactly zero
  (`5995564`).
- A solve that reaches the iteration limit with its dual residual and gap
  within tolerance gets the same purification as a last resort, and finishes if
  the re-projection brings the primal residual within tolerance (`95d58b6`). See
  [Stalls on the primal residual](#stalls-on-the-primal-residual).

The pivot floor and the `epsilon * I` retry are both needed (`a31f9ed`). The
floor repairs pivots lost to rounding; the retry handles a system that is
singular as a whole. Neither covers the other's cases.

### Why an interior-point method

It was a provisional choice, made when a quadratic objective looked likely. It
is *not* required for loops: a simplex method can solve a recipe loop too.
Simplex would also warm-start better after a cost change. The quadratic norms
that now ship do use the quadratic objective, so replacing the method would
affect them.

### Quality-recycling loops

The five-stage quality-recycling loop converges.
`tests/cases/lp_quality_recycling_loop.lua` and `lp_quality_cascade.lua` pin it.

## Dust: why "zero" is not zero

An interior-point method approaches the optimal face from inside. A variable
whose true value is 0 stops near `mu / s`, where `mu` is about the tolerance and
`s` is the variable's reduced cost. The cheaper the variable, the larger the
leftover.

**Zero purification** uses the fact that at an optimum either `x` or `s` is
zero. If a converged variable has `s > x`, it is set to 0. Because that can
disturb the balance, the remaining variables are re-projected, with a
residual-limited fallback. A variable can only be caught if its reduced cost
exceeds about `sqrt(1e-7)`, or 2^-11.6. **Verified**.

Purification therefore depends on the cost scale. The first L2 configuration
priced both recipes and violations below that threshold and never purified
anything. Raising the recipe cost and the quadratic coefficient by the same
factor keeps the optimum and clears the threshold (`86a9872`). **Measured**
(2026-06-20, 60 problems, not re-aggregated): exact zeros rose 2.3 times and
values in the intermediate band fell by 34%. What remains, at about 2e-5 or
less, was accepted by the maintainer.

## The recipe tie-break

Every recipe costs `recipe_epsilon = 2^-6`, plus a small amount derived from a
hash of its name (`jitter_strength = 2^-4`). Bridges get only the hash part.
**Verified**.

- The flat part removes circulation that achieves nothing, such as filling and
  emptying barrels.
- The hash part makes one of several equivalent recipes win, so that the same
  factory gives the same answer after a harmless change of formulation. It is a
  pure function of the key, so it is safe in multiplayer.

**The value.** It was 2^-10 at first and became 2^-6 in `9fa94a4`. **Measured**
(2026-06-13, 1,660 problems, not re-aggregated): 88 problems improved and 10
became slightly worse, all within tolerance noise, and total machines fell 9.7%.
At 2^-5 the first target losses appear. The grading used the reference solver,
so read it as "fewer machines at the same violation", not as a quality score.

**A recipe cost does not break scale invariance.** In exact arithmetic, doubling
the target still doubles the answer. The deviation seen in tests is dust of size
tolerance / epsilon. The earlier conclusion that the two are incompatible is
withdrawn.

## Row reduction

`solver/substitution.lua` removes a balance row when its only other member is an
escape variable that appears nowhere else. The escape is then a fixed multiple of
the recipe, so its cost moves to the recipe and its value is restored after the
solve (`4988bcb`). `surplus_sink` is never folded, because it is a real
inequality. **Verified**.

**Measured** (2026-06-07, not re-aggregated):

| Problem set | Rows removed | Speedup |
| --- | --- | --- |
| pyanodon, 309 problems | 50% | 5.8x |
| Space Age, 330 problems | 34.5% | 1.75x |

The solution was unchanged on all 639. An older note says the reduction shifted
137 problems; that measurement belongs to a different fold that never shipped.

Folding one recipe into another was tried too. **Measured** (2026-06-07, not
re-aggregated): it removes only about 6% of rows, because nearly every material
has its own import or dump variable and those break the fixed ratio between
recipes. It also made one problem singular.

## Scaling

| Idea | Outcome |
| --- | --- |
| Scale the columns of A | No effect on the step. `A D^2 A^T` does not change, because `D` absorbs the scale. |
| Divide b and c by a scalar | Breaks existing fixtures. |
| Make `mu` relative | Suite stays green, but the epsilon behaviour does not improve. |
| Scale rows, on feasibility solves | Shipped for Phase-I builds only ([placement.md](placement.md)). There the question is yes or no, so no price is distorted. |
| Diagonal scaling of `P`, on quadratic solves | Shipped. The linear path is left alone. |

The first three are **Measured** (2026-06, not re-run). The last two are
**Verified** in the code.

**Scale-normalized tie-break.** The idea was to normalize magnitudes first, then
apply a stronger tie-break, so that cold and warm starts always agree.
**Measured** (2026-06-16, not re-aggregated):

| Variant | Ties with the reference | Same answer from both starts |
| --- | --- | --- |
| No extra tie-break | 91.0% | 68.2% |
| Flat | 56.3% | 85.7% |
| Structure-aware | 80.9% | 73.2% |

Every gain in reproducibility cost more in quality. Not adopted. The hooks remain
in `solver/problem_generator.lua` and are off.

## Quadratic objective

`a245bf9` added a separable convex term. It needed extra care to converge.
**Verified** in the code: diagonal scaling, stepwise regularization, and
acceptance of a stalled solve when its best residual is within 1e-3 after 50
iterations without improvement. **Measured** (2026-06-19, not re-aggregated):
1,674 of 1,678 problems converged with a small ridge on the recipes that exists
only in the probe. The shipped two-stage L2 later converged on all 1,678
([norms.md](norms.md)).

## Warm starts

A warm start is worth using only when nearly the same linear problem is solved
again, such as after an edit or in the second solve of `legacy`.

- **Between stages of a staged solve: always cold** (`6cf1304`, `6f79b56`).
  Each stage has a different objective, so the last answer is a corner far from
  the new central path. **Measured** (2026-06-15, 360 Space Age problems, not
  re-aggregated): warm-starting every cascade stage changed 45 verdicts against a
  noise floor of 4 and took 4.3 times the iterations.
- **Into a quadratic solve: always cold** (`d27c18c`). The warm start nearly
  converges and then diverges to a false all-zero answer. Two repaired warm
  strategies converge but take about as many iterations as a cold start, around
  22. They remain behind `qp_warm_strategy`. The failure does not reproduce in
  the headless suite; the in-game smoke test is what guards it.

An earlier note predicted that warm starts would beat cold ones once the changed
verdicts were fixed. The measurement above refuted that.

The lexicographic target rescue is the exception that was left in: its stages
(target-only measurement, then the re-solve at ship costs) are warm-started from
the solve before them. That works on almost every problem and fails where the
baseline gave the target up and the plan that meets it is very large: the
measurement solve ends "singular" or runs to the limit from the warm seed, and
finishes in 25 to 35 iterations from a cold one. A rescue stage that does not
converge is therefore solved once more, cold (`6b8b0da`). **Measured**
(2026-12-26, `essential` norm, explorer problems the norms were not tuned on):
8 of 3,623 problems ended without a plan for this reason, all of them
quality-recycling chains with a target of one rare item per second; with the
retry all 8 finish. On a second set generated afterwards with other seeds, 5 of
4,135 end "singular" without the retry and none with it. Whether the rescue
should simply start every stage cold was not measured.

## Stalls on the primal residual

Some solves reach the dual tolerance and close the gap by about iteration 100
and then spend the rest of the 600 with the relative primal residual between
1e-6 and 1e-3, never under 1e-7. It happens on plans of 10^6 to 10^7 machines
grown from a target of 1/s, and also on plans of a few hundred machines.
**Measured** (2026-12-26): 2 of 3,623 new explorer problems under `essential` and
5 under `legacy`, plus pyanodon seed 124 of the older corpus, which had been
recorded as a known limit.

The purification's re-projection solves with the unweighted `A W A^T` instead of
the Newton system's `A D^2 A^T`. Applied to such an iterate, it brings the
residual to 1e-8 .. 1e-12 in one step. **Measured** (2026-12-26): it repairs all
three `essential` cases and 2 of the 5 `legacy` ones. A third `legacy` case
stalls in a rescue stage and finishes through that stage's cold retry; the
other two stay "unfinished". That the Newton system's conditioning is the cause
is an inference from this, not something that was isolated.

Both changes were audited with `tests/audit` on the two corpora they were
developed on (5,661 problems and the 16 hand-built factories, `legacy` and
`essential`): the audited plan changed only where there had been none, 11 times
under `essential` and 3 under `legacy`. On the second set (4,135 problems, solved
only after the code was fixed) every `essential` solve finishes, where 6 did not
before; under `legacy` 4 of 8 remain.

Where a solve stalls depends on the platform's arithmetic. A Space Age capture
that runs to the limit on Linux (Lua 5.4 and LuaJIT) gets under the tolerance by
itself at iteration 401 on Windows with Lua 5.4.6. Counts of unfinished solves
from a headless run on one platform are therefore not exact for the game.

## Speed

**Measured** in Factorio 2.0.77 (2026-06-16, not re-run): the Cholesky
factorization takes 63% to 78% of the time on large problems.

**Memoized factorization** (`70e9344`) caches the fill pattern and is
bit-identical. It is about 2.1 times faster under stock Lua, but no faster, or
about 11% slower, inside Factorio. It is off (`cholesky_memo = false`). A
benchmark outside the game does not predict this; measure in the engine.
