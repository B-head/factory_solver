local flib_table = require "__flib__/table"
local acc = require "manage/accessor"
local create_problem = require "solver/create_problem"
local linear_programming = require "solver/linear_programming"
local substitution = require "solver/substitution"
local observe_price = require "solver/observe_price"
local cascade = require "solver/cascade"
local mode_compress = require "solver/mode_compress"
local placement = require "solver/placement"
local lpneed = require "solver/lpneed"
local essential_set = require "solver/essential_set"
local idle_lines = require "solver/idle_lines"
local vk = require "solver/var_key"
local tn = require "manage/typed_name"

local iterate_limit = 600

-- The shipped solver dispatch (2026-06-20) is per-solution: solution.solver_norm
-- picks how the import/dump imbalance is balanced. All five user-selectable norms
-- run on the SAME un-gated baseline build and differ only in problem shaping:
--   "l1"          concentrate -- the plain ungated baseline (linear elastic_cost),
--                 one solve. The L1 norm: the imbalance piles onto few channels.
--   "l2"          balanced -- the baseline with the violation elastics repriced to
--                 a pure quadratic (create_problem's violation_quad), one (QP)
--                 solve, THEN the mode-compression fold (M.l2_compress_step):
--                 sibling violation channels collapse to one per group and the
--                 problem re-solves without the losers. The L2 norm: the
--                 imbalance spreads evenly.
--   "l2_baseline" the identical L2 QP shaping as "l2", but WITHOUT the
--                 compression fold -- the pre-fold answer, exposed so it can be
--                 compared side by side against "l2" on the same solution.
--   "linf"        leveled -- a two-stage min-max (M.linf_step): minimize the peak
--                 violation, then minimize total under that cap. The L-infinity
--                 norm.
--   "legacy"      the old hard reachability gate + two-pass diagnose: the
--                 default until "essential" replaced it, kept selectable, and
--                 what a solution without a norm (one from before the setting)
--                 is solved by.
--   "essential"   the heuristic gate (reachability verdict + deficit seeds +
--                 catalyst closure + two-pass diagnose) replaced by the exact
--                 structural classification of solver/essential_set.lua, and
--                 the cost ladder re-priced from it (see "Essential-set norm"
--                 below): no import hatch for what the recipes can make, a
--                 loop's makeup dearer than a surplus, an unavoidable surplus
--                 and raw input cheap. The classification runs as a
--                 tick-sliced job before the build (M.essential_step) and is
--                 kept per line-set structure. A short solve cycle
--                 (M.essential_plan_step) reopens the hatches only when a
--                 target cannot be met without them, settles a target that
--                 is met on paper only, and takes the plan at one flat dump
--                 price instead where that plan is smaller and leaves no more
--                 over; every solve of it has its own target rescue.
-- "cascade" is the retired staged rescue (solver/cascade.lua), kept dispatchable
-- but NOT offered in the UI, so its fixtures keep validating it. The target
-- rescue (M.target_rescue_step) runs in front of every norm: targets are tier-1.
-- L2 cost scale. The IPM converges to the analytic centre of the optimal face,
-- so a 0-optimal variable parks at the "dust" residual x ~ mu/s* (mu ~ tol at
-- termination, s* its reduced cost). The dual-certified zero-purification
-- (linear_programming.certify_zeros) only snaps a variable it can prove zero --
-- s_i > x_i, equivalently x_i < sqrt(mu) -- so a 0-optimal column is reachable by
-- purify only if its s* clears sqrt(mu) ~ sqrt(1e-7) ~ 2^-11.6. The earlier L2
-- build priced its violation elastics at 0 + a quad=2 (zero marginal cost at the
-- origin -> s* -> 0) and its recipe tier at a tiny 2^-20 (s* ~ 2^-20), so EVERY
-- 0-optimal column sat far below the purify threshold and L2 snapped nothing to 0
-- (it left tens of recipes / imports / dumps parked at 1e-4..1e-1).
--
-- The fix raises the recipe tier and the violation quad TOGETHER (a uniform scale
-- of the {recipe, violation} objective by 2^10, so the build-vs-import crossover
-- eps/quad stays at 2^-21 and the L2 optimum is argmin-invariant -- verified:
-- sum(viol^2), the genuine recipe set, and the import/dump totals are preserved),
-- and adds a small linear floor on the violation elastics (the elastic-net L1
-- admixture). Now every costable column's reduced cost clears sqrt(mu): the recipe
-- zeros park near 0 (s* = eps = 2^-10, well above sqrt(mu)) and the violation zeros
-- snap to EXACTLY 0 (the floor carries their purify certificate). The quad must be
-- raised, not just the linear floor: without it the now-material recipe tier is
-- undercut by the cheap quad import and an over-cycling chain collapses to importing
-- its completed intermediates (the L1 cheat); the leak point is kept at 2^-21 so
-- building still wins at the margin.
--
-- The scale factor (2^10) is deliberately kept SMALL: the quad sits just above the
-- target tier (2^11 vs target_cost 2^10) so it prevents the collapse and pulls the
-- violations to the purify floor WITHOUT dominating the target tier and over-firing
-- the rescue. (An earlier cut scaled by 2^14 -- quad 2^15, 32x the target tier --
-- which cleaned the pathological deep-cycle recipe dust to EXACTLY 0 too, but made
-- the baseline relax targets for tiny forced violations; this trades a little of
-- that recipe-dust cleaning -- those zeros now park at ~1e-4, below the report
-- threshold rather than exactly 0 -- for a quad that respects the tier order.)
-- sqrt(mu) is the IPM zero floor, NOT a constant we can lower without re-tuning
-- tolerance / conditioning.
local VIOLATION_QUAD = 2 ^ 11 -- L2 norm curvature, scaled with L2_RECIPE_EPS (was 2)
local VIOLATION_FLOOR = 2 ^ -8 -- elastic-net linear floor on the violation elastics (> sqrt(mu))
local L2_RECIPE_EPS = 2 ^ -10
-- L2 two-stage violation lock (M.l2_lock_step). The single weighted L2
-- objective trades the recipe tier against the violation quad at the finite
-- rate eps*M (M = machines per product unit), so on machine-heavy chains the
-- machine tier BUYS violation: the crossover eps*M/quad reaches ~0.05/s at
-- M ~ 1e5 machines per unit/s (pyanodon scale -- the PyBlock guar report had
-- 11% of an Exact target imported). That breaks the problem definition's
-- V >> M lexicography, so the L2 norms solve in two stages: stage 1 measures
-- the violation optimum with the recipe tier dropped to a pure face
-- regularizer (the target_rescue_epsilon precedent -- it only bounds futile
-- cycles for the IPM, and cycles are violation-neutral so the measured caps
-- are unaffected by its mushy enforcement), then stage 2 re-solves at ship
-- costs with each violation GROUP capped at its measured optimum + margin
-- (create_problem.plan_violation_locks / apply_violation_locks). Corpus A/B
-- (tests/research/probe_l2_twostage.lua, all 1678 explorer dumps, 2026-07-08):
-- every stage converged, ~2x solve cost, violations dropped to the stage-1
-- optimum wherever the single stage had bought them (297 problems >10%
-- better), targets unmoved (max drift 1.6e-5 = tolerance noise); the only
-- "regressions" were violation columns parking at the abs margin floor.
-- Margins mirror the rescue budget (IPM relative residual + abs floor when
-- the optimum is 0).
local L2_STAGE1_EPS = 2 ^ -20
local l2_lock_rel, l2_lock_abs = 1e-3, 1e-6
-- L-infinity capped-stage peak budget: relative slack for the IPM's relative
-- residual plus an absolute floor when the peak is 0 (the target-rescue values).
local linf_budget_rel, linf_budget_abs = 1e-3, 1e-6

-- Lexicographic target rescue (M.target_rescue_step). The single weighted LP
-- trades the target against violations at the finite exchange rate
-- target_cost / elastic_cost = 2^10, so a target whose chain forces more than
-- 1024 violation units per target unit is rationally abandoned -- and since
-- the trade is linear it is all-or-nothing (the all-zero collapse; 30/1678
-- explorer corpus problems, the identical set under the hard and the soft
-- gate). The rescue restores the problem definition's tier-1 absolutism (a
-- reachable target is met no matter the violation bill) with two extra
-- solves, paid only when the baseline actually relaxed a target: stage 1
-- re-solves with a target-only objective (-> T_min, the least violation the
-- build can structurally reach), then sum(elastic) <= budget(T_min) rides
-- every later build as a hard row. Validated corpus-wide by
-- tests/research/probe_target_rescue.lua: tier-1 losses 30 -> 0 under the
-- soft gate (30 -> 2 under the legacy hard gate; those 2 are structural --
-- the gate denied an escape the chain needs, so stage 1 itself cannot reach
-- the target and the rescue correctly restores the baseline).
local target_rescue_trigger = 1e-6
-- Budget margin over the stage-1 optimum: relative slack for the IPM's
-- relative-residual convergence plus an absolute floor when T_min = 0. Same
-- values as the reference solver's stage budgets.
local target_budget_rel, target_budget_abs = 1e-3, 1e-6

-- Sparse elastic placement (solver_norm "batch" / "smart"; see
-- solver/placement.lua and M.placement_step). Both norms first solve the
-- all-elastic L2 base (the guard reference), then re-solve the L2 restricted
-- to a sparse placement -- measured by Phase-I feasibility solves ("batch",
-- research probe_batch_iis.lua: mean 2.2 Phase-I solves, activation -52%) or
-- derived statically from the necessity law ("smart",
-- probe_scc_compress.lua/probe_law_fix.lua: no extra solves, -30%). The guard
-- compares the restricted solve's PHYSICAL import+dump total against the
-- base's and widens the placement while the ratio exceeds PLACEMENT_GUARD
-- (research: a sparse set placed away from the true imbalance amplifies
-- physically through stoichiometric chains -- up to 430x unguarded; the
-- guarded corpus runs end with 0 failures at max ratio 1.5). Constants match
-- the corpus-validated probes.
local PLACEMENT_GUARD = 1.5 -- "smart" only: accepted physical inflation over the base solve
local PLACEMENT_ADDK = 6 -- "smart" only: groups added per rank-widening round
local PLACEMENT_MAX_ROUNDS = 4 -- "smart" only: guard widening rounds before standing / restoring
local PLACEMENT_MAX_P1 = 24 -- Phase-I opening backstop (one group per iteration)
-- Recipe activity floor as a fraction of the base solve's rate (the shipped
-- analog of the research forcerec; solver/placement.lua M.apply_rate_floors).
-- 1.0 = the sparse re-solve keeps every line at least as active as the
-- all-elastic base, so escapes consolidate only through RUNNING MORE (washing
-- a dump through a consumer chain), never by shutting factory parts down.
local PLACEMENT_RATE_FLOOR = 1.0
-- Phase-I decision thresholds, RELATIVE to the base solve's physical
-- violation total (with an absolute floor for the violation-free case): the
-- placement decisions must scale with the problem, or the same factory at a
-- 30x smaller target crosses the absolute cutoffs and gets a qualitatively
-- different placement (user report: "changing the scale is unstable").
local PLACEMENT_ART_TOL_REL = 1e-4 -- "feasible" threshold on the summed artificials
local PLACEMENT_SUPPORT_TOL_REL = 1e-5 -- per-row artificial support threshold
local placement_art_tol_abs = 1e-6
local placement_support_tol_abs = 1e-7

---The scale-following Phase-I thresholds for one placement state.
---@param pm PlacementState
---@return number art_tol
---@return number support_tol
local function placement_tolerances(pm)
    local S = (pm.base_imp or 0) + (pm.base_dmp or 0)
    return math.max(PLACEMENT_ART_TOL_REL * S, placement_art_tol_abs),
        math.max(PLACEMENT_SUPPORT_TOL_REL * S, placement_support_tol_abs)
end

-- Essential-set norm (solver_norm "essential"; solver/essential_set.lua,
-- M.essential_step and M.essential_plan_step). The classification splits the
-- intermediates of the line set, per side, into ESSENTIAL (import side: the
-- union of the minimal sets of imports that let the set make everything else,
-- i.e. the loop-makeup positions -- the only places where an import is
-- structurally legitimate) and DERIVED (always replaceable by fabrication from
-- more-upstream imports); the dump side is the mirror (a surplus no plan can
-- avoid against one some combination of the recipes uses up). The build then
-- says, per slot unit (create_problem's amount weights):
--   raw input                 ESSENTIAL_RAW_COST: nearly free. The user placed
--                             the recipes that draw it, so drawing more of it
--                             is how every other imbalance should be closed;
--                             it only has to cost something so that a draw
--                             nobody needs stays at zero.
--   machine                   recipe_epsilon (2^-6), as everywhere: sixteen
--                             raw units.
--   unavoidable dump          the legacy source tier (1): bookkeeping, not a
--                             penalty. Paid where the recipes must let
--                             something out, so a plan is not bent out of
--                             shape (more makeup, far more machines) to hide it.
--   any other dump (waste)    the flat elastic tier (2^10), as in legacy.
--   makeup (essential import) elastic_cost * ESSENTIAL_MAKEUP_K (2^16): a
--                             supply some other factory has to deliver, so it
--                             is bought only as far as the targets need it --
--                             a unit of it is worth ESSENTIAL_MAKEUP_K units
--                             of surplus let out instead.
--   derived import            no hatch at all. Only when the targets cannot be
--                             met without one (M.essential_plan_step, "open")
--                             is the solve repeated with these hatches back
--                             in, at elastic_cost * ESSENTIAL_DERIVED_K (2^26,
--                             above target relaxation, so the baseline still
--                             refuses them and the target rescue buys the
--                             least that saves the target).
--   a row the budget left     makeup on the import side, waste on the dump
--   unclassified              side: neither invited nor removed.
--   temperature bridge        free, as everywhere, but its tie-break is
--                             narrowed to ESSENTIAL_BRIDGE_JITTER and the
--                             import prices get a tie-break of their own
--                             (ESSENTIAL_IMPORT_JITTER); see those below.
-- Targets keep the legacy tier. That puts a target (2^20) only 16 makeup units
-- above giving up, so a loop that needs more makeup than that per unit of its
-- target is abandoned by the baseline and restored by the lexicographic target
-- rescue (M.target_rescue_step) -- which is what the rescue is for.
--
-- The first version of this norm (2026-12-22, K = 2^12 on a derived import,
-- makeup at the source tier) was the same build with the makeup priced like a
-- raw input. An audit of its plans against written criteria (tests/audit on
-- the research branch, 2054 plans) found that upside down: it bought makeup to
-- remove a surplus (180 plans) and left imports and surpluses that more raw
-- input would have removed (163), 364 defective plans in all. The prices
-- above are the audit's own reference plan ("sparing") plus the cheap raw
-- input, which is what removed those two classes.
--
-- Under the audit's rules as revised for the maintainer's rulings of the same
-- day (plans OK / to be looked at / defective, of 2054): these prices
-- 1917 / 99 / 38, the first version 1566 / 56 / 432, "legacy" 1448 / 83 / 523.
-- Three further moves of a price were measured the same way and dropped:
--   * A cheap waste dump (2^0: a surplus is worth removing only where that
--     takes fewer than 64 machines per unit of it; unavoidable dump at the
--     raw price). 1644 / 149 / 261, and one of the sixteen hand-built
--     factories mines its copper ore and lets it out unworked. No price
--     separates "work the material on" from "scale the factory up to hide a
--     by-product": both cost machines per unit of surplus, and a slow recipe
--     makes the first as dear as the second. So an avoidable surplus is
--     removed at any scale -- of the 1448 plans "legacy" gets right, 33 come
--     out ten or more times larger here, which the audit reports as "out of
--     scale", for a person to look at.
--   * The unavoidable dump at the waste price, i.e. no dump-side classes.
--     1914 / 122 / 18: fewer defects by the rules, but material that could be
--     worked on is let out where it is, and a surplus the recipes cannot
--     avoid is fought with machines (2696 of them instead of 3.3, to let out
--     1.4/s instead of 1.67/s).
--   * The unavoidable dump at the raw price. 1876 / 93 / 85: a surplus is
--     left that a few more machines and more raw input remove.
--
-- What the cheap unavoidable dump costs (measured 2026-12-27 on 9,796
-- problems, docs/research/rework.md). A surplus is "avoidable" exactly when
-- some combination of the recipes turns it into dumps at unavoidable
-- positions. So at these prices a plan never leaves one: it works it into up
-- to 1024 times as many units at an unavoidable position, on up to 65,536
-- machines per unit. Where the surplus let out at the end is as large as the
-- one it replaced, or larger, the plan is larger and leaves more over than the
-- plan that just lets the material out (1,956 machines and 5.33 units of
-- hydrogen chloride a second against 1.5 machines and 1.67 units of biomass).
-- No price for the unavoidable dump between the two tiers separates that from
-- the cases the cheap price is there for (4, 16, 64 and 256 were solved: each
-- shrinks some plans and grows about as many others). So the solve cycle asks
-- for a second opinion instead: where the finished plan lets something out at
-- an unavoidable position, the build is solved once more with every dump at
-- the waste tier, and that plan stands when it is the smaller one and leaves
-- no more over (M.essential_plan_step, EssentialState.flat). 169 of the 9,796
-- plans change, all to fewer machines, none to a surplus or an import larger
-- by 1%; the second solve runs on 1,161 of them, 11% more pump ticks in all.
local ESSENTIAL_RAW_COST = 2 ^ -10
local ESSENTIAL_MAKEUP_K = 2 ^ 6
local ESSENTIAL_DERIVED_K = 2 ^ 16
local ESSENTIAL_UNAVOIDABLE_MULT = 1 / create_problem.elastic_cost
-- The two tie-breaks of this build (both a key hash, see create_problem's
-- key_unit_hash: deterministic, the same on every client).
--
-- A bridge's default tie-break is up to 2^-10 per slot unit: exactly this
-- build's raw price, and a sixteenth of a machine, on every unit of a fluid
-- that is relabelled. Bridges carry whole fluid flows, so on a large one the
-- tie-break outweighed machines and raw input and chose the plan: one explorer
-- factory ran 1854 heat exchangers of one kind where 927 of another do (6%
-- more machines in all, more raw steam, the same imports and surplus), and
-- another kept a surplus that the prices say to remove. Narrowed to 2^-20 the
-- bridges still get one canonical routing, and of 2038 corpus plans all but 2
-- (by under 2% of their machines) are the plan the prices give with no bridge
-- tie-break at all. Against the default width: 37 plans use at least 1% fewer
-- machines (13 at least 10% fewer), 6 at least 1% more.
--
-- The default width did a second job by accident. An import of one fluid can
-- often be taken at several temperatures at the same price, and the bridges'
-- tie-break was what separated them (the solver's clean-up of near-zero flows
-- only acts where the prices differ by about 2^-12). With the bridges narrowed
-- and nothing else done, 135 of the 2038 plans split one import over two
-- temperatures. So the import prices are spread by a relative 2^-22 instead:
-- at the makeup price that is up to 2^-6, one machine, per unit imported.
-- Imports are the small flows of a plan, so the spread stays below what it
-- breaks ties between; with it the plans show as many import rows as before
-- (1187 against 1180). The measurements, and the widths that were not chosen,
-- are in docs/research/essential-default.md.
local ESSENTIAL_BRIDGE_JITTER = 2 ^ -20
local ESSENTIAL_IMPORT_JITTER = 2 ^ -22
-- A material target counts as met on paper only (create_problem.
-- diagnose_paper_targets) when the recipes account for less than what the
-- solve claims to deliver by more than this. Half the target-rescue budget
-- margin, so a rescued target next to a paper-free plan never reads as paper.
local essential_paper_rel, essential_paper_abs = 5e-4, 1e-6
-- A settled baseline still misses a target when its relaxation exceeds this:
-- twice the rescue's trigger, so that a target the rescue restored to within
-- its budget margin (target_budget_abs, below) reads as met.
local essential_missed = 2e-6
-- "make" replaces "use" as the answer to a paper target only when its plan is
-- cheaper by more than this share (two solves of one plan differ by solver
-- noise, and a tie must not cost a third solve).
local essential_variant_margin = 1e-6
-- The flat-price plan (EssentialState.flat) replaces the plan of the price
-- table only when it runs fewer machines by more than `machines`, and lets
-- out, brings in and misses no more (within `slack`, plus `abs` in slot
-- units). Below `abs` of surplus at the unavoidable positions there is nothing
-- the cheap price could have bought, and no second solve. The 1% is the one
-- width that was measured; nothing was tuned on it. A table, exported as
-- M.essential_flat, only so a research probe can measure the norm without its
-- second solve or at another width; nothing changes it in the game.
local essential_flat = { machines = 0.01, slack = 1e-4, abs = 1e-6 }
-- The two classification knobs, in the job's own work units (arithmetic
-- operations, never wall time -- every client must stop at the same place). A
-- table, exported as M.essential_tuning, only so the headless suite can shrink
-- them to make a small fixture span many ticks or run out of budget; nothing
-- changes them in the game.
--   work_per_tick  Stock Lua 5.2 does 1e7 - 2e7 units per second, so a slice
--                  is 5 - 15 ms: the order of one interior-point iteration on
--                  the same line sets (2 - 19 ms measured), i.e. a classifying
--                  tick costs what a solving tick costs. Corpus cost at this
--                  rate: median 1 tick, 90% within 2, 99% within 29, the
--                  heaviest line set 85.
--   budget         Per side, before the rest is left unclassified (see above):
--                  about twelve times what the heaviest corpus line set needs
--                  for both sides, and at most 1024 ticks per side.
local essential_tuning = {
    work_per_tick = 2 ^ 17,
    budget = essential_set.default_budget,
}

---The build shaping a finished classification stands for (see the table above).
---@param job EssentialJob A finished job with both sides classified.
---@return table<string, number> shortage CreateProblemOptions.shortage_cost_overrides
---@return table<string, number> surplus CreateProblemOptions.surplus_cost_overrides
---@return table<string, true> derived The intermediates whose import hatch the build omits.
local function essential_overrides(job)
    local import, dump = job.sides.import, job.sides.dump
    local derived = essential_set.derived(job, "import")
    local shortage, surplus = {}, {}
    for _, key in ipairs(job.structure.rows) do
        local tier = derived[key] and ESSENTIAL_DERIVED_K or ESSENTIAL_MAKEUP_K
        shortage[key] = tier * (1 + ESSENTIAL_IMPORT_JITTER * create_problem.key_unit_hash(key))
    end
    for _, key in ipairs(dump.essential) do surplus[key] = ESSENTIAL_UNAVOIDABLE_MULT end
    return shortage, surplus, derived
end

-- The plain build: no gate and no cycle-entry seeding, so every produced-and-
-- consumed material owns both escapes. It is what the classification reads the
-- line-set structure off (essential_set.structure), and the base every build
-- of the essential norm is shaped from.
local function essential_plain_options()
    return {
        reachability_gating = false,
        deficit_seeding = false,
        catalyst_closure = false,
        surplus_sink_gating = false,
    }
end

---Check the classification held on the solution against the line set as it is
---now (solver_norm == "essential"), on a PLAIN build of it -- the solved build
---omits hatches, so it cannot double as the classifier's input. When the
---structure differs from the classified one -- a line was added, removed or
---re-tuned, or the constraints now reach other lines -- a new classification
---job starts and takes over the "calculating" state (M.essential_step).
---Comparing on EVERY rebuild, instead of trusting the fresh-edit detection,
---means a stale classification can never shape a changed line set.
---@param solution Solution
---@param plain Problem The plain build of the solution's lines and constraints.
---@return boolean pending True when a classification must finish before a build may be solved.
local function essential_gate(solution, plain)
    local structure = essential_set.structure(plain)
    local es = solution.essential
    -- A finished classification without its hatch list was written by the
    -- first version of this norm: classify again rather than read it.
    if es and not es.job and not es.derived then es = nil end
    if es and essential_set.same_structure(es.structure, structure) then
        if not es.job then return false end
        -- An edit that left the line set's structure alone (a target amount,
        -- say) re-armed "ready" while the job was in flight: carry on with it.
    else
        solution.essential = {
            structure = structure,
            job = essential_set.begin(structure, { budget = essential_tuning.budget }),
        }
    end
    solution.solver_state = "calculating"
    solution.solver_iteration = nil
    return true
end

---What the targets ask for, as a flat comparable list (material, limit type,
---amount per target): the essential norm's per-solve decisions
---(EssentialState.open / paper) were taken for exactly these targets, and a
---rebuild that finds other ones starts over. Numbers stay numbers -- nothing
---here depends on how a platform prints a float.
---@param constraints Constraint[]
---@return (string|number)[]
local function essential_targets(constraints)
    local list = {}
    for _, constraint in ipairs(constraints) do
        list[#list + 1] = tn.typed_name_to_variable_name(constraint)
        list[#list + 1] = constraint.limit_type
        list[#list + 1] = constraint.limit_amount_per_second
    end
    return list
end

---@param a (string|number)[]?
---@param b (string|number)[]
---@return boolean
local function same_targets(a, b)
    if not a or #a ~= #b then return false end
    for i = 1, #a do
        if a[i] ~= b[i] then return false end
    end
    return true
end

---Shape a build of the essential norm (solver_norm == "essential") by the
---classification held on the solution and by where its solve cycle stands: the
---prices of the table at the top, no hatch on a derived import unless the
---cycle reopened them, and the escape a paper-target variant goes without
---(M.essential_plan_step). A rebuild that does not continue the cycle -- a
---fresh edit, or one that finds other targets than the cycle's decisions were
---taken for -- starts it over from the closed baseline.
---@param solution Solution
---@param options table The plain CreateProblemOptions (plus the target rescue's own shaping), completed in place.
---@param continues boolean The rebuild was armed by the cycle itself (the target rescue or M.essential_plan_step), not by an edit.
local function essential_shape(solution, options, continues)
    local es = assert(solution.essential)
    local targets = essential_targets(solution.constraints)
    if not (continues and same_targets(es.targets, targets)) then
        if continues then
            -- A target edit landed between a stage arming its re-solve and
            -- this rebuild: the rescue state its restart flag preserved was
            -- measured for other targets.
            solution.target_rescue = nil
            options.target_only_objective = nil
            options.target_budget = nil
        end
        es.open, es.paper, es.flat = nil, nil, nil
        solution.essential_held = nil
    end
    es.targets = targets

    options.class_cost = { initial_source = ESSENTIAL_RAW_COST }
    options.bridge_jitter = ESSENTIAL_BRIDGE_JITTER
    options.shortage_cost_overrides = es.shortage
    -- The flat-price build: no dump-side classes, every surplus at the waste
    -- tier (a dump the player allows keeps its own price, apply_surplus_allowed).
    local flat = es.flat
    if not (flat and flat.mode == "flat") then
        options.surplus_cost_overrides = es.surplus
    end
    local hatch, sink = {}, {}
    if not es.open then
        for key in pairs(es.derived) do hatch[key] = true end
    end
    local paper = es.paper
    if paper and paper.mode == "make" then
        for key in pairs(paper.keys) do hatch[key] = true end
    elseif paper and paper.mode == "use" then
        for key in pairs(paper.keys) do sink[key] = true end
    end
    options.hatch_exclude = hatch
    options.sink_exclude = sink
end

---Compute (once per solution, cached on solution.law5a) the strict law5a
---family-placement exclusions and stamp them onto `options`: every material
---row whose base is NOT in the family (SCC-unit members + multi-output
---junction outputs; solver/placement.lua M.law5a_placement) loses its
---|shortage_source| hatch and its |surplus_sink| escape via
---CreateProblemOptions.hatch_exclude / sink_exclude. Family placement is
---representative-free so no base solve is needed -- a scratch create_problem
---(no solve) is all the placement reads. Used by solver_norm == "l1" /
---"l2_baseline" / "linf" to enforce the sparse-placement discipline the
---"batch" / "smart" norms already carry, without opening the door to
---widening / repair. Strict: an LP the family cannot balance is left
---infeasible (the user picked strict).
---@param solution Solution
---@param get_normalized fun(): NormalizedProductionLine[]
---@param options table
local function apply_law5a(solution, get_normalized, options)
    if not solution.law5a then
        local lines = get_normalized()
        local scratch = create_problem.create_problem(
            solution.name, solution.constraints, lines, nil,
            {
                reachability_gating = false,
                deficit_seeding = false,
                catalyst_closure = false,
                surplus_sink_gating = false,
            }
        )
        local groups = placement.violation_groups(scratch)
        local placed = placement.law5a_placement(scratch, lines)
        local hatch, sink = placement.excludes(groups, placed)
        solution.law5a = { hatch = hatch, sink = sink }
    end
    options.hatch_exclude = solution.law5a.hatch
    options.sink_exclude = solution.law5a.sink
end

-- A surplus the player allows (Solution.surplus_allowed): "this material may be
-- left over". The dump of such a material gets a small price of its own, so a
-- plan is no longer scaled up to use the material. Nothing else about the build
-- changes.
--
-- The price, per norm. Under "essential" it is the price of a raw input (2^-10
-- per slot unit, a sixteenth of a machine): the marker says "do not run
-- machines to use this up", and the material is still used where a line needs
-- it for a target or for something unmarked. Until 2026-12-28 it was 1 (sixty-
-- four machines, the price of a dump the line set cannot avoid), which read
-- "leave this over only where using it up is dear": on the 6,959 corpus
-- problems where markers ask for a smaller plan, 2,858 plans did not change at
-- that price and 148 do not at this one; the ladder between the two has no
-- step (docs/research/marker-price.md). What the low price costs: a line whose
-- only job is to use a marked material up stops, so a marker on the main path
-- of a "use this up" target stops what is below it. "legacy" keeps 1: a raw
-- input costs 1 there, and no other price was measured under it.
--
-- The other side of it: the marked dump is also an outlet for the surpluses
-- that are NOT marked. Where one of those can be turned into the marked
-- material, the plan does that instead of letting it out, whatever the machines
-- (the unmarked one still weighs 65,536 a unit), and can end up larger than the
-- plan without the marker: 11 of the 345 corpus problems with something to
-- mark. tests/cases/lp_surplus_allowed.lua pins both sides.
--
-- Why a marker per material and not a price for the whole solve: measured on
-- 2,054 problems (docs/research/surplus-vs-machines.md), the plans that grow
-- tenfold to remove a surplus mostly do it for ONE material, the price at which
-- that stops differs from problem to problem by orders of magnitude, and a
-- lower price for every surplus leaves three to eleven other plans with a
-- surplus that a few machines would have removed. Which material may be left
-- over is the player's call, so they name it.
--
-- A table, exported as M.surplus_allowance, only so a research probe can
-- measure another price; nothing changes it in the game.
local surplus_allowance = {
    essential = 2 ^ -10,
    legacy = 1,
}

---Price the dumps the player allows (see surplus_allowance). Works on a copy:
---the overrides a norm passes in (the essential classification's) are stored
---on the solution and shared by every rebuild.
---@param solution Solution
---@param options table The CreateProblemOptions of this build, completed in place.
local function apply_surplus_allowed(solution, options)
    local allowed = solution.surplus_allowed
    if not allowed or #allowed == 0 then return end
    local base = options.class_cost and options.class_cost.surplus_sink or create_problem.elastic_cost
    -- A norm the marker has no effect under (M.honors_surplus_allowed) still
    -- passes through here; it keeps the price it always had.
    local cost = surplus_allowance[solution.solver_norm or "legacy"] or surplus_allowance.legacy
    local mult = cost / base
    local overrides = {}
    for key, own in pairs(options.surplus_cost_overrides or {}) do overrides[key] = own end
    for _, typed_name in ipairs(allowed) do
        local key = tn.typed_name_to_variable_name(typed_name)
        local own = overrides[key]
        overrides[key] = own and math.min(own, mult) or mult
    end
    options.surplus_cost_overrides = overrides
end

-- A material the player allows to be bought (Solution.purchase_allowed): "this
-- may come from outside, even though a line here makes it". The mirror of the
-- surplus marker. It takes the place of the prices and refusals the norm has for
-- that import -- the makeup tier or no hatch at all under "essential", the
-- reachability gate under "legacy" -- by giving the material an |initial_source|
-- of its own, like a raw input's (CreateProblemOptions.supply_costs).
--
-- The price (per slot unit) is per norm. Under "essential" it is what a raw
-- input costs, 2^-10, like a marked surplus: a marked material is one the plan
-- takes from outside, and the lines that make it run only where that is cheaper
-- than a raw unit (or where something else needs them). It was 1 (sixty-four
-- machines a unit: "may, not must") until 2026-12-30; at that price a marker
-- changed the plan only where making the material took more than sixty-four
-- machines a unit, and of the plans a player could want on small problems the
-- marker combinations reached 21%, against 93% at the raw price
-- (docs/research/marker-variety.md). Under "legacy" raw input itself costs 1 a
-- unit, so at 1 buying beats nearly every chain that starts from raw (406 of
-- 1,129 problems stop making the marked material); at 16 it is 91, and the
-- price there still says "may, not must". Measured in
-- docs/research/purchase-marker.md.
--
-- A table, exported as M.purchase_allowance, only so a research probe can
-- measure another price; nothing changes it in the game.
local purchase_allowance = {
    essential = 2 ^ -10,
    legacy = 16,
}

---Open and price the imports the player allows (see purchase_allowance). Works
---on a copy, like apply_surplus_allowed. One hatch stays shut: a target met on
---paper only is being solved for the plan that MAKES it
---(M.essential_plan_step, "make"), and buying it is what that variant rules out.
---@param solution Solution
---@param options table The CreateProblemOptions of this build, completed in place.
local function apply_purchase_allowed(solution, options)
    local allowed = solution.purchase_allowed
    if not allowed or #allowed == 0 then return end
    local paper = solution.essential and solution.essential.paper
    local shut = paper and paper.mode == "make" and paper.keys or {}
    local cost = assert(purchase_allowance[solution.solver_norm or "legacy"])
    local hatch = {}
    for key in pairs(options.hatch_exclude or {}) do hatch[key] = true end
    local costs = {}
    for _, typed_name in ipairs(allowed) do
        local key = tn.typed_name_to_variable_name(typed_name)
        costs[key] = cost
        if not shut[key] then hatch[key] = nil end
    end
    options.hatch_exclude = hatch
    options.supply_costs = costs
end

-- Proportional row reduction: fold provably surplus-free producer/consumer
-- doubletons out of the LP before the IPM solves it, then reconstruct the
-- eliminated variables. The IPM works on the smaller reduced problem; the full
-- problem stays the canonical variable space that filter_result / diagnose /
-- report read. Flip to false to solve the full problem directly (immediate
-- rollback to the pre-substitution behaviour). See solver/substitution.lua.
local substitution_enabled = true

local M = {}

M.essential_tuning = essential_tuning
M.essential_flat = essential_flat
M.surplus_allowance = surplus_allowance
M.purchase_allowance = purchase_allowance

-- The norms that act on the player's markers: the ones whose plan a marked dump
-- price can reach. The others settle the surpluses before any price is read:
-- l1 / l2_baseline / linf build no dump for a position outside the law5a
-- family, l2 locks every violation at its least amount, batch / smart place
-- their escapes by necessity. Under those a surplus marker changes nothing
-- (tests/cases/lp_surplus_allowed.lua pins which is which). The purchase marker
-- is held to the same two, so that the player has one rule to know.
local surplus_allowed_norms = { legacy = true, essential = true }

---Whether the solution's norm lets the player's markers (Solution.surplus_allowed
---and purchase_allowed) have an effect.
---@param solution Solution
---@return boolean
function M.honors_surplus_allowed(solution)
    return surplus_allowed_norms[solution.solver_norm or "legacy"] == true
end

---A second Solution over the same lines and constraints as `solution`, ready to
---be solved cold by the same pump: the start of a plan the solution is set
---against (M.surplus_baseline_need, M.idle_probe_need). Its constraints and
---lines are the solution's own tables, which the pump only reads.
---@param solution Solution
---@return Solution
local function shadow_of(solution)
    ---@type Solution
    local shadow = {
        name = solution.name,
        constraints = solution.constraints,
        production_lines = solution.production_lines,
        quantity_of_machines_required = {},
        solver_state = "ready",
        solver_norm = solution.solver_norm,
    }
    -- The classification depends on the lines alone; the solve cycle's own
    -- decisions (open / paper) belong to the solution's plan and stay behind.
    local es = solution.essential
    if es and not es.job then
        shadow.essential = {
            structure = es.structure, sides = es.sides, work = es.work,
            shortage = es.shortage, surplus = es.surplus, derived = es.derived,
        }
    end
    return shadow
end

---The "without the markers" plan a solution still needs solved, or nil. A
---solution that allows a surplus or a purchase is compared with the plan it
---would have had without (manage/report.lua compare_with_surplus_baseline), so
---once it has settled, the same constraints and lines are solved once more with
---surplus_allowed and purchase_allowed both left out. That second Solution
---(Solution.surplus_baseline) is driven by the same pump, cold: it is the plan
---the player gets by not marking anything, whatever the marked plan went through
---before.
---
---It is created here and dropped by the next forwerd_solve of the solution
---itself (any edit re-arms "ready", and a solution that needs solving always
---goes first), so it never outlives the plan it is compared with and never sees
---lines edited halfway. Its constraints and lines are the solution's own tables,
---which the pump only reads. A frozen solution has no baseline (its counts did
---not come from this solver), and neither has one whose norm ignores the marker.
---@param solution Solution
---@return Solution?
function M.surplus_baseline_need(solution)
    if not (solution.surplus_allowed or solution.purchase_allowed) or solution.solver_state == "freeze"
        or not M.honors_surplus_allowed(solution) then
        return nil
    end
    local baseline = solution.surplus_baseline
    if not baseline then
        baseline = shadow_of(solution)
        baseline.is_surplus_baseline = true
        solution.surplus_baseline = baseline
    end
    if baseline.solver_state == "ready" or baseline.solver_state == "calculating" then
        return baseline
    end
    return nil
end

-- What a settled baseline is read for: its counts, against the lines they
-- belong to. Everything else a solve leaves behind is dropped.
local surplus_baseline_kept = {
    name = true, constraints = true, production_lines = true,
    quantity_of_machines_required = true, inactive_recipe_variables = true,
    solver_state = true, solver_norm = true, is_surplus_baseline = true,
}

---Strip a baseline that has settled down to what the comparison reads: a
---finished solve's Problem and packed variables are the bulk of a Solution, and
---this one is never warm-started from.
---@param baseline Solution
---@return boolean settled False while its solve is still running.
function M.settle_surplus_baseline(baseline)
    if baseline.solver_state == "ready" or baseline.solver_state == "calculating" then
        return false
    end
    local dropped = {}
    for key in pairs(baseline) do
        if not surplus_baseline_kept[key] then dropped[#dropped + 1] = key end
    end
    for _, key in ipairs(dropped) do baseline[key] = nil end
    return true
end

-- How many idle chains of one plan are probed. Each probe is a whole solve.
local idle_probe_limit = 3
-- A probe that used the leftover up is repeated this often, each time at a
-- tenth of the level before (solver/idle_lines.lua IdleCause.exhausted).
local idle_probe_retries = 3
local idle_probe_retry_share = 0.1

---A probe of `solution`: the same lines, markers and constraints, plus one
---constraint that forces `chain_end` to run `level` machines. The constraint
---list is a copy (the constraints themselves are shared, read-only).
---@param solution Solution
---@param chain_end TypedName Recipe name of the line to force.
---@param level number
---@param retry integer How many probes of this chain came before.
---@return Solution
local function new_idle_probe(solution, chain_end, level, retry)
    local probe = shadow_of(solution)
    -- The player's markers are part of the plan that is asked about.
    probe.surplus_allowed = solution.surplus_allowed
    probe.purchase_allowed = solution.purchase_allowed
    probe.idle_probe_end = chain_end
    probe.idle_probe_level = level
    probe.idle_probe_retry = retry
    local constraints = {}
    for i, constraint in ipairs(solution.constraints) do constraints[i] = constraint end
    constraints[#constraints + 1] = {
        type = chain_end.type, name = chain_end.name, quality = chain_end.quality,
        limit_type = "lower", limit_amount_per_second = level,
    }
    probe.constraints = constraints
    return probe
end

---Ask for the plans that show what running the idle part of a finished plan
---would cost (solver/idle_lines.lua): one per line named in `chain_ends`, the
---same lines and constraints with that line forced to run a little, solved cold
---by the pump once nothing else needs solving (M.idle_probe_need). The answers
---land in Solution.idle_causes (M.settle_idle_probe).
---
---Called by whoever reads the reasons (manage/report.lua get_idle_reasons), so
---a plan nobody looks at is never probed. Like the baseline of a marked plan,
---the probes are dropped by the next forwerd_solve of the solution itself, and
---so are their answers.
---@param solution Solution
---@param chain_ends TypedName[] Recipe names of the lines to force, in the order they matter.
---@param reasons table<string, IdleReason> What idle_lines.explain said, for the level to force each at.
function M.request_idle_probes(solution, chain_ends, reasons)
    if solution.solver_state ~= "finished" or solution.idle_causes then return end
    solution.idle_causes = {}
    local probes = {}
    for _, chain_end in ipairs(chain_ends) do
        local reason = reasons[vk.material(chain_end)]
        local level = reason and reason.probe_level
        if level and #probes < idle_probe_limit then
            probes[#probes + 1] = new_idle_probe(solution, chain_end, level, 0)
        end
    end
    solution.idle_probes = probes
end

---The probe of a solution's idle lines that still needs solving, or nil.
---@param solution Solution
---@return Solution?
function M.idle_probe_need(solution)
    local probes = solution.idle_probes
    if not probes or solution.solver_state ~= "finished" then return nil end
    for _, probe in ipairs(probes) do
        if probe.solver_state == "ready" or probe.solver_state == "calculating" then
            return probe
        end
    end
    return nil
end

---Read a probe that has settled and drop it: what forcing its line costs goes
---to the probed solution's `idle_causes` under the line's recipe key (`false`
---when the probe has no plan to compare, or gave the forcing up). Only that
---answer is kept; the probe's Problem and variables go with it.
---
---A probe that pushed so hard that it used the leftover up does not answer the
---question (part of what it took is the price of running beyond the leftover):
---it is replaced by one at a lower level, a limited number of times, and the
---chain stays "being computed" meanwhile.
---@param force_data ForceLocalData
---@param probe Solution
---@return boolean settled False while its solve is still running, or when another probe took its place.
function M.settle_idle_probe(force_data, probe)
    if probe.solver_state == "ready" or probe.solver_state == "calculating" then
        return false
    end
    -- The probed solution is the one that lists the probe (not looked up by
    -- name: a solution can be renamed while its probe is solved). A probe that
    -- nobody lists is an orphan: its plan was solved again in the meantime.
    local solution, index = nil, nil
    for _, candidate in pairs(force_data.solutions) do
        for i, listed in ipairs(candidate.idle_probes or {}) do
            if listed == probe then solution, index = candidate, i end
        end
    end
    if not solution or not index then return true end

    local chain_end = assert(probe.idle_probe_end)
    local cause = nil
    if solution.solver_state == "finished" and probe.solver_state == "finished"
        and solution.problem and solution.raw_variables and probe.problem and probe.raw_variables then
        local lines = M.to_normalized_production_lines(solution.production_lines, force_data.research_bonuses)
        cause = idle_lines.compare(lines, create_problem.create_temperature_bridges(lines), solution.constraints, {
            machines = solution.quantity_of_machines_required,
            primals = solution.problem.primals, x = solution.raw_variables.x,
        }, {
            machines = probe.quantity_of_machines_required,
            primals = probe.problem.primals, x = probe.raw_variables.x,
        }, chain_end, assert(probe.idle_probe_level))
    end
    local retry = probe.idle_probe_retry or 0
    if cause and cause.exhausted and retry < idle_probe_retries then
        solution.idle_probes[index] = new_idle_probe(solution, chain_end,
            probe.idle_probe_level * idle_probe_retry_share, retry + 1)
        return false
    end
    table.remove(solution.idle_probes, index)
    local causes = solution.idle_causes or {}
    causes[vk.material(chain_end)] = cause or false
    solution.idle_causes = causes
    return true
end

---The next solution to advance by one tick: any solution that needs solving;
---only when there is none, the baseline of a solution that carries a marker
---(M.surplus_baseline_need; `is_surplus_baseline` tells the two apart); and
---only when there is none of those either, a probe of a plan's idle lines
---(M.idle_probe_need; `idle_probe_end` is set on it).
---@return ForceLocalData?
---@return Solution?
function M.find_the_need_for_solve()
    for _, force in pairs(game.forces) do
        local force_data = storage.forces[force.index]
        if not force_data then
            goto continue
        end

        for _, solution in pairs(force_data.solutions) do
            if solution.solver_state == "calculating" or solution.solver_state == "ready" then
                return force_data, solution
            end
        end

        ::continue::
    end
    for _, force in pairs(game.forces) do
        local force_data = storage.forces[force.index]
        if force_data then
            for _, solution in pairs(force_data.solutions) do
                local baseline = M.surplus_baseline_need(solution)
                if baseline then
                    return force_data, baseline
                end
            end
        end
    end
    for _, force in pairs(game.forces) do
        local force_data = storage.forces[force.index]
        if force_data then
            for _, solution in pairs(force_data.solutions) do
                local probe = M.idle_probe_need(solution)
                if probe then
                    return force_data, probe
                end
            end
        end
    end
    return nil, nil
end

---comment
---@param force_data ForceLocalData
---@param solution Solution
function M.forwerd_solve(force_data, solution)
    local bonuses = force_data.research_bonuses

    -- The plan is about to change, so the one it was compared with is stale,
    -- and so is what was read off it (manage/report.lua get_idle_reasons) and
    -- what was being asked about it (M.request_idle_probes).
    solution.surplus_baseline = nil
    solution.idle_reasons = nil
    solution.idle_probes = nil
    solution.idle_causes = nil

    -- Normalized lines are needed by create_problem on a "ready" rebuild and by
    -- the two-pass diagnose below. Compute lazily and share the result so a tick
    -- that does both never normalizes twice.
    local normalized = nil
    local function get_normalized()
        if not normalized then
            normalized = M.to_normalized_production_lines(solution.production_lines, bonuses)
        end
        return normalized
    end

    -- An essential-set classification in flight owns the "calculating" state:
    -- no LP is being solved yet (see essential_gate / M.essential_step). Any
    -- edit re-arms "ready" as usual and lands in the rebuild below, which
    -- re-checks the structure.
    if solution.solver_state == "calculating" and solution.essential and solution.essential.job then
        M.essential_step(solution)
        return
    end

    if solution.solver_state == "ready" then
        -- A fresh "ready" (edit / migration / new solution) drops in-flight
        -- target-rescue state so the next solve restarts from a clean baseline.
        -- The rescue's own restarts set tr_restart; the downstream loops'
        -- restarts (op_restart / reclassify_pending / cc_restart / lf_restart /
        -- lc_restart) keep the settled budget so their re-solves stay locked on
        -- the rescued target. lf_restart in particular must preserve the "done"
        -- sentinel: dropping it made target_rescue_step re-measure the min-max /
        -- capped solutions and re-arm stage 1 mid-linf, destroying solution.linf
        -- and livelocking rescue<->linf on any problem where the rescue fires.
        -- lc_restart likewise keeps the compress re-solve locked on the rescued
        -- target (an unlocked channel deletion can trade the target away past
        -- the 2^10 exchange-rate ceiling). ll_restart (the L2 two-stage lock)
        -- sits here for the same reason: the locked stage-2 build must carry
        -- the rescued budget, and target_rescue_step's "done" sentinel must
        -- survive the stage rebuild or it re-arms stage 1 mid-pipeline (the
        -- linf livelock class).
        -- es_restart (the essential norm's own re-solves, M.essential_plan_step)
        -- is deliberately NOT in the list: each of them is a new baseline in
        -- another configuration and wants its own rescue. It is read here, with
        -- tr_restart, only to tell that norm's branch below whether this
        -- rebuild continues its solve cycle.
        local essential_continues = (solution.tr_restart or solution.es_restart) and true or false
        solution.es_restart = nil
        -- The plan the essential norm holds aside while it solves its second
        -- opinion belongs to that cycle alone: any other rebuild (an edit, a
        -- norm switch) drops it.
        if not essential_continues then solution.essential_held = nil end
        if not (solution.tr_restart or solution.op_restart or solution.reclassify_pending
                or solution.cc_restart or solution.lf_restart or solution.lc_restart
                or solution.ll_restart or solution.pm_restart) then
            solution.target_rescue = nil
            -- law5a exclusions (l1 / l2_baseline / linf) are structural: they
            -- depend only on the lines / constraints, so every stage's own
            -- restart preserves them. A truly fresh ready (edit / migration /
            -- norm switch) invalidates them here alongside the rescue.
            solution.law5a = nil
        end
        solution.tr_restart = nil

        local norm = solution.solver_norm or "legacy"
        -- A classification job left in flight by a switch away from the
        -- essential norm belongs to no pipeline any more. (A FINISHED
        -- classification is kept: it is keyed by the line-set structure, so
        -- switching back re-uses it.)
        if norm ~= "essential" and solution.essential and solution.essential.job then
            solution.essential = nil
        end
        local options = nil
        -- The cascade build in flight this tick (nil = the un-gated baseline).
        -- A cascade build is shaped after create_problem and skips the
        -- substitution fold (its objective is overwritten). Set only on the
        -- retained "cascade" norm.
        local cc_build = nil
        -- The L-infinity stage shaping this build (nil unless norm == "linf").
        local linf_stage = nil
        -- Whether to apply the L2 cost shaping after construction (norm == "l2").
        local apply_l2 = false
        -- Whether to shape this build into the sparse-placement Phase-I
        -- feasibility LP (norm == "batch", placement phase "phase1").
        local phase1_shape = false
        -- Whether this is a build of the essential norm: classified (or
        -- re-checked) on a plain build first, then shaped by the classification.
        local essential_build = false
        if norm == "cascade" then
            -- Retained (UI-hidden) staged rescue: un-gated baseline, then the
            -- cascade (M.cascade_step) owns every later build. A fresh "ready"
            -- drops in-flight cascade state; the loop's OWN restart keeps it.
            if not solution.cc_restart then solution.cascade = nil end
            solution.cc_restart = nil
            solution.observe_price = nil
            solution.forced_imports = nil
            solution.reclassify_pending = nil
            solution.linf = nil
            solution.lf_restart = nil
            solution.l2_compress = nil
            solution.lc_restart = nil
            solution.l2_lock = nil
            solution.ll_restart = nil
            solution.placement = nil
            solution.pm_restart = nil

            local cc = solution.cascade
            if cc and cc.build then
                cc_build = cc.build
                options = cascade.build_options(cc_build)
            else
                -- The baseline: the PLAIN problem -- un-gated and with no
                -- cycle-entry seeding -- matching the reference the cascade
                -- approximates. The cascade's stages, not a gate or seeding, do
                -- the rescue work. (Earlier this named only reachability_gating
                -- and silently inherited the gated deficit / catalyst seeding
                -- from create_problem's old default -- a bug, now stated in full.)
                options = {
                    reachability_gating = false,
                    deficit_seeding = false,
                    catalyst_closure = false,
                }
            end
        else
            -- The five shipping norms share the un-gated baseline; clear the
            -- retained loops' in-flight state so a switch INTO one of these
            -- starts clean.
            solution.cascade = nil
            solution.cc_restart = nil
            solution.observe_price = nil
            solution.op_restart = nil

            -- l1 / l2 / l2_baseline / linf are FULLY un-gated: every
            -- create_problem gate and cycle-entry heuristic is explicitly OFF
            -- (only legacy turns them on).
            -- Stated in full so the dispatch reads the whole option set, not the
            -- create_problem defaults.
            if norm == "l1" then
                solution.forced_imports = nil
                solution.reclassify_pending = nil
                solution.linf = nil
                solution.lf_restart = nil
                solution.l2_compress = nil
                solution.lc_restart = nil
                solution.l2_lock = nil
                solution.ll_restart = nil
                solution.placement = nil
                solution.pm_restart = nil
                options = {
                    reachability_gating = false,
                    deficit_seeding = false,
                    catalyst_closure = false,
                    surplus_sink_gating = false,
                }
                apply_law5a(solution, get_normalized, options)
            elseif norm == "l2" then
                solution.forced_imports = nil
                solution.reclassify_pending = nil
                solution.linf = nil
                solution.lf_restart = nil
                solution.placement = nil
                solution.pm_restart = nil
                -- A fresh "ready" (edit / norm switch) drops the in-flight mode
                -- compression; the compress step's OWN restart (lc_restart)
                -- keeps it so this rebuild omits the folded channels. lc_restart
                -- also rode the target-rescue preserve list above: the compress
                -- build must stay locked on the rescued target (deleting a
                -- spreading channel raises the survivors' quadratic marginal
                -- cost, and an unlocked re-solve can rationally trade the
                -- target away past the 2^10 exchange-rate ceiling).
                if not solution.lc_restart then solution.l2_compress = nil end
                -- The two-stage violation lock: the stage's OWN restart
                -- (ll_restart) keeps it, and so does the compress restart --
                -- the compressed rebuild re-applies the group locks below, or
                -- the fold would re-open the eps-vs-quad trade the lock closed.
                if not (solution.ll_restart or solution.lc_restart) then
                    solution.l2_lock = nil
                end
                solution.ll_restart = nil
                solution.lc_restart = nil
                -- L2: un-gated, shaped by shape_l2 below (violation quad +
                -- linear floor), solved in two stages (M.l2_lock_step). The
                -- FIRST build (no l2_lock state yet) is the violation
                -- measurement: its recipe tier drops to a pure face
                -- regularizer so eps*M cannot buy violation (see
                -- L2_STAGE1_EPS). Every later build runs at the ship tier --
                -- raised to clear the purify zero-floor sqrt(mu) (see
                -- L2_RECIPE_EPS) -- with the measured group caps re-applied.
                options = {
                    reachability_gating = false,
                    deficit_seeding = false,
                    catalyst_closure = false,
                    surplus_sink_gating = false,
                    recipe_epsilon = solution.l2_lock and L2_RECIPE_EPS or L2_STAGE1_EPS,
                }
                -- The compressed rebuild: omit the sibling channels the plan
                -- folded away (import losers via hatch_exclude, dump losers via
                -- sink_exclude). The QP handoff cold-starts this solve on its
                -- own (linear_programming.qp_warm_strategy = "cold").
                local lc = solution.l2_compress
                if lc and lc.phase == "compress" then
                    options.hatch_exclude = lc.hatch
                    options.sink_exclude = lc.sink
                end
                apply_l2 = true
            elseif norm == "l2_baseline" then
                -- L2 baseline: the identical QP shaping and two-stage
                -- violation lock as "l2" (same un-gated options, same staged
                -- recipe_epsilon, same shape_l2 + lock application below) but
                -- the mode-compression fold never runs -- l2_compress stays
                -- permanently nil so the UI can show this side by side with
                -- "l2" to see what the fold changed.
                solution.forced_imports = nil
                solution.reclassify_pending = nil
                solution.linf = nil
                solution.lf_restart = nil
                solution.l2_compress = nil
                solution.lc_restart = nil
                solution.placement = nil
                solution.pm_restart = nil
                if not solution.ll_restart then solution.l2_lock = nil end
                solution.ll_restart = nil
                options = {
                    reachability_gating = false,
                    deficit_seeding = false,
                    catalyst_closure = false,
                    surplus_sink_gating = false,
                    recipe_epsilon = solution.l2_lock and L2_RECIPE_EPS or L2_STAGE1_EPS,
                }
                apply_law5a(solution, get_normalized, options)
                apply_l2 = true
            elseif norm == "linf" then
                solution.forced_imports = nil
                solution.reclassify_pending = nil
                -- A fresh "ready" drops the in-flight L-infinity state; the
                -- stage's OWN restart (lf_restart) keeps it so the rebuild stays
                -- on the same stage.
                if not solution.lf_restart then solution.linf = nil end
                solution.lf_restart = nil
                solution.l2_compress = nil
                solution.lc_restart = nil
                solution.l2_lock = nil
                solution.ll_restart = nil
                solution.placement = nil
                solution.pm_restart = nil
                options = {
                    reachability_gating = false,
                    deficit_seeding = false,
                    catalyst_closure = false,
                    surplus_sink_gating = false,
                }
                linf_stage = solution.linf and solution.linf.phase or nil
                -- Thread the settled target budget (M.linf_step's t_limit) into
                -- both min-max stages, so meeting the targets stays tier-1 above
                -- the peak / capped objectives. Load-bearing on the capped stage:
                -- it re-costs the violations back to the L1 elastic_cost, so
                -- without the budget row it re-enters the baseline's collapse
                -- economics (target_cost / elastic_cost = 1024) and abandons the
                -- very target the rescue just restored. Matches the corpus-
                -- validated probe (tests/research/probe_linf_ship.lua) and the
                -- lp_solver_norms fixtures, which both carry target_budget on
                -- the minmax AND capped builds.
                if solution.linf and solution.linf.t_limit then
                    options.target_budget = solution.linf.t_limit
                end
                apply_law5a(solution, get_normalized, options)
            elseif norm == "batch" or norm == "smart" then
                solution.forced_imports = nil
                solution.reclassify_pending = nil
                solution.linf = nil
                solution.lf_restart = nil
                solution.l2_compress = nil
                solution.lc_restart = nil
                solution.l2_lock = nil
                solution.ll_restart = nil
                -- A fresh "ready" (edit / norm switch) drops the in-flight
                -- placement; the step's OWN restart (pm_restart) keeps it so
                -- the rebuild stays on the same phase. pm_restart also rides
                -- the target-rescue preserve list above (the linf livelock
                -- class): every placement build must keep the rescued budget.
                if not solution.pm_restart then solution.placement = nil end
                solution.pm_restart = nil
                -- Sparse placement: the same un-gated baseline as "l2". The
                -- FIRST build (no placement state yet) is the all-elastic L2
                -- base -- the guard's physical reference. Later builds carry
                -- the placement exclusions: the Phase-I feasibility LP
                -- ("batch" only; shaped below) or the restricted L2.
                options = {
                    reachability_gating = false,
                    deficit_seeding = false,
                    catalyst_closure = false,
                    surplus_sink_gating = false,
                    recipe_epsilon = L2_RECIPE_EPS,
                }
                local pm = solution.placement
                if pm and (pm.phase == "phase1" or pm.phase == "prune"
                        or pm.phase == "restricted") then
                    if pm.phase == "prune" then
                        -- Irreducibility probe: the placement minus the probed
                        -- group -- still feasible means the opening was
                        -- redundant and gets dropped.
                        local trial = {}
                        for base in pairs(pm.placed) do trial[base] = true end
                        local probed = pm.prune_list[pm.prune_index]
                        if probed then trial[probed] = nil end
                        options.hatch_exclude, options.sink_exclude =
                            placement.excludes(pm.groups, trial)
                    else
                        options.hatch_exclude, options.sink_exclude =
                            placement.excludes(pm.groups, pm.placed)
                    end
                    -- Thread the settled target budget (the linf t_limit move)
                    -- into every placement build: the Phase-I must measure the
                    -- material imbalance GIVEN the targets stay met (or the
                    -- collapse economics relax them and the support names
                    -- nothing), and the restricted L2 must not trade a target
                    -- away when the sparse placement makes it expensive. The
                    -- generic rescue threading below overwrites this with the
                    -- rescue's own budget when one settled -- the same value
                    -- pm.t_limit was seeded from.
                    if pm.t_limit then
                        options.target_budget = pm.t_limit
                    end
                end
                if pm and (pm.phase == "phase1" or pm.phase == "prune") then
                    phase1_shape = true
                else
                    apply_l2 = true
                end
            elseif norm == "essential" then
                solution.forced_imports = nil
                solution.reclassify_pending = nil
                solution.linf = nil
                solution.lf_restart = nil
                solution.l2_compress = nil
                solution.lc_restart = nil
                solution.l2_lock = nil
                solution.ll_restart = nil
                solution.placement = nil
                solution.pm_restart = nil
                -- Essential set: the PLAIN build (no gate, no cycle-entry
                -- seeding -- the exact classification replaces them all),
                -- shaped below by the classification held on the solution
                -- (essential_shape), once essential_gate has checked that it
                -- still describes this line set.
                options = essential_plain_options()
                essential_build = true
            else
                -- "legacy": the original gated solver -- the hard reachability
                -- gate plus deficit / catalyst cycle-entry seeding and the
                -- two-pass diagnose. surplus_sink_gating stays OFF: it breaks IPM
                -- convergence on the Fulgora recycling problems (and legacy is the
                -- default norm), matching the create_problem doc that ships it off.
                -- A fresh "ready" drops forced imports left from a previous
                -- reclassify pass; the two-pass restart sets reclassify_pending.
                if not solution.reclassify_pending then
                    solution.forced_imports = nil
                end
                solution.reclassify_pending = nil
                solution.linf = nil
                solution.lf_restart = nil
                solution.l2_compress = nil
                solution.lc_restart = nil
                solution.l2_lock = nil
                solution.ll_restart = nil
                solution.placement = nil
                solution.pm_restart = nil
                options = {
                    reachability_gating = true,
                    deficit_seeding = true,
                    catalyst_closure = true,
                    surplus_sink_gating = false,
                }
            end
        end

        -- Target-rescue build shaping (config-independent; see
        -- M.target_rescue_step): stage 1 measures T_min with a target-only
        -- objective; once the budget is locked, EVERY later rebuild (observe /
        -- verify / two-pass restarts included) carries the budget row so no
        -- re-solve can fall back into the target collapse. Skipped for a
        -- cascade build: the rescue settles BEFORE the cascade begins, and the
        -- cascade's own builds carry the target budget through build_options.
        if not cc_build then
            local rescue = solution.target_rescue
            if rescue and rescue.phase == "stage1" then
                options = options or {}
                options.target_only_objective = true
            elseif rescue and rescue.budget then
                options = options or {}
                options.target_budget = rescue.budget
            end
        end

        if essential_build then
            ---@cast options table
            -- Classify (or re-check) before anything is solved. A pending
            -- classification takes the "calculating" state; the plain build
            -- stands in as the problem until the rebuild that follows the job.
            local plain = create_problem.create_problem(
                solution.name, solution.constraints, get_normalized(), nil, essential_plain_options())
            if essential_gate(solution, plain) then
                solution.problem = plain
                solution.inactive_recipe_variables = plain.inactive_recipe_variables
                return
            end
            essential_shape(solution, options, essential_continues)
        end

        if solution.surplus_allowed then
            options = options or {}
            apply_surplus_allowed(solution, options)
        end
        -- After the norm's own shaping: the marker overrules the hatches it shut.
        if solution.purchase_allowed and M.honors_surplus_allowed(solution) then
            options = options or {}
            apply_purchase_allowed(solution, options)
        end

        solution.problem = create_problem.create_problem(
            solution.name,
            solution.constraints,
            get_normalized(),
            solution.forced_imports,
            options
        )
        if essential_build then
            -- The price ladder of this norm spans 2^-10 .. 2^26: see
            -- Problem.pinned_gap.
            solution.problem.pinned_gap = true
        end

        -- A cascade stage build shapes the problem after construction: cost
        -- overrides (stage objective / fix-test prices) plus the budget-lock
        -- and synthetic-demand rows. See solver/cascade.lua M.shape_problem.
        if cc_build then
            cascade.shape_problem(solution.problem, cc_build)
        elseif apply_l2 and not options.target_only_objective then
            -- L2 ("balanced"): violation elastics -> quadratic + a small linear
            -- floor (the elastic-net admixture that lets purify reach 0), ports free.
            -- NOT applied to the target-rescue stage-1 build: target_only_objective
            -- re-costs every non-target column to a measurement epsilon, and
            -- re-quadding the violations on top of it made stage 1 pay the full
            -- violation bill -- so on a collapse problem (surplus >> the
            -- target's linear worth) stage 1 collapsed too, measured "no
            -- headroom", and the rescue silently restored the collapsed
            -- baseline. Stage 1 must stay the pure target-only LP the other
            -- norms measure with (caught by lp_l2_state_machine's rescue case).
            create_problem.shape_l2(solution.problem, VIOLATION_QUAD, VIOLATION_FLOOR)
            -- Stage 2 (and every later l2 rebuild, the compress re-solve
            -- included): cap each violation group at its measured stage-1
            -- optimum. The fallback build carries no caps (l2_lock.caps nil).
            local ll = solution.l2_lock
            if ll and ll.caps then
                create_problem.apply_violation_locks(solution.problem, ll.caps)
            end
        elseif linf_stage == "minmax" then
            -- L-infinity stage 1: re-cost to min-max (add the peak primal + cap
            -- rows). See create_problem.shape_minmax / M.linf_step.
            create_problem.shape_minmax(solution.problem, "minmax", nil)
        elseif linf_stage == "capped" then
            -- L-infinity stage 2: cap the peak at the locked t_budget and keep
            -- the build's normal L1 costs.
            create_problem.shape_minmax(solution.problem, "capped", solution.linf.t_budget)
        elseif phase1_shape then
            -- Sparse-placement Phase-I ("batch"): every cost to 0, a ±
            -- artificial pair on every row. The art keys are held on the
            -- placement state so the step can read the support back.
            solution.placement.arts = placement.shape_phase1(solution.problem)
        end
        -- Sparse-placement recipe floors, on BOTH placement builds (after
        -- shape_phase1, so the floor rows carry no artificials): without
        -- them the sparse system "balances" every subgraph the target does
        -- not need by shutting it down (a row with no escape balances at
        -- 0 = 0), the Phase-I support names nothing there, and the user's
        -- factory dies outside the target chain.
        do
            local pm = solution.placement
            if (norm == "batch" or norm == "smart") and pm and pm.rates
                and (pm.phase == "phase1" or pm.phase == "prune"
                    or pm.phase == "restricted") then
                placement.apply_rate_floors(solution.problem, pm.rates, PLACEMENT_RATE_FLOOR)
            end
        end
        -- Mirror the inactive-recipe set onto the solution so save / UI lookups
        -- (which see solution, not problem) can gray out isolated lines without
        -- reaching through solution.problem (which is nil after migrations).
        solution.inactive_recipe_variables = solution.problem.inactive_recipe_variables

        -- Fold proportional doubletons out once per "ready" rebuild. The reduced
        -- problem (and its reconstruction map) ride on solution.problem so they
        -- persist across the per-tick "calculating" IPM steps; the IPM never
        -- re-reduces. Stored as plain tables -- the reduced Problem gets its
        -- metatable re-attached on load alongside solution.problem (see
        -- manage/save.lua resetup_force_data_metatable).
        -- Cascade stage builds are folded too. The fold runs AFTER shape_problem,
        -- so it conserves the OVERRIDDEN stage cost (escape-singleton cost folds
        -- onto the kept recipe; surplus_sink and the lock-row escapes are
        -- multi-row and never folded), and the unfold below reconstructs the
        -- priced-escape values the cascade reads back. Measured (FS_SUBST in
        -- tests/research/probe_cascade_ship.lua): 3.5x wall-clock on the pyanodon
        -- slice with bit-identical reference grading; the SA30 buckets stayed
        -- inside the off-vs-off degenerate-face noise band (two un-folded runs
        -- already varied tie 349<->343). The earlier worry that folding would
        -- corrupt the stage objective was wrong -- reduce reads the live
        -- (overridden) cost, not the original.
        -- Classification fix-test builds (cascade.is_cold) are NOT folded: their
        -- verdict reads which priced escape still flows -- a degenerate-vertex read
        -- -- and the fold shifts that vertex onto a different reduced structure than
        -- the full, canonicalized problem the headless drivers validate the verdict
        -- on. Folding here reintroduced the engine-only producibility misclassification
        -- (Asteroid up-cycling: a non-producible import read as producible -> wrong
        -- Vp lock -> polish pinned at M=258 vs the reachable 221) because the reduced
        -- problem is solved with its own build-order column layout, bypassing
        -- ensure_canonical on the full problem. The heavy stage / final / polish
        -- builds still fold (the 3.5x speedup is theirs; their objective is the
        -- machine count, not a vertex-read verdict).
        -- The L-infinity shaped builds are not folded: shape_minmax adds the
        -- peak primal and one cap row per violation after construction, so the
        -- violation columns are multi-row and the simple doubleton fold would
        -- not match the post-shape structure cleanly. linf is opt-in and only
        -- two solves, so skipping the fold costs little.
        -- The L2 / L-infinity shaped builds are not folded: shape_l2 puts a
        -- quadratic on the (singleton) violation escapes and shape_minmax adds
        -- cap rows, so the doubleton fold (which folds singleton escapes onto a
        -- recipe) would drop the quad / not match the post-shape structure.
        -- The Phase-I build is not folded either: the artificial columns sit
        -- on every row, so no escape is a singleton the doubleton fold could
        -- take, and the build is a cheap one-shot LP anyway.
        local fold = substitution_enabled
            and not (cc_build and cascade.is_cold(cc_build))
            and linf_stage == nil
            and not apply_l2
            and not phase1_shape
        if fold then
            local reduced, reconstruction = substitution.reduce(solution.problem)
            reduced.pinned_gap = solution.problem.pinned_gap
            solution.problem.reduced = reduced
            solution.problem.reconstruction = reconstruction
        else
            solution.problem.reduced = nil
            solution.problem.reconstruction = nil
        end
        -- raw_variables intentionally preserved across re-prepares: constraint
        -- and line edits change b (and sometimes the variable set), but recipe
        -- x values from the previous converged solve are near the new optimum
        -- and let the IPM warm-start instead of restarting from the default.
        -- make_primal_variables falls back to the default for keys missing from
        -- prev_x, so added/removed lines are handled automatically.
    end

    local problem = assert(solution.problem)

    -- Solve the reduced problem when one was built; otherwise the full problem.
    -- solution.raw_variables is kept in FULL variable-key space: the reduced
    -- problem's keys are a subset of the full keys, so make_*_variables warm-
    -- starts straight from it (the eliminated keys are simply ignored), and
    -- unfold() turns the reduced result back into full space (filling each
    -- eliminated x via x_elim = k * x_rep) so filter_result / diagnose / report
    -- below all see the complete variable set.
    local solve_problem = problem.reduced or problem
    -- The sparse-placement builds (Phase-I / prune / restricted) get triple
    -- headroom: all-zero costs plus the concentration's huge-against-dust
    -- value spread leave them ill-conditioned, and several sat right at the
    -- default limit (converging or not run to run). The limit only bounds
    -- the worst case -- a converging solve still stops at convergence.
    local limit = iterate_limit
    do
        local pm = solution.placement
        if pm and pm.phase ~= nil and pm.phase ~= "done" then
            limit = iterate_limit * 3
        end
    end
    local state, iteration, raw = linear_programming.solve(
        solve_problem,
        solution.solver_state,
        solution.solver_iteration,
        solution.raw_variables,
        acc.tolerance,
        limit
    )
    solution.solver_state = state
    solution.solver_iteration = iteration
    if problem.reconstruction then
        solution.raw_variables = substitution.unfold(raw, problem.reconstruction)
    else
        solution.raw_variables = raw
    end

    solution.quantity_of_machines_required = problem:filter_result(solution.raw_variables)

    -- The lexicographic target rescue sits between the baseline and either
    -- downstream loop: while it has a solve in flight (stage 1 / budget
    -- re-solve / restore) the loops below wait for the rescued baseline.
    if solution.solver_state == "finished" and M.target_rescue_step(solution) then
        return
    end
    -- A rescue stage that did not converge is solved once more from a cold
    -- start before anything downstream gets to see the failure.
    if M.target_rescue_retry(solution) then
        return
    end

    local norm = solution.solver_norm or "legacy"
    if norm == "cascade" then
        -- The retained (UI-hidden) cascade staged rescue. Each stage is a full
        -- incremental solve; advancing it sets solver_state="ready" + cc_restart
        -- so the rebuild above stays on the same cascade build. Driven on ANY
        -- terminal state, not just "finished": a stage CAN diverge (the
        -- deletion-final / staged-relay fallbacks exist for exactly that), so
        -- cascade_step must run to advance the fallback chain rather than stall.
        local st = solution.solver_state
        if st ~= "ready" and st ~= "calculating" then
            M.cascade_step(solution, get_normalized())
        end
    elseif norm == "linf" then
        -- L-infinity two-stage min-max. Each stage is a full incremental solve;
        -- advancing it sets solver_state="ready" + lf_restart so the rebuild
        -- above stays on the same stage. See M.linf_step.
        if solution.solver_state == "finished" then
            M.linf_step(solution)
        end
    elseif norm == "l2" or norm == "l2_baseline" then
        -- L2 pipeline: the two-stage violation lock settles first (measurement
        -- solve -> group-capped ship re-solve; see M.l2_lock_step), then -- on
        -- the "l2" norm only -- the mode compression folds sibling channels
        -- and re-solves under the same caps. Both are driven on ANY terminal
        -- state, not just "finished": a non-finished stage must advance to its
        -- fallback / baseline restore rather than stall.
        local st = solution.solver_state
        if st ~= "ready" and st ~= "calculating" then
            if M.l2_lock_step(solution) then
                return
            end
            if norm == "l2" then
                M.l2_compress_step(solution)
            end
        end
    elseif norm == "batch" or norm == "smart" then
        -- Sparse elastic placement (base -> [Phase-I loop + prune] ->
        -- restricted + guard). Driven on ANY terminal state: a non-finished
        -- stage must advance to its widening / restore fallback rather than
        -- stall.
        local st = solution.solver_state
        if st ~= "ready" and st ~= "calculating" then
            M.placement_step(solution, norm, get_normalized())
        end
    elseif norm == "legacy" then
        -- Legacy two-pass diagnose-then-reclassify. When the FIRST pass
        -- converges, re-seed every avoidable export-feasible cheat as a forced
        -- import and restart once, warm-started. forced_imports is nil through
        -- pass 1 so this fires exactly once per solve cycle.
        if solution.solver_state == "finished"
            and solution.forced_imports == nil
            and solution.raw_variables
            and solution.problem then
            local avoidable = create_problem.diagnose_avoidable_cheats(
                solution.raw_variables.x, solution.problem.primals, get_normalized())
            if next(avoidable) ~= nil then
                solution.forced_imports = avoidable
                solution.reclassify_pending = true
                solution.solver_state = "ready"
                solution.solver_iteration = nil
                -- raw_variables kept as the pass-2 warm start.
            end
        end
    elseif norm == "essential" then
        -- Essential set: the settled baseline may still miss a target for want
        -- of a derived import, or meet one on paper only (M.essential_plan_step).
        -- Driven on ANY terminal state: a variant that does not converge must
        -- fall back rather than stand.
        local st = solution.solver_state
        if st ~= "ready" and st ~= "calculating" then
            M.essential_plan_step(solution, get_normalized())
        end
    end
    -- "l1": the baseline (plus the target rescue above) is the answer; no
    -- downstream loop.
end

---Advance the essential-set classification in flight by one tick's worth of
---work (solver_norm == "essential"; see essential_gate). The job is plain data
---on the solution, so it survives save/load and reaches a joining client
---mid-flight, and its work is counted in operations, so every client stops at
---the same place. When it finishes, the result is kept on the solution as the
---two cost-override tables (plus the per-side lists, for diagnostics and a
---future UI) under the structure it was computed for, and "ready" is re-armed
---as a FRESH solve -- a classification only ever runs in front of a baseline,
---so there is no pipeline state to preserve and no restart flag.
---@param solution Solution
function M.essential_step(solution)
    local es = assert(solution.essential)
    local job = assert(es.job)
    if not essential_set.advance(job, essential_tuning.work_per_tick) then
        return
    end
    es.job = nil
    es.sides = job.sides
    es.work = job.work
    es.shortage, es.surplus, es.derived = essential_overrides(job)
    solution.solver_state = "ready"
    solution.solver_iteration = nil
end

---One finished solve of the essential norm as the paper-target variants are
---compared by: how far it is from its targets, and what the rest of its plan
---costs at the build's own prices (the targets' relaxation left out -- its
---budget margin alone would outweigh a small plan). Summed in key order, so
---the two numbers do not depend on the order a table happens to be walked in.
---@param problem Problem
---@param x table<string, number>
---@return EssentialVariantResult
local function essential_result(problem, x)
    local primals = problem.primals
    local keys = {}
    for key in pairs(primals) do keys[#keys + 1] = key end
    table.sort(keys)
    local miss, cost = 0, 0
    for _, key in ipairs(keys) do
        local primal = primals[key]
        if primal.kind == "elastic" or primal.kind == "headroom" then
            miss = miss + math.abs(x[key] or 0)
        else
            cost = cost + primal.cost * (x[key] or 0)
        end
    end
    return { miss = miss, cost = cost }
end

---True when variant `a` is the better plan: it meets the targets better, or as
---well (within the rescue's budget margin) on a clearly cheaper plan.
---@param a EssentialVariantResult
---@param b EssentialVariantResult
---@return boolean
local function essential_better(a, b)
    local margin = 2 * (target_budget_abs + target_budget_rel * math.max(a.miss, b.miss))
    if a.miss < b.miss - margin then return true end
    if b.miss < a.miss - margin then return false end
    return a.cost < b.cost - essential_variant_margin * math.abs(b.cost)
end

---What a finished solve of the essential norm runs, brings in, lets out and
---misses, by the build's own variables (machines; slot units), plus what it
---lets out at the positions the classification prices cheap. What the player
---allows to be bought is a raw input here (its own |initial_source|), not an
---import. Summed in key order, so the numbers do not depend on the order a table
---happens to be walked in.
---@param problem Problem
---@param x table<string, number>
---@param unavoidable table<string, number> EssentialState.surplus: the materials whose dump the classification prices cheap.
---@return EssentialPlanTotals
local function essential_totals(problem, x, unavoidable)
    local primals = problem.primals
    local keys = {}
    for key in pairs(primals) do keys[#keys + 1] = key end
    table.sort(keys)
    local totals = { machines = 0, import = 0, surplus = 0, unavoidable = 0, miss = 0 }
    for _, key in ipairs(keys) do
        local primal, value = primals[key], x[key] or 0
        local kind = primal.kind
        if kind == "recipe" then
            totals.machines = totals.machines + value
        elseif kind == "shortage_source" then
            totals.import = totals.import + value
        elseif kind == "surplus_sink" and primal.material then
            totals.surplus = totals.surplus + value
            if unavoidable[primal.material] then
                totals.unavoidable = totals.unavoidable + value
            end
        elseif kind == "elastic" or kind == "headroom" then
            totals.miss = totals.miss + math.abs(value)
        end
    end
    return totals
end

---True when the flat-price plan `b` is to stand instead of the plan `a` of the
---price table: clearly smaller, and no worse in what it leaves over, brings in
---or misses (essential_flat).
---@param a EssentialPlanTotals
---@param b EssentialPlanTotals
---@return boolean
local function essential_flat_better(a, b)
    local function no_more(x, y)
        return x <= y * (1 + essential_flat.slack) + essential_flat.abs
    end
    return b.machines < a.machines * (1 - essential_flat.machines)
        and no_more(b.surplus, a.surplus)
        and no_more(b.import, a.import)
        and no_more(b.miss, a.miss)
end

---The solve cycle up to the plan of the price table: the reopened hatches and
---the paper-target variants (see M.essential_plan_step).
---@param solution Solution
---@param lines NormalizedProductionLine[]
---@param restart fun() Arm the next solve of the cycle.
---@return boolean restarted
local function essential_settle_step(solution, lines, restart)
    local es, problem = assert(solution.essential), assert(solution.problem)
    local paper = es.paper
    if paper and paper.phase == "done" then return false end
    local x = solution.solver_state == "finished" and solution.raw_variables and solution.raw_variables.x or nil

    if not paper then
        -- The baseline (target-rescued) just terminated. One that did not
        -- converge is nothing to build on: it stands as it is.
        if not x then return false end
        if not es.open and next(es.derived) ~= nil
            and observe_price.target_relax(problem.primals, x) > essential_missed then
            es.open = true
            restart()
            return true
        end
        local keys = create_problem.diagnose_paper_targets(
            x, problem.primals, solution.constraints, lines, essential_paper_rel, essential_paper_abs)
        if next(keys) == nil then return false end
        es.paper = { phase = "make", mode = "make", keys = keys }
        restart()
        return true
    elseif paper.phase == "make" then
        paper.make = x and essential_result(problem, x) or nil
        paper.phase, paper.mode = "use", "use"
        restart()
        return true
    elseif paper.phase == "use" then
        paper.use = x and essential_result(problem, x) or nil
        local make, use = paper.make, paper.use
        if use and not (make and essential_better(make, use)) then
            paper.phase = "done"
            return false
        end
        -- "make" won, or neither variant converged (mode nil: the plain plan).
        paper.phase, paper.mode = "settle", make and "make" or nil
        restart()
        return true
    end
    -- "settle" just terminated: whatever state it reached stands.
    paper.phase = "done"
    return false
end

---Advance the essential norm's solve cycle one step after a terminal solve
---(solver_norm == "essential"). The target rescue settles first (targets are
---tier-1); then two things can still be wrong with the settled baseline, and
---each is answered by another baseline in a different configuration -- a whole
---new solve with its own rescue, cold-started (the previous optimum leans on
---the very escape the next build goes without):
---
---  A target is still missed. The closed build has no hatch on a derived
---    import; if that is why, nothing else can tell. So the solve is repeated
---    ONCE with those hatches back in at their price (EssentialState.open).
---    This is also the second chance of a target the rescue's stage 1 could
---    not reach for the size of the plan it needs.
---
---  A target is met on paper only (create_problem.diagnose_paper_targets): its
---    material is brought in and let out again, and nothing makes or uses it.
---    A target the user sets is one they want the factory to make or to use,
---    so the two honest readings are solved -- "make" (no import of the
---    target material: the recipes make the amount) and "use" (no dump of it:
---    whatever is brought in is used up) -- and the better one stands: closer
---    to the targets first, then the cheaper plan. "import AND dump" is the
---    only thing the two leave out, so the better of them is the best plan
---    without it. "use" is solved last because it usually wins and then
---    stands as solved; when "make" wins it is solved once more ("settle").
---    A variant that does not converge loses; when neither does, the plain
---    plan is restored.
---
---The plan those settle on is the plan of the price table. One more solve
---asks whether the cheap unavoidable dump made it larger for nothing
---(EssentialState.flat; the measurement is in the comment on the prices):
---
---  The finished plan lets something out at an unavoidable position. Only
---    there can the cheap price have bought anything, so only then is the
---    same configuration (hatches and paper variant as settled) solved once
---    more with every dump at the waste tier. That plan stands when it runs
---    clearly fewer machines and lets out, brings in and misses no more
---    (essential_flat_better). Otherwise the plan held aside is restored
---    verbatim, with no third solve -- and so is it when the flat-price solve
---    does not converge.
---
---Mutates solution.essential and, when another solve is needed, re-arms
---solver_state = "ready" with es_restart set, so the rebuild keeps the cycle
---(and, as es_restart is not on the rescue's preserve list, drops the settled
---rescue for a fresh one).
---@param solution Solution
---@param lines NormalizedProductionLine[]
---@return boolean restarted
function M.essential_plan_step(solution, lines)
    local es, problem = solution.essential, solution.problem
    if not es or es.job or not problem then return false end

    local function restart()
        solution.es_restart = true
        solution.solver_state = "ready"
        solution.solver_iteration = nil
        solution.raw_variables = nil
    end

    local flat = es.flat
    if not flat then
        if essential_settle_step(solution, lines, restart) then return true end
        -- The plan of the price table stands. Ask for the second opinion only
        -- where it finished and lets something out at an unavoidable position.
        local x = solution.solver_state == "finished" and solution.raw_variables and solution.raw_variables.x or nil
        local totals = x and essential_totals(problem, x, es.surplus or {}) or nil
        if not totals or totals.unavoidable <= essential_flat.abs then
            es.flat = { phase = "done" }
            return false
        end
        es.flat = { phase = "solve", mode = "flat", base = totals }
        -- Hold the finished plan so that it is restored without solving again
        -- (the L2CompressState.saved pattern). The rescue state goes with it:
        -- the flat-price solve gets one of its own. Kept beside the essential
        -- state, not in it: that state is plain data, a Problem is not.
        solution.essential_held = {
            problem = problem,
            raw_variables = solution.raw_variables,
            machines = solution.quantity_of_machines_required,
            target_rescue = solution.target_rescue,
        }
        restart()
        return true
    end
    if flat.phase == "done" then return false end

    -- "solve": the flat-price solve reached a terminal state.
    local x = solution.solver_state == "finished" and solution.raw_variables and solution.raw_variables.x or nil
    local saved = assert(solution.essential_held)
    local stands = false
    if x then
        local result = essential_totals(problem, x, es.surplus or {})
        flat.result = result
        -- A flat-price plan that meets a target on paper only is no plan to
        -- take (the settled configuration rules that out wherever a paper
        -- variant stands; this covers the plain plan).
        stands = essential_flat_better(assert(flat.base), result)
            and next(create_problem.diagnose_paper_targets(
                x, problem.primals, solution.constraints, lines, essential_paper_rel, essential_paper_abs)) == nil
    end
    if not stands then
        solution.problem = saved.problem
        solution.raw_variables = saved.raw_variables
        solution.quantity_of_machines_required = saved.machines
        solution.inactive_recipe_variables = saved.problem.inactive_recipe_variables
        solution.target_rescue = saved.target_rescue
        solution.solver_state = "finished"
        solution.solver_iteration = nil
        flat.mode = nil
    end
    solution.essential_held = nil
    flat.phase = "done"
    return false
end

---Advance the L2 two-stage violation lock one step after a terminal solve
---(solver_norm == "l2" / "l2_baseline"). The target rescue settles first
---(targets are tier-1); then:
---  measurement finished (no l2_lock state yet; the build ran at
---    L2_STAGE1_EPS) -> measure the per-group violation caps off its optimum
---    (create_problem.plan_violation_locks) and arm the "locked" re-solve at
---    ship costs; the caps ride every later l2 rebuild.
---  "locked" finished -> the answer stands ("done"); the caps stay on the
---    settled state so the mode-compression re-solve rebuilds under them.
---  measurement or "locked" NOT finished (diverged / iterate limit) -> arm
---    "fallback": a plain ship-cost re-solve with no caps -- exactly the
---    pre-two-stage single solve -- rather than standing on a failed stage or
---    on the measurement's non-ship epsilon. Convergence robustness only: no
---    corpus problem needed it (1678/1678 stages converged, see L2_STAGE1_EPS).
---  "fallback" terminal -> whatever it reached stands ("done").
---Mutates solution.l2_lock and, when another solve is needed, re-arms
---solver_state="ready" with ll_restart set so the rebuild keeps the lock state
---AND the settled target rescue (ll_restart sits in both preserve lists; see
---the linf livelock note on the rescue preserve condition).
---Returns true while a lock-stage solve is in flight, so the caller defers the
---mode compression to the locked answer.
---@param solution Solution
---@return boolean restarted
function M.l2_lock_step(solution)
    if not solution.problem then return false end
    local ll = solution.l2_lock
    if ll and ll.phase == "done" then return false end

    local function restart()
        solution.ll_restart = true
        solution.solver_state = "ready"
        solution.solver_iteration = nil
        -- solution.raw_variables stays as-is: the QP handoff discards the warm
        -- seed on its own (linear_programming.qp_warm_strategy = "cold").
    end

    if not ll then
        -- The measurement build just terminated.
        if solution.solver_state ~= "finished" or not solution.raw_variables then
            solution.l2_lock = { phase = "fallback" }
            restart()
            return true
        end
        solution.l2_lock = {
            phase = "locked",
            caps = create_problem.plan_violation_locks(
                solution.problem, solution.raw_variables.x, l2_lock_rel, l2_lock_abs),
        }
        restart()
        return true
    elseif ll.phase == "locked" then
        if solution.solver_state ~= "finished" then
            ll.phase = "fallback"
            ll.caps = nil
            restart()
            return true
        end
        ll.phase = "done"
        return false
    end
    -- "fallback" just terminated: whatever state it reached stands.
    ll.phase = "done"
    return false
end

---Advance the lexicographic target rescue one step after a finished solve.
---Phases: a baseline that finished with active target relaxation arms
---"stage1" (re-solve with create_problem's target_only_objective); stage 1
---finished locks the budget and arms "resolve" (re-solve at ship costs under
---it), or "restore" (plain re-solve) when stage 1 found no headroom -- the
---stage-1 answer itself must never stand, its costs are not the ship's.
---Mutates solution.target_rescue and, when another solve is needed, re-arms
---solver_state="ready" with tr_restart set so the rebuild keeps the state.
---Returns true while a rescue solve is in flight, so the caller defers the
---downstream loops (observe-price / two-pass) to the rescued baseline.
---@param solution Solution
---@return boolean restarted
function M.target_rescue_step(solution)
    if not solution.raw_variables or not solution.problem then return false end
    local rescue = solution.target_rescue
    if rescue and rescue.phase == "done" then return false end
    local primals = solution.problem.primals
    local x = solution.raw_variables.x

    local function restart()
        solution.tr_restart = true
        solution.solver_state = "ready"
        solution.solver_iteration = nil
    end

    if not rescue then
        -- The baseline just finished. No active target relaxation: park a
        -- "done" sentinel so later finishes in this solve cycle skip the check.
        local t0 = observe_price.target_relax(primals, x)
        if t0 <= target_rescue_trigger then
            solution.target_rescue = { phase = "done" }
            return false
        end
        solution.target_rescue = { phase = "stage1", t0 = t0 }
        restart()
        return true
    elseif rescue.phase == "stage1" then
        local t_min = observe_price.target_relax(primals, x)
        if t_min < rescue.t0 - target_rescue_trigger then
            rescue.budget = t_min * (1 + target_budget_rel) + target_budget_abs
            rescue.phase = "resolve"
        else
            -- No headroom: the target really is this far unreachable (e.g. the
            -- hard gate denied an escape the chain needs). Re-solve plain to
            -- restore the baseline answer.
            rescue.phase = "restore"
        end
        restart()
        return true
    end
    -- "resolve" / "restore" just finished: the rescued (or restored) baseline
    -- stands and the downstream loops may proceed on it this tick.
    rescue.phase = "done"
    return false
end

---Give a rescue stage that did not converge a second, cold-started solve.
---
---The rescue's stages are warm-started (target_rescue_step keeps
---solution.raw_variables), which saves iterations as long as it works. But
---each stage follows a build with ANOTHER objective -- stage 1 (targets only)
---the baseline at ship costs, "resolve" / "restore" (ship costs again) stage 1
----- so the seed is an optimum of the wrong problem: a boundary point off the
---new build's central path. Mostly the solver walks back from there. Where the
---baseline gave the target up and the plan that meets it is very large, it
---does not: on quality-module recycling chains (targets of one rare item per
---second, plans of 10^3 .. 10^8 machines) stage 1 ended "singular" or ran to
---the iteration limit from the warm seed and finished in about 25 iterations
---from a cold one (8 of 400 such explorer problems under the essential norm,
---2026-12-26; the same reason M.linf_step and M.essential_plan_step solve
---their stages cold).
---
---A solve that fails hands back no variables (linear_programming.solve), so
---re-arming the same phase IS the cold start. Once per phase: a stage that
---fails cold as well stands as it is, as before, and whatever the norm does
---about a failed solve happens then. A solve that finishes never gets here,
---so every plan that came out before comes out the same.
---@param solution Solution
---@return boolean restarted
function M.target_rescue_retry(solution)
    local state = solution.solver_state
    if state == "ready" or state == "calculating" or state == "finished" then return false end
    local rescue = solution.target_rescue
    if not rescue then return false end
    local phase = rescue.phase
    if phase == "done" then return false end
    if rescue.retried == phase then return false end
    -- sumneko-lua does not narrow a string-literal union on an early return,
    -- so `phase` still reads as including "done" here.
    ---@diagnostic disable-next-line: assign-type-mismatch
    rescue.retried = phase
    solution.tr_restart = true
    solution.solver_state = "ready"
    solution.solver_iteration = nil
    solution.raw_variables = nil
    return true
end

---Advance the L-infinity ("leveled") two-stage min-max one step after a finished
---solve (solver_norm == "linf"). The target rescue settles first (targets are
---tier-1); then:
---  baseline finished -> arm "minmax" (re-solve under create_problem.shape_minmax
---    "minmax", which minimizes the peak violation t). The settled target budget
---    (t_limit) threads into BOTH stage builds as create_problem's target_budget
---    row, so the min-max and capped solves keep the targets met.
---  "minmax" finished -> read the least peak t_min, lock t_budget = t_min + margin,
---    arm "capped" (re-solve minimizing total violation under t <= t_budget).
---  "capped" finished -> the leveled answer stands.
---Mutates solution.linf and, when another solve is needed, re-arms
---solver_state="ready" with lf_restart set so the rebuild keeps the stage (AND
---the settled target_rescue -- lf_restart sits in the rebuild's preserve list,
---which both threads the rescued budget and keeps target_rescue_step's "done"
---sentinel alive so it cannot re-arm stage 1 mid-linf).
---@param solution Solution
function M.linf_step(solution)
    if not solution.raw_variables or not solution.problem then return end
    local linf = solution.linf
    if linf and linf.phase == "done" then return end

    -- Each L-infinity stage is solved COLD -- the warm seed (the prior stage's
    -- solution.raw_variables) is dropped so the IPM restarts from the cold
    -- Mehrotra central path. Same rationale as the cascade (M.arm_cascade_build):
    -- the min-max and capped builds carry a DIFFERENT objective than the build
    -- they follow (the baseline's L1 cost, then the min-max peak cost), so the
    -- previous stage's optimum is a boundary point OFF this build's central path,
    -- and warm-starting an interior-point method from it walks the duality measure
    -- the wrong way. Measured on the explorer corpus: warm-starting the min-max
    -- stage diverged (mu climbing, a free import column running to ~4e11, hitting
    -- the iterate limit) on seed_121 / seed_131 tnetneg cycles -- and did so only
    -- under the pairs-order one headless VM happened to assemble the LP in, so it
    -- read as a flaky 2/1678 non-convergence. Cold-starting converges them in
    -- 23-25 iterations, identically across VMs, AND is faster than the warm solves
    -- that did limp through (32-34 iterations). The baseline + target-rescue
    -- stages are NOT cold-started here (they run before linf_step and keep their
    -- iteration-saving warm-start; they share the L1 objective across edits).
    local function restart()
        solution.lf_restart = true
        solution.solver_state = "ready"
        solution.solver_iteration = nil
        solution.raw_variables = nil
    end

    if not linf then
        -- The baseline (target-rescued) just finished. Arm the min-max stage,
        -- threading the settled target budget. When no rescue fired (or it
        -- restored with no headroom), lock the stages at the baseline's own
        -- achieved relaxation instead -- the cascade's `rescue_budget or
        -- M.budget(T)` move (solver/cascade.lua begin) -- so the capped stage's
        -- return to L1 costs can never shed the target below what the baseline
        -- held (target_cost / elastic_cost caps out at 1024 violation units
        -- per target unit, the same collapse economics the rescue exists for).
        local t_limit = solution.target_rescue and solution.target_rescue.budget
        if not t_limit then
            local t0 = observe_price.target_relax(solution.problem.primals, solution.raw_variables.x)
            t_limit = t0 * (1 + target_budget_rel) + target_budget_abs
        end
        solution.linf = { phase = "minmax", t_limit = t_limit }
        restart()
    elseif linf.phase == "minmax" then
        -- The peak primal's value is the least achievable peak violation; lock it
        -- (with the IPM relative-residual margin) and re-solve under the cap.
        local t_min = math.abs(solution.raw_variables.x[vk.linf_peak()] or 0)
        linf.t_budget = t_min * (1 + linf_budget_rel) + linf_budget_abs
        linf.phase = "capped"
        restart()
    else
        -- "capped" just finished: the leveled solution stands.
        linf.phase = "done"
    end
end

---Advance the L2 mode compression one step after a terminal solve
---(solver_norm == "l2"). The target rescue settles first; then:
---  baseline finished -> plan the fold (solver/mode_compress.lua: group the
---    active violation channels by base material AND kind, keep each group's
---    max-flow winner). Nothing to fold -> "done" at zero extra cost. Otherwise
---    hold the baseline answer aside and arm the "compress" re-solve, whose
---    rebuild omits the folded channels (hatch_exclude / sink_exclude).
---  "compress" finished -> the compressed answer stands.
---  "compress" NOT finished (diverged / unbounded / iterate limit) -> restore
---    the held baseline verbatim -- problem, raw variables, machine counts --
---    with no third solve. This is convergence robustness only, NOT a quality
---    gate: no corpus problem needed it (1676/1676 compress solves converged),
---    and no in-code verdict judges the compressed answer's quality (verify-
---    gate thresholds are unvalidated, so none ship).
---Mutates solution.l2_compress and, when the compress solve is needed, re-arms
---solver_state="ready" with lc_restart set so the rebuild keeps the compress
---state and the settled target rescue.
---@param solution Solution
function M.l2_compress_step(solution)
    if not solution.problem then return end
    local lc = solution.l2_compress
    if lc and lc.phase == "done" then return end

    if not lc then
        -- The baseline (target-rescued) just terminated. If it failed, leave
        -- the terminal state for the UI -- there is nothing to compress.
        if solution.solver_state ~= "finished" or not solution.raw_variables then
            solution.l2_compress = { phase = "done" }
            return
        end
        local plan = mode_compress.plan(solution.problem, solution.raw_variables.x)
        if not plan then
            solution.l2_compress = { phase = "done" }
            return
        end
        solution.l2_compress = {
            phase = "compress",
            hatch = plan.hatch,
            sink = plan.sink,
            -- Hold the finished baseline so a non-finished compress solve
            -- restores it without solving again. The problem rides storage as
            -- plain tables; manage/save.lua re-attaches its metatable on load.
            saved = {
                problem = solution.problem,
                raw_variables = solution.raw_variables,
                machines = solution.quantity_of_machines_required,
            },
        }
        solution.lc_restart = true
        solution.solver_state = "ready"
        solution.solver_iteration = nil
        -- solution.raw_variables stays as-is: the QP handoff discards the warm
        -- seed on its own (linear_programming.qp_warm_strategy = "cold").
        return
    end

    -- phase == "compress": the folded re-solve reached a terminal state.
    if solution.solver_state ~= "finished" and lc.saved then
        local saved = lc.saved
        solution.problem = saved.problem
        solution.raw_variables = saved.raw_variables
        solution.quantity_of_machines_required = saved.machines
        solution.inactive_recipe_variables = saved.problem.inactive_recipe_variables
        solution.solver_state = "finished"
        solution.solver_iteration = nil
    end
    lc.saved = nil
    lc.phase = "done"
end

-- ---------------------------------------------------------------------------
-- Static prune acceleration (solver/lpneed). The irreducibility prune asks,
-- per opening, "closing this escape -- still feasible?", and each such query
-- is a Phase-I solve driven through the pump. lpneed answers the same question
-- in linear/closed form for the large share of prune queries it can, so those
-- skip the LP; only "undecided" queries fall through to the Phase-I solve.
--
-- The static problem mirrors the shipped Phase-I feasibility build EXACTLY bar
-- the artificials: same excludes (via closed_cols), target budget, and recipe
-- rate floors (all hard). free_rows drops exactly the rows shape_phase1 would
-- put an UNmapped artificial on -- the rows the pipeline's mapped-art verdict
-- ignores. So a static "feasible" implies the LP would read mapped-art 0 (a
-- valid drop), and a static "infeasible" implies the LP is infeasible too
-- (dropping rows only relaxes; relaxed-infeasible => infeasible => keep).
-- Neither verdict can drop an escape the feasibility needs. The build is made
-- ONCE per sweep with every escape present; each candidate is a closed_cols
-- query over it. Verdict is iteration-order-invariant, so pm.placed stays MP-
-- deterministic (see solver/lpneed).
---@param solution Solution
---@param pm table the placement state (solution.placement)
---@param lines NormalizedProductionLine[]
---@return fun(trial: table<string, true>): string decide trial placement -> verdict
local function build_static_prune(solution, pm, lines)
    local problem = create_problem.create_problem(solution.name, solution.constraints, lines, nil, {
        reachability_gating = false,
        deficit_seeding = false,
        catalyst_closure = false,
        surplus_sink_gating = false,
        recipe_epsilon = L2_RECIPE_EPS,
        target_budget = pm.t_limit,
    })
    local mat2base = placement.invert_groups(pm.groups)
    -- free_rows BEFORE the floors are added, so the (hard) floor rows are never
    -- freed. A row is free iff it is neither a violation-group material row (the
    -- mapped rows the verdict counts) nor target machinery (elastic / headroom
    -- limit + budget rows, which shape_phase1 keeps hard).
    local target_rows = {}
    for key, p in pairs(problem.primals) do
        if p.kind == "elastic" or p.kind == "headroom" then
            for row in pairs(problem.subject_terms[key] or {}) do target_rows[row] = true end
        end
    end
    local free_rows = {}
    for row in pairs(problem.duals) do
        if not mat2base[row] and not target_rows[row] then free_rows[row] = true end
    end
    if pm.rates then
        placement.apply_rate_floors(problem, pm.rates, PLACEMENT_RATE_FLOOR)
    end
    local group_escapes = {}
    for key, p in pairs(problem.primals) do
        if (p.kind == "shortage_source" or p.kind == "surplus_sink") and p.material then
            local base = p.material_base or p.material
            local list = group_escapes[base]
            if not list then
                list = {}
                group_escapes[base] = list
            end
            list[#list + 1] = key
        end
    end
    return function(trial)
        local closed_cols = {}
        for base in pairs(pm.groups) do
            if not trial[base] then
                for _, key in ipairs(group_escapes[base] or {}) do closed_cols[key] = true end
            end
        end
        local ok, res = pcall(lpneed.decide, problem, { free_rows = free_rows, closed_cols = closed_cols })
        if not ok then return "undecided" end
        return res.verdict
    end
end

---Clear as many prune candidates as lpneed can decide from pm.prune_index, then
---either arm the Phase-I solve for the first undecided candidate or -- if the
---sweep is exhausted -- advance to the restricted re-solve. Always re-arms the
---pump (pm_restart), mirroring M.placement_step's restart().
---@param solution Solution
---@param pm table
---@param lines NormalizedProductionLine[]
local function advance_prune(solution, pm, lines)
    local decide = build_static_prune(solution, pm, lines)
    while pm.prune_list and pm.prune_list[pm.prune_index] do
        local b = pm.prune_list[pm.prune_index]
        local trial = {}
        for base in pairs(pm.placed) do trial[base] = true end
        trial[b] = nil
        local verdict = decide(trial)
        if verdict == "feasible" then
            pm.placed[b] = nil -- redundant opening: drop, as a feasible LP prune would
            pm.prune_index = pm.prune_index + 1
        elseif verdict == "infeasible" then
            pm.prune_index = pm.prune_index + 1 -- provably necessary: keep
        else
            break -- undecided: the Phase-I solve settles this one
        end
    end
    if not (pm.prune_list and pm.prune_list[pm.prune_index]) then
        pm.prune_list = nil
        pm.prune_index = nil
        pm.phase = "restricted"
    end
    solution.pm_restart = true
    solution.solver_state = "ready"
    solution.solver_iteration = nil
    solution.raw_variables = nil
end

---Advance the sparse elastic placement one step after a terminal solve
---(solver_norm == "batch" / "smart"; see solver/placement.lua for the shared
---machinery and the research provenance). The target rescue settles first
---(targets are tier-1); then:
---  base (all-elastic L2) finished -> index the violation groups, record the
---    physical totals (the guard reference) and hold the answer aside (the
---    restore fallback). "smart" derives its static placement here and arms
---    the restricted re-solve; "batch" arms the Phase-I loop.
---  "phase1" ("batch" only) finished -> read the artificial support; feasible
---    (sum ~ 0) arms the irreducibility prune, otherwise open the single
---    largest-artificial group and re-measure. A diverged Phase-I or an
---    empty support falls back to placing everything (= the plain L2).
---  "prune" ("batch" only) -> re-close each opening solo and drop the ones
---    the feasibility does not need; the surviving set is irreducible.
---  "restricted" finished -> "batch" STANDS unconditionally (the placement
---    is definition-exact -- every escape provably necessary -- so a
---    physical guard that re-adds escapes to tame the totals would
---    contradict it; the ratio is recorded on pm.ratio as information).
---    "smart" (a heuristic with no necessity proof) keeps the physical
---    guard: over PLACEMENT_GUARD it widens structurally (the SCC /
---    junction partners of the inflated carriers; every SCC member when
---    the solve did not even converge) and re-solves. A smart placement
---    that cannot be widened back to convergence -- or a batch restricted
---    solve that fails numerically -- restores the held base answer
---    verbatim (no extra solve).
---Every placement re-solve is COLD (the warm seed is dropped): the stages
---swap objectives (L2 <-> Phase-I <-> restricted L2), and warm-starting an
---IPM across an objective swap walks the duality measure the wrong way (the
---linf lesson; the QP handoff additionally cold-starts on its own).
---Mutates solution.placement and, when another solve is needed, re-arms
---solver_state="ready" with pm_restart set so the rebuild keeps the in-flight
---placement AND the settled target rescue (pm_restart sits in the rebuild's
---preserve list).
---@param solution Solution
---@param norm SolverNorm "batch" | "smart"
---@param lines NormalizedProductionLine[]
function M.placement_step(solution, norm, lines)
    if not solution.problem then return end
    local pm = solution.placement
    if pm and pm.phase == "done" then return end
    local finished = solution.solver_state == "finished" and solution.raw_variables ~= nil

    local function restart()
        solution.pm_restart = true
        solution.solver_state = "ready"
        solution.solver_iteration = nil
        solution.raw_variables = nil
    end

    if not pm then
        -- The base (all-elastic L2, target-rescued) just terminated. If it
        -- failed, leave the terminal state for the UI -- there is no
        -- reference to place against.
        if not finished then
            solution.placement = { phase = "done" }
            return
        end
        local groups = placement.violation_groups(solution.problem)
        if next(groups) == nil then
            -- No violation escapes at all (no intermediates): the base answer
            -- IS the sparse answer.
            solution.placement = { phase = "done" }
            return
        end
        local stats = placement.violation_stats(solution.problem, solution.raw_variables.x)
        -- The target budget every placement build carries (the linf t_limit
        -- move): the rescue's settled budget when one fired, else the base
        -- solve's own achieved relaxation plus the IPM margin -- so neither
        -- the Phase-I measurement nor a sparse re-solve can trade a target
        -- away past what the all-elastic base held.
        local t_limit = solution.target_rescue and solution.target_rescue.budget
        if not t_limit then
            local t0 = observe_price.target_relax(solution.problem.primals, solution.raw_variables.x)
            t_limit = t0 * (1 + target_budget_rel) + target_budget_abs
        end
        pm = {
            groups = groups,
            base_imp = stats.imp,
            base_dmp = stats.dmp,
            gp = stats.gp,
            t_limit = t_limit,
            rates = placement.recipe_rates(solution.problem, solution.raw_variables.x),
            placed = {},
            rounds = 0,
            p1iters = 0,
            -- Hold the finished base so an unrecoverable restricted solve
            -- restores it without solving again (the l2_compress pattern).
            saved = {
                problem = solution.problem,
                raw_variables = solution.raw_variables,
                machines = solution.quantity_of_machines_required,
            },
        }
        solution.placement = pm
        if norm == "smart" then
            pm.placed, pm.units, pm.junctions =
                placement.law_placement(solution.problem, lines, stats.gp)
            pm.phase = "restricted"
        else
            pm.phase = "phase1"
        end
        restart()
        return
    end

    if pm.phase == "phase1" then
        local art_tol, support_tol = placement_tolerances(pm)
        local widened_all = false
        if finished and pm.arts then
            -- Termination reads only the artificials that map onto a violation
            -- group: residual art on an unmapped row (a fluid window etc.) is
            -- imbalance no escape placement could absorb anyway, and holding
            -- the loop open on it would spin to the place-all fallback.
            local _, support =
                placement.phase1_support(pm.arts, solution.raw_variables.x, support_tol)
            local mat2base = placement.invert_groups(pm.groups)
            local mapped_total = 0
            for _, s in ipairs(support) do
                if mat2base[s.row] then mapped_total = mapped_total + s.art end
            end
            if mapped_total <= art_tol then
                -- Feasible. Prune before standing: the greedy openings are an
                -- upper bound (an early opening can be made redundant by a
                -- later one -- the research IIS irreducibility pass), and the
                -- placement must carry no escape the feasibility does not
                -- need.
                pm.arts = nil
                local list = {}
                for base in pairs(pm.placed) do list[#list + 1] = base end
                -- Prune the physically smallest openings first, so where a
                -- substitutable pair leaves a choice the larger carrier
                -- survives.
                table.sort(list, function(a, b)
                    local pa, pb = pm.gp[a] or 0, pm.gp[b] or 0
                    if pa ~= pb then return pa < pb end
                    return a < b
                end)
                pm.prune_list = list
                pm.prune_index = 1
                if #list > 0 then
                    -- Static-clear whatever lpneed can before arming any
                    -- Phase-I prune solve; only undecided candidates pay one.
                    pm.phase = "prune"
                    advance_prune(solution, pm, lines)
                else
                    pm.phase = "restricted"
                    restart()
                end
                return
            end
            -- Open ONLY the largest-artificial unopened group. Opening the
            -- whole support at once shipped first and over-opened badly: the
            -- Phase-I L1 objective is degenerate along serial chains (the
            -- imbalance can exit at any link), so the IPM's analytic-centre
            -- support names every link of the chain -- 10 opened vs 2 needed
            -- on the Nuc Sample report.
            local added = 0
            for _, s in ipairs(support) do
                local base = mat2base[s.row]
                if base and not pm.placed[base] then
                    pm.placed[base] = true
                    added = 1
                    break
                end
            end
            pm.p1iters = pm.p1iters + 1
            widened_all = added == 0 or pm.p1iters >= PLACEMENT_MAX_P1
        else
            -- The Phase-I LP itself diverged (feasible by construction, so
            -- this is IPM trouble; corpus: 1/1677).
            widened_all = true
        end
        if widened_all then
            -- No progress to be had: place everything, degenerating the
            -- restricted solve to the plain L2 the base already reached.
            for base in pairs(pm.groups) do pm.placed[base] = true end
            pm.arts = nil
            pm.phase = "restricted"
        end
        restart()
        return
    end

    if pm.phase == "prune" then
        -- An UNDECIDED candidate's Phase-I probe just terminated (lpneed could
        -- not settle it, so advance_prune armed the LP): the build had the
        -- probed group re-closed (the rest of the placement open). Still
        -- feasible -> the opening was redundant, drop it permanently;
        -- infeasible (or the probe did not converge -- conservative) -> keep.
        local b = pm.prune_list[pm.prune_index]
        if b and finished and pm.arts then
            local art_tol, support_tol = placement_tolerances(pm)
            local _, support =
                placement.phase1_support(pm.arts, solution.raw_variables.x, support_tol)
            local mat2base = placement.invert_groups(pm.groups)
            local mapped_total = 0
            for _, s in ipairs(support) do
                if mat2base[s.row] then mapped_total = mapped_total + s.art end
            end
            if mapped_total <= art_tol then
                pm.placed[b] = nil
            end
        end
        pm.arts = nil
        pm.prune_index = pm.prune_index + 1
        -- Static-clear the following candidates before arming the next probe.
        advance_prune(solution, pm, lines)
        return
    end

    -- phase == "restricted": the sparse re-solve reached a terminal state.
    if finished then
        local stats = placement.violation_stats(solution.problem, solution.raw_variables.x)
        local base_total = pm.base_imp + pm.base_dmp
        local ratio = base_total > 1e-9 and (stats.imp + stats.dmp) / base_total or 1
        -- Kept as information (a future UI hint): how far the sparse
        -- answer's physical import+dump total sits from the all-elastic base.
        pm.ratio = ratio
        if norm == "batch" then
            -- Definition-pure: every escape in the placement is provably
            -- necessary (the prune), so nothing may be added back -- a
            -- physical guard that re-opens feasibility-irrelevant escapes
            -- to tame the totals contradicts the definition (it re-added
            -- the very depleted-fuel-cell dump the prune had removed on
            -- the Nuc Sample report). The concentrated amounts ARE the
            -- answer; adjusting them is the user's call.
            pm.saved = nil
            pm.phase = "done"
            return
        end
        if ratio <= PLACEMENT_GUARD or pm.rounds >= PLACEMENT_MAX_ROUNDS then
            -- The sparse answer stands. Out-of-rounds over the guard stands
            -- too: it converged, and restoring the base would silently hide
            -- the placement the user asked to see.
            pm.saved = nil
            pm.phase = "done"
            return
        end
        -- "smart" only: the heuristic placement has no necessity proof, so
        -- the physical guard (and its widening) stays -- it is what repairs
        -- the heuristic's misses (the corpus failure dissection).
        local added = placement.widen_structural(
            pm.units, pm.junctions, pm.gp, stats.gp, pm.placed)
        if added == 0 then
            added = placement.widen_rank(pm.gp, pm.placed, PLACEMENT_ADDK)
        end
        if added == 0 then
            pm.saved = nil
            pm.phase = "done"
            return
        end
        pm.rounds = pm.rounds + 1
        restart()
        return
    end

    -- The restricted solve did NOT converge. For "batch" the placement is
    -- Phase-I-certified feasible, so this is IPM numerics, not semantics:
    -- restore the held base verbatim (below) rather than widen a placement
    -- the definition already fixed. For "smart" (whose placement can be
    -- statically infeasible -- 4/1474 on the corpus) widen and retry while
    -- rounds remain.
    if norm == "smart" and pm.rounds < PLACEMENT_MAX_ROUNDS then
        local added = placement.widen_all_units(pm.units, pm.placed)
        if added == 0 then
            added = placement.widen_rank(pm.gp, pm.placed, PLACEMENT_ADDK)
        end
        if added > 0 then
            pm.rounds = pm.rounds + 1
            restart()
            return
        end
    end
    -- Out of rounds (or nothing left to widen) without a converged restricted
    -- solve: restore the held base answer verbatim.
    local saved = pm.saved
    if saved then
        solution.problem = saved.problem
        solution.raw_variables = saved.raw_variables
        solution.quantity_of_machines_required = saved.machines
        solution.inactive_recipe_variables = saved.problem.inactive_recipe_variables
        solution.solver_state = "finished"
        solution.solver_iteration = nil
    end
    pm.saved = nil
    pm.phase = "done"
end

---Advance the cascade staged rescue one step after a terminal solve. On the
---first call (no in-flight state) it begins the cascade on the
---target-rescued baseline; later calls feed the just-solved cascade build into
---cascade.advance, which either wants another solve (re-arm "ready") or settles
---("done" -- the held answer stands) or asks to restore the adopted answer
---("restore" -- rebuild the adopted problem and re-filter WITHOUT solving,
---because the last stage's result was rejected). cascade.advance handles
---non-finished solves itself (its deletion-final / staged-relay fallbacks), so
---this is driven on any terminal state; only the baseline must have finished to
---begin at all.
---@param solution Solution
---@param lines NormalizedProductionLine[]
function M.cascade_step(solution, lines)
    local cc = solution.cascade
    if not cc then
        -- The baseline (target-rescued) just terminated. If it failed, leave
        -- the terminal state for the UI -- there is no answer to cascade on.
        if solution.solver_state ~= "finished" or not solution.raw_variables then
            return
        end
        local rescue_budget = solution.target_rescue and solution.target_rescue.budget
        cc = cascade.begin(solution.problem, solution.raw_variables, lines, rescue_budget)
        solution.cascade = cc
        -- begin always leaves a build wanted (the pipeline ends with the
        -- polish), but guard anyway.
        if cc.build then
            M.arm_cascade_build(solution, cc.build)
        end
        return
    end
    if cc.phase == "done" then return end

    cascade.advance(cc, solution.problem, solution.raw_variables, solution.solver_state)

    -- A compact settled sentinel: drops the heavy working set (the adopted
    -- PackedVariables snapshot, the entry / verdict tables) but keeps the
    -- per-tier rescue outcome flags so idle ticks skip re-entry and diagnostics
    -- (the smoke read-side, future UI) can see what the cascade did.
    local function settled()
        return { phase = "done", vp_rescued = cc.vp_rescued, vf_rescued = cc.vf_rescued,
            vc_rescued = cc.vc_rescued, polish = cc.polish, vp_deleted = cc.vp_deleted,
            relay = cc.relay, solves = cc.solves }
    end

    if cc.phase == "restore" then
        -- The last stage's result was rejected: rebuild the adopted problem
        -- and restore its answer without solving. filter_result reads only the
        -- is_result primals against raw.x, and recipe keys are build-invariant,
        -- so the rebuilt problem yields the adopted machine counts exactly.
        local build = cc.build
        solution.problem = create_problem.create_problem(
            solution.name, solution.constraints, lines, nil, cascade.build_options(build))
        cascade.shape_problem(solution.problem, build)
        solution.problem.reduced = nil
        solution.problem.reconstruction = nil
        solution.inactive_recipe_variables = solution.problem.inactive_recipe_variables
        solution.raw_variables = cc.adopted_raw
        solution.quantity_of_machines_required =
            solution.problem:filter_result(solution.raw_variables)
        solution.solver_state = "finished"
        solution.cascade = settled()
        return
    end

    if cc.build then
        M.arm_cascade_build(solution, cc.build)
    else
        -- phase == "done": the held solution IS the adopted answer (its
        -- filter_result already ran this tick). Fold to the sentinel so idle
        -- ticks do not re-enter.
        solution.cascade = settled()
    end
end

---Re-arm the per-tick pump for the next cascade build: flip solver_state back
---to "ready" with cc_restart so the rebuild keeps the in-flight cascade state.
---EVERY cascade stage is solved COLD -- the warm seed (solution.raw_variables)
---is dropped unconditionally so the IPM restarts from the cold Mehrotra central
---path the reference solves on. Two findings drove this (project_cascade_warmstart):
---  1. The classification builds (cascade.is_cold -- fix-test verdict /
---     support-probe universe growth) MUST be cold: warming reads a different
---     degenerate vertex and corrupts the verdict (the warm verdict drift), and
---     does so non-deterministically.
---  2. Warming the heavy stage / final / polish builds buys nothing: each
---     cascade build carries a DIFFERENT objective (a new stage cost / budget
---     row), so the previous stage's optimum is not near this build's optimum,
---     and the boundary warm seed mismatches the IPM's interior preference --
---     measured zero cascade-internal speedup. The only warm that pays off is
---     the baseline's cross-EDIT re-solve, which never routes through here
---     (raw_variables is preserved across re-prepares above, not by this fn).
---With no upside and a real drift risk, the compromise is to cold-start them all.
---solution.raw_variables is only the warm SEED here (the cascade's adopted answer
---lives in cc.adopted_raw), so dropping it is safe; unfold(nil) /
---filter_result(nil) both no-op until the cold solve fills it back in.
---@param solution Solution
---@param build CascadeBuild
function M.arm_cascade_build(solution, build)
    solution.cc_restart = true
    solution.solver_state = "ready"
    solution.solver_iteration = nil
    solution.raw_variables = nil -- cold-start every stage; see the note above
end

---Advance the observe-price fixed point one step after a baseline / observe /
---verify solve has finished. Mutates solution.observe_price (the in-flight plan)
---and, when another solve is needed, flips solver_state back to "ready" with
---op_restart set so the rebuild keeps the plan. When the plan converges (or there
---is nothing to price) it leaves solver_state == "finished" and the current
---solution stands. Spread across ticks exactly like the old two-pass restart.
---@param solution Solution
---@param lines NormalizedProductionLine[]
function M.observe_price_step(solution, lines)
    if not solution.raw_variables or not solution.problem then return end
    local primals = solution.problem.primals
    local x = solution.raw_variables.x
    local op = solution.observe_price

    local function restart()
        solution.op_restart = true
        solution.solver_state = "ready"
        solution.solver_iteration = nil
    end

    if not op then
        -- The baseline (soft-gate only) solve just finished. Two things split the
        -- avoidable cheats it left:
        --   * observe-price's plan -- self-sustaining IDLE cycles to fabricate;
        --   * the two-pass diagnose -- the remaining avoidable export-feasible
        --     cheats (running-on-imported-input cycles where import is correct,
        --     e.g. lp_two_pass_reclassify), cheap-imported via forced_imports.
        -- The diagnose is a structural import-seeder (it picks WHICH material to
        -- import), the same role deficit_seeding / catalyst_closure play, so it
        -- stays. Exclude observe-price's fabricate targets so the two don't fight.
        local plan = observe_price.collect_plan(primals, x, solution.raw_variables.s, lines)
        local imports = create_problem.diagnose_avoidable_cheats(x, primals, lines)
        if plan then
            for _, k in ipairs(plan.keys) do imports[k.material] = nil end
        end
        if not plan and next(imports) == nil then
            -- Nothing to fabricate or cheap-import: park a "done" sentinel so we
            -- don't re-diagnose on every idle tick.
            solution.observe_price = { phase = "done" }
            return
        end
        solution.observe_price = {
            phase = plan and "observe" or "finalize",
            plan = plan,
            imports = imports,
            group_index = 1,
            round = 0,
        }
        restart()
    elseif op.phase == "finalize" then
        -- No fabricate plan -- the single solve that applied the cheap-import set
        -- just finished and stands.
        op.phase = "done"
    elseif op.phase == "observe" then
        -- The observe solve for group_index just finished: price (or freeze) it,
        -- then observe the next group, or move on to verify.
        observe_price.apply_observe(op.plan, op.plan.groups[op.group_index], primals, x)
        op.group_index = op.group_index + 1
        if op.group_index <= #op.plan.groups then
            restart()
        else
            op.phase = "verify"
            op.round = 0
            restart()
        end
    elseif op.phase == "verify" then
        op.round = op.round + 1
        local live = observe_price.apply_verify(op.plan, x, op.round)
        if live and op.round < observe_price.MAX_ROUNDS then
            restart()
        else
            op.phase = "done"
        end
    end
    -- op.phase == "done": nothing to do; the finished solution stands.
end

---comment
---@param production_lines ProductionLine[]
---@param bonuses ResearchBonuses?
---@return NormalizedProductionLine[]
function M.to_normalized_production_lines(production_lines, bonuses)
    local normalized_production_lines = {}
    for _, line in ipairs(production_lines) do
        local normalized_line, effectivity = acc.normalize_production_line(line, bonuses)

        -- Quality decomposition is LP-only: it splits one per-quality product
        -- amount into the distribution that module quality bonus would
        -- actually emit. UI and totals consume the pre-decomposition amount.
        local decomposed = {}
        for _, product in ipairs(normalized_line.products) do
            local unlocked = bonuses and bonuses.unlocked_qualities or nil
            for _, value in ipairs(M.quality_decomposition(product, effectivity.quality, unlocked)) do
                table.insert(decomposed, value)
            end
        end
        normalized_line.products = decomposed

        table.insert(normalized_production_lines, normalized_line)
    end
    M.resolve_bare_fluids(normalized_production_lines)
    return normalized_production_lines
end

---Fill in implicit temperature info on every fluid NormalizedAmount in the
---given lines (see acc.resolve_bare_fluid_product / _ingredient for the exact
---semantics). Mutates in place because the LP variable names downstream are
---computed from these same NormalizedAmounts.
---@param normalized_production_lines NormalizedProductionLine[]
function M.resolve_bare_fluids(normalized_production_lines)
    local function resolve_ingredient(amount)
        if amount.type ~= "fluid" then return end
        amount.minimum_temperature, amount.maximum_temperature =
            acc.resolve_bare_fluid_ingredient(amount.name,
                amount.minimum_temperature,
                amount.maximum_temperature)
    end

    for _, line in ipairs(normalized_production_lines) do
        for _, product in ipairs(line.products) do
            if product.type == "fluid" then
                product.minimum_temperature, product.maximum_temperature =
                    acc.resolve_bare_fluid_product(product.name,
                        product.minimum_temperature,
                        product.maximum_temperature)
            end
        end
        for _, ingredient in ipairs(line.ingredients) do
            resolve_ingredient(ingredient)
        end
        if line.fuel_ingredient then
            resolve_ingredient(line.fuel_ingredient)
        end
        -- The spent fluid is an OUTPUT, so widen it like a product (a bare one
        -- resolves to the point [default, default]). It normally already carries the
        -- emitted point temperature from normalize, making this a no-op; the call
        -- keeps the residue symmetric with recipe products for the rare bare case.
        local spent = line.fuel_spent_fluid
        if spent and spent.type == "fluid" then
            spent.minimum_temperature, spent.maximum_temperature =
                acc.resolve_bare_fluid_product(spent.name,
                    spent.minimum_temperature, spent.maximum_temperature)
        end
    end
end

---comment
---@param normalized_amount NormalizedAmount
---@param effectivity_quality number
---@param unlocked_qualities table<string, boolean>?
---@return NormalizedAmount[]
function M.quality_decomposition(normalized_amount, effectivity_quality, unlocked_qualities)
    if effectivity_quality <= 0 then
        return { normalized_amount }
    end

    local source_quality_proto = prototypes.quality[normalized_amount.quality]
    local source_level = source_quality_proto and source_quality_proto.level or 0
    -- utility_constants.maximum_quality_jump caps how many tier steps above the
    -- input quality a single craft can produce. Vanilla default is 255 (i.e.
    -- effectively unlimited), but mods may set it lower to model engines that
    -- only allow a one-tier jump per craft. Reading it through
    -- prototypes.utility_constants picks up any modded override without
    -- assuming a fixed value here.
    local max_jump = prototypes.utility_constants.maximum_quality_jump or 255

    local current_quality = normalized_amount.quality
    local current_probability = 1
    local ret = {}

    repeat
        local next_quality
        local next_probability
        local quality_prototype = prototypes.quality[current_quality]
        local next_proto = quality_prototype.next
        -- Walk to the next tier if (a) it exists in the prototype tree,
        -- (b) it's unlocked by the player's research snapshot, and
        -- (c) it's still within maximum_quality_jump tiers of the source.
        -- unlocked_qualities=nil means "no force snapshot" and falls back to
        -- the prototype-level chain (legacy behavior).
        local next_unlocked = next_proto
            and (not unlocked_qualities or unlocked_qualities[next_proto.name])
        local within_jump = next_proto and (next_proto.level - source_level) <= max_jump
        if next_unlocked and within_jump then
            next_quality = next_proto.name
            if quality_prototype.name == normalized_amount.quality then
                next_probability = math.min(effectivity_quality * quality_prototype.next_probability, 1)
            else
                -- Factorio 2.1 adds chain_probability, the probability of a
                -- SECOND (and later) consecutive tier jump within one craft --
                -- a different, typically much smaller number than
                -- next_probability, which only governs the first jump. 2.0
                -- has no such field at all, and indexing a nonexistent field
                -- on a runtime prototype throws rather than returning nil, so
                -- the read is pcall-guarded; failure or an actual nil value
                -- both fall back to the pre-2.1 (next_probability) math. A
                -- successful read of 0 (legendary, no further jump) is a real
                -- value and must NOT be treated as "missing".
                local ok, chain_probability = pcall(function() return quality_prototype.chain_probability end)
                if ok and chain_probability ~= nil then
                    next_probability = current_probability * chain_probability
                else
                    next_probability = current_probability * quality_prototype.next_probability
                end
            end
        else
            next_quality = "unknown-quality"
            next_probability = 0
        end

        ---@type NormalizedAmount
        local add_value = {
            type = normalized_amount.type,
            name = normalized_amount.name,
            quality = current_quality,
            amount_per_second = (current_probability - next_probability) * normalized_amount.amount_per_second,
            minimum_temperature = normalized_amount.minimum_temperature,
            maximum_temperature = normalized_amount.maximum_temperature,
        }
        table.insert(ret, add_value)

        current_quality = next_quality
        current_probability = next_probability
    until 0 == current_probability

    return ret
end

return M
