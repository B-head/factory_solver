# tests/audit/

**Plan audit**: a repeatable way to answer the question the maintainer used to
answer by eye — *is this solved plan of use to the player who is going to build
the factory?* — for the sample problems, with a language model (Claude Sonnet) as
the reviewer.

The headless suite (`tests/run.lua`) checks that the LP is solved, and the smoke
test checks that the mod's layers agree. Neither looks at whether the plan makes
sense as a factory. This folder does, and only that. Nothing shipped depends on it
and it is not part of any pass/fail gate; like `tests/research/`, it reads
solutions, it does not change them.

## How a verdict is reached

Three independent parts, so that none of them has to be trusted alone:

1. **The audit sheet** (`make_sheets.lua` → `sheet.lua`, `audit_lib.lua`). One text
   file per (problem, plan), in physical units, that states only what can be
   computed:
   - **A. Targets** — asked vs. what the placed recipes deliver.
   - **B. Summary**, **C. Books that do not balance** — every intermediate that
     crosses the factory boundary (import / export), with who makes and uses it.
     The ledger is recomputed from the machine counts alone, the way
     `manage/report.lua` does for the GUI; no escape variable or cost tier of any
     solver is read, so a sheet means the same thing for a shipped norm, a research
     formulation or numbers typed in from another calculator.
   - **D. Recipes**, **E. Boundary that needs no justification** (raw inputs, pure
     outputs).
   - **F. Structure of the recipe set** — from the exact essential-set
     classification (`tests/research/essential_set.lua`): which intermediates can be
     made from raw inputs, which are loop-makeup positions (an import there is
     legitimate), which are unavoidable-surplus positions.
   - **G. Reference plans** for the same problem, as mechanical evidence:
     - `TIGHTEN` — a *proof* about the audited plan: an LP that may only use the
       audited plan's own imports and surpluses, none of which may grow. If it
       removes one, the audited plan was improvable with nothing made worse.
     - `STRICT` — never imports what the recipes can make; loop makeup costs what
       a raw input costs, an avoidable surplus 1024 times that.
     - `SPARING` — the same gate, but buys as little loop makeup as the targets
       need (makeup priced 64 times an avoidable surplus).
     - `LAX` — may break any book at one flat price.

     The three priced plans bracket the open question (import or make, makeup or
     surplus). They are evidence, not the answer: a sheet never says which plan is
     right.
2. **The rubric** ([RUBRIC.md](RUBRIC.md)). Written for a reviewer who has never
   played a factory game: the game in one page, what makes a plan good (it is of
   use to the player who builds it), how to read a sheet, a decision procedure
   **R1–R8** that ends in `OK`, `NG` (the plan is of no use, or a plainly better
   one is on the sheet) or `REVIEW` (a question of scale or balance that the sheet
   cannot decide), and a casebook of 23 real cases with their numbers.
3. **Two readers of the same sheet.**
   - The **reviewer model** gets the rubric, the task description
     ([JUDGE.md](JUDGE.md)) and a batch of sheets, and writes one JSON line per
     sheet: what it read off the sheet, the verdict, the findings with the numbers
     that trigger them, and a two-sentence summary in Japanese for the plan's
     author.
   - The **mechanical triage** (`triage.lua`) applies the same R1–R7 (R8, `other`,
     is the reviewer's alone) to the facts record written next to each sheet. The
     reviewer never sees it.

   The triage costs nothing, so it reads every sheet. The reviewer reads a sample
   that the triage's reading steers (see "Reading a sample"), or everything.

   `aggregate.lua` joins the two and lists every sheet where they disagree. A
   disagreement is either a rule the rubric states badly or something only a
   reader notices; both are worth a look, and they are the only sheets a person
   has to open.

The verdict classes and finding types (`outsourced`, `improvable`,
`makeup_excess`, `target_missed`, `makeup_vs_surplus`, `surplus_trade`, ...) are
defined in RUBRIC.md §4. Every threshold there is a named constant in `triage.lua` /
`audit_lib.lua`; change them together.

One thing a sheet cannot show, because it reads machine counts only: a solver that
"meets" a material target by bringing the target material in and handing it
straight out (no recipe touches it) leaves no trace in the recipes. The sheet reads
such a plan as *the factory does nothing about the target* (`NOT MET`, with the
words `NO RUNNING RECIPE MAKES OR USES THIS MATERIAL`), which is what a player
would see built; whether the solver gave the target up or bought it is not told
apart, and both are `NG`.

## Files

| File | Role |
| --- | --- |
| `audit_lib.lua` | Loading problems, the structure facts, the reference plans, the ledger, traces. |
| `sheet.lua` | Renders one audited plan as the text sheet and as a facts record. |
| `audit.lua` | One audited plan end to end (shared by the two generators). |
| `make_sheets.lua` | CLI: sheets + `facts*.jsonl` for dumps / a directory of dumps / a bundle. |
| `triage.lua` | The mechanical reading of RUBRIC.md R1–R7. |
| `make_sample.lua` | CLI: draws the sheets a reviewer reads when it is not to read them all. |
| `sampling.lua` | The arithmetic of that draw: random stream, allocation, the bound on what was not read. |
| `make_batches.lua` | CLI: packs sheets into batch files, one per reviewer session. |
| `aggregate.lua` | CLI: triage vs. reviewer runs vs. known answers; report and TSV. |
| `make_calibration.lua` | CLI: blind sheets with known answers from `calibration_cases.lua`. |
| `calibration_cases.lua` | The 121 calibration cases and why each answer is known. |
| `json_read.lua` | Small JSON reader for facts and verdict lines. |
| `RUBRIC.md`, `JUDGE.md` | What the reviewer reads. |

## Running an audit

All tools run from the repo root with any `lua` (5.2+) or `luajit` (about 1.5x
faster on a Space Age slice; the verdicts are the same, see "Run-to-run noise"
below). Output directories must exist.

```sh
# 1. Sheets. --plan is what gets audited: a shipped norm (legacy, l1, linf, batch,
#    smart, ...), a reference formulation (strict / sparing / lax), or
#    file:<path> for a Lua file returning { ["<recipe key>"] = machines }.
lua tests/audit/make_sheets.lua --out out/sa --plan legacy --corpus space-age --dir <explore_sa30>
lua tests/audit/make_sheets.lua --out out/py --plan legacy --corpus pyanodon  --dir <explore_problems>
lua tests/audit/make_sheets.lua --out out/b16 --plan legacy --bundle <bundle16_normalized.lua>
#    A big corpus can be shared by several processes: --shard 1/4 ... --shard 4/4.

# 2. The mechanical triage alone (no model needed):
lua tests/audit/aggregate.lua --sheets out/sa --sheets out/py --sheets out/b16

# 3. Which sheets the reviewer reads: a sample (see "Reading a sample" below) ...
lua tests/audit/make_sample.lua --sheets out/sa --sheets out/py --sheets out/b16 --always bundle16 --out judge/sample
#    ... packed into batches (10 sheets / 90 kB each by default). Without --only, every sheet is packed.
lua tests/audit/make_batches.lua --sheets out/sa --sheets out/py --sheets out/b16 --out judge/batches --only judge/sample.txt

# 4. One reviewer session per batch (see below), each writing judge/out/batch_NNN.jsonl.

# 5. Join everything (--sample only when a sample was read).
lua tests/audit/aggregate.lua --sheets out/sa --sheets out/py --sheets out/b16 \
    --verdicts sonnet=judge/out --sample judge/sample.tsv --report audit_report.md --tsv audit.tsv
```

Where the inputs come from:

- **Corpus dumps** are written by the chain explorer (`tests/explore_chains.ps1`);
  the research corpus is 1678 pyanodon and 360 Space Age problems. Dump basenames
  collide between the two, hence `--corpus`.
- **`bundle16_normalized.lua`** (the 16 hand-built factories) is written by the
  smoke test: `tests/smoke_rcon.ps1` calls `dump_bundle16_normalized`, which
  writes it to the run workspace's `script-output` (keep the workspace with
  `-KeepRun`). Its numbers follow the game data of the Factorio build that ran.

### The reviewer session

One fresh session per batch, model **Sonnet**, with file read and write tools only.
Put copies of `RUBRIC.md` and `JUDGE.md`, the batch files and an empty output
directory in a folder that holds nothing else (the facts, the triage output and
the calibration key must not be within reach), and give each session this prompt:

```text
You are auditing factory plans. Your full task description is the file <dir>/JUDGE.md - read it first and follow it exactly.

The three paths it refers to are:
- RUBRIC = <dir>/RUBRIC.md
- BATCH = <dir>/batches/batch_001.md
- OUTPUT = <dir>/out/batch_001.jsonl

Rules for this session:
- Read only JUDGE.md, RUBRIC and BATCH. The batch is long: read it in parts (offset/limit) until you have seen every sheet from its first line to its END OF SHEET line.
- Do not open any other file or directory, do not run shell commands, do not search, and do not delegate to other agents.
- Write OUTPUT with the Write tool: one JSON object per line, one line per sheet, in the order of the batch.
- Finish with the single line JUDGE.md asks for (`done: N sheets (OK a / REVIEW b / NG c)`).
```

In Claude Code this is one subagent per batch (`model: sonnet`), a dozen at a
time. A session reads about 110 kB of text and takes about half a minute.
`aggregate.lua` reports sheets without a verdict and unreadable lines; rerun just
those with `make_batches.lua --only <file of sheet stems>`.

## Reading a sample

The triage reads every sheet for nothing; a reviewer session costs about 115k
tokens per ten sheets. `make_sample.lua` picks the sheets the reviewer reads, so
that its reading goes where a wrong verdict is most likely and still says
something about the sheets it did not read. (Reading all 2054 sheets was the first
plan; the maintainer preferred a random sample in which the problem groups known
to give trouble are more likely to be picked.)

**Layers.** A sheet belongs to the first layer that fits, and `--size` gives each
layer its number of sheets:

| Layer | Which sheets | Default size |
| --- | --- | --- |
| `always` | A corpus named with `--always` (the hand-built factories). | all of them |
| `changed` | With `--previous <tsv of an earlier aggregate run>`: the triage reads the problem differently than it did then. This is what a change to the solver did. | 60 |
| `flagged` | The triage says `NG` or `REVIEW`. | 60 |
| `ok_differs` | `OK`, but a reference plan is another plan or TIGHTEN found something: the triage weighed a difference and let it pass, which is where a wrong `OK` would sit. | 60 |
| `ok_same` | `OK`, and every reference plan is the audited plan again. | 40 |

**Strata.** A layer is split into strata, and each stratum is a simple random
sample of its sheets:

- `flagged` (and the not-`OK` part of `changed`): one stratum per finding type.
  Each gets 2 sheets (`--minimum`) or all it has, the rest goes in proportion to
  the sheets, so a rule that rarely fires is still read.
- `ok_differs`, `ok_same`: one stratum per **problem group** - the corpus plus the
  explorer configuration that generated the problem (`cycle_recipe ... tnetneg
  h48`), the unit in which trouble comes. Each group gets 1 sheet
  (`--group-minimum`), the rest goes in proportion to the sheets, counted twice
  (`--prone-factor`) for a group **prone to trouble**: one where at least 25%
  (`--prone-rate`) of all its sheets are `NG` or `REVIEW` for the triage.

Every sheet gets a number from a seeded generator and a stratum takes its lowest
ones. So the same sheets, options and `--seed` give the same sample on any Lua; a
larger `--size` adds sheets and drops none; and the same problems under another
plan get the same numbers, so two samples overlap where their strata do.

**What the sample says about the rest.** `aggregate.lua --sample <prefix>.tsv`
adds, per layer: how many sheets were read, on how many the reviewer's verdict is
not the triage's, the estimate of how many of the whole layer differ (each
stratum's share, scaled up), and - only where nothing differs - a bound: the
largest number of differing sheets the layer could hold with the reviewer still
having at least a 5% chance (`sampling.RISK`) of meeting none. The bound is exact
for the draw (hypergeometric, worst case over where the differing sheets sit);
with a difference on the table there is no bound to quote: settle the difference,
then draw again. `make_sample.lua` prints the same bound in advance, for the case
that the reviewer agrees everywhere.

A sample measures how often the two readers disagree. It does not measure how
often both are wrong in the same way; that is what the calibration set is for.

## Calibration: is the reviewer any good?

Before a reviewer (a model, or a new revision of the rubric) is trusted with a real
audit it is measured on sheets whose right verdict is known:

```sh
lua tests/audit/make_calibration.lua --cases tests/audit/calibration_cases.lua --out cal \
    --bundle <bundle16_normalized.lua> --root pyanodon=<explore_problems> --root space-age=<explore_sa30>
lua tests/audit/make_batches.lua --sheets cal --out judge_cal/batches
# ... reviewer sessions ...
lua tests/audit/aggregate.lua --sheets cal --verdicts sonnet=judge_cal/out --expected cal/expected.tsv
```

The sheets are blind (`calibration/c017`: no problem name, no plan name) and
shuffled. `calibration_cases.lua` holds 121 cases; the `origin` of each says why
its answer is known:

| Origin | Cases | Why the answer is known |
| --- | --- | --- |
| `approved` | 16 | The 16 hand-built factories under the default norm: the baseline the maintainer approved by eye (`BUNDLE16_V060` in `manage/smoke_rcon.lua`). All `OK`. |
| `known_defect` | 12 | Documented defects: the quality-loop "cheat" (buying the upgraded intermediates instead of running the loop; 5 plans), the Fulgora top down collapse (importing makeable intermediates; 5 plans), and two regressions of approved plans (Fulgora top down letting its science pack out instead of researching it, Begining running only the miner). All `NG`. |
| `deviation` | 8 | Other norms (and the LAX formulation) whose plans leave the approved baseline on the hand-built factories by importing a makeable intermediate or letting out a material the baseline uses. All `NG` - by the rubric, not by a ruling of the maintainer: a comment in `manage/smoke_rcon.lua` calls the un-gated norms' divergences "valid alternative solutions". |
| `sabotage` | 18 | A plan spoiled in a known way (scaled, a recipe dropped or boosted, a pointless fill/empty loop, an unfinished solve). 17 `NG`; one corpus plan at half scale is `REVIEW` (nothing on its sheet meets the target without importing a makeable material). |
| `threshold` | 1 | The same pointless loop below the 5% waste threshold: `OK`. |
| `corpus` | 66 | Corpus plans read one by one against the rubric: 52 picked by a seeded stratified draw over the triage's finding types, 4 added by hand for the surplus rule (R6), 10 added with the rulings of 2026-12-22, each on one side of a threshold those brought in. 16 `OK`, 30 `NG`, 20 `REVIEW`. |

The answers of the `corpus`, `deviation`, `sabotage` and `threshold` cases are the
rubric's own: they say what the rules give when read by hand, and move when a rule
moves (the rulings of 2026-12-22 changed 13 of them). Only `approved` and
`known_defect` are answers from outside the rubric.

Seven of the cases are also casebook cases of the rubric (marked `+casebook`), so a
reviewer can score those by recall; the report gives accuracy per origin.

`<change>` suffixes of a case's plan (`+scale:0.5`, `+drop:<recipe>`,
`+boost:<recipe>:<f>`, `+set:<recipe>:<n>`, `+zero`, `+state:<name>`) spoil a plan
in a known way; see the header of `make_calibration.lua`.

## The rulings of 2026-12-22

The first version of the rubric left six classes of plans as `REVIEW` and asked the
maintainer to rule. The rulings, and what each changed:

**The standard.** Not the maintainer's taste: whether the plan is information of
use in the actual factory game. A plan that looks valid and is of no use there is
basically wrong. The exception is a plan that is possible in theory and not
realistic: there the judgement splits between a player who wants a factory that
can be built and one who values knowing that it is unrealistic.

| Question | Ruling | In the rules |
| --- | --- | --- |
| Up to what machine factor is importing a makeable material a defect? | "Exactly the exception." Under a threshold one way, otherwise `REVIEW`. | R4 and R7 use *far out of scale* (x300 and 300 machines more) in place of x1000: up to there the plan that makes the material is `OK` and the plan that imports it is `NG`; beyond, both are `REVIEW`. |
| Is buying more loop makeup to remove a surplus a defect? | A surplus is normally tolerated; more makeup has to be made in another factory unless there is an endless supply. Basically `NG`; a matter of balance, so there may be exceptions. | R5: `NG makeup_excess` whenever a clean reference needs at most half the makeup, also when it lets more surplus out than it saves. Exceptions, both `REVIEW`: more than 10 units of surplus per unit saved (`makeup_vs_surplus`), or the leaner plan is out of scale (`makeup_vs_scale`, new). |
| Is an import or surplus that more raw input removes a defect? | The tool does not tell raw inputs from makeup by kind; a player who leaves a material without a maker presumably wants it used. `NG`. | R3 `improvable_with_raw` stays `NG`. |
| A surplus that a reference moves to an unavoidable position? | Not judged well by the measurements so far: `REVIEW`. | R6 `surplus_trade` stays `REVIEW`. |
| A target at a loop-makeup position? | A player does not want a plan that neither makes nor consumes the target at all: always `NG`. | R2: a missed material target that no running recipe makes or uses is `NG target_missed` with no reference needed. `target_vs_makeup` is gone. Target material that is brought in and *used* by running recipes is makeup like any other, so `paper_target` and `paper_target_trade` went into R5. |
| A plan with orders of magnitude more machines? | Also the exception: under a threshold `OK`, otherwise `REVIEW`. | R7 `out_of_scale` unchanged (x10 and 10 machines more than a clean reference). |

Two things follow from the rulings rather than being stated in them:

- A plan that proves a defect must not itself be a plan nobody would build. So
  the leaner plan of R5 and the tightened plan of R3 are held to the same scale
  tests as R7, and each side of an out-of-scale pair is `REVIEW` when it is the
  audited one (RUBRIC.md, cases 12 and 21).
- "Always `NG`" holds also where no realistic plan meets the target. On pyanodon
  `seed_124 cycle_recipe tnetneg h48` the only way to make the target takes about
  22 million machines; the default norm's plan runs nothing and is `NG`.

## What the thresholds are

| Constant | Value | Meaning |
| --- | --- | --- |
| `triage.MATERIAL_CUT` | 0.2 | TIGHTEN removing a book, or cutting it by this share, is a defect. |
| `triage.WASTE_CUT` | 0.05 | The same books on this share fewer machines is waste. |
| `triage.EXCESS_CUT` | 0.5 | Against another plan, the import total (or the avoidable surplus total) has to fall to this share to count. |
| `triage.OUT_OF_SCALE` | 10 | One plan is *out of scale* next to another with at least this many times the machines **and** at least this many machines more. Used between two plans that import at loop-makeup positions only. |
| `triage.EXTREME_SCALE` | 300 | *Far out of scale*: the same test with this number, used wherever the smaller plan imports a material the recipes can make. |
| `triage.SURPLUS_BALANCE` | 10 | A plan that buys less loop makeup proves a defect only while it lets out at most this many units of avoidable surplus per unit of makeup it saves. |
| `audit_lib.TRACE_SHARE` | 0.01 | An imbalance under this share of the material's own flow is a trace: listed, never a finding. |
| `audit_lib.TARGET_REL` | 0.002 | A target counts as met within this relative miss. |
| `audit_lib.SAME_REL` | 0.005 | Two plans (or two import totals) this close are the same. |
| `triage` `EDGE` (local) | 1e-6 | Every threshold above is inclusive within this relative tolerance, so a quantity that sits exactly on a threshold (an import total of exactly half) reads the same on every run. |

They were set by reading real sheets, not derived, and none of the numbers is the
maintainer's: the rulings above say where a threshold belongs, not what it is.

- The smallest imbalance a hand-built factory relies on is 4e-4 of its plan's
  largest flow, so the trace rules stay below that.
- `EXTREME_SCALE` sits between two anchors. The approved quality loop runs 76
  times the machines of importing its product, so that much is still "make it".
  The example put to the maintainer with the question, which the ruling calls
  exactly the "possible in theory, not realistic" exception, needs 637 times the
  machines (16766 against 26.3) to do without its import. The "and 300 machines
  more" half keeps a small factory out of it: 0.3 machines against 167 is x557,
  and 167 machines get built.
- `SURPLUS_BALANCE` has no anchor. The measured ratios of the default norm's
  plans run from 1 to 62 with a median near 4 (the SPARING reference itself
  trades at 64); 10 is an order of magnitude, like `OUT_OF_SCALE`.

## Limits

- **The standard is usefulness in the game, and the rubric is one reading of it.**
  The maintainer's words (2026-12-22): the standard is not their taste but whether
  the plan is information of use in the actual factory game; a plan that looks
  valid and is of no use there is basically wrong. The rules are that standard
  worked out case by case (see "The rulings of 2026-12-22"), anchored on the
  approved baseline and the documented defects. A reviewer model applying them
  faithfully says the rules are stated clearly — not that they are right; a class
  of verdicts that is of no use to a player is fixed by changing the rule in
  RUBRIC.md and `triage.lua` and re-running the calibration.
- **`REVIEW` is not a verdict, and some of it stays.** It marks a pair of plans
  that differ by orders of magnitude in machines, or a trade of loop makeup
  against surplus that is too lopsided to call. For the first kind the maintainer
  ruled that there is no single answer: a player who wants a factory to build and
  a player who wants to know what the recipes can do read it differently.
- **Imports of different materials are counted, not valued.** A shotgun counts
  like a plank. The makeup rule compares totals in the solver's units, which is
  why its lopsided cases end in `REVIEW` (RUBRIC.md, cases 12, 20 and 21).
- **The reference plans share the solver's target row.** Where the target material
  sits at a loop-makeup position they can "meet" the target by importing it and
  running nothing, like the audited plan. The verdict does not depend on them
  there (rule R2 needs no reference), but the sheet then shows no better plan.
- **No reference plan tolerates a surplus to save machines.** STRICT and SPARING
  both price an avoidable surplus far above a machine, so where the audited plan
  runs hundreds of times the machines to get rid of a small surplus, the sheet
  shows no smaller plan and the verdict is `OK`. Checked across the two norms of
  the record: of the 2054 problems, two have an `OK` plan next to which the other
  norm's plan (targets met, imports at loop-makeup positions only) is at least
  ten times and ten machines smaller - pyanodon `seed_109 cycle_recipe vin_sin
  trecipe_con h24` (`essential` 2077 machines, `legacy` 8.5 with 1.3 units/s of
  avoidable surplus, itself `REVIEW surplus_trade`) and `seed_96` of the same
  group (11.9 against 1.1).
- **The reference plans are LP solves by the same interior-point code** as the
  shipped norms. `TIGHTEN` is a dominance proof only as far as that solve is
  trusted; a `books` improvement it reports is checked against the recomputed
  ledger of the tightened plan, not against its objective.
- **Structure labels come from the essential-set classification**, so a plan
  produced with the same classification (the `essential` norm) cannot be caught
  importing a makeable by construction. The other rules do not depend on it.
- The shipped `l2` norm is not audited by default: its result varies with LuaJIT's
  per-process `pairs()` order.

## Run-to-run noise

The reference plans are interior-point solves, and under LuaJIT the iteration order
of `pairs()` changes from process to process. Two independent generations of all
4108 sheets (the 2054 problems under `legacy` and under `essential`) gave the same
verdict and the same finding types on every sheet. The sheets themselves differ
only in the order of entries that print equal and in last digits. One sheet is
known to move: on pyanodon `seed_73 cycle_recipe tnetneg h48` the SPARING reference
does not finish on every run, and the finding type then moves between
`import_trade` and `import_vs_scale` (both `REVIEW`; earlier generations showed
each). Lua 5.4 and LuaJIT agree on the verdicts where both were run (the
hand-built factories and a Space Age slice), and `make_sample.lua` draws the same
sample on both.

## Record (2026-12-22)

Tree: 9fa8827 plus this folder. Data: the research corpus (1678 pyanodon and 360
Space Age dumps) and the 16 hand-built factories normalized with Factorio 2.1
data. All numbers below are sheets, read with the rules as they stand after the
rulings of 2026-12-22; "before the rulings" refers to the rules of 5d636be.

**Calibration (121 cases).** The triage's verdict matches the key on 121 of 121,
and it reports every finding type the key names (the key names the finding a case
is known for; on 10 cases the triage adds a second one). No reviewer model has
read this version of the rubric yet. On the rubric before the rulings Sonnet's
verdict matched the key of that time on 106 of 106 in each of two runs (with the
triage's finding types on every sheet, and the same between the runs), and on 7 of
7 after the surplus rule was added.

**`legacy`, all 2054 problems, triage.** `OK` 1448 / `REVIEW` 83 / `NG` 523.

| Corpus | Sheets | `OK` | `REVIEW` | `NG` |
| --- | --- | --- | --- | --- |
| hand-built | 16 | 16 | 0 | 0 |
| Space Age | 360 | 267 | 13 | 80 |
| pyanodon | 1678 | 1165 | 70 | 443 |

Findings (46 sheets carry two): `outsourced` 301, `makeup_excess` 119,
`target_missed` 67, `improvable_with_raw` 48, `out_of_scale` 41, `scale_vs_import`
24, `surplus_trade` 23, `makeup_vs_scale` 11, `import_vs_scale` 7, `import_trade`
6, `makeup_vs_surplus` 5. No `not_converged`, `target_not_met`, `improvable`,
`wasted_machines` or `improvable_at_scale`.

Before the rulings the same sheets read `OK` 1460 / `REVIEW` 120 / `NG` 474. What
moved: 55 `REVIEW` -> `NG` (49 `makeup_vs_surplus` -> `makeup_excess`; 6 missed
targets that nothing makes or uses -> `target_missed`), 12 `OK` -> `REVIEW` (the
audited plan runs 300 to 1000 times the machines of a plan that imports a makeable
material: `scale_vs_import`), 6 `NG` -> `REVIEW` (5 `outsourced` ->
`import_vs_scale`, 1 `makeup_excess` -> `makeup_vs_scale`). The 4 `paper_target`
sheets are `makeup_excess` now.

The 67 `target_missed` sheets all run zero machines, and all carry the marker
(no running recipe makes or uses the target material). Read against the solver's
own variables, 65 of them bring the target material in and hand it out (48 as a
shortage import, 17 as an initial source) and 2 use the target relaxation
(pyanodon `seed_124 cycle_recipe tnetneg h48`, `seed_23 cycle_recipe ttrapdown
h48`) - the two problems earlier research counted as "target given up".

The 301 `outsourced` sheets by the machines of the smallest clean reference plan
against the audited plan: no more 92, up to x2 94, up to x10 61, up to x100 41, up
to x300 9, beyond x300 but fewer than 300 machines more 4 (pyanodon `seed_26
cycle_scc tnetneg h24` 71.8 against 0.1, `seed_131 cycle_recipe tnetneg h48` 83.8
against 0.13, `seed_38 cycle_recipe ttrapdown h48` 167 against 0.3, `seed_10
cycle_scc ttrapdown h24` 26.9 against 0.05). The 13 sheets from x100 on are the
ones `EXTREME_SCALE` decides; the largest absolute cases under it are `seed_65
cycle_recipe ttrapdown h24` (5365 machines against 49.4, x108) and `seed_44
cycle_scc ttrapdown h24` (4992 against 29.7, x168).

**The sample for `legacy`** (`make_sample.lua` defaults, seed 1, `--always
bundle16`): 176 of the 2054 sheets - 16 `always`, 60 of 606 `flagged`, 60 of 525
`ok_differs`, 40 of 907 `ok_same`; 128 pyanodon, 32 Space Age, 16 hand-built; 12 of
the 24 groups are prone. If a reviewer agrees with the triage on all of them, at
most 32 (5.3%) of the flagged sheets, 36 (6.9%) of `ok_differs` and 102 (11.2%) of
`ok_same` differ, at 95%. Not read by a reviewer yet.

**`essential`, all 2054 problems, triage only.** `OK` 1566 / `REVIEW` 56 / `NG`
432 (hand-built 16 / 0 / 0, Space Age 257 / 9 / 94, pyanodon 1293 / 47 / 338).
Findings (65 sheets carry two): `makeup_excess` 252, `improvable_with_raw` 160,
`out_of_scale` 59, `scale_vs_import` 31, `target_missed` 20, `makeup_vs_scale` 14,
`makeup_vs_surplus` 6, `improvable_at_scale` 3, `import_trade` 2, `not_converged`
2, `surplus_trade` 2, `import_vs_scale` 1, `improvable` 1. No `outsourced`.

Against `legacy`, problem by problem: 222 `NG` -> `OK` and 22 `REVIEW` -> `OK`,
but 124 `OK` -> `NG` and 14 `REVIEW` -> `NG`; 294 are `NG` under both. The norm
prices loop makeup like a raw input and an avoidable surplus 1024 times that, so
it buys makeup to remove small surpluses (`makeup_excess` 119 -> 252) and leaves
imports that more raw input would remove (`improvable_with_raw` 48 -> 160). On 18
problems it brings the target material in and runs nothing, 17 of them with the
target at a loop-makeup position; with the 2 plans that did not converge these are
the 20 `target_missed`. Before the rulings these sheets read `OK` 1579 / `REVIEW`
111 / `NG` 364; 75 went from `REVIEW` to `NG`, 72 of them `makeup_vs_surplus` ->
`makeup_excess`. A sample with
`--previous <the legacy tsv>` draws 236 sheets, 60 of them from the 570 problems
the triage reads differently under the two norms.

**Other plans on the hand-built factories** (the shipped norms `l1`, `linf`,
`batch`, `smart` and the LAX formulation; 80 sheets): `OK` 62 / `NG` 18, as before
the rulings. The 18 are the plans that leave the approved baseline: the
quality-loop cheat (5), Fulgora top down and bottom up importing makeable
intermediates (5 each), and the space platform importing an intermediate (2) or
letting ice out (1).

**Sonnet over the corpus, before the rulings (history).** The first plan was to
have the reviewer read every sheet. 444 of the 2054 `legacy` sheets were read (the
hand-built factories and the first 428 pyanodon sheets in name order): `OK` 331 /
`REVIEW` 13 / `NG` 100, and 442 agreed with the triage of that version. Both
disagreements were faults of the method, fixed since:

- the triage's R2 took a TIGHTEN plan that meets a target by opening a new import
  for a proof (it now requires TIGHTEN's verdict to be `books` / `books_raw`);
- a plan that lets out a consumable surplus which a clean reference does without,
  at no more import, had no rule. Sonnet reported it as `other`; it became the
  surplus rule (R6).

The run stopped there, and the maintainer chose a sample over reading everything
("Reading a sample").

**Cost of a reviewer session.** About 115k tokens and half a minute per batch of
ten sheets; twenty sessions in parallel worked. All 2054 sheets of one plan
generate in about 7 minutes on four LuaJIT processes.
