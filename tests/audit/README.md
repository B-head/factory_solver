# tests/audit/

**Plan audit**: a repeatable way to answer the question the maintainer used to
answer by eye — *is this solved plan one a player would actually build?* — for
every sample problem, with a language model (Claude Sonnet) as the reviewer.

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
   played a factory game: the game in one page, what makes a plan good, how to read
   a sheet, a decision procedure **R1–R8** (R6b included) that ends in `OK`, `NG`
   (a defect: a better plan is on the sheet) or `REVIEW` (a trade-off the
   maintainer has to rule on), and a casebook of 19 real cases with their numbers.
3. **Two readers of the same sheet.**
   - The **reviewer model** gets the rubric, the task description
     ([JUDGE.md](JUDGE.md)) and a batch of sheets, and writes one JSON line per
     sheet: what it read off the sheet, the verdict, the findings with the numbers
     that trigger them, and a two-sentence summary in Japanese for the plan's
     author.
   - The **mechanical triage** (`triage.lua`) applies the same R1–R7 (R8, `other`,
     is the reviewer's alone) to the facts record written next to each sheet. The
     reviewer never sees it.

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
such a plan as *the factory does not make the target* (`NOT MET`), which is what a
player would see built; whether the solver gave the target up or bought it is not
told apart.

## Files

| File | Role |
| --- | --- |
| `audit_lib.lua` | Loading problems, the structure facts, the reference plans, the ledger, traces. |
| `sheet.lua` | Renders one audited plan as the text sheet and as a facts record. |
| `audit.lua` | One audited plan end to end (shared by the two generators). |
| `make_sheets.lua` | CLI: sheets + `facts*.jsonl` for dumps / a directory of dumps / a bundle. |
| `triage.lua` | The mechanical reading of RUBRIC.md R1–R7 (R6b included). |
| `make_batches.lua` | CLI: packs sheets into batch files, one per reviewer session. |
| `aggregate.lua` | CLI: triage vs. reviewer runs vs. known answers; report and TSV. |
| `make_calibration.lua` | CLI: blind sheets with known answers from `calibration_cases.lua`. |
| `calibration_cases.lua` | The 110 calibration cases and why each answer is known. |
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

# 3. Batches for the reviewer (10 sheets / 90 kB each by default).
lua tests/audit/make_batches.lua --sheets out/sa --sheets out/py --sheets out/b16 --out judge/batches

# 4. One reviewer session per batch (see below), each writing judge/out/batch_NNN.jsonl.

# 5. Join everything.
lua tests/audit/aggregate.lua --sheets out/sa --sheets out/py --sheets out/b16 \
    --verdicts sonnet=judge/out --report audit_report.md --tsv audit.tsv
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
shuffled. `calibration_cases.lua` holds 110 cases; the `origin` of each says why
its answer is known:

| Origin | Cases | Why the answer is known |
| --- | --- | --- |
| `approved` | 16 | The 16 hand-built factories under the default norm: the baseline the maintainer approved by eye (`BUNDLE16_V060` in `manage/smoke_rcon.lua`). All `OK`. |
| `known_defect` | 12 | Documented defects: the quality-loop "cheat" (buying the upgraded intermediates instead of running the loop; 5 plans), the Fulgora top down collapse (importing makeable intermediates; 5 plans), and two regressions of approved plans (Fulgora top down letting its science pack out instead of researching it, Begining running only the miner). All `NG`. |
| `deviation` | 8 | Other norms (and the LAX formulation) whose plans leave the approved baseline on the hand-built factories by importing a makeable intermediate or letting out a material the baseline uses. All `NG` - by the rubric, not by a ruling of the maintainer: a comment in `manage/smoke_rcon.lua` calls the un-gated norms' divergences "valid alternative solutions". |
| `sabotage` | 17 | An approved plan spoiled in a known way (scaled, a recipe dropped or boosted, a pointless fill/empty loop, an unfinished solve). All `NG`. |
| `threshold` | 1 | The same pointless loop below the 5% waste threshold: `OK`. |
| `corpus` | 56 | Corpus plans read one by one against the rubric: 52 picked by a seeded stratified draw over the triage's finding types, 4 added by hand for R6b. 16 `OK`, 21 `NG`, 19 `REVIEW`. |

Six of the cases are also casebook cases of the rubric (marked `+casebook`), so a
reviewer can score those by recall; the report gives accuracy per origin.

`<change>` suffixes of a case's plan (`+scale:0.5`, `+drop:<recipe>`,
`+boost:<recipe>:<f>`, `+set:<recipe>:<n>`, `+zero`, `+state:<name>`) spoil a plan
in a known way; see the header of `make_calibration.lua`.

## What the thresholds are

| Constant | Value | Meaning |
| --- | --- | --- |
| `triage.MATERIAL_CUT` | 0.2 | TIGHTEN removing a book, or cutting it by this share, is a defect. |
| `triage.WASTE_CUT` | 0.05 | The same books on this share fewer machines is waste. |
| `triage.EXCESS_CUT` | 0.5 | Against another plan, the import total has to fall to this share to count. |
| `triage.EXTREME_SCALE` | 1000 | "Make it instead of importing it" is an open question only from this machine factor on. |
| `triage.OUT_OF_SCALE`, `OUT_OF_SCALE_MACHINES` | 10, 10 | A plan is out of scale when a clean reference needs this many times (and this many) fewer machines. |
| `audit_lib.TRACE_SHARE` | 0.01 | An imbalance under this share of the material's own flow is a trace: listed, never a finding. |
| `audit_lib.TARGET_REL` | 0.002 | A target counts as met within this relative miss. |
| `audit_lib.SAME_REL` | 0.005 | Two plans (or two import totals) this close are the same. |
| `triage` `EDGE` (local) | 1e-6 | Every threshold above is inclusive within this relative tolerance, so a quantity that sits exactly on a threshold (an import total of exactly half) reads the same on every run. |

They were set by reading real sheets, not derived: the approved quality loop runs
76 times the machines of importing its product, so "far more machines" alone
cannot be a defect; the smallest imbalance a hand-built factory relies on is 4e-4
of its plan's largest flow, so the trace rules stay below that.

## Limits

- **The rubric is the maintainer's taste written down by someone else.** The
  reviewer model applies it faithfully (see the record below), which says the
  rules are stated clearly — not that they are right. What anchors them is the
  approved baseline, the documented defects and the maintainer's reading of the
  casebook; a class of verdicts the maintainer disagrees with is fixed by changing
  the rule in RUBRIC.md and `triage.lua` and re-running the calibration.
- **`REVIEW` is not a verdict.** It marks a trade-off the written problem
  definition does not settle (loop makeup against surplus, an import against
  1000 times the machines). Those need a ruling per class, after which the rule
  becomes `OK` or `NG`.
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
of `pairs()` changes from process to process. Two independent generations of the
same 2134 sheets (the 2054 problems under `legacy`, and the 16 hand-built factories
under five other norms) gave the same verdict on every sheet. The sheets
themselves differ only in the order of entries that print equal and in last
digits, with one exception: on pyanodon `seed_73 cycle_recipe tnetneg h48` a
reference plan lands on one of two different solutions, and the finding type moves
between `import_trade` and `import_vs_scale` (both `REVIEW`). Lua 5.4 and LuaJIT
agree on the verdicts where both were run (the hand-built factories and a Space
Age slice).

## Record (2026-12-22)

Tree: 9fa8827 plus this folder. Data: the research corpus (1678 pyanodon and 360
Space Age dumps) and the 16 hand-built factories normalized with Factorio 2.1
data. All numbers below are sheets.

**Calibration (110 cases).** The triage's verdict matches the key on 110 of 110.
Sonnet's verdict matched it on 106 of 106 in each of two runs over the cases that
existed then, and on 7 of 7 with the current rubric (the four R6b cases and three
`OK` cases next to that rule). In both runs Sonnet's verdicts and finding types
were the same as the triage's on every sheet, and the same between the runs. (The
key names the finding a case is known for: on six cases both readers add a second
finding, and on the unstable sheet named above both report the other type.)

**`legacy`, all 2054 problems, triage.** `OK` 1460 / `REVIEW` 120 / `NG` 474.

| Corpus | Sheets | `OK` | `REVIEW` | `NG` |
| --- | --- | --- | --- | --- |
| hand-built | 16 | 16 | 0 | 0 |
| Space Age | 360 | 268 | 40 | 52 |
| pyanodon | 1678 | 1176 | 80 | 422 |

Findings (46 sheets carry two): `outsourced` 306, `makeup_excess` 67,
`makeup_vs_surplus` 62, `target_missed` 61, `improvable_with_raw` 48,
`out_of_scale` 41, `surplus_trade` 23, `scale_vs_import` 11, `import_trade` 7,
`target_not_met` 5, `paper_target` 4, `paper_target_trade` 3, `import_vs_scale` 1,
`target_vs_makeup` 1. No `not_converged`, `improvable`, `wasted_machines` or
`improvable_at_scale`.

The 67 sheets whose target is not made all run zero machines. Read against the
solver's own variables, 65 of them bring the target material in and hand it out
(48 as a shortage import, 17 as an initial source) and 2 use the target relaxation
(pyanodon `seed_124 cycle_recipe tnetneg h48`, `seed_23 cycle_recipe ttrapdown
h48`) - the two problems earlier research counted as "target given up".

**Sonnet over the corpus (partial).** 444 of the 2054 sheets were read (the
hand-built factories and the first 428 pyanodon sheets in name order), with the
rubric as it was before R6b: `OK` 331 / `REVIEW` 13 / `NG` 100. 442 agreed with the
triage of that version. Both disagreements were faults of the method, now fixed:

- the triage's R2 took a TIGHTEN plan that meets a target by opening a new import
  for a proof (it now requires TIGHTEN's verdict to be `books` / `books_raw`);
- a plan that lets out a consumable surplus which a clean reference does without,
  at no more import, had no rule. Sonnet reported it as `other`; it became R6b.

Against the current rules 440 agree; the other 4 are R6b sheets, of which Sonnet
had called 3 `OK` (right under the rubric it was given) and 1 `REVIEW other`. The
remaining 1610 sheets (1250 pyanodon, 360 Space Age) have the triage's verdict
only.

**`essential`, all 2054 problems, triage only.** `OK` 1579 / `REVIEW` 111 / `NG`
364. Against `legacy`: `outsourced` 306 -> 0 and `target_missed` 61 -> 16, but
`makeup_excess` 67 -> 180, `improvable_with_raw` 48 -> 163, `makeup_vs_surplus`
62 -> 86, `out_of_scale` 41 -> 59, `not_converged` 0 -> 2. 121 problems that are
`OK` under `legacy` are `NG` under `essential`, 222 go the other way. The norm
prices loop makeup like a raw input and an avoidable surplus 1024 times that, so
it buys makeup to remove small surpluses, and where the target material itself
sits at a makeup position it buys the target (18 plans on zero machines).

**Other plans on the hand-built factories** (the shipped norms `l1`, `linf`,
`batch`, `smart` and the LAX formulation; 80 sheets): `OK` 62 / `NG` 18. The 18
are the plans that leave the approved baseline: the quality-loop cheat (5),
Fulgora top down and bottom up importing makeable intermediates (5 each), and
the space platform importing an intermediate (2) or letting ice out (1).

**Cost of a reviewer session.** About 115k tokens and half a minute per batch of
ten sheets; twenty sessions in parallel worked.
