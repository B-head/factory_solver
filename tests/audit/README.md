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
     - `TRIM` — the audited plan with machines switched off: no recipe runs on
       more machines than the audited plan gives it, the targets stay met, no
       import grows; what leaves the factory is free. It shows the work the
       targets do not need and what that work does (the raw input it draws,
       which surplus it turns into which).
     - `LEAN` — the floor: the fewest machines that meet the targets on the
       audited plan's imports. Any placed recipe may run, on any number of
       machines; no import grows; raw inputs and what leaves the factory are
       free. No plan that brings in no more than the audited one is smaller.
     - (`KEEP` — the floor inside the audited plan's own books — is still
       computed with `--refs ...,keep`. No rule has read it since the rework of
       2026-12-28, and it is off by default.)
     - `STRICT` — never imports what the recipes can make; loop makeup costs what
       a raw input costs, an avoidable surplus 1024 times that.
     - `SPARING` — the same gate, but buys as little loop makeup as the targets
       need (makeup priced 64 times an avoidable surplus).
     - `LAX` — may break any book at one flat price.

     The three priced plans bracket the open question (import or make, makeup or
     surplus). They are evidence, not the answer: a sheet never says which plan is
     right. Under a priced plan that buys less than the audited one, the sheet
     prints whether buying less that way is worth it by the declared rates
     (`audit_lib.order_worth`).

     `TIGHTEN`, `TRIM`, `LEAN` and `KEEP` are solved twice when needed. The first solve is
     *closed*: an import or surplus the audited books do not have has no escape
     variable at all, and an audited one cannot pass its cap, so the result is
     inside the audited plan's books by construction. Where that solve does not
     finish, a second one prices those escapes instead (256 times the shipped
     tier). Its plan is read back against the audited books: where it stayed
     inside them it is as good a proof, and where a price was paid it is a
     trade, which proves nothing, and the sheet prints `not available`.
   - **H. Steering with markers** — a measurement, not a comparison. The
     smallest plan of section G that meets the targets on at least 5% fewer
     machines is taken as a plan a player might want. The materials it lets out or buys in
     a larger amount are marked ("Allowed surplus" / "Allowed purchases"), and
     the audited plan's own solver runs again with those markers. The section
     prints where that plan lands: `ARRIVES`, `STOPS SHORT`, `UNCHANGED`,
     `LARGER` (with whether less of what is unmarked is bought or left over) or
     `NO PLAN` (`audit_lib.steering`; the same code as `marker_reach.lua`).
     Where that falls short, everything the smaller plan lets out or buys is
     marked and the solver runs a second time (`SECOND TRY`); arriving on
     either try is arriving.
     Only for a finished, target-meeting plan of a solver that reads the
     markers (`essential`, `legacy`).
2. **The rubric** ([RUBRIC.md](RUBRIC.md)). Written for a reviewer who has never
   played a factory game: the game in one page, what makes a plan good (it is of
   use to the player who builds it), how to read a sheet, a decision procedure
   **R1–R7** in three questions (is the plan broken; does it follow the declared
   order; can a player who wants another plan get it with markers) that ends in
   `OK`, `NG` (broken or off the order, and a plan on the sheet proves it) or
   `REVIEW` (the plan is in order, but the markers do not lead to the smaller
   plan the sheet shows), and a casebook of real cases with their numbers. See
   "The rework of 2026-12-28" for how the rules came to this form.
3. **Two readers of the same sheet.**
   - The **reviewer model** gets the rubric, the task description
     ([JUDGE.md](JUDGE.md)) and a batch of sheets, and writes one JSON line per
     sheet: what it read off the sheet, the verdict, the findings with the numbers
     that trigger them, and a two-sentence summary in Japanese for the plan's
     author.
   - The **mechanical triage** (`triage.lua`) applies the same R1–R6 (R7, `other`,
     is the reviewer's alone) to the facts record written next to each sheet. The
     reviewer never sees it.

   Both decide on the numbers **as the sheet prints them**. The facts record holds
   every amount at full precision, but a book cut by 19.98% prints as `-20.0%`,
   and a triage that compared the unrounded number parted with the reviewer on
   every sheet where the rounding lands on a threshold. So the number formats live
   in one place (`shown.lua`): the sheet prints with them and the triage compares
   what they show. For the same reason a sheet prints every ratio a rule asks for
   (`xK the audited total`, the `WORTH IT` / `NOT WORTH IT` of the declared
   rates, the word of section H), so that no reader has to divide or multiply
   rounded numbers.

   The triage costs nothing, so it reads every sheet. The reviewer reads a sample
   that the triage's reading steers (see "Reading a sample"), or everything.

   `aggregate.lua` joins the two and lists every sheet where they disagree. A
   disagreement is either a rule the rubric states badly or something only a
   reader notices; both are worth a look, and they are the only sheets a person
   has to open.

   It also holds what the reviewer read off each sheet against the facts: the
   nine fields of the `read` block of a verdict line (solver state, targets, the
   untouched-target words, the outcome of TIGHTEN, the number of avoidable
   imports, the import total, which reference plans are clean, the machine
   total, section H in one word; `triage.read_of` gives what the sheet says). Two readers who
   agree on a verdict have not shown that the reviewer read the sheet, and a
   verdict that agrees on a misread sheet agrees by luck; the report counts the
   sheets with every field right and lists the others (`READ` lines).

The verdict classes and finding types (`outsourced`, `improvable`,
`makeup_excess`, `target_missed`, `marker_short`, `marker_unmoved`, ...) are
defined in RUBRIC.md §4. Every number there is a named constant in `triage.lua` /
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
| `audit_lib.lua` | Loading problems, the structure facts, the reference plans, the ledger, traces, the declared rates, the marker measurement. |
| `sheet.lua` | Renders one audited plan as the text sheet and as a facts record. |
| `shown.lua` | The number formats of a sheet, and the number a reader takes from each (shared by `sheet.lua` and `triage.lua`). |
| `audit.lua` | One audited plan end to end (shared by the two generators). |
| `make_sheets.lua` | CLI: sheets + `facts*.jsonl` for dumps / a directory of dumps / a bundle. |
| `triage.lua` | The mechanical reading of RUBRIC.md R1–R6 (the three questions), and what a sheet says in the fields a reviewer reads off it. |
| `make_sample.lua` | CLI: draws the sheets a reviewer reads when it is not to read them all. |
| `sampling.lua` | The arithmetic of that draw: random stream, allocation, the bound on what was not read. |
| `make_batches.lua` | CLI: packs sheets into batch files, one per reviewer session. |
| `aggregate.lua` | CLI: triage vs. reviewer runs vs. known answers, and the reviewer's reading of each sheet vs. the facts; report and TSV. |
| `marker_reach.lua` | CLI: per problem, the markers that ask for each smaller reference plan and how far the marked plan goes ("The markers, measured"). |
| `marker_report.lua` | CLI: the tables of that measurement, and a TSV. |
| `make_calibration.lua` | CLI: blind sheets with known answers from `calibration_cases.lua`. |
| `calibration_cases.lua` | The 160 calibration cases and why each answer is known. |
| `plans/` | Plans of other solvers kept as numbers (`make_sheets.lua --save-plans`), for the calibration and casebook cases that rest on them. |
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
#    --save-plans <dir> also writes every audited plan as numbers (<id>__<plan>.lua),
#    the file that --plan file:<path> reads back.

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

The marker measurement is separate from the verdicts and reads the same inputs:

```sh
lua tests/audit/marker_reach.lua --out out/reach_py.jsonl --corpus pyanodon --dir <explore_problems> --price 0.0009765625
lua tests/audit/marker_report.lua --tsv out/reach.tsv out/reach_*.jsonl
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
time. A session reads about 140 kB of text (the rubric is 46 kB of it; a batch
holds seven or eight sheets under the 90 kB limit) and takes about half a minute
and 125k tokens.
`aggregate.lua` reports sheets without a verdict and unreadable lines; rerun just
those with `make_batches.lua --only <file of sheet stems>`.

## Reading a sample

The triage reads every sheet for nothing; a reviewer session cost about 125k
tokens per batch when it was last measured (see the record). `make_sample.lua`
picks the sheets the reviewer reads, so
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
| `ok_differs` | `OK`, but a priced reference plan is another plan, TIGHTEN found something, section H steered toward a smaller plan, or a rule looked at something and let it pass (the triage's `weighed`: a purchase the targets need, less makeup that is not worth it by the declared rates, markers that made the plan larger in order): the triage weighed a difference, which is where a wrong `OK` would sit. | 60 |
| `ok_same` | `OK`, and nothing of that kind. | 40 |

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
    --bundle <bundle16_normalized.lua> --root pyanodon=<explore_problems> --root space-age=<explore_sa30> \
    --root quality=<the quality set of the second unseen corpus>
lua tests/audit/make_batches.lua --sheets cal --out judge_cal/batches
# ... reviewer sessions ...
lua tests/audit/aggregate.lua --sheets cal --verdicts sonnet=judge_cal/out --expected cal/expected.tsv
```

The sheets are blind (`calibration/c017`: no problem name, no plan name) and
shuffled. `calibration_cases.lua` holds 160 cases; the `origin` of each says why
its answer is known:

| Origin | Cases | Why the answer is known |
| --- | --- | --- |
| `approved` | 16 | The 16 hand-built factories under the default norm: the baseline the maintainer approved by eye (`BUNDLE16_V060` in `manage/smoke_rcon.lua`). 13 `OK`; 3 `REVIEW` since the rework of 2026-12-28, by question 3 (the plan is in order, and the markers that ask for the smaller plan on its sheet do not lead there). |
| `known_defect` | 12 | Documented defects: the quality-loop "cheat" (buying the upgraded intermediates instead of running the loop; 5 plans), the Fulgora top down collapse (importing makeable intermediates; 5 plans), and two regressions of approved plans (Fulgora top down letting its science pack out instead of researching it, Begining running only the miner). All `NG`. |
| `deviation` | 8 | Other norms (and the LAX formulation) whose plans leave the approved baseline on the hand-built factories by importing a makeable intermediate or letting out a material the baseline uses. All `NG` - by the rubric, not by a ruling of the maintainer: a comment in `manage/smoke_rcon.lua` calls the un-gated norms' divergences "valid alternative solutions". |
| `sabotage` | 19 | A plan spoiled in a known way (scaled, a recipe dropped or boosted, a pointless fill/empty loop, an unfinished solve, a machine switched on in a problem whose target no placed recipe touches). All `NG` (the corpus plan at half scale too, since the rework of 2026-12-28: a plan on its sheet meets the target, by buying). |
| `threshold` | 1 | The same pointless loop below the 5% waste threshold: `OK`. |
| `corpus` | 104 | Corpus plans read one by one against the rubric: 52 picked by a seeded stratified draw over the triage's finding types, 4 added by hand for the surplus rule (R6), 10 added with the rulings of 2026-12-22, each on one side of a threshold those brought in, 20 added with the revision of 2026-12-23: the rework rule (R8) on both sides of each of its thresholds, the scale rule against the trim plan, two plans whose numbers round onto a threshold, and plans whose only "improvement" is a surplus at an unavoidable-surplus position, 9 added with the ruling of 2026-12-26: the excuse of R7 on both sides of each of its two halves, and 5 added with the ruling of 2026-12-27: the second excuse where the total surplus falls to a fifth, where it triples, on both sides of the half it asked for, and where a reference that brings no more in does without the surplus, and 2 added with the two further rulings of that day, on both sides of "less in all", and 2 added with the decision of that day on R6: a larger reference that lets out exactly as much, and a smaller one that does without the surplus. Many of those rules are retired; the cases stayed and their answers were re-derived under the three questions. One more came with the decision of 2026-12-28 on targets no placed recipe touches. Two went from `REVIEW` to `OK` with the second try of section H (2026-12-29). 54 `OK`, 45 `NG`, 5 `REVIEW`. |

The answers of the `corpus`, `deviation`, `sabotage` and `threshold` cases are the
rubric's own: they say what the rules give when read by hand, and move when a rule
moves (the rulings of 2026-12-22 changed 13 of them, the rework rule one, the
ruling of 2026-12-26 three, the ruling of 2026-12-27 twelve, the two further
rulings of that day seven, the rework of 2026-12-28 twenty-nine, three
`approved` ones among them, the second try of 2026-12-29 two). Only `known_defect`, and the first two questions
on `approved`, are answers from outside the rubric.

A case lists every finding type the rules give, not only the one it is known for,
and `aggregate.lua` reports the cases where a reader has the expected verdict for
other reasons (`finding types: N of the M ...`, then one `TYPES` line each). A case
that is not `OK` and lists no type asks for none (none does at present: the one
whose finding moved from run to run left the set on 2026-12-28, see "Run-to-run
noise").

Fourteen cases audit a plan of the `essential` norm (seven from two older
versions of it, seven from the norm as shipped on 2026-12-26). Those plans are
kept as numbers under `plans/` and read back with `--plan file:<path>`, so that
the cases stay what they are when that solver changes.

Sixteen of the cases are also casebook cases of the rubric (marked `+casebook`),
so a reviewer can score those by recall; the report gives accuracy per origin.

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
| A surplus that a reference moves to an unavoidable position? | Not judged well by the measurements so far: `REVIEW`. | R6 `surplus_trade` stays `REVIEW`. Narrowed on 2026-12-27 ("The decision of 2026-12-27 on moved surpluses"): not against a reference that runs more machines and lets out as much in all or more. |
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

The maintainer read the rules as they stood after this and had no objection
(2026-12-23).

## The revision of 2026-12-23

Three things changed the rules once more.

**What the reviewer found.** Sonnet read the calibration set and the `legacy`
sample with the rubric of bd42c05 (numbers in the record below). It agreed with
the key on all 121 calibration cases and with the triage on 173 of the 176 sampled
sheets. The other three it marked `REVIEW other`, and they are one gap: the plan
draws raw input and runs machines to turn a by-product that has to leave the
factory into another material that leaves it as well. On pyanodon `seed_133
cycle_recipe trecipe_con h48` the fuel oil the target gives off is filled into
cans made of raw plastic and steel, on 11.8 machines where 5.1 let the fuel oil
out as it is (a second problem of that seed does the same with cans emptied of
raw methanol); on `seed_132` 2880 machines work 24000/s of gravel into filtration
media that nothing uses. No reference plan showed it, because every one of them
prices a surplus above a machine. So:

- a new reference plan, `TRIM`: the audited plan with machines switched off;
- **R8**, `rework_trade` (`REVIEW`): the trim plan runs at least 5% fewer
  machines, saves raw input, and does without a surplus of the audited plan (gone,
  or cut by a fifth) - unless the work is *cheap* (at most one unit of raw input
  per unit it takes off the avoidable surplus) or what it makes is a *product* (at
  least 0.2 units of pure output per unit of surplus done without). Never `NG`:
  this is one surplus replaced by another, which the rulings leave at `REVIEW`;
- the TRIM half of **R7**, `scale_vs_surplus` (`REVIEW`): the audited plan is far
  out of scale next to its trim plan. That is the plan which multiplies its
  machines to keep an avoidable surplus in. The maintainer decided on 2026-12-23,
  for the `essential` norm, that a solver gives such a plan as it is and that the
  audit reads it as `REVIEW`.

**What the author of another norm found**, reading the sheets of that norm's
plans (the reworked `essential`):

- R3 counted an export at an unavoidable-surplus position as a book that can be
  improved (20 of that norm's 32 `improvable_with_raw` sheets lowered nothing
  else). The rubric's own section 2 says such a surplus costs nothing, and letting
  less of it out takes more machines wherever a solver has not done it already.
  R3 now leaves such a line out, unless the material is a target material.
- The caps of TIGHTEN had 0.1% of head-room, so that the audited plan is an
  interior point of the solve. Inside that head-room a large import can rise by
  more than a small surplus elsewhere amounts to, and the sheet then read
  "improved, nothing made worse" (11 sheets). The head-room is 1e-5 now; rises too
  small to count on their own are added up, and an improvement they pay for is a
  trade (`paid` in the facts); and TIGHTEN and TRIM are solved closed first (see
  "How a verdict is reached").

Checking those turned up a third fault of the same kind. An open (priced) TIGHTEN
solve had bought 0.001/s of an import the audited plan does not have - a trace
for the ledger, with 3/s of the material flowing - and with it removed a whole
surplus of 0.6/s. The plan of an open solve now counts as a proof only when it
stays inside the audited books, traces included (`outside` in the facts);
otherwise the sheet prints `not available` and no rule reads the block.

**Numbers as printed** (see "How a verdict is reached"). Two corpus plans sit on
a threshold by rounding - a cut of 19.98%, an import total of exactly half - and
are calibration cases now. The difference between two totals prints as `0` only
within the noise of two solves (1e-5 of the totals): the half percent used before
hid a real purchase of makeup on eight sheets of `essential` plans, which then
read as `surplus_trade` although the reference had bought makeup to use the
surplus up.

The numbers this revision brought in (5%, a fifth, one unit of raw input, 0.2, and
the use of *far out of scale* against the trim plan) are mine, like the earlier
ones, and were put to the maintainer in the report, with what hangs on them. The
answer (2026-12-23): these are thresholds this audit method newly defined, the
maintainer has no information to judge them by yet, and later research will have
to tell; until then they stand as proposed.

## The correction of 2026-12-26

After the `essential` norm became the default, three of its plans on the 9,796
explorer problems still read `NG`, and all three were errors of this audit, not
of the plans (`docs/research/essential-default.md`). Two rules were wrong. Both
are corrected here; the numbers are in the record of 2026-12-26 below.

**A share of a flow is not a size.** An imbalance under 1% of the material's own
flow was a trace whatever its amount, and the totals that the rules compare
leave traces out. But a plan decides how much of a material it moves. On
pyanodon `seed_158 up_recipe` (second explorer set) the SPARING reference passes
1667/s of hydrogen round a loop, so the 6.667/s it is short of is 0.4% of that
flow and was a trace: the reference seemed to bring in nothing, and the audited
plan read `NG makeup_excess` although both bring in the same 6.667/s. On `seed_375` (third set) the LAX reference brings in
0.1/s of `u-236`, a material the recipes can make once a loop is fed, into a
loop that loses 0.1% a pass. That was a trace too, so the reference seemed to
import nothing, and the `essential` plan, which buys 0.6173/s of loop makeup
like STRICT and SPARING, read `NG makeup_excess`. The `legacy` plan of that
problem is the LAX plan, and read `OK` with its import hidden.

The share rule now applies only while the amount is also under 0.1% of the
largest target (`audit_lib.TRACE_SHARE_ASKED`). The residue rules are as they
were (a millionth of the plan's largest flow, the solver's tolerance, 1e-5 of
the largest target, a material only idle recipes touch). The number was set by
looking at what the share rule alone had hidden on the third pyanodon set, five
plans a problem: where the amount is residue of the interior-point method it
stays under 4e-4 of the largest target, and the two imports above are 0.1 and
0.33 of it.

**A relabelling is not a place.** A temperature bridge relabels a fluid
(`steam@500` becomes `steam@15..2000` for a recipe that takes any steam in that
range) and costs nothing, so the same plan can be written with its shortage
under either key. The ledger recomputes the bridge flows as a maximum flow and
booked a shortage wherever that flow happened to leave it, which was the range
the consumers take. The structure labels of the two keys differ: the key the
loop is fed at is a loop-makeup position, the range is "makeable once a loop is
fed". So steam bought as loop makeup and relabelled read as a makeable material
brought in: `NG outsourced` on pyanodon `seed_411` (third set), and `REVIEW
import_trade` wherever every reference bought it the same way - 11 of the 13
`import_trade` sheets that the test on the second set reported (steam on 9,
`outlet-gas-04` on 2).

`bridge_flows` now takes the structure, and leaves a fluid's shortage and
surplus where no plan could avoid them, as far as the bridges allow:

- the maximum flow fills the keys that are no loop-makeup position first, and
  draws first on the keys that are no unavoidable-surplus position;
- a shortage that is still left at a key the recipes can only make once a loop
  is fed is moved up the bridges to the nearest loop-makeup position, and a
  surplus at a key that cannot be used up on its own down to the nearest
  unavoidable-surplus position;
- a key that the recipes can make from raw inputs keeps its shortage (bringing
  that in is avoidable under any label), a consumable one its surplus, and
  nothing is moved onto or off a target material.

A sheet says `relabelled as` / `relabelled from` where a bridge carries the
amount, and RUBRIC.md tells the reviewer to judge by the `structure:` label of
the line. Three things in the code follow from the move:

- "only idle recipes touch it" is now asked along the bridges: steam brought in
  at 500 degrees for a running consumer of `steam@15..2000` is in use, also
  when the one recipe that names 500 degrees is idle;
- the boxes of TIGHTEN and TRIM cap a moved surplus under the key it is made
  at. `create_problem` gives a consumer's range no surplus escape, so a cap at
  the unavoidable-surplus position would cap nothing and close the escape the
  plan uses (six sheets, all of them `not available` or a trade until this was
  seen);
- the facts files carry `trace_import_units`, `trace_avoidable_import_units`,
  `trace_surplus_units` and `asked`. No rule reads them; they are there to
  check what the trace rule hides.

**What moved.** Rule by rule, from generating every sheet twice on the same
tree, once with the rules before and once with the rules after (`essential`),
and from regenerating the `legacy` sheets that differ from the record with the
rules before:

| `essential`, `OK` / `REVIEW` / `NG` | rules before | rules after |
| --- | --- | --- |
| Older explorer corpus, 2,038 | 1,864 / 174 / 0 | 1,864 / 174 / 0 |
| Second explorer set, 3,623 | 3,415 / 207 / 1 | 3,426 / 197 / 0 |
| Third explorer set, 4,135 | 3,883 / 250 / 2 | 3,889 / 246 / 0 |
| All, 9,796 | 9,162 / 631 / 3 | 9,179 / 617 / 0 |

26 sheets differ between the two columns. On 17 of them every reference solve
ended the same way in both generations, so the rules moved them. All are
pyanodon problems of the second and third set:

- `NG` to `OK`, 3: the three false defects (`seed_158`, `seed_375`,
  `seed_411`).
- `REVIEW import_trade` to `OK`, 12 (`seed_199`, `221`, `239` twice, `287`,
  `293` four times, `391`, `406`, `450`): loop makeup bought under one
  temperature and relabelled. A thirteenth sheet (`seed_450 ttrapdown h48`)
  loses `import_trade` and stays `REVIEW rework_trade`.
- `OK` to `REVIEW rework_trade`, 1 (`seed_264 cycle_recipe tnetneg h24`). 671/s
  of steam made at 150 degrees has to leave. The plan heats it to 500 degrees
  on 3.4 machines and 0.67/s of fuel rods and lets it out there; the trim plan
  lets it out as it is made. Booked under `steam@150` ("consumable once a
  surplus leaves downstream") the trim plan's steam counted as an avoidable
  surplus that the audited plan's work removes, which excused the work. It is
  the same steam at the same unavoidable-surplus position (`steam@15..500`),
  so the work removes nothing and the rule now asks. What makes the norm heat
  it is in `docs/research/essential-default.md` ("Open").

On the other 9 a reference solve ended differently in the two generations
(finished in one, `singular` or with the target given up in the other). All
nine are on the two quality corpora (see "Run-to-run noise").

No sheet of the older corpus changed its verdict or its finding types.

| `legacy`, `OK` / `REVIEW` / `NG` | record | rules after |
| --- | --- | --- |
| Older explorer corpus, 2,038 | 1,391 / 123 / 524 | 1,391 / 123 / 524 |
| Second explorer set, 3,623 | 2,676 / 180 / 767 | 2,679 / 170 / 774 |
| Third explorer set, 4,135 | 3,123 / 233 / 779 | 3,123 / 228 / 784 |
| All, 9,796 | 7,190 / 536 / 2,070 | 7,193 / 521 / 2,082 |

The `legacy` record is the audit of the tree before (the norm's plans did not
change since). 33 sheets differ from it. The 30 that differed in a first
generation were generated again with the rules before, which shows 20 moved by
the rules, all pyanodon:

- `REVIEW import_trade` to `NG outsourced`, 11 (`seed_221`, `287` twice, `293`
  four times, `391`, `406`, `450` twice). The plan imports materials the
  recipes can make once a loop is fed (`sand-casting` on `seed_293`, `latex`
  on `seed_450`, `fish-egg` on `seed_287`) where STRICT imports at loop-makeup
  positions only, steam among them. The references' steam used to read as a
  makeable import too, so no reference was clean and the rule could only ask.
- `OK` to `NG outsourced`, 1: `seed_375`, the import the share rule hid.
- `REVIEW import_trade` to `OK`, 2 (`seed_239` twice; the plans equal the
  `essential` ones).
- `REVIEW surplus_trade` to `OK`, 2 (`seed_284 trecipe_con h24`, `seed_398`): a
  surplus made at one temperature (`neutron@100`, `steam@150`) whose
  unavoidable-surplus position is the range its consumers take.
- another finding type on an `NG` sheet, 4 (`seed_450 h48` twice: `import_trade`
  to `outsourced`; `seed_21` of the older corpus twice: `outsourced` to
  `makeup_excess`).

The other 13 are on the two quality corpora, and none was traced to the rules:
on six the first generation with the rules after still agreed with the record;
four read the same with the rules before as after (they differ from the record
for another reason, which was not looked for); on three a reference solve ended
differently in the generation with the rules before than in both generations
with the rules after (see "Run-to-run noise" for why that is not a proof either
way).

One TRIM block was lost to the trace rule: on pyanodon `seed_35 cycle_recipe
ttrapdown h48` (`essential`, `REVIEW out_of_scale` before and after) the trim
plan lets out 0.0039/s of the target material, 0.39% of its flow, to switch
311 machines off. That was a trace and the block read "the targets are met on
fewer machines"; it is an amount the solve decided, a target material may not
leave in a larger amount, and the block now reads `not available`.

**What was checked.** The calibration set regenerated with these rules: the
triage agrees with the key on 141 of 141 cases and names the expected finding
types on 140 of 140. The hand-built factories: 32 of 32 sheets `OK` (`essential`
and `legacy`). No reference plan of the 19,592 sheets has hidden imports that
would carry its import total over the half of the audited plan's that the
makeup rule asks for. The seven `import_trade` sheets that `essential` keeps
were read: each imports an item that the recipes can make once a loop is fed
(the animal or plant of the tier below the target's), every reference that
meets the target imports it too, and STRICT and SPARING give the target up. No
bridge is involved, and `REVIEW` is what the rules give.

**What was not.** No reviewer model has read a sheet since the wording of the
`traces` line and the `relabelled` partners changed; the triage does not read
either. The reading of quality problems whose plan imports the target's
normal-quality item in bulk and recycles it was left alone: there is no ruling
on that form.

## The ruling of 2026-12-26

**The question.** After the correction above, 392 of the 617 `essential` plans
that read `REVIEW` carried a scale finding: the plan runs ten or hundreds of
times the machines of a reference plan. The maintainer's idea was to look at
which way the objective pushes the recipe that carries those machines: where
the solver is trying to shrink it and cannot, the machines are needed and the
plan could pass. `docs/research/objective-direction.md` is the study. In short:

- The direction can be read from the shadow prices of a finished solve, and it
  agrees well with experiment (correlation 0.90 with the share of machines TRIM
  switches off, over 610 plans).
- Read alone it is not safe. Of 49 scale plans that the prices call "needed", 15
  shrink when a surplus is made cheap, 8 of them tenfold: the smaller plan runs
  a recipe that is idle in the audited one, and an idle recipe has no price to
  read. Only solving again shows it.
- Solving again separates the scale plans cleanly. In 57 nothing shrinks, and
  in every one of those the smaller reference plan brings more in: a material
  the recipes can make (36), or more loop makeup (21).

**The ruling.** Put to the maintainer as: these plans are large only because
they do not import; should the audit pass them? The answer (2026-12-26, in
translation): "Even if some would call it NG, when only unrealistic plans are
possible I make it OK. Those two [the plan that avoids importing a makeable
material, and the plan that saves loop makeup] look OK to me, so they are OK."

**What changed.**

- A sixth reference plan, **LEAN** (`audit_lib.plan_lean`): the fewest machines
  that meet the targets on the audited plan's imports. It is TRIM's problem
  with the machine caps taken off and every placed recipe allowed, and with
  machines as the one thing that costs: a raw input, an import inside its cap
  and a surplus all cost 2^-20 a unit (`LEAN_FLOW_COST`) against 2^-6 for a
  machine. Every plan that meets the targets without bringing more in, of any
  material, is a point of that problem, so its machine count is a floor under
  all of them. It is solved closed first and priced second and read back
  against the audited books, like TRIM (`audit_lib.leaned`).
- **The excuse of R7.** An `out_of_scale` or `scale_vs_import` finding against a
  reference is dropped when (1) the audited plan is not out of scale next to
  LEAN and (2) LEAN is itself as far above that reference as the finding asks
  of the audited plan (x10 and 10 machines for a clean reference, x300 and 300
  for one that imports a makeable material). The triage records such a pass as
  `weighed: scale_floor`, so the sample of `OK` sheets takes it up.
- The sheet prints the LEAN block, and under each priced reference a `next to
  LEAN` line, so that both halves of the excuse are printed comparisons. The
  `read` block of a verdict line has a tenth field, `lean`.
- Section 2 of the rubric says when a plan nobody would build is still the
  answer; casebook case 18 (170,173 machines, the floor at 39,944, the plan that
  imports at 15.8) moved from `REVIEW` to `OK`, and cases 30 and 31 are new.
- Calibration: three corpus cases moved from `REVIEW` to `OK` (c006, c059,
  c113), and nine were added on both sides of each half of the excuse (c142 to
  c150); 150 cases.

**Three decisions inside LEAN**, each made on a plan that showed the need:

- *A target material may leave.* TRIM never lets a target material out in a
  larger amount, and the first LEAN did the same. On pyanodon `seed_129
  cycle_scc ttrapdown h24` the target is 1/s of charcoal briquettes; the
  `essential` plan makes them and runs 3,360 machines to use them up, and
  every reference makes them on 2.7 machines and lets them leave, on the same
  imports. Held to the audited plan's zero, LEAN said `NO SMALLER PLAN` and the
  excuse passed the plan as "what not importing costs", which it is not: the
  references import nothing more. Six of 617 plans turned on this. LEAN now
  lets a target material leave; the plan stays `REVIEW out_of_scale` (case 30).
  Whether using a product up or letting it out is the better plan is not
  decided by that: the floor only must not hide the smaller plan.
- *Except one the audited plan brings in.* The solver's target row counts an
  import of the target material towards the target. A plan that brings the
  target in and hands it straight out meets its target on no machine, and LEAN
  did that, in whole or in part, on six plans (Space Age `seed_130 cycle_recipe
  tnetneg h24`: 53 machines down to 0.0002). The books net an import against
  an export of the same material, so they read the target as missed and the
  block as `not available`. So where the audited plan brings a target material in (an input
  budget, a makeup position, a material the target asks to be used up), that
  material is held as in TRIM. What this gives up: where such a material could
  also be made in a net amount and let out, the floor is too high. Then the
  material is makeable and the audited plan imports it, which R4 takes up.
- *Both halves.* Condition 2 alone would pass a plan that is large for two
  reasons at once. 67 of the 617 plans are at their floor while the floor is not
  far enough above the reference (pyanodon `seed_103 cycle_recipe tnetneg h24`:
  x14.1 the STRICT plan, of which x9.27 is what making the comb costs and x1.52
  the plan's own; case 31). They stay `REVIEW`: the ruling was given on the
  plans whose whole size is the import's, and this audit has no rule yet for
  splitting a factor.

**What LEAN agrees with.** The study's own floor was the smallest of TRIM and
three solves of the shipped pump with the surplus priced at 1, 1/64 and 1/4096
of a raw input. LEAN is within 10% of it on 602 of the 611 `REVIEW` plans that
have both, smaller on 5 (the cheap-surplus solves do not minimize machines)
and larger on 4, by 24% at most. Those four were not looked into; the study
held its solves to the import total, where LEAN caps every material by itself.

**What it moved** (all 9,796 problems generated again, both norms; the record
is below):

- `essential`: 617 `REVIEW` become 500. The excuse turns 115 sheets from
  `REVIEW` to `OK` (70 `scale_vs_import`, 45 `out_of_scale`) and takes a scale
  finding off six more that keep another one. No `NG` appears.
- `legacy`: 521 `REVIEW` become 472. The excuse turns 49 sheets to `OK` (42
  `scale_vs_import`, 7 `out_of_scale`) and takes a scale type off 11 sheets that
  are `NG` for another reason. The 2,082 `NG` are the same sheets.
- Ten more sheets changed, all on the two quality corpora and none by a rule: a
  reference solve ended differently than in the last generation ("Run-to-run
  noise").
- Of the 249 scale findings from a reference that the `essential` sheets keep,
  11 fail the first half of the excuse alone (the plan is out of scale next to
  its own floor), 67 the second alone, 171 both.
- The 16 hand-built factories read `OK` under both norms as before. Ten are
  `NO SMALLER PLAN`; Begining runs 180 times its lean plan (the miner alone,
  the ore let out), which is why a lean plan on fewer machines is never a
  finding.


## The ruling of 2026-12-27

**The question.** After the ruling above, 500 `essential` plans still read
`REVIEW`, and 484 of them for one reason in several forms: the plan runs more
machines than a smaller plan on the same imports, and the smaller plan lets a
by-product out that the audited plan works up (`out_of_scale`, `scale_vs_import`
and `scale_vs_surplus` on 257 sheets, `rework_trade` on 214, both on 13). Put to
the maintainer as: is a plan that takes ten times the machines so as to leave
nothing over acceptable? The answer (2026-12-27, in translation): "If the front
end lets me name what may be left over, I would rather have the plan with no
surplus on ten times the machines: it is easier to compare." The mod has that
marker (`Solution.surplus_allowed`, the "Allowed surplus" dialog; see
`docs/research/surplus-vs-machines.md`).

The ruling is about a plan that leaves nothing over. How far it reaches beyond
that is this audit's reading, and so is every number below.

**What changed.**

- A seventh reference plan, **KEEP** (`audit_lib.plan_keep`): LEAN's problem
  with the surpluses held as well. Any placed recipe may run on any number of
  machines; no intermediate is imported or let out that the audited plan does
  not import or let out, and none in a larger amount; raw inputs and pure
  outputs are free; machines are the one thing that costs. Where it is no
  smaller, every plan that is smaller brings more in or lets more out, of some
  material. It is solved closed first and priced second and read back against
  the audited books like LEAN; the sheet prints `NO SMALLER PLAN` or `A SMALLER
  PLAN INSIDE THE SAME BOOKS`, and the `read` block of a verdict line has an
  eleventh field, `keep`.
- The TRIM and LEAN blocks print two more things: every surplus of the plan
  added up, the unavoidable-surplus positions included, next to the audited
  plan's (`xK of that`), and, for LEAN, the target materials it lets out that
  the audited plan does not.
- **The second excuse of R7, and the third of R8.** A scale finding against any
  plan (a reference, or the trim plan), and a `rework_trade`, are dropped when
  all of these hold:
  - *A. The plan is at the floor of its own books.* KEEP is no smaller, or
    smaller without the audited plan being out of scale next to it.
  - *B. It leaves less over than the smaller plans on its imports.* For the
    trim plan and the lean plan, each where it is smaller: either it does
    without none of the audited plan's surpluses (the audited plan only keeps
    in what the other lets out; `weighed: surplus_kept`), or the audited plan
    lets out at most half as much in all, counted over every position
    (`weighed: surplus_halved`; the half is `EXCESS_CUT`). The half went the
    same day: see "Two more rulings of 2026-12-27".
  - *C. The smaller plan does not hand the product on.* The lean plan lets no
    target material out that the audited plan uses up, and neither does the
    reference the finding names.
  - *D. A reference that brings no more in lets out all that the audited plan
    does.* Asked only of the reference the finding names, and only when that
    one imports at loop-makeup positions alone and its import total is not
    above the audited plan's: each surplus of the audited plan has to be among
    its exports, in at least that amount (`triage.lua`, `covered`).
- Section 2 of the rubric says which large plans the ruling covers and which
  two kinds it does not; casebook cases 12, 25, 28 and 31 moved from `REVIEW`
  to `OK`, cases 24 and 30 say why they stay, and cases 32, 33 and 34 are new.
- Calibration: twelve corpus cases moved from `REVIEW` to `OK`, five `NG` cases
  lost a scale finding they carried besides, and five were added (c151 to
  c155); 155 cases.
- R2 says in words that a target no placed recipe makes or uses is `REVIEW
  target_not_met` and not the `NG` of an untouched target: the first reviewer
  to meet such a sheet read it as `NG` (see the record).

**Why four conditions.** Each was added on plans that showed the need.

- *A* is rarely the deciding one for `essential`: of the 494 `REVIEW` plans that
  meet their targets, KEEP is no smaller on 491, smaller by 3% and by 51% on
  two, and not available on one. The norm puts a plan at the floor of its own
  books; what A guards is another solver's plan, which may be large for no
  reason at all.
- *B* is where the ruling ends. 345 of the plans let something out that a
  smaller plan does without: they turn one surplus into another. Counted over
  every position, 158 of them leave at most half as much as that plan, 71 cut
  the total by 20 to 50%, 56 by less, 22 leave the same and 38 leave **more**
  (pyanodon `seed_88 cycle_recipe vex_sex trecipe_con h24`: 1,956 machines
  instead of 1.5 take 1.667 units/s of biomass off the books and let 53.33/s of
  hydrogen chloride out, 5.333 units, at an unavoidable-surplus position; case
  33). The shipped norm counts a surplus at an unavoidable-surplus position
  cheaply, so to the solver that plan has no surplus; to a player it has a
  larger one. The audit passes the first group and leaves the rest `REVIEW`.
- *C* came out of the calibration set. Held to A and B alone, the excuse passed
  pyanodon `seed_129 cycle_scc ttrapdown h24` (the briquettes of the ruling
  above: 3,362.7 machines use the product up, 2.7 make it and let it leave) and
  a second plan like it. The product a target asks for is not a surplus the
  player may or may not allow.
- *D* came out of reading the sheets A to C had passed. B weighs the audited
  plan against the trim and the lean plan, which are the smallest plans on its
  imports and let out whatever that takes. STRICT and SPARING are plans on the
  same imports too when they buy no more makeup, and they are priced to let
  little out. pyanodon-new `seed_157 cycle_scc vex_sex tnetneg h24`: 72.1
  machines leave 0.1178 units/s over; the lean plan (2.9 machines) leaves
  1.684, so B held; but the strict plan meets the target on 4.8 machines, with
  no import, and leaves 0.1281, a tenth more, most of it another material.
  Fifteen times the machines for that is not the plan the ruling describes. D reads the
  plain form only: the reference has to let out everything the audited plan
  does. Seven of the 285 sheets A to C passed fail it (space-age `seed_1
  both_recipe vin_sin trecipe_con h12` is case 34), and 278 pass.

**What it moved** (all 9,796 problems generated again, both norms; the record
is below):

- `essential`: 500 `REVIEW` become 222. The excuse turns 277 sheets from
  `REVIEW` to `OK`: 134 where the smaller plans do without none of the audited
  plan's surpluses, 143 by the half. They carried `out_of_scale` (132),
  `rework_trade` (74, and three more together with a scale finding),
  `scale_vs_import` (51) and `scale_vs_surplus` (17). No `NG` appears.
- `legacy`: 472 `REVIEW` become 331. The excuse turns 139 sheets to `OK` (51
  `rework_trade`, 43 `scale_vs_import`, 29 `out_of_scale`, 15
  `scale_vs_surplus`, one with two of them), takes a type off six `REVIEW`
  sheets that keep another, and off 81 sheets that are `NG` for another reason.
  The 2,082 `NG` are the same sheets.
- Six more sheets changed, all on the quality corpora and none by a rule: one
  `essential` sheet and three `legacy` ones went from `REVIEW` to `OK`, one
  `legacy` sheet the other way, and one `NG` sheet gained a type ("Run-to-run
  noise").
- Condition D holds back seven `essential` and three `legacy` sheets that A to
  C would pass, and keeps `out_of_scale` on 17 `legacy` sheets that are `NG`
  because they buy more makeup than the reference (so the reference brings
  less in, and does without a surplus besides).
- Condition A decided nothing. No `essential` plan is out of scale next to its
  keep plan. Ten `legacy` plans are, and none of them has a scale finding the
  rest of the excuse would have dropped (seven read `OK`, three are `NG` for
  another reason).
- The 222 `essential` sheets left: 120 turn one surplus into another and end
  with 50 to 99% of the smaller plan's total, 51 end with the same or more, 28
  use up the product where the lean plan lets it leave (C), 7 fail D, and 16
  have a finding the ruling does not touch (`import_trade` 7, `target_not_met`
  6, `makeup_vs_surplus`, `surplus_trade`, and one whose keep plan is not
  available).
- The 16 hand-built factories read `OK` under both norms as before, and KEEP
  says `NO SMALLER PLAN` on all 32 sheets.

**Does the marker reach the smaller plan?** The ruling rests on it, so it was
measured (`tests/research/probe_marker_reach.lua`): on each of the 500
problems, the materials the smaller plan of the sheet lets out in a larger
amount were marked as the screen would mark them, and the shipped pump solved
again. Of the 489 problems that have such a plan and such materials:

| Marked plan, as a share of the way down to the smaller plan | Shipped price (1) | Price 2^-10 |
| --- | --- | --- |
| 90% or more | 315 | 445 |
| 50% to 90% | 50 | 20 |
| 1% to 50% | 36 | 5 |
| unchanged | 62 | 0 |
| larger than the unmarked plan | 26 | 19 |

A marked surplus still costs 1 a unit, which is what 64 machines cost
(`surplus_allowance.cost` in `manage/pre_solve.lua`). All 62 plans the marker
leaves alone save fewer than 64 machines per unit of surplus they would let
out (pyanodon `seed_26 cycle_recipe vex_sex trecipe_con h48`: 589 machines
instead of 1 to use up 10/s of biomass, 58.8 a unit), so at that price the
large plan is still the cheaper one. With the marker nearly free every plan
moves, and 445 arrive. Of the 278 sheets that read `OK` now, the shipped
marker brings 159 down, 51 part of the way, leaves 55 alone and makes 13
larger; nearly free, 257, 12, 0 and 9. The plans that grow are the known side of a marker (it
is an outlet for everything that can be made into the marked material). The
audit does not read the marker, and nothing in the rules depends on this
table; it says how far the condition of the ruling holds in the mod as shipped.


## Two more rulings of 2026-12-27

**The questions.** The first ruling left 222 `essential` sheets `REVIEW`, and
two kinds of them were put to the maintainer the same day: the 120 plans that
turn one surplus into another and end with less in all, but not with half; and
the 28 that use up the product a target asks for where a smaller plan hands it
on. The answers (in translation): "The 120 do not look like a defect of the
solver, so they are OK. As for the product of a target: planning a factory that
uses the target up as a raw material is one of the uses of this tool, so a plan
that uses the target up is OK at any stage." The other kinds (the same total or
more; a reference on the same imports that does without a surplus; findings the
ruling does not touch) were not ruled on.

**What changed.** Only `triage.lua`, the rubric and the calibration key. No
sheet or facts file changes, so the sheets of the record below are the ones of
the first run of the day, read again.

- *B has no half.* Where a smaller trim or lean plan does without one of the
  audited plan's surpluses, the audited plan has to let out less than that plan
  in all, as the sheet prints the two totals: `x0.99 of that` or less
  (`weighed: surplus_less`, which replaces `surplus_halved`). `x1.00` is as
  much, and fails. `EXCESS_CUT` is no longer read here.
- *A plan that hands the product on is no yardstick.* Condition C of the first
  round is gone, and turned around: a lean plan that lets a target material out
  where the audited plan uses it up is not weighed in B (the trim plan, which
  never does so, decides alone), and a reference that exports a target material
  the audited plan does not export in that amount is not asked for the old
  condition D.
- The old D is condition **C** in the rubric now; nothing else about it changed.
- Casebook: cases 24 (fuel oil canned, three quarters as much left) and 30 (the
  briquettes used up on 3,362.7 machines) moved from `REVIEW` to `OK`.
  Calibration: seven keys moved to `OK` (c052, c080, c122, c125, c143, c146,
  c154), c114 lost its `rework_trade`, and two threshold cases were added: c156
  (`x0.99`, `OK`) and c157 (`x1.00`, `REVIEW`); 157 cases.

**What it moved** (the 19,592 sheets of the first run, read again):

- `essential`: 222 `REVIEW` become 82. 116 of the 120 plans that end with less
  read `OK`; the other four also have a clean reference on their imports that
  does without one of their surpluses (C), and stay. 24 of the 28 plans that
  use the product up read `OK`; of the other four, three let out as much as
  their trim plan or more (pyanodon `seed_143 cycle_scc vex_sex tnetneg h24`,
  `x1.00`, is c157) and one keeps a `surplus_trade`. No `NG` appears.
- `legacy`: 331 `REVIEW` become 264. 67 sheets turn `OK`, three `REVIEW` sheets
  lose their `rework_trade` and keep another finding, and 45 `NG` sheets lose a
  type. The 2,082 `NG` are the same sheets.
- The kinds that were not ruled on read as before: the 51 `essential` plans
  that end with the same total or more, the 7 the old D held back, and the 16
  with a finding the rulings do not touch are all still `REVIEW`. No sheet went
  from `OK` to another verdict.
- The 82 `essential` sheets left: 54 let out as much as a smaller plan or more
  (51 and 3), 11 fail C (7 and 4), 17 have a finding the rulings do not touch
  (`import_trade` 7, `target_not_met` 6, `surplus_trade` 2, `makeup_vs_surplus`
  1, and one whose keep plan is not available).
- The marker (see the table above; measured in the first run, counted again
  over the sheets that read `OK` now): of the 418 of the 500, the shipped
  marker brings 253 down to the smaller plan, 79 part of the way, leaves 61
  alone and makes 25 larger; nearly free, 377, 23, 0 and 18.


## The decision of 2026-12-27 on moved surpluses

**The question.** The 54 `essential` sheets that the two further rulings left
as "the same total or more" turned out to be the price table at work
(`docs/research/rework.md`): a dump at an unavoidable-surplus position costs 1,
a waste dump 1,024, so the solve works an avoidable surplus over into an
unavoidable one whenever the recipes allow it, on whatever machines that takes.
The second solve of `essential` puts the smaller plan back where it leaves no
more over. Audited by the rules as they were, that made things *worse* on
paper: 45 of the smaller plans read `REVIEW surplus_trade`, because R6 held
against each the very plan it had replaced - a reference that does without the
avoidable surplus by moving it. For 28 problems both the old plan and the new
one read `REVIEW`, under different rules. The maintainer was shown both counts
and three options (build the second solve and narrow R6; one flat dump price
and narrow R6; leave both as they are) and chose the first. Its text on the
card (in translation): "169 plans become smaller and none larger. The audit's
'a traded surplus is a question' is no longer used for a trade in which the
total does not fall."

**The rule.** R6 passes over a reference that does without an avoidable surplus
of the audited plan when the reference runs more machines (its machines line
says `this plan is larger`) and lets out as much in all or more (its `every
surplus` line says `x1.00 the audited total` or more). Such a reference has
moved the surplus and gained nothing. `weighed: surplus_moved` marks a sheet
where every reference that does without the surplus was passed over, so the
sample of `OK` sheets takes it up. What stays `REVIEW surplus_trade`: a
reference that is the smaller plan or the same size, and a larger one that lets
out less in all.

- The condition on machines is narrower than the card's sentence. Of the 15
  `legacy` sheets that keep the finding, 9 are held against a *smaller*
  reference that lets out as much in all or more; no `essential` sheet is. The
  measurement shown to the maintainer had the condition, so it is kept.
- The reference block of a sheet prints a new line for it, `every surplus, the
  unavoidable-surplus positions included: X (the audited plan: Y; xK the
  audited total)`. The facts files already carried the number
  (`export_units`); the sheets were made again so that a reviewer can read it.
- Casebook: case 19 (the example of R6 since the first version) is `OK` now and
  shows the excuse at its edge, `x1.00`; case 35 is new, a smaller reference,
  `REVIEW`. Calibration: c107, c109 and c110 move to `OK`; c158 and c159 are
  the two cases. No case in the two calibration corpora has a larger reference
  that lets out less in all (four `legacy` sheets of the later sets do, for
  example `pyanodon-new/seed_423 cycle_recipe tnetneg h24`, `x0.84`).

## The markers, measured (2026-12-28)

> Taken while a "may be left over" marker cost 1 a unit under `essential`.
> Since the same day it costs 2^-10; what that changes is the last row of the
> ladder in [docs/research/marker-price.md](../../docs/research/marker-price.md).

**Why.** Since 2026-12-28 a player has two markers: "may be left over"
(`Solution.surplus_allowed`) and "may be bought" (`Solution.purchase_allowed`).
Several rulings above pass a plan because a smaller one is "a marker away", and
the rules themselves read neither marker. The maintainer asked how the rules
would look if the markers were taken as given; the first step chosen was to
measure, on every problem, whether the markers do reach the smaller plan. No
rule, threshold or verdict changed with this section.

**What the audit reads now.** A problem can carry the two lists (a dump or a
bundle entry with `surplus_allowed` / `purchase_allowed`, as a Solution holds
them). `audit_lib.plan_shipped` solves with them, the sheet prints them in its
header and the facts record lists their keys. The explorer writes none, so no
corpus sheet changed. `tests/fixtures/nuc_sample.lua` is the first problem with
markers: the maintainer's own plan, see below.

**The measurement** (`marker_reach.lua`, counted by `marker_report.lua`). Per
problem, starting from the shipped `essential` plan:

1. The *other plans* are the reference plans TRIM, LEAN, STRICT, SPARING and
   LAX. One is taken up when it is finished, meets the targets and runs fewer
   machines (by more than 1%).
2. The markers a player would set to ask for it are read off its books
   (`audit_lib.markers_toward`): "may be left over" on every intermediate it
   lets out in a larger amount, "may be bought" on every intermediate it brings
   in in a larger amount. Nothing else of the other plan is used.
3. The problem is solved again with those markers, through the same pump as the
   mod (`pre_solve.forwerd_solve`), and the machines of the marked plan are
   placed between the two (`audit_lib.reach`): *arrives* at 90% of the way down
   or more, *larger* above 101% of the unmarked plan, *unchanged* within 1% of
   it, in between otherwise. 90% and 50% only name the columns.
4. With `--price`, the marked solve is repeated with both markers at another
   price per unit, to tell "the marker cannot do it" from "the marker costs
   too much".

**Result**, 9,796 explorer problems and the 16 hand-built factories, no solve
failed. 6 shipped plans miss their target (the `target_not_met` sheets) and are
left out. 6,963 problems have a smaller plan among the five, 6,959 of them with
something to mark. Toward the *smallest* other plan of each problem:

| | Problems | Arrives | 50 to 90% | Under 50% | Unchanged | Larger | No plan |
| --- | --- | --- | --- | --- | --- | --- | --- |
| All | 6,959 | 3,261 | 374 | 221 | 2,858 | 245 | 0 |
| The other plan is ten times and ten machines smaller | 1,721 | 1,256 | 101 | 40 | 313 | 11 | 0 |
| Takes "may be left over" only | 4,519 | 1,007 | 328 | 207 | 2,804 | 173 | 0 |
| Takes "may be bought" only | 2,143 | 1,989 | 37 | 11 | 50 | 56 | 0 |
| Takes both | 297 | 265 | 9 | 3 | 4 | 16 | 0 |

For 3,836 problems the markers of at least one of the five arrive. Per kind of
other plan (smaller / arrives / unchanged / larger): TRIM 5,394 / 1,499 /
2,897 / 316, LEAN 6,161 / 1,483 / 3,312 / 436, STRICT 1,218 / 915 / 155 / 84,
SPARING 310 / 239 / 40 / 14, LAX 3,014 / 2,808 / 7 / 114. One marked solve
toward a LEAN plan misses a target (it is not the smallest plan of its
problem).

- **"May be bought" does what it says.** 93% of the plans that only need it
  arrive, 2% stay.
- **"May be left over" mostly stays put, and the price is why.** A marked
  surplus costs 1 a unit, 64 machines. 2,839 of the 2,858 unchanged plans save
  fewer than 64 machines per unit they would let out, so the large plan is
  still the cheaper one by the mod's own prices. With both markers at 2^-10 a
  unit, 2,636 of the 2,858 arrive, 117 go part of the way, 97 stay and 8 grow;
  over all 6,959, 6,436 arrive and 99 stay.
- **Where the difference is one of scale, the markers reach it more often**:
  73% of the plans that are ten times and ten machines smaller, against 47% of
  all.
- **Larger plans are the declared order at work, with few exceptions.** 231 of
  the 245 marked plans that grew buy or leave over less of what is *not*
  marked (by 1% or more); 14 do neither. A marker makes one material cheap,
  and the solve spends that on getting rid of an unmarked import or surplus,
  on whatever machines it takes (`pyanodon/seed_58 cycle_recipe vin_sin
  trecipe_con h24`: three materials marked "may be bought", every surplus
  gone, 1,663 units a second, by buying 43,076 a second of one of the three;
  1,111 machines become 1.5 million).
  Half of the 245 grow by less than 1.8 times, 109 double or more, 30 grow
  tenfold or more.
- **The 35 `REVIEW` sheets of `essential`**: 6 are the missed targets. Of the
  other 29, the markers arrive for 25, go part of the way for 1, change
  nothing for 1 (both arrive at 2^-10), make 1 larger, and 1 has no smaller
  plan among the five.

Per corpus (arrives / in between / unchanged / larger): `pyanodon` 728 / 116 /
322 / 59, `pyanodon-new` 1,256 / 236 / 585 / 95, `space-age` 91 / 14 / 117 /
11, `space-age-new` 588 / 119 / 731 / 51, `quality` 297 / 75 / 727 / 15,
`space-age-quality` 165 / 35 / 201 / 14, `vanilla` 132 / 0 / 172 / 0,
hand-built 4 / 0 / 3 / 0.

**Nuc Sample** (`tests/fixtures/nuc_sample.lua`, pinned by
`tests/cases/marker_nuc_sample.lua`): 25 lines, one target (use 15 uranium ore
a second), 20 materials marked "may be left over" by the maintainer. Lines that
run: 11 without markers, 11 with the 20, 11 with `sb-oxide` and `plastic-bar`
marked "may be bought" alone, 19 with those two and the 20, and all 25 (149.2
machines) with those two and "may be left over" on `pu-239` and
`phosphorous-acid` only. Neither of the last two alone does it. Four markers
reach the plan the maintainer wanted; the audit's five other plans do not
contain it, because every one of them stops where the ore is used up.

**What this does not measure.**

- The other plans are the audit's own five. A plan a player wants and none of
  them produces (Nuc Sample: carry the stream through the lines that were
  placed) is not looked for.
- The markers are read off the other plan's books, all at once. A player sees
  only their own plan; whether the screen tells them which materials to mark
  was not tested.
- Reach is by machines only. A marked plan that arrives can still differ from
  the other plan in what it buys and leaves over.
- 2^-10 is one alternative price, picked as "nearly free" (a raw input costs
  as much). It was not searched for a best price and nothing proposes it.

Tree: the tools on 20d2e3a; a sample of 91 problems solved again on 726a1a3
(the External recipes removed) lands in the same class for every other plan.
About 50 minutes on four cores with LuaJIT.

## The rework of 2026-12-28: three questions

Everything from "The rulings of 2026-12-22" down to "The decision of 2026-12-27
on moved surpluses" is the history of rules that no longer exist. They are kept
because the rulings in them still stand; the thresholds and excuses built on
them do not.

**Why.** Until this day the audit asked *is this the plan a player wants* and
answered from the structure of the recipe set (makeable / loop makeup /
avoidable surplus) plus eight thresholds of scale and balance, two excuses and
a seventh reference plan. A hand-built factory of the maintainer's ("Nuc
Sample", `tests/fixtures/nuc_sample.lua`) showed the labels missing what the
player meant, and the maintainer's words on it were that the standard of the
theory and the standard a real factory needs keep parting. Since the two
markers ("Allowed surplus", "Allowed purchases") let the player say which
materials may be left over and which may be bought, the maintainer asked how
the rules would look if they took the markers as given. The proposal was three
questions, in three steps; step 1 is "The markers, measured" above, the price
of the surplus marker was lowered in between (`docs/research/marker-price.md`),
and this section is steps 2 and 3.

**The rules now** (RUBRIC.md sections 2 and 4, `triage.lua`):

| Question | Rule | Finding | Verdict |
| --- | --- | --- | --- |
| 1. Is the plan broken? | R1 solver state | `not_converged` | NG |
| | R2 a target is missed | `target_missed`; `runs_without_target` when no placed recipe makes or uses any target and the plan still runs, buys or leaves something (nothing at all: no finding, since the decision later that day, below); `target_unreachable` when nothing else on the sheet meets it | NG; NG; REVIEW |
| | R3 TIGHTEN lowers a book by drawing more raw input / the same books on 5% fewer machines | `improvable_with_raw`, `wasted_machines` | NG |
| 2. Does it follow the declared order? | R3 TIGHTEN lowers a book with nothing made worse | `improvable` | NG |
| | R4 a makeable material is bought and a clean reference meets the targets | `outsourced` | NG |
| | R5 a clean reference buys at most four fifths of the makeup and its line says `WORTH IT` | `makeup_excess` | NG |
| 3. Can a player steer it with markers? | R6 section H: `STOPS SHORT` / `UNCHANGED` / `LARGER ... NOT LESS of either` / `NO PLAN` | `marker_short`, `marker_unmoved`, `marker_larger`, `marker_breaks` | REVIEW |
| | R7 | `other` (the reviewer's alone) | REVIEW |

The declared order: targets by running recipes, then nothing unmarked bought
beyond what the targets need, then nothing unmarked left over, then the fewest
machines. It is declared with the rates the `essential` solver prices by: a
unit of loop makeup costs 2^16, a unit of avoidable surplus 2^10, a machine
2^-6, so one unit bought is worth 64 units of avoidable surplus and one unit of
avoidable surplus 65,536 machines (`audit_lib.RATE_PURCHASE`, `RATE_SURPLUS`,
`order_worth`). **No rule weighs machines against a purchase or a surplus any
more.**

**What went.** `improvable_at_scale` (R3), `import_vs_scale` and `import_trade`
(R4), `makeup_vs_surplus` and `makeup_vs_scale` (R5), `surplus_trade` (R6),
`out_of_scale`, `scale_vs_import`, `scale_vs_surplus` and both excuses (R7),
`rework_trade` and its three excuses (R8); `target_not_met` is now
`target_unreachable`. With them the constants `EXCESS_CUT`, `OUT_OF_SCALE`,
`EXTREME_SCALE`, `SURPLUS_BALANCE`, `RAW_BALANCE`, the KEEP reference plan (off
by default; `--refs ...,keep` still computes it) and two of the eleven fields
of a verdict line's `read` block (`trim`, `lean`, `keep` out, `steering` in).
The rubric went from 1,173 lines and 35 cases to about 740 lines and 23 cases.

**What came.**
- Under a reference plan that buys less, the sheet prints `by the declared
  rates (...), buying less this way is: WORTH IT / NOT WORTH IT`, so that R5 is
  read, not computed.
- Section H (`audit_lib.steering`, the code `marker_reach.lua` now also runs
  on): the smallest plan of section G on at least 5% fewer machines
  (`audit_lib.STEER_CUT`) is taken as a plan a player might want, its markers
  are read off its books and the audited plan's own solver runs again with
  them.
- R2 takes any reference that meets the targets as a witness of a missed
  target, also one that buys a makeable material: targets come before
  purchases.
- R4 and R5 take clean references only. A first form of R5 took any reference
  that meets the targets; 610 `essential` plans turned `NG`, all against LAX,
  which buys the product of a loop instead of running it (the approved quality
  loop among them).
- A reference that lets less out is no finding at all (RUBRIC.md, after R5).
  Inside the audited books TIGHTEN answers the question; outside them the
  reference has moved the surplus, and whether the player can have that plan is
  section H's question. This is the one thing the reviewer model caught (see
  below): the first text said only that an unavoidable-surplus position costs
  nothing, by which a reference that moves a surplus there reads as the better
  plan.

**Step 2: both rule sets side by side.** The commit "audit: the three questions
next to the rules of today" holds the new rules as `triage.questions` next to
the old `triage.triage`, and `tests/audit/compare_rules.lua`, which runs both on the same facts records and
lists every plan they part on (both are gone again in the commit after it).
Run on the stored facts of the audit of 2026-12-27 ("Record (2026-12-27, R6
narrowed)", 9,812 plans a solver), with the final form of the new rules.
Question 3 was asked from a fresh run of `marker_reach.lua` at the shipped
price (`main` c32870c, `essential`, 9,812 problems, none failed); for `legacy`
it was not asked on the corpus.

| `essential` | new OK | new REVIEW | new NG | all |
| --- | --- | --- | --- | --- |
| old OK | 9,444 | 333 | 0 | 9,777 |
| old REVIEW | 28 | 7 | 0 | 35 |
| old NG | 0 | 0 | 0 | 0 |
| all | 9,472 | 340 | 0 | 9,812 |

| `legacy` | new OK | new REVIEW | new NG | all |
| --- | --- | --- | --- | --- |
| old OK | 7,334 | 0 | 195 | 7,529 |
| old REVIEW | 35 | 6 | 160 | 201 |
| old NG | 0 | 0 | 2,082 | 2,082 |
| all | 7,369 | 6 | 2,437 | 9,812 |

- `essential`, questions 1 and 2: no `NG`, as before. Of the 35 old `REVIEW`,
  28 pass (12 `out_of_scale`, 6 `import_trade`, 6 `rework_trade`, 2
  `surplus_trade`, 1 `makeup_vs_surplus`, 1 `scale_vs_surplus`), 6 are the
  quality problems whose target no recipe touches (`target_unreachable`), and
  one `import_trade` plan is `REVIEW` again by question 3.
- `essential`, question 3: 334 plans. `marker_short` 227, `marker_unmoved` 100,
  `marker_larger` 6, `marker_breaks` 1. The plan the markers do not lead to is
  5 to 20% smaller in 86 of the 327 short or unmoved ones, 20 to 50% in 97, 50
  to 90% in 116 and a tenth of the size or less in 28. By set: pyanodon 39 of
  1,678, pyanodon-new 87 of 3,000, quality 60 of 1,200, space-age 11 of 360,
  space-age-new 91 of 2,259, space-age-quality 40 of 456, vanilla 5 of 843, the
  hand-built factories 1 of 16 (Nuclear: the reactor alone is the smaller plan,
  and a marker on the heat changes nothing). 156 more plans grow with the
  markers and buy or leave less of what is unmarked (`larger_in_order`,
  passed).
- `legacy`: no old `NG` is lost. 355 plans turn `NG`: 195 old `OK` that buy 20
  to 50% more makeup than a clean reference (the old line was half), 122 old
  makeup `REVIEW`s and 3 `surplus_trade` (`makeup_excess`), 23
  `import_vs_scale` (`outsourced`), 12 `improvable_at_scale`
  (`improvable_with_raw`, one of them `outsourced` as well). 35 old `REVIEW`
  pass.

**Step 3: the old rules retired**, with the rubric, JUDGE.md, the `read` block
and the calibration key.

- Calibration: 158 cases (`calibration_cases.lua`). 29 answers changed: 11
  `REVIEW` to `NG` (scale no longer excuses a purchase or a proof), 2 `OK` to
  `NG` (`makeup_excess` between half and four fifths), 10 `OK` to `REVIEW`
  (question 3, three of the approved hand-built factories among them: Oil
  Processing 1, Nuclear, Generator, all under `legacy`), 5 `REVIEW` to `OK`,
  one `REVIEW` to `NG` (the half-scale plan, by the new witness of R2). One
  case left the set (`c025`): its answer came to depend on whether a reference
  solve on 32,000 machines finishes, which differs from run to run. The triage
  agrees with the key on 158 of 158.
- The reviewer model (Sonnet) read 64 of the 158 sheets in ten sessions (the 29
  changed cases and 35 drawn at random; about 107k tokens a session). First
  read: 63 of 64 with the key and the triage, every `read` field right on 64 of
  64. The one miss was a legacy plan (`c159`) next to a STRICT plan with no
  avoidable surplus on fewer machines, which the model gave `REVIEW other`: by
  the rubric as it stood, it was right to ask. The paragraph on moved surpluses
  went in, and a fresh session on that batch of four gave 64 of 64. Seven of
  the 64 are worked cases of the rubric. The other 94 sheets were not read.

**Not built, and what the numbers do not cover.**
- The proposal's question 3 had a third check (does the material the idle
  line's tooltip names make the chain run) and one more "other plan" (run the
  placed lines as far as they go). Neither exists: the only evidence for them
  is one factory.
- The corpus was not solved again for sections A to G: questions 1 and 2 were
  asked of the facts stored on 2026-12-27, before the merges of that day and
  the next (the Factorio 2.1 migration, the idle-line reasons, the purchase
  marker, the removal of the External recipes, the marker's price). None of
  them is meant to change a plan with no marker set, but that was not checked
  on the corpus. Fresh sheets in the new format exist for the calibration set
  and the 16 hand-built factories only.
- The surplus side of question 2 is TIGHTEN alone. 19 `essential` and 17
  `legacy` plans that pass have a clean reference which buys no more, lets at
  most four fifths of the avoidable surplus out and no more in all. For 17 of
  the `essential` ones the reference runs more machines and lets out as much in
  all (the second solve of 2026-12-27 chose the audited plan over it); the
  other two leave 0.002 units/s that a LAX plan avoids inside its traces.
- Two verdicts were seen to move from run to run on problems with plans of
  tens of thousands of machines or more: the calibration case above, and the
  one `marker_breaks` (quality `seed_6 both_recipe ... h24`, 4.9 million
  machines: in two reruns the LAX plan did not finish and the markers toward
  TRIM arrived). See "Run-to-run noise".
- 5% (a plan worth steering toward), 20% (less makeup that counts) and nine
  tenths of the way (arrived) are numbers of this audit, not of the
  maintainer.

Data: `/mnt/project-files/audit/rework_2026-12-28/` (the comparison TSV, the
marker-reach records, the calibration set, the reviewer's lines).

## The decision of 2026-12-28 on targets no recipe touches

The rework left six problems a solver at `REVIEW target_unreachable`: quality
problems (`seed_141` and `seed_192` of the second unseen set, three shapes
each) whose one target is `rocket-part [rare]`, while the placed rocket-part
recipe makes parts of normal quality only. No placed recipe makes or uses the
target, so no plan can meet it; both solvers answer with the empty plan. The
maintainer asked whether such a problem could simply be `OK` when the whole
answer is zero, and agreed to this form:

| The problem | The plan | Verdict |
| --- | --- | --- |
| No placed recipe makes or uses any target | nothing runs, nothing is bought, nothing leaves | `OK` (`weighed`: `no_target_to_meet`) |
| No placed recipe makes or uses any target | anything runs, is bought or leaves | `NG runs_without_target` |
| A placed recipe makes or uses the target, and none runs | | `NG target_missed`, as before |

The first line alone would not do: "everything is zero" is also what the 187
`legacy` plans look like that do nothing about a target their recipes can
meet, and those stay `NG`. The difference is on the sheet in words (section A:
`no placed recipe makes or uses it` against `NO RUNNING RECIPE MAKES OR USES
THIS MATERIAL`) and in the facts as `missed_targets[].absent`; the `read` block
of a verdict line says `"targets": "no_recipe"`.

"Any target" is meant: the rule asks that *every* target of the problem is of
that kind (`triage.no_recipe`). A problem with one such target and another
target besides stays `REVIEW target_unreachable`, whatever its plan does: what
runs there may serve the other target, the reference plans all miss the first
one and so prove nothing for questions 2 and 3, and the corpus has no such
problem to try a rule on. `target_unreachable` also stays for a target that
placed recipes touch and nothing on the sheet meets (none in the corpus).

Counted on the stored facts of the rework, with the six problems written
again under both solvers (the stored facts lack the two new fields):

| | OK | REVIEW | NG |
| --- | --- | --- | --- |
| `essential` | 9,478 (was 9,472) | 334 (was 340) | 0 |
| `legacy` | 7,375 (was 7,369) | 0 (was 6) | 2,437 |

Every `REVIEW` left under `essential` is one of question 3. No plan of the
corpus is `runs_without_target`: all 199 plans that miss a target run nothing
(187 `target_missed`, the 12 above). The rule's `NG` side is exercised by one
spoiled plan only (calibration `c161`: the empty plan with one machine of
rocket fuel switched on; `c160` is the empty plan itself, case 22 of the
rubric, and case 24 is `c161`). The triage agrees with the key on 160 of 160.
No reviewer session read the two new sheets or the changed paragraph of R2.

## The second try of section H (2026-12-29)

**Why.** 327 of the 334 `essential` plans at `REVIEW` said that the markers
which ask for the smaller plan stop short of it (227) or change nothing (100).
Each was solved again to find out what holds it. Of the 327,

- 146 lacked a marker. The markers were read off the *difference* of the two
  plans, so a material both plans let out stayed unmarked, and the solver spent
  the freedom the marks gave it on clearing that one, on machines the smaller
  plan does not have. One more mark was enough for 123 of them, two for 19,
  three for 4;
- 181 are held by a price: the "may be left over" marker's (86), the "may be
  bought" marker's (61), a raw input's (27), or two of these together (7).

None was an error of the solver: an independent one (HiGHS) finds the same
optimum on 325, and the other two are the second, flat-price solve of
`essential`, which it reproduces when it is given that step. So for 146 plans
the finding was about how the audit sets the markers, not about the plan or the
marker. The maintainer agreed to change that rule, and that rule only: no
price and nothing in the solver moves.

**The rule.** The first marking stays as it was. Where it would be a finding
(short, unchanged, or larger without clearing an unmarked book), everything the
smaller plan lets out or buys is marked and the solver runs once more
(`audit_lib.steering`, `second`). If that arrives there is no finding
(`weighed`: `arrives_with_all_marks`); if it does not, the finding is the one of
the first marking. Four things follow from choices made here:

- *Only where the first one falls short*, not in its place: of 567 random
  problems whose first marking arrives, 3 no longer arrive with everything
  marked.
- *Only arriving counts on the second try.* `LARGER` that clears an unmarked
  book is in order on the first try; on the second everything the smaller plan
  leaves over is waived already, and the player still does not get that plan.
- *No second try after `NO PLAN`.* A marker that costs the player the plan is
  a fault whatever another set of markers does.
- *Only toward the plan the verdict rests on.* The line `other smaller plans,
  with their own markers` still shows first markings.

**Counts.** The 334 solved again, every other verdict taken over (a plan that
passed cannot be turned by the rule):

| | OK | REVIEW | NG |
| --- | --- | --- | --- |
| `essential` before | 9,478 | 334 | 0 |
| `essential` now | 9,628 | 184 | 0 |

| First marking | plans | second try made | arrives | does not | nothing further to mark |
| --- | --- | --- | --- | --- | --- |
| stops short | 227 | 147 | 134 | 13 | 80 |
| changes nothing | 100 | 41 | 12 | 29 | 59 |
| larger, not in order | 6 | 4 | 3 | 1 | 2 |

149 plans pass by the rule. The 150th is the one `marker_breaks`, which again
did not reproduce: the LAX plan did not finish and the first marking toward TRIM
arrives, as in the two reruns noted above. The 184 are `marker_short` 93,
`marker_unmoved` 88, `marker_larger` 3; Nuclear of the hand-built factories is
among them (one marker, on the heat, and nothing further to mark). 181 of them
are the plans held by a price, and whether those prices are right is not a
question the audit answers.

`legacy` was not counted on the corpus (question 3 never was). On the
calibration set two of its ten steering cases arrive on the second try and
became `OK` (`c132`, `c135`), one fails it (`c091`), seven have nothing further
to mark. The triage gives the key's answer on 160 of 160.

**Reviewer.** Sonnet read 32 sheets in four sessions (about 138k tokens each):
16 that now pass, 13 that do not, and the three calibration sheets with a
second try, drawn with a fixed seed and mixed. 32 of 32 verdicts agree with the
triage, with the same finding types and every field of the `read` block right.

Limits: the second try marks a material the audited plan leaves over already.
A player has no way to see on the screen that this one mark is missing; the
rule says that the plan can be had, not that it is easy to ask for. Arriving is
judged by machines, as before.

Data: `/mnt/project-files/audit/second_try_2026-12-29/` (verdicts, the marker
records of the 334, the calibration set, the reviewer's sheets and lines) and
`/mnt/project-files/audit/steering_causes_2026-12-29/` (the causes).

## The purchase marker at 2^-10 (2026-12-30)

**Why.** No rule of the audit changed. The `essential` norm's price of a
"may be bought" marker went from 1 a unit to 2^-10, a raw input's
([docs/research/marker-variety.md](../../docs/research/marker-variety.md)), and
question 3 solves with the shipped price. 61 of the 181 plans that the section
above calls "held by a price" were held by this one.

**Counts.** `marker_reach.lua` run again on all 9,812 problems at the new
price, second try included; questions 1 and 2 from the stored facts (the
audited plans carry no marker, so the price does not reach them):

| | OK | REVIEW | NG |
| --- | --- | --- | --- |
| `essential` before | 9,628 | 184 | 0 |
| `essential` now | 9,691 | 121 | 0 |

64 plans leave `REVIEW` (49 `marker_unmoved`, 14 `marker_short`, 1
`marker_larger`) and one enters it. The 121 are `marker_short` 79,
`marker_unmoved` 39, `marker_larger` 2 and `marker_breaks` 1. 155 pass on the
second try (149 before) and 148 as larger in order (156).

The one that enters is `quality/seed_119 cycle_recipe vin_sin qrare trecipe_con
h48` (8.76 million machines): with "may be bought" on mk2 power armor, toward
its LAX plan, the solve ends `singular`. At the earlier price that marked solve
finished on 12,089 machines. The problem is of the unstable kind described in
"Run-to-run noise" (a rare-quality target, `h48`): its LAX plan itself fails
to finish in 5 of 8 repeats, and then the first marking is toward another plan
and arrives. Where LAX finishes, the marked solve failed in 3 of 3 repeats, so
this is a fault of the solver on that problem that the lower price uncovers.
Open.

`legacy` was not counted (its price did not change). The calibration set made
again at the new price gives the key's answer on 160 of 160. No reviewer
session was run: no sheet format and no rule changed.

Data: `/mnt/project-files/audit/buy_price_2026-12-30/`.

## What the thresholds are

| Constant | Value | Meaning |
| --- | --- | --- |
| `triage.MATERIAL_CUT` | 0.2 | TIGHTEN removing a book, or cutting it by this share, is a defect. |
| `triage.WASTE_CUT` | 0.05 | The same books on this share fewer machines is waste. |
| `audit_lib.RATE_PURCHASE` | 64 | The declared order: one unit of loop makeup bought is worth this many units of avoidable surplus. |
| `audit_lib.RATE_SURPLUS` | 65536 | The declared order: one unit of avoidable surplus is worth this many machines. |
| `audit_lib.STEER_CUT` | 0.05 | Section H steers toward another plan only when it runs this share fewer machines. |
| `audit_lib.REACH_ARRIVED` | 0.9 | Section H: the marked plan has arrived when it covers this share of the way down to the other plan. |
| `audit_lib.TRACE_SHARE` | 0.01 | An imbalance under this share of the material's own flow is a trace (listed, never a finding), while it is also under `TRACE_SHARE_ASKED`. |
| `audit_lib.TRACE_SHARE_ASKED` | 0.001 | The share rule hides nothing that reaches this share of the largest target, in the solver's units (see "The correction of 2026-12-26"). |
| `audit_lib.TARGET_REL` | 0.002 | A target counts as met within this relative miss. |
| `audit_lib.SAME_REL` | 0.005 | Two plans this close (targets, machines, every imbalance) are the same plan. |
| `audit_lib.BALANCE_REL` | 1e-5 | Two totals this close print a difference of `0`: the noise between two solves of one problem (up to 3e-5 was measured on residue-sized amounts, real differences start near 1e-4). |
| `audit_lib.IMPROVE_REL` | 0.01 | TIGHTEN and TRIM: a book that moves by under this share of itself has not moved (small rises are added up, see `paid`). Section H: a marked plan within this share of the audited plan's machines is unchanged, one beyond it larger (`REACH_MOVED`). |
| `audit_lib.CAP_EPS` | 1e-5 | TIGHTEN, TRIM, LEAN and KEEP: head-room on the cap of an audited import or surplus, as small as the interior-point method takes. |
| `audit_lib.LEAN_FLOW_COST` | 2^-20 | LEAN: what a unit of raw input, of an import inside its cap or of surplus costs, against 2^-6 for a machine: 16,384 units a second weigh what one machine does, so the plan is the one with the fewest machines. |
| `triage` `EDGE` (local) | 1e-6 | Every threshold above is inclusive within this relative tolerance, far below what a sheet prints: half of a printed total must not miss the number it equals by the last bit of a double. |

Except for the two rates they were set by reading real sheets, not derived, and
none of the numbers is the maintainer's.

- The smallest imbalance a hand-built factory relies on is 4e-4 of its plan's
  largest flow, so the trace rules stay below that.
- The two rates are not chosen: they are the ratios of the `essential`
  solver's own price tiers (loop makeup 2^16, avoidable surplus 2^10, a machine
  2^-6). A plan of that solver cannot be off them; a plan of another solver can.
- `MATERIAL_CUT` is also the share by which a clean reference has to buy less
  makeup before R5 looks at it (`x0.80 the audited total` or less). Until the
  rework of 2026-12-28 that line was a half; at 20% the default norm has 195
  more `NG` plans, the structural norm none.
- `STEER_CUT` is `WASTE_CUT` again. Without it a fifth of the steering findings
  were about a plan under 5% smaller (66 of 337, counted when four fifths of
  the corpus had been measured).
- The thresholds of scale and balance that stood here until 2026-12-28 (10,
  300, 0.5, 10, 1, 0.2) are gone with their rules; the sections above tell
  how each was set.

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
- **A plan that is large in order to keep a surplus in is shown only as far as
  TRIM goes.** STRICT and SPARING price an avoidable surplus far above a machine,
  so they never show the smaller plan that lets one out. TRIM does, but only by
  switching the audited plan's own machines off: a smaller plan that needs
  another route is not on the sheet. And its scale rule uses the far larger test,
  so a plan that runs up to 300 times the machines of its trim plan reads `OK`
  unless another rule takes it up (the approved Begining runs 36 times; 88
  `legacy` and 109 `essential` plans that read `OK` run 10 times and more). The
  example this limit was first written for, the `essential` plan of pyanodon
  `seed_109 cycle_recipe vin_sin trecipe_con h24` (2077 machines then, 578 in
  the reworked norm, where the default norm's plan has 8.5), now reads `REVIEW
  rework_trade`; `seed_96` of the same group (11.9 machines against 1.1) still
  reads `OK`.
- **LEAN shows that smaller plan, and no rule faults a plan for it.** Since the
  ruling of 2026-12-26 the sheet prints the fewest machines the audited plan's
  imports allow, other recipes included. It is read only to excuse a scale
  finding (R7), never to make one: the approved Begining runs 180 times its
  lean plan. So 764 `essential` and 693 `legacy` plans that read `OK` are out
  of scale next to their lean plan, and 7 and 6 of them far out of scale
  (pyanodon-new `seed_326 cycle_recipe tnetneg h24`: 682.7 machines where 1.27
  meet the target with 12.75 units/s let out, and TRIM has nothing to switch
  off). Whether "far out of scale next to LEAN" should be a `REVIEW` like
  `scale_vs_surplus` was not asked.
- **The second excuse stops where the rulings do.** The maintainer ruled on
  the plan that leaves nothing over, on the plan that turns one surplus into
  another and ends with less, and on the plan that uses the product of a
  target up. The audit leaves `REVIEW` every plan that turns one surplus into
  another and ends with as much or more (54 `essential` plans; pyanodon
  `seed_88 cycle_recipe vex_sex trecipe_con h24` runs 1,956 machines where 1.5
  do). "Less" is read off the print, so the smallest difference that counts is
  the one between `x0.99` and `x1.00`. The totals are counted in the solver's
  units over every position, the unavoidable-surplus ones included, so a plan
  that trades a barrel for ten units of gas counts as leaving the same over.
- **Where the lean plan hands the product on, B rests on the trim plan.** The
  lean plan is the one smaller plan that may run other recipes more, and it is
  not weighed when it lets a target material out. The trim plan can only
  switch machines off, so a smaller plan that keeps the product inside by
  another route is seen by neither. A lean plan that holds the target
  materials would be the exact yardstick; it would be an eighth reference
  plan and a new sheet for every problem.
- **Condition C knows no "less in all".** Against a reference that brings no
  more in, the excuse holds only when that reference lets out everything the
  audited plan does. The sheet prints no total over every position for a
  reference plan, so what B allows next to the trim and lean plans cannot be
  read there. 11 `essential` sheets are held back by C alone, and some of them
  let out less in all than the reference that holds them (pyanodon `seed_111
  cycle_recipe vex_sex trecipe_con h48`: 464.3 machines let out 10 units/s in
  all where the strict plan, on 17 machines, lets out 208 of molten salt at an
  unavoidable-surplus position). No ruling was given on this kind, and they
  read `REVIEW`.
- **KEEP excuses, it never accuses.** Like LEAN it is read only to drop a
  finding. Seven `legacy` plans that read `OK` are out of scale next to their
  keep plan: they run ten times the machines and more to draw less raw input,
  inside the same imports and surpluses. TIGHTEN holds the raw inputs and so
  calls that no improvement, and no rule weighs raw input against machines.
  No `essential` plan is in that position.
- **The markers are read, not judged.** The ruling passes large plans because
  the smaller one is a marker away. Whether it is was measured on every
  problem ("The markers, measured"): at the shipped price the markers reach
  the smallest other plan for 3,261 of 6,959 problems and leave 2,858 plans as
  they are. A sheet shows the markers a problem carries and the plan is solved
  with them, but no rule reads them: a marked surplus still counts as a
  surplus, a marked import as an import.
- **LEAN is a floor material by material.** It caps each import of the audited
  plan and allows no other. A reference plan that brings in less in total but
  a different material counts as bringing more in, which is what R4 and the
  ruling mean by it. So does a plan that swaps one makeup material for another
  of the same loop; R5 compares the totals of those.
- **R8 counts, it does not value.** "Raw input", "surplus" and "pure output" are
  totals in the solver's units, and which leftover a player would rather have is
  not on the sheet. That is why the rule ends in `REVIEW` and never in `NG`.
- **The reference plans are LP solves by the same interior-point code** as the
  shipped norms. `TIGHTEN` is a dominance proof only as far as that solve is
  trusted; an improvement it reports is checked against the recomputed ledger of
  the tightened plan, not against its objective. Where the closed solve of
  TIGHTEN or TRIM does not finish and the priced one leaves the audited books,
  the sheet says `not available` and that block proves nothing either way (two
  `legacy` sheets in the record; which ones can change from run to run).
- The TRIM block lists what changes down to residue-sized entries (`0/s ->
  0.000115/s (new)`), and it has no line for an import the trim plan saves; the
  rules read neither.
- **Structure labels come from the essential-set classification**, so a plan
  produced with the same classification (the `essential` norm) cannot be caught
  importing a makeable by construction. The other rules do not depend on it.
- The shipped `l2` norm is not audited by default: its result varies with LuaJIT's
  per-process `pairs()` order.
- **Where a fluid's shortage or surplus is booked follows the structure
  labels** (the correction of 2026-12-26), so it is as good as the
  classification. A shortage is moved only to a loop-makeup position that a
  bridge reaches, to the nearest one when there are several, and never onto or
  off a target material. A plan that brings a fluid in under a key the recipes
  can make from raw inputs is charged for it whatever it is relabelled as.

## Run-to-run noise

The reference plans are interior-point solves, and under LuaJIT the iteration order
of `pairs()` changes from process to process. Two independent generations of all
4188 sheets of the record (the 2054 problems under `legacy` and under the reworked
`essential`, and the 80 sheets of the other norms on the hand-built factories)
gave the same verdict and the same finding types on every sheet. The sheets
themselves differ in the order of entries that print equal, in last digits, and
in which solve TIGHTEN came from: whether its closed solve finishes within the
iteration limit varies (on 40 `legacy` and 55 `essential` sheets between those
two generations), and where it does not, the block can read `not available` in
one generation and `NO IMPROVEMENT` in the next (two `essential` sheets). No rule
reads either. One sheet is known to move between finding types: on pyanodon
`seed_73 cycle_recipe tnetneg h48` the SPARING reference does not finish on every
run, and the finding type then moves between `import_trade` and `import_vs_scale`
(both `REVIEW`; earlier generations showed each). Lua 5.4 and LuaJIT agree on the
verdicts where both were run (the hand-built factories and a Space Age slice),
and `make_sample.lua` draws the same sample on both.

The quality corpora of the second and third explorer set (added after the
paragraph above was written) are noisier. Their reference solves do not all
end the same way in every process: STRICT, SPARING or LAX is `finished` in one
generation and `singular`, `unfinished` or finished with the target given up
in the next, mostly on the `h24` and `h48` problems with a rare-quality target.
A rule that needs that reference then fires in one generation and not in the
other. Two generations of all 19,592 sheets with the rules of 2026-12-26
differ on 18 (9 `essential`, 9 `legacy`): 14 quality sheets and 2 Space Age
quality sheets between `OK` and `REVIEW`, one quality `NG` sheet that loses a
second finding type, and the pyanodon `seed_73` sheet above. No sheet entered
or left `NG`, and every sheet outside those corpora but `seed_73` was the same.

The end state is not a coin thrown per process only: it also depends on what
the process did before the solve. On quality `seed_99 both_recipe h24` the
SPARING reference met the target when the corpus was audited with the rules
before, gave it up in both generations with the rules after, and met it again
when the problem was audited alone, twice on each tree. The rules do not touch
the reference solves; code that allocates differently before them is enough.
So the `OK` and `REVIEW` counts of the two quality corpora are good to a few
sheets, and a difference between two audits there has to be held against the
references' states in the facts files (`state` and `targets_ok` of `strict`,
`sparing`, `lax`) before it is read as the effect of a change.

Since the rework of 2026-12-28 this noise can cross into `NG`. R4 gives
`outsourced` when a clean reference meets the targets, on whatever machines, so
a reference solve that finishes in one process and not in the next moves the
verdict: the default norm's plan for pyanodon `seed_73 cycle_recipe tnetneg h48`
buys four makeable materials on 14.7 machines, and is `NG outsourced` when
STRICT or SPARING finishes (on 32,184 machines; three runs of three) and passes
R4 when neither does (one run, the calibration set built as a whole). It was
calibration case `c025` and left the set for that. Section H has the same
weakness where the other plan is one of those references (the one
`marker_breaks` of the record of that day). No count of how many sheets this
touches was made.

## Record (2026-12-27, R6 narrowed)

Tree: the second solve of `essential` (622e6e1) with R6 as "The decision of
2026-12-27 on moved surpluses" has it, and the `every surplus` line on the
reference blocks of a sheet. The plans are those of the record below, and so
are the facts the rules read; only R6 reads them differently. The counts are
those facts (`essential` of the record below, `legacy` of the one under it)
read by the new `triage.lua`. Every sheet of both norms was then made again
for the new line (19,624 sheets, none failed): the `essential` sheets read
exactly the same, and three `legacy` sheets of the quality corpora read
differently with the totals unchanged (one `OK` to `REVIEW`, one `REVIEW` to
`OK`, one `NG` with a type less; "Run-to-run noise").

| Problems | `essential` | Before | `legacy` | Before |
| --- | --- | --- | --- | --- |
| Older explorer corpus, 2,038 | 2,031 / 7 / 0 | 2,006 / 32 / 0 | 1,482 / 32 / 524 | 1,461 / 53 / 524 |
| Second explorer set, 3,623 | 3,612 / 11 / 0 | 3,585 / 38 / 0 | 2,777 / 72 / 774 | 2,753 / 96 / 774 |
| Third explorer set, 4,135 | 4,118 / 17 / 0 | 4,097 / 38 / 0 | 3,254 / 97 / 784 | 3,236 / 115 / 784 |
| All, 9,796 | 9,761 / 35 / 0 | 9,688 / 108 / 0 | 7,513 / 201 / 2,082 | 7,450 / 264 / 2,082 |
| Hand-built factories, 16 | 16 / 0 / 0 | 16 / 0 / 0 | 16 / 0 / 0 | 16 / 0 / 0 |

Every change is a `REVIEW surplus_trade` that became `OK`: 73 `essential`
sheets and 63 `legacy` ones, each marked `weighed: surplus_moved`. No sheet
moves the other way and no other finding type changes. Against the plans the
norm made before its second solve (9,714 / 82 / 0), 47 `essential` sheets are
`OK` that were `REVIEW` and none is worse; 46 of the 54 sheets "same total or
more" are among them. The 8 that stay: 4 whose total is 0.1 to 0.4% less and
prints as `x1.00`, and 4 where the plan at one flat dump price is the larger
one.

The 35 `essential` sheets left: `out_of_scale` 12, `import_trade` 7,
`rework_trade` 6, `target_not_met` 6, `surplus_trade` 2 (both against a
reference that is a machine or less smaller and lets nothing out),
`makeup_vs_surplus` 1, `scale_vs_surplus` 1. Of the 201 `legacy` sheets, 15 keep `surplus_trade`: 9
against a smaller reference that lets out as much in all or more, 2 against a
smaller one that lets out less, 4 against a larger one that lets out less.

Calibration: 159 of 159 cases with the expected finding types (c107, c109, c110
to `OK`; c158 and c159 new). The language server reports nothing new. The
headless suite does not reach `tests/audit` and was not run again (335 of 335
at 48c2eec). No reviewer has read a sheet with the new line or under the
narrowed rule.

## Record (2026-12-27, the second solve of `essential`)

Tree: 622e6e1, which is a893dc3 plus the second solve of the `essential` norm
(`EssentialState.flat`, `docs/research/rework.md`): where a finished plan lets
something out at an unavoidable-surplus position, the build is solved once more
with every dump at the waste tier, and that plan stands when it runs fewer
machines and lets out, brings in and misses no more. The rules are those of the
record below. Every `essential` sheet was made again (9,796 problems and the 16
hand-built factories, no sheet failed); `legacy` is not touched by the change
and keeps its sheets.

| Problems | `essential` | Before |
| --- | --- | --- |
| Older explorer corpus, 2,038 | 2,006 / 32 / 0 | 2,015 / 23 / 0 |
| Second explorer set, 3,623 | 3,585 / 38 / 0 | 3,592 / 31 / 0 |
| Third explorer set, 4,135 | 4,097 / 38 / 0 | 4,107 / 28 / 0 |
| All, 9,796 | 9,688 / 108 / 0 | 9,714 / 82 / 0 |
| Hand-built factories, 16 | 16 / 0 / 0 | 16 / 0 / 0 |

169 plans changed, every one to fewer machines (26 tenfold), none to a surplus
in all or an import larger by 1% (two import 0.1% more, under 1e-5 units); the
hand-built factories keep their machine counts. Finding types of the 108 `REVIEW` sheets: `surplus_trade` 75,
`out_of_scale` 12, `import_trade` 7, `rework_trade` 6, `target_not_met` 6,
`makeup_vs_surplus` 1, `scale_vs_surplus` 1.

Against the record below: 19 sheets go from `REVIEW` to `OK`, 45 from `OK` to
`REVIEW` and 28 stay `REVIEW` under another finding; all 73 are `surplus_trade`
now. More `REVIEW` sheets on smaller plans is two rules meeting: of the 54
sheets "same total or more" of the record below, the new plan is the smaller
plan that those sheets were held against, and R6 holds against it the plan it
replaced -- a reference that moves the surplus to an unavoidable-surplus
position on more machines, which the ruling of 2026-12-22 left a question.
Which of the two plans is the better one has no ruling yet.

A research switch in `triage.lua` (`TOTAL_WEIGHED`, off at this tree and gone
since) read R6 by the total over every position: no `surplus_trade` against a
reference that runs more machines and lets out as much in all or more. With it
the same sheets read 9,761 / 35 / 0, and the sheets of the record below read as
they do without it. It narrows the ruling of 2026-12-22, so it was put to the
maintainer; it is the rule of the record above.

Calibration: 157 of 157 cases with the expected finding types (the `essential`
plans of the set are kept as numbers, so the change does not reach them).
Headless suite 335 of 335; the language server reports nothing new outside
`tests/research`. No reviewer has read a sheet of a plan the second solve
chose.

## Record (2026-12-27, after the two further rulings)

Tree: 07eae18 plus the two further rulings of 2026-12-27 (B without the half,
plans that hand the product on not weighed). The sheets and facts are the ones
of the record below, read again by the new `triage.lua`; nothing was solved
again.

| Problems | `essential` | `legacy` |
| --- | --- | --- |
| Older explorer corpus, 2,038 | 2,015 / 23 / 0 | 1,461 / 53 / 524 |
| Second explorer set, 3,623 | 3,592 / 31 / 0 | 2,753 / 96 / 774 |
| Third explorer set, 4,135 | 4,107 / 28 / 0 | 3,236 / 115 / 784 |
| All, 9,796 | 9,714 / 82 / 0 | 7,450 / 264 / 2,082 |
| Hand-built factories, 16 | 16 / 0 / 0 | 16 / 0 / 0 |

`OK` / `REVIEW` / `NG` of the triage. Finding types of the 82 `essential`
sheets that are `REVIEW`: `rework_trade` 36, `out_of_scale` 31, `import_trade`
7, `target_not_met` 6, `surplus_trade` 2, `makeup_vs_surplus` 1,
`scale_vs_import` 1, `scale_vs_surplus` 1. Of the 264 `legacy` sheets:
`surplus_trade` 78, `makeup_vs_scale` 68, `makeup_vs_surplus` 66,
`import_vs_scale` 24, `import_trade` 15, `improvable_at_scale` 12,
`target_not_met` 6, `out_of_scale` 4, `rework_trade` 2, `scale_vs_import` 1.

Against the record below: 140 `essential` and 67 `legacy` sheets go from
`REVIEW` to `OK`, 4 `REVIEW` sheets and 45 `legacy` `NG` sheets lose a finding
type, and nothing else moves.

Calibration: 157 of 157 cases, and the expected finding types on every case
that asks for one. Headless suite 331 of 331; the language server reports
nothing new. No reviewer has read a sheet under these two rulings.

## Record (2026-12-27)

Tree: 1c934f8 plus the ruling of 2026-12-27 (the KEEP reference, the second
excuse of R7 and the third of R8, with condition D). Data as in the record of
2026-12-26. LuaJIT, four processes, both norms in one pass; about 100 minutes
with the seventh reference plan. No problem failed.

| Problems | `essential` | `legacy` |
| --- | --- | --- |
| Older explorer corpus, 2,038 | 1,971 / 67 / 0 | 1,442 / 72 / 524 |
| Second explorer set, 3,623 | 3,546 / 77 / 0 | 2,735 / 114 / 774 |
| Third explorer set, 4,135 | 4,057 / 78 / 0 | 3,206 / 145 / 784 |
| All, 9,796 | 9,574 / 222 / 0 | 7,383 / 331 / 2,082 |
| Hand-built factories, 16 | 16 / 0 / 0 | 16 / 0 / 0 |

`OK` / `REVIEW` / `NG` of the triage. Finding types of the 222 `essential`
sheets that are `REVIEW`: `rework_trade` 150, `out_of_scale` 48,
`scale_vs_import` 15, `import_trade` 7, `target_not_met` 6, `scale_vs_surplus`
4, `surplus_trade` 2, `makeup_vs_surplus` 1.

The KEEP block over the 9,796 `essential` sheets: `NO SMALLER PLAN` 9,663, `A
SMALLER PLAN INSIDE THE SAME BOOKS` 120, `not computed` 6 (the target is
missed), `not available` 7; 249 needed the priced solve. Over the `legacy`
sheets: 8,040, 1,561, 193 and 2, with 293 priced. No `essential` plan is out of
scale next to its keep plan; ten `legacy` plans are (pyanodon-new `seed_163
cycle_scc vex_sex ttrapdown h24`: 1.5 million machines where 114,005 keep the
same books, by drawing more raw input, which TIGHTEN does not allow and no rule
faults).

Calibration: 155 of 155 cases, and the expected finding types on every case
that asks for one. Headless suite 331 of 331; the language server reports
nothing new in `tests/audit` (six warnings in the new
`tests/research/probe_marker_reach.lua`, of the kinds its sibling probes carry).

**A reviewer on the new sheets.** Before condition D was added, Sonnet read 30
of the 500 sheets (a seeded draw: 14 the excuse had turned `OK`, 16 still
`REVIEW`, each of the four kinds A to C leave among them) with this rubric and
`JUDGE.md`, in 7 sessions and 863,597 tokens: 123 thousand a session, 29
thousand a sheet, against 17 thousand in the record of 2026-12-23 (the sheets
carry two more reference blocks, and the rubric is 70 kB). It gave the
triage's verdict on 29, with the same finding types and all eleven `read`
fields right, and `OK` on all 14 of the new `OK` sheets. On the thirtieth
(quality `seed_141`, a `rocket-part [rare]` target no placed recipe makes or
uses) it said `NG target_missed` where the triage says `REVIEW target_not_met`:
R2 did not say which of the two a target is that no recipe touches, and does
now. None of the 30 is one of the seven sheets D holds back, so no model has
read a sheet where D decides. At that cost the 222 sheets left would take
about 6.4 million tokens.

## Record (2026-12-26, after the ruling)

Tree: 486cff2 plus the ruling of 2026-12-26 (the LEAN reference and the excuse
of R7). Data as in the record below. LuaJIT, four processes, both norms in one
pass; about 75 minutes with the sixth reference plan. No problem failed.

| Problems | `essential` | `legacy` |
| --- | --- | --- |
| Older explorer corpus, 2,038 | 1,902 / 136 / 0 | 1,412 / 102 / 524 |
| Second explorer set, 3,623 | 3,460 / 163 / 0 | 2,687 / 162 / 774 |
| Third explorer set, 4,135 | 3,934 / 201 / 0 | 3,143 / 208 / 784 |
| All, 9,796 | 9,296 / 500 / 0 | 7,242 / 472 / 2,082 |
| Hand-built factories, 16 | 16 / 0 / 0 | 16 / 0 / 0 |

`OK` / `REVIEW` / `NG` of the triage. Finding types of the 500 `essential`
sheets that are `REVIEW`: `rework_trade` 227, `out_of_scale` 181,
`scale_vs_import` 68, `scale_vs_surplus` 22, `import_trade` 7, `target_not_met`
6, `surplus_trade` 2, `makeup_vs_surplus` 1.

The LEAN block over the 9,796 `essential` sheets: `NO SMALLER PLAN` 3,589, `A
SMALLER PLAN ON THE SAME IMPORTS` 6,200, `not computed` 6 (the target is
missed), `not available` 1; eight needed the priced solve. Over the `legacy`
sheets: 3,329, 6,273, 193 and 1. The lean plan is under half the trim plan on
780 `essential` sheets, and the trim plan is out of scale next to it on 144:
that much of a plan's slack TRIM does not show, because it needs another
recipe or lets a target material out.

Calibration: 150 of 150 cases, and the expected finding types on all 149 that
ask for one. Headless suite 331 of 331; the language server reports nothing new.
The sampled reviewer was not run on these sheets, so no model has yet read a
sheet with a LEAN block.

## Record (2026-12-26)

Tree: d13f795 (`essential` is the default norm) plus the correction of
2026-12-26. Data: the three explorer sets (2,038 + 3,623 + 4,135 = 9,796
problems; the second and third are the dumps kept after dropping repeats) and
the 16 hand-built factories. LuaJIT, four processes; all 19,592 sheets generate
in about an hour, most of it on the two quality corpora. No problem failed.
The branch was then moved onto 981f50e (the allowed-surplus marker, which
shapes no plan unless a material is marked): there the 360 Space Age problems
of the older corpus and the hand-built factories gave the same plans and the
same verdicts (752 sheets).

| Problems | `essential` | `legacy` |
| --- | --- | --- |
| Older explorer corpus, 2,038 | 1,864 / 174 / 0 | 1,391 / 123 / 524 |
| Second explorer set, 3,623 | 3,426 / 197 / 0 | 2,679 / 170 / 774 |
| Third explorer set, 4,135 | 3,889 / 246 / 0 | 3,123 / 228 / 784 |
| All, 9,796 | 9,179 / 617 / 0 | 7,193 / 521 / 2,082 |
| Hand-built factories, 16 | 16 / 0 / 0 | 16 / 0 / 0 |

`OK` / `REVIEW` / `NG` of the triage. Finding types of the 617 `essential`
sheets that are `REVIEW`: `out_of_scale` 230, `rework_trade` 227,
`scale_vs_import` 140, `scale_vs_surplus` 22, `import_trade` 7,
`target_not_met` 6 (the target is a rare rocket part that no placed recipe
makes or uses), `surplus_trade` 2, `makeup_vs_surplus` 1. Of the 2,082 `legacy`
sheets that are `NG`: `outsourced` 1,015, `makeup_excess` 588,
`improvable_with_raw` 331, `target_missed` 187, and smaller ones.

What the correction moved, and what was checked, is under "The correction of
2026-12-26". The numbers of the quality corpora move by a few sheets from one
generation to the next ("Run-to-run noise"). The sampled reviewer was not run
on these sheets.

## Record (2026-12-23)

Tree: 9fa8827 plus this folder; the reworked `essential` norm is audited on its
own branch (`claude/project-thread-sdqtlk` at 5872bfc) with this folder copied in.
Data: the research corpus (1678 pyanodon and 360 Space Age dumps) and the 16
hand-built factories normalized with Factorio 2.1 data. All numbers below are
sheets, read with the rules as they stand after the revision of 2026-12-23.
"bd42c05" is the commit with the rules after the rulings of 2026-12-22, before
that revision.

**Calibration (141 cases).** The triage's verdict matches the key on 141 of 141,
with the key's finding types on all 140 cases that ask for some.

**The reviewer on the present rubric** (Sonnet, 2026-12-23; 85 sessions, 10.58
million tokens in all, about 125k and half a minute per session, none failed or
had to be repeated).

- The calibration set, 141 cases in 19 sessions: 141 of 141 with the key, and the
  key's finding types on all 140 cases that ask for some.
- The `legacy` sample, 231 sheets in 32 sessions: 231 agree with the triage, with
  the same finding types on every sheet. So nothing is left to settle, and the
  bounds of the draw hold: at most 31 (5.2%) of the 592 flagged sheets, 39 (7.1%)
  of the 552 `ok_differs` and 97 (11.6%) of the 839 `ok_same` would be read
  differently by the reviewer, at 95%; the 16 hand-built factories and the 55
  sheets the revision changed were read in full.
- The `essential` sample, 236 sheets in 34 sessions (`OK` 161 / `REVIEW` 74 /
  `NG` 1): 236 agree with the triage, with the same finding types on every
  sheet. The bounds of that draw: at most 32 (5.2%) of the 616 `changed` sheets
  (the problems the triage reads differently under the two norms), 1 of the 68
  flagged, 36 (5.3%) of the 685 `ok_differs` and 58 (8.7%) of the 669 `ok_same`,
  at 95%; the 16 hand-built factories were read in full.
- What it read off the sheets: every one of the nine fields of the `read` block
  is what the sheet says, on all 608 sheets.
- No finding `other` on any sheet. That is the channel through which the two
  gaps of the earlier runs came in (below), so its silence says something: on
  608 sheets the reviewer saw nothing the rules do not name. The three sheets
  of the last gap are in the `legacy` sample again and read `REVIEW
  rework_trade` for both readers.

What this run measures is that Sonnet reads a sheet correctly and applies the
rules as they are written. It does not measure the rules: 113 of the 141
calibration answers are the rubric's own (only the 16 approved plans and the 12
recorded defects come from outside it), and a sheet on which both readers follow
a rule that is wrong for the game reads as an agreement. What hangs on the two
treatments nobody has approved is under "What the thresholds are". Two sheets of
the `essential` sample show what such an agreement can hold:

- pyanodon `seed_150 cycle_recipe ttrapdown h48`, `OK` for both: 537316 machines
  for one machine of the target recipe. The STRICT plan takes 92052 and lets
  15.6 units/s of two intermediates out, the trim plan 6392.5; x5.84 and x84.1
  are under the two scale tests (10 next to a clean reference, 300 next to the
  trim plan). The reviewer's summary names the size and says the rules do not
  flag it.
- pyanodon `seed_103 cycle_recipe tnetneg h24`, `REVIEW out_of_scale` for both:
  the plan makes the target material in a closed loop on 427 machines, and the
  STRICT plan it is measured against makes none - it brings 1/s of the target
  material in at its loop-makeup position and uses it up on 30 machines. The
  rubric counts that import as makeup like any other (the ruling makes `NG` only
  of a plan that neither makes nor uses the target). A finding names a reference
  that brings the target material itself in on 9 of the 175 `essential` sheets
  that are `REVIEW` (6 `out_of_scale`, 3 `scale_vs_import`; 8 carry no other
  finding) and on 25 `legacy` sheets (9 `outsourced`, 4 `makeup_excess`, 2
  `out_of_scale`, 1 `scale_vs_import`, and 9 `target_missed`, where the
  untouched target decides without it).

**The reviewer on the rubric of bd42c05** (Sonnet, 2026-12-22; 38 sessions, 4.47
million tokens in all, about 117k per session). The calibration set of that time,
121 cases in 15 sessions: 121 of 121 with the key, and the triage's finding types
on every sheet. The `legacy` sample, 176 sheets in 23 sessions: 173 agree with the
triage. The three others are the gap described under "The revision of
2026-12-23"; all three read `REVIEW rework_trade` now. Before that, on the rubric
before the rulings, Sonnet's verdict matched the key of that time on 106 of 106 in
each of two runs.

**`legacy`, all 2054 problems, triage.** `OK` 1407 / `REVIEW` 123 / `NG` 524.

| Corpus | Sheets | `OK` | `REVIEW` | `NG` |
| --- | --- | --- | --- | --- |
| hand-built | 16 | 16 | 0 | 0 |
| Space Age | 360 | 263 | 17 | 80 |
| pyanodon | 1678 | 1128 | 106 | 444 |

Findings (58 sheets carry two or more): `outsourced` 301, `makeup_excess` 119,
`target_missed` 67, `improvable_with_raw` 48, `rework_trade` 47, `out_of_scale`
41, `scale_vs_import` 24, `surplus_trade` 23, `makeup_vs_scale` 11,
`import_vs_scale` 7, `scale_vs_surplus` 7, `import_trade` 6, `makeup_vs_surplus`
5. No `not_converged`, `target_not_met`, `improvable`, `wasted_machines` or
`improvable_at_scale`.

With the rules of bd42c05 the same problems read `OK` 1448 / `REVIEW` 83 / `NG`
523. What moved: 40 `OK` -> `REVIEW` (34 `rework_trade`, 5 `scale_vs_surplus`, 1
both) and 1 `OK` -> `NG` (pyanodon `seed_145 cycle_scc tnetneg h24`: more raw
input cuts a makeup import by 19.98%, printed `-20.0%`). 13 sheets keep their
verdict and gain a finding (12 `rework_trade`, 1 `scale_vs_surplus`), and one
`NG` sheet loses its `improvable_with_raw` (pyanodon `seed_120 cycle_scc
trecipe_con h72`: the improvement was paid for by small rises elsewhere).

The reference plans built from the audited plan's own books: TIGHTEN's closed
solve finished on 1978 of the 2054 sheets and the priced one was needed on 76;
two sheets print `not available` (pyanodon `seed_142 cycle_recipe trecipe_con
h48`, `seed_65 cycle_recipe ttrapdown h48`). TRIM meets the targets on fewer
machines on 1100 sheets, has nothing to switch off on 887 and is not computed on
the 67 that miss a target; it is never `not available`.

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
bundle16`, `--previous` the triage of bd42c05): 231 of the 2054 sheets - 16
`always`, all 55 `changed`, 60 of 592 `flagged`, 60 of 552 `ok_differs`, 40 of 839
`ok_same`; 179 pyanodon, 36 Space Age, 16 hand-built; 12 of the 24 groups are
prone. If a reviewer agrees with the triage on all of them, at most 31 (5.2%) of
the flagged sheets, 39 (7.1%) of `ok_differs` and 97 (11.6%) of `ok_same`
differ, at 95%. 32 batches, read by Sonnet (above). The `OK` sheets on which
a rule looked at the trim plan and let it pass number 226 (170 by an excuse of
R8, 88 by the scale test, 32 of them both); all are in `ok_differs` or `always`,
and 27 are in the sample.

**`essential` (reworked, 5872bfc), all 2054 problems.** `OK` 1878 /
`REVIEW` 175 / `NG` 1 (hand-built 16 / 0 / 0, Space Age 345 / 15 / 0, pyanodon
1517 / 160 / 1). Findings (6 sheets carry two): `rework_trade` 71, `out_of_scale`
65, `scale_vs_import` 32, `scale_vs_surplus` 9, `surplus_trade` 2, `import_trade`
1, and on one sheet `not_converged` with `target_missed` (pyanodon `seed_124
cycle_recipe tnetneg h48`, the problem whose honest plan takes 22 million
machines). No `outsourced`, `makeup_excess` or `improvable_with_raw`.

Against `legacy`, problem by problem: 481 `NG` -> `OK`, 42 `NG` -> `REVIEW`, 27
`REVIEW` -> `OK`; 37 `OK` -> `REVIEW` (32 `out_of_scale`, 4 `rework_trade`, 1
`scale_vs_surplus`); one problem is `NG` under both. The norm does not import
what the recipes can make and buys no makeup to remove a surplus, and it removes
an avoidable surplus at any number of machines - by its definition, and by the
maintainer's decision of 2026-12-23 it gives such a plan as it is. That is what
the audit shows as `REVIEW`: of the 1407 problems whose `legacy` plan is `OK`, the
`essential` plan runs at least 3 times the machines on 52, at least 10 times on
33 and at least 100 times on 11.

**The sample for `essential`** (`make_sample.lua` defaults, seed 1, `--always
bundle16`, `--previous` the `legacy` tsv): 236 of the 2054 sheets - 16 `always`,
60 of the 616 `changed` (the problems the triage reads differently under the two
norms), 60 of 68 `flagged`, 60 of 685 `ok_differs`, 40 of 669 `ok_same`. 34
batches, read by Sonnet (above).

"Removes" means "works into something else that leaves". Of the 1107 `essential`
plans whose trim plan is smaller, 1095 keep in an avoidable surplus that the trim
plan lets out, and 978 of those draw raw input to turn it into pure outputs
(538), into other surpluses (80) or into both (360). The default norm does the
same on 960 of 1091 plans; what differs is how far it goes (10 times the trim
plan and 10 machines more: 170 `essential` plans against 150; 300 times and 300
more: 25 against 9). The thread that owns the norm traces it to the norm's
prices (an avoidable surplus 1024 a unit, a surplus at an unavoidable position
1, a machine 1/64): moving a unit from the first kind to the second pays for
some 65000 machines. Its example is on the sheet as it says: the plan of
pyanodon `seed_88 both_recipe vin_sin trecipe_con h12` runs 199 machines, 173
of them breeding fish, to use up 1.667/s of biomass, and lets 2.762/s of fish
and 20/s of hydrogen chloride out at unavoidable positions instead, where the
trim plan has 1.375 machines (`REVIEW out_of_scale`). With both kinds of
surplus at one price that plan went back to 1.4 machines (the thread's
measurement, not repeated here).

The first version of the norm (a758d17) read `OK` 1566 / `REVIEW` 56 / `NG` 432
with the rules of bd42c05: it priced loop makeup like a raw input and bought it
to remove small surpluses (`makeup_excess` 252, `improvable_with_raw` 160).

**Other plans on the hand-built factories** (the shipped norms `l1`, `linf`,
`batch`, `smart` and the LAX formulation; 80 sheets): `OK` 62 / `NG` 18, as with
every earlier version of the rules. The 18 are the plans that leave the approved
baseline: the quality-loop cheat (5), Fulgora top down and bottom up importing
makeable intermediates (5 each), and the space platform importing an
intermediate (2) or letting ice out (1).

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

**Cost.** With the present rubric (50 kB) a reviewer session takes about 125k
tokens and half a minute per batch (85k to 131k, 10 to 41 seconds; sixteen
sessions in parallel worked, twenty did with the rubric before). The 51 sessions
on the calibration set and the `legacy` sample spent 6.36 million tokens on 7.06
MB of rubric, task description and batches, 0.90 tokens per byte given: 2.35
million for the calibration set (19 sessions) and 4.02 million for the `legacy`
sample (32). The `essential` sample (34 sessions, 4.64 MB) took 4.21 million,
0.91 per byte, where that rate had foretold about 4.2 million. The run on the
rubric of bd42c05 (36 kB) took about 117k tokens a session, 0.98 per byte. All
2054 sheets of one plan generate in about 8 minutes on four LuaJIT processes.
