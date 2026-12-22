-- Which intermediates may a plan legitimately import, and which may it dump?
-- The essential set, computed as a job that can be spread over many ticks.
--
-- Definitions (A = net production per unit rate; rows = intermediates, i.e. the
-- materials both produced and consumed by the line set; columns = recipes and
-- temperature bridges; raws and pure products are free and carry no row):
--
--   closure   cl(S) = S plus every intermediate that some x >= 0 net-produces
--             while no intermediate outside S goes negative (dumping is free).
--             cl({}) is "producible from raws alone".
--   potential p >= 0 with A^T p <= 0: a weighting of materials that every recipe
--             weakly destroys. Farkas: i is outside cl(S) iff some potential
--             vanishing on S has p_i > 0. Supports of potentials are union-closed.
--   atom      an inclusion-minimal non-empty support.
--   ESSENTIAL the union of the atoms = the union of all minimal sets of imports
--             that let the line set make everything else. A material outside it
--             is DERIVED: any import of it can be replaced by fabrication from
--             more-upstream imports, so removing every derived import escape
--             always leaves the problem feasible.
--
-- The dump side is the exact mirror (A -> -A): materials the set cannot absorb.
--
-- The classification depends only on the line set (which recipes exist and
-- their net coefficients), never on targets or amounts, so one result serves
-- every re-solve until a line changes: compare M.structure outputs with
-- M.same_structure and keep the finished job.
--
-- Deciding "is i essential" is NP-complete in general (the prime-attribute
-- problem of functional dependencies embeds; Lucchesi & Osborn 1978). Real line
-- sets are small: the search is exact, with a work budget. When the budget runs
-- out the rows not settled yet are reported as `unknown`: they may or may not be
-- essential, so their escapes have to stay.
--
-- Why a JOB: in multiplayer every client runs every handler, and a classification
-- can cost far more than one tick may spend. A job is a plain table (numbers,
-- strings, booleans, nested tables; no functions, no metatables, nothing that
-- relies on two fields being the same table), so it can live in `storage`,
-- survive save/load and reach a joining client mid-flight. M.advance moves it
-- by a bounded amount of WORK -- counted in arithmetic operations, never in
-- wall time -- so every client stops at the same place on the same tick.
--
-- How a question is answered ("which rows of this support stay non-producible
-- once everything outside it, and one dropped row, may be imported at will?"):
--   1. sign propagation, exact and linear: a recipe none of whose inputs is
--      still constrained makes its outputs producible; a row no live recipe
--      makes is blocked, and so is every recipe that needs it;
--   2. reachability: only rows downstream of what just changed can change, and
--      rows of an already known support cannot -- what is left are the
--      candidates;
--   3. a candidate's fate depends on its ancestors alone, so the candidates
--      plus their ancestors, cut into connected pieces, are each one small cone
--      LP. It is solved by a dense tableau simplex from the slack basis (the
--      cone has no interior, which an interior-point method handles badly) and
--      accepted only with both certificates: a primal witness for the
--      producible rows, a dual potential for the rest.
--
-- How the atoms are found: the maximal support splits into independent
-- components. In each, one question per row tells what that row generates on
-- its own; rows that generate each other form a class (a support holds a class
-- entirely or not at all), and the table seeds every later question. Then each
-- class is either covered by an atom found through it or refuted -- and what a
-- refuted row generates is derived with it, because the derived set is closed.
--
-- Provenance: tests/research/essential_set.lua is the recursive research
-- version this was ported from (validated there against an external LP solver
-- and exact rational arithmetic). The two agree on all 2038 chain-explorer
-- dumps of the research corpus, both sides; tests/cases/essential_set.lua pins
-- them against each other on random networks, and pins the job contract.
--
-- The module never parses variable-key strings (CLAUDE.md): it reads
-- Primal.kind / Primal.material and the subject terms.
local M = {}

local abs = math.abs
local concat = table.concat
local sort = table.sort

-- Smallest reduced cost that still counts as improving.
local COST_EPS = 1e-9
-- Feasibility tolerance of the certificate checks, on the equilibrated matrix.
local FEAS_TOL = 1e-6
-- { pivot threshold, Bland's rule from the first pivot }. A dense tableau can
-- lose accuracy on the widest-ranging line sets, so an LP is attempted under
-- several pivoting strategies and the first attempt whose own witness and
-- potential classify every row exactly once wins. Certificates of different
-- attempts are deliberately not mixed: with yields down to 1e-5 in real recipe
-- data, a witness that passes the tolerance while cheating a blocked row by a
-- hair does occur, and only the potential of the same basis exposes it.
local STRATEGIES = { { 1e-7, false }, { 1e-5, false }, { 1e-9, false }, { 1e-7, true }, { 1e-9, true } }
-- Alternating column / row max-abs normalization passes.
local EQUILIBRATION_ROUNDS = 3

---Default work budget per side (see M.begin). Work is counted in arithmetic
---operations of the propagation and of the simplex pivots; stock Lua 5.2 does
---roughly 2e7 of them per second. The heaviest line set of the research corpus
---(2038 chain-explorer dumps, up to 112 intermediates) needs 1.1e7 for both
---sides together.
M.default_budget = 2 ^ 27

---@alias EssentialSideName "import"|"dump"

---@class EssentialStructure
---@field rows string[] Intermediate material keys, sorted.
---@field cols string[] Keys of the recipe / bridge variables that touch a row, sorted.
---@field col_ptr integer[] Compressed-column starts: column j owns entries col_ptr[j] .. col_ptr[j + 1] - 1.
---@field col_row integer[] Row index of each entry, ascending within a column.
---@field col_val number[] Net production of that row by that column at unit rate (never 0).

---@class EssentialSideResult
---@field nonproducible string[] Rows the line set cannot net-produce from raws alone (dump side: cannot net-absorb into products alone), sorted. Every row when the budget ran out before even that was known.
---@field essential string[] Union of the atoms found: the legitimate import (dump) positions, sorted.
---@field unknown string[] Rows left unclassified by an exhausted budget, sorted: possibly essential, so their escapes have to stay.
---@field atoms string[][] The atoms found while covering, each a sorted material-key list.
---@field complete boolean False when the budget ran out (unknown is then non-empty).

---@class EssentialStats
---@field queries integer Support questions answered (memo misses).
---@field lps integer Cone LPs solved.
---@field lp_hits integer Cone LPs answered from the per-side LP memo.
---@field attempts integer Simplex attempts (an LP may need several strategies).
---@field pivots integer Simplex pivots.
---@field uncertified integer LPs no strategy could certify (they fall back to the first attempt's reading).

---@class EssentialJob
---@field structure EssentialStructure
---@field budget number Work budget per side.
---@field work number Work done so far.
---@field done boolean
---@field sides table<EssentialSideName, EssentialSideResult> Filled as each side finishes.
---@field stats EssentialStats
---@field first_side integer
---@field last_side integer
---@field side integer The side being classified, or the last one classified: 1 = import, 2 = dump.

---A job while it runs: the EssentialJob plus the search state (SEARCH_FIELDS),
---all of it plain data. Every field below is dropped when the job is done.
---@class EssentialSearch : EssentialJob
---@field row_ptr integer[] Compressed-row starts of the mirror index.
---@field row_pos integer[] Position in the column arrays of each row-ordered entry.
---@field row_col integer[] Column of each row-ordered entry, ascending within a row.
---@field s number[] Equilibrated values, parallel to structure.col_val.
---@field sign number +1 on the import side, -1 on the dump-side mirror.
---@field side_work number job.work when the current side started.
---@field stack table[] Search frames.
---@field ret integer[]|false|nil Return register of the frame that just finished.
---@field memo table<string, integer[]> Answered support questions.
---@field lp_memo table<string, integer[]> Blocked rows of each cone LP solved on this side.
---@field atoms integer[][] Atoms found on this side, in discovery order.
---@field atom_keys table<string, integer> Atom key -> position in atoms.
---@field atoms_at table<integer, integer[]> Row -> indices of the atoms containing it.
---@field branch integer[][] Per atom, the rows worth branching on (see branch_set).
---@field covered table<integer, true> Rows inside some atom.
---@field derived table<integer, true> Rows proven to be in no atom.
---@field rep table<integer, integer> Row -> representative of its class (set once its component's static pass is done).
---@field gen table<integer, integer[]> Row -> the other rows of its component it generates on its own (filled by the static pass).
---@field gens_of table<integer, integer[]> Row -> the rows generating it, as far as the static pass got.
---@field fail table<string, true> (row, support) pairs proven to hold no atom.
---@field unknown integer[] Rows of components the budget did not reach.
---@field n0 integer[]? The maximal support of this side, once known.
---@field comps integer[][]? Independent components of n0, smallest first.
---@field comp integer[]? The component being searched.
---@field abort boolean? Set when the budget ran out mid-search.
---@field q table? The support question in flight.
---@field lp table? The cone LP in flight.

-- The fields of EssentialSearch that EssentialJob does not have.
local SEARCH_FIELDS = {
    "row_ptr", "row_pos", "row_col", "s", "sign", "side_work", "stack", "ret", "memo", "lp_memo",
    "atoms", "atom_keys", "atoms_at", "branch", "covered", "derived", "rep", "gen", "gens_of", "fail",
    "unknown", "n0", "comps", "comp", "abort", "q", "lp",
}

local SIDE_NAMES = { "import", "dump" }

local function to_set(list)
    local set = {}
    for _, i in ipairs(list) do set[i] = true end
    return set
end

local function contains_all(set, list)
    for _, i in ipairs(list) do
        if not set[i] then return false end
    end
    return true
end

-- ---------------------------------------------------------------------------
-- Structure
-- ---------------------------------------------------------------------------

---Extract the intermediates x structure-columns matrix from a PLAIN build
---(create_problem with no gating / seeding options, so every produced-and-
---consumed material owns a shortage escape). Rows and columns are sorted by
---key, so the result does not depend on table iteration order.
---@param problem Problem
---@return EssentialStructure
function M.structure(problem)
    local rows, seen = {}, {}
    for _, primal in pairs(problem.primals) do
        local material = primal.material
        if primal.kind == "shortage_source" and material and not seen[material] then
            seen[material] = true
            rows[#rows + 1] = material
        end
    end
    sort(rows)
    local row_index = {}
    for i, key in ipairs(rows) do row_index[key] = i end

    local candidates = {}
    for key, primal in pairs(problem.primals) do
        if primal.kind == "recipe" or primal.kind == "bridge" then candidates[#candidates + 1] = key end
    end
    sort(candidates)

    local cols, col_ptr, col_row, col_val = {}, { 1 }, {}, {}
    local count = 0
    local value = {}
    for _, key in ipairs(candidates) do
        local hit = {}
        for dual, coefficient in pairs(problem.subject_terms[key] or {}) do
            local i = row_index[dual]
            if i and coefficient ~= 0 then
                hit[#hit + 1] = i
                value[i] = coefficient
            end
        end
        if #hit > 0 then
            sort(hit)
            for _, i in ipairs(hit) do
                count = count + 1
                col_row[count] = i
                col_val[count] = value[i]
            end
            cols[#cols + 1] = key
            col_ptr[#cols + 1] = count + 1
        end
    end
    return { rows = rows, cols = cols, col_ptr = col_ptr, col_row = col_row, col_val = col_val }
end

local function same_list(a, b)
    if #a ~= #b then return false end
    for k = 1, #a do
        if a[k] ~= b[k] then return false end
    end
    return true
end

---True when two structures are identical, i.e. a classification of one is a
---classification of the other.
---@param a EssentialStructure
---@param b EssentialStructure
---@return boolean
function M.same_structure(a, b)
    return same_list(a.rows, b.rows) and same_list(a.cols, b.cols)
        and same_list(a.col_ptr, b.col_ptr) and same_list(a.col_row, b.col_row)
        and same_list(a.col_val, b.col_val)
end

---Build the row-ordered mirror index and the equilibrated values. Scaling a
---column rescales that recipe's rate and scaling a row rescales that material's
---unit; neither changes which materials are producible.
---@param job EssentialSearch
local function build_scratch(job)
    local st = job.structure
    local m, n = #st.rows, #st.cols
    local col_ptr, col_row, col_val = st.col_ptr, st.col_row, st.col_val
    local nnz = #col_row

    local row_ptr = {}
    for i = 1, m + 1 do row_ptr[i] = 0 end
    for e = 1, nnz do
        local i = col_row[e] + 1
        row_ptr[i] = row_ptr[i] + 1
    end
    row_ptr[1] = 1
    for i = 2, m + 1 do row_ptr[i] = row_ptr[i] + row_ptr[i - 1] end
    local fill = {}
    for i = 1, m do fill[i] = row_ptr[i] end
    local row_pos, row_col = {}, {}
    for j = 1, n do
        for e = col_ptr[j], col_ptr[j + 1] - 1 do
            local i = col_row[e]
            local at = fill[i]
            row_pos[at] = e
            row_col[at] = j
            fill[i] = at + 1
        end
    end

    local s = {}
    for e = 1, nnz do s[e] = col_val[e] end
    for _ = 1, EQUILIBRATION_ROUNDS do
        for j = 1, n do
            local first, last = col_ptr[j], col_ptr[j + 1] - 1
            local mx = 0
            for e = first, last do
                local a = abs(s[e])
                if a > mx then mx = a end
            end
            if mx > 0 then
                for e = first, last do s[e] = s[e] / mx end
            end
        end
        for i = 1, m do
            local first, last = row_ptr[i], row_ptr[i + 1] - 1
            local mx = 0
            for at = first, last do
                local a = abs(s[row_pos[at]])
                if a > mx then mx = a end
            end
            if mx > 0 then
                for at = first, last do
                    local e = row_pos[at]
                    s[e] = s[e] / mx
                end
            end
        end
    end

    job.row_ptr, job.row_pos, job.row_col, job.s = row_ptr, row_pos, row_col, s
    job.work = job.work + nnz * (1 + 2 * EQUILIBRATION_ROUNDS)
end

-- ---------------------------------------------------------------------------
-- Cone LP: which candidate rows of a core are net-producible
-- ---------------------------------------------------------------------------
--
--   maximize sum t_i   s.t.  -(S x)_k + [t_k] <= 0 for every core row k,
--                            t_i <= 1,  x, t >= 0
--
-- over the rows and columns of one core. Only the CANDIDATE rows carry a t; the
-- other rows are already known to be non-producible and stay as constraints.
-- The slack basis is feasible, so no phase 1 is needed. At the optimum t_i is 1
-- on the producible candidates and 0 on the others, and the duals of the first
-- row block are a potential p (S^T p <= 0) with p_i >= 1 on every non-producible
-- candidate -- the answer carries both certificates.
--
-- Tableau columns: x (1..n), t (n+1..n+g), slack of block 1 (n+g+1..n+g+f),
-- slack of block 2 (n+g+f+1..n+2g+f), rhs. Rows: block 1 (1..f, one per core
-- row), block 2 (f+1..f+g, the caps), then the objective row (reduced costs;
-- negative = improving).

---Lay out the starting tableau of the current strategy.
---@param job EssentialSearch
---@param lp table
local function lp_build(job, lp)
    local st = job.structure
    local col_ptr, col_row, s, sign = st.col_ptr, st.col_row, job.s, job.sign
    local rows, trows, cols = lp.rows, lp.trows, lp.cols
    local f, g, n = #rows, #trows, #cols
    local N = n + 2 * g + f
    local rhs = N + 1
    local R = f + g

    local T = {}
    for r = 1, R + 1 do
        local row = {}
        for c = 1, rhs do row[c] = 0 end
        T[r] = row
    end
    local local_row = {}
    for k = 1, f do local_row[rows[k]] = k end
    for jj = 1, n do
        local j = cols[jj]
        for e = col_ptr[j], col_ptr[j + 1] - 1 do
            local k = local_row[col_row[e]]
            if k then T[k][jj] = -(sign * s[e]) end
        end
    end
    local basis = {}
    local obj = T[R + 1]
    for k = 1, f do
        T[k][n + g + k] = 1
        basis[k] = n + g + k
    end
    for m = 1, g do
        T[local_row[trows[m]]][n + m] = 1
        local cap = T[f + m]
        cap[n + m] = 1
        cap[n + g + f + m] = 1
        cap[rhs] = 1
        basis[f + m] = n + g + f + m
        obj[n + m] = -1
    end

    lp.T, lp.basis, lp.banned = T, basis, {}
    lp.iter, lp.stalled, lp.last_value, lp.finished = 0, 0, 0, false
    lp.bland = STRATEGIES[lp.strategy][2]
    lp.stage = "pivot"
    job.stats.attempts = job.stats.attempts + 1
    job.work = job.work + (R + 1) * rhs
end

---Run simplex pivots of the current attempt until it ends or the work limit is
---reached. All loop state lives in `lp`, so the next call resumes exactly here.
---@param job EssentialSearch
---@param lp table
---@param limit number Stop once job.work reaches this.
local function lp_pivot(job, lp, limit)
    local T, basis, banned = lp.T, lp.basis, lp.banned
    local f, g, n = #lp.rows, #lp.trows, #lp.cols
    local N = n + 2 * g + f
    local rhs = N + 1
    local R = f + g
    local obj = T[R + 1]
    local strategy = STRATEGIES[lp.strategy]
    local pivot_eps, bland_only = strategy[1], strategy[2]
    local max_iter = 2000 + 50 * N
    local work = job.work
    local iter, stalled, bland, last_value = lp.iter, lp.stalled, lp.bland, lp.last_value
    local pivots = 0
    local ended = false

    while work < limit do
        if iter >= max_iter then
            ended = true
            break
        end
        iter = iter + 1
        -- sum t cannot exceed g: once every t sits at its cap the answer is final.
        if obj[rhs] >= g - 1e-9 then
            lp.finished = true
            ended = true
            break
        end
        -- Dantzig pricing with a largest-pivot tie-break is the numerically safe
        -- default; every row of block 1 has a zero right-hand side, so the walk
        -- is heavily degenerate, and after a run of non-improving pivots the
        -- rule falls back to Bland's (lowest index in, lowest basis index out),
        -- which cannot cycle.
        local enter
        if bland then
            for c = 1, N do
                if obj[c] < -COST_EPS and not banned[c] then
                    enter = c
                    break
                end
            end
        else
            local best = -COST_EPS
            for c = 1, N do
                local cost = obj[c]
                if cost < best and not banned[c] then best, enter = cost, c end
            end
        end
        if not enter then
            lp.finished = true
            ended = true
            break
        end
        work = work + N + R

        local min_ratio = math.huge
        for r = 1, R do
            local row = T[r]
            local a = row[enter]
            if a > pivot_eps then
                local ratio = row[rhs] / a
                if ratio < min_ratio then min_ratio = ratio end
            end
        end
        if min_ratio == math.huge then
            -- The objective is bounded, so an improving column with no usable
            -- pivot is round-off in its reduced cost (or in its entries): set
            -- it aside.
            banned[enter] = true
        else
            local leave
            if bland then
                local leave_basis = math.huge
                for r = 1, R do
                    local row = T[r]
                    local a = row[enter]
                    if a > pivot_eps then
                        local ratio = row[rhs] / a
                        if ratio <= min_ratio + 1e-12 and basis[r] < leave_basis then
                            leave, leave_basis = r, basis[r]
                        end
                    end
                end
            else
                local best_pivot = 0
                for r = 1, R do
                    local row = T[r]
                    local a = row[enter]
                    if a > pivot_eps then
                        local ratio = row[rhs] / a
                        if ratio <= min_ratio + 1e-12 and a > best_pivot then
                            leave, best_pivot = r, a
                        end
                    end
                end
            end

            -- Normalize the pivot row and remember where it is non-zero: the
            -- elimination below only has to touch those columns (subtracting
            -- factor * 0 changes nothing).
            local prow = T[leave]
            local piv = prow[enter]
            local nz, nnz = {}, 0
            for c = 1, rhs do
                local v = prow[c]
                if v ~= 0 then
                    prow[c] = v / piv
                    nnz = nnz + 1
                    nz[nnz] = c
                end
            end
            prow[enter] = 1
            local updated = 0
            for r = 1, R + 1 do
                if r ~= leave then
                    local row = T[r]
                    local factor = row[enter]
                    if factor ~= 0 then
                        for k = 1, nnz do
                            local c = nz[k]
                            row[c] = row[c] - factor * prow[c]
                        end
                        row[enter] = 0
                        updated = updated + 1
                    end
                end
            end
            basis[leave] = enter
            -- Right-hand sides are non-negative by construction; clamp the round-off.
            for r = 1, R do
                local row = T[r]
                if row[rhs] < 0 then row[rhs] = 0 end
            end
            pivots = pivots + 1
            work = work + rhs + R + nnz * updated

            local value = obj[rhs]
            if value > last_value + 1e-9 then
                last_value, stalled, bland = value, 0, bland_only
            else
                stalled = stalled + 1
                if stalled > 30 + R then bland = true end
            end
        end
    end

    lp.iter, lp.stalled, lp.bland, lp.last_value = iter, stalled, bland, last_value
    job.stats.pivots = job.stats.pivots + pivots
    job.work = work
    if ended then lp.stage = "conclude" end
end

---Read the finished attempt, check both certificates on the equilibrated
---matrix, and either record the LP's answer or move on to the next strategy.
---
---The witness x is valid when it keeps every core row non-negative; the
---potential p is valid when it is non-negative and destroyed by every column.
---Each candidate then needs exactly one of the two: net >= 1/2 under a valid
---witness (producible) or p >= 1/2 under a valid potential (not producible). A
---run that stops early because every t reached its cap has no optimal duals,
---and needs none.
---@param job EssentialSearch
---@param lp table
local function lp_conclude(job, lp)
    local st = job.structure
    local col_ptr, col_row, s, sign = st.col_ptr, st.col_row, job.s, job.sign
    local T, basis = lp.T, lp.basis
    local rows, trows, cols = lp.rows, lp.trows, lp.cols
    local f, g, n = #rows, #trows, #cols
    local N = n + 2 * g + f
    local rhs = N + 1
    local R = f + g
    local obj = T[R + 1]

    local x, t, p, net = {}, {}, {}, {}
    for jj = 1, n do x[jj] = 0 end
    for m = 1, g do t[m] = 0 end
    for k = 1, f do
        net[k] = 0
        p[k] = obj[n + g + k]
    end
    for r = 1, R do
        local b = basis[r]
        local v = T[r][rhs]
        if b <= n then x[b] = v elseif b <= n + g then t[b - n] = v end
    end

    local local_row = {}
    for k = 1, f do local_row[rows[k]] = k end
    local primal_ok, dual_ok = true, lp.finished
    local touched = 0
    for jj = 1, n do
        local j = cols[jj]
        local xj = x[jj]
        local dot = 0
        for e = col_ptr[j], col_ptr[j + 1] - 1 do
            local k = local_row[col_row[e]]
            if k then
                local v = sign * s[e]
                net[k] = net[k] + v * xj
                dot = dot + v * p[k]
                touched = touched + 1
            end
        end
        if dot > FEAS_TOL then dual_ok = false end
    end
    for k = 1, f do
        if net[k] < -FEAS_TOL then primal_ok = false end
        if p[k] < -FEAS_TOL then dual_ok = false end
    end
    job.work = job.work + touched + R

    local certified = true
    local blocked = {}
    for m = 1, g do
        local k = local_row[trows[m]]
        local shown_producible = primal_ok and net[k] >= 0.5
        local shown_blocked = dual_ok and p[k] >= 0.5
        if shown_producible == shown_blocked then
            certified = false
            break
        end
        if shown_blocked then blocked[#blocked + 1] = trows[m] end
    end

    if not certified then
        if not lp.first_guess then
            local guess = {}
            for m = 1, g do guess[m] = t[m] > 0.5 end
            lp.first_guess = guess
        end
        if lp.strategy < #STRATEGIES then
            lp.strategy = lp.strategy + 1
            lp.T, lp.basis, lp.banned = nil, nil, nil
            lp.stage = "build"
            return
        end
        -- No strategy certified this LP: fall back to the first attempt's reading.
        job.stats.uncertified = job.stats.uncertified + 1
        blocked = {}
        for m = 1, g do
            if not lp.first_guess[m] then blocked[#blocked + 1] = trows[m] end
        end
    end

    job.stats.lps = job.stats.lps + 1
    job.lp_memo[lp.key] = blocked
    job.lp = nil
end

-- ---------------------------------------------------------------------------
-- Support question: sign propagation, then the cone LPs of what survives
-- ---------------------------------------------------------------------------
--
-- "Which rows of this support, other than the dropped one, stay non-producible
-- once the dropped row may be imported too?" Three exact reductions come before
-- any LP:
--
--   1. Sign propagation. Forward: a column with no negative entry on a still-
--      constrained row makes every row it produces producible, and a producible
--      row stops constraining its consumers (plus everything the static table
--      says it generates on its own). Backward: a row no live column produces
--      is blocked for good, and every column consuming it is dead. The two do
--      not interact (a dead column keeps a negative entry on a blocked row, so
--      it never fires), so one pass of each reaches the joint fixpoint.
--   2. Reachability. The support was entirely non-producible before the drop,
--      and a row's fate is decided by its ancestors alone (inputs of the
--      columns producing it, transitively). So only rows DOWNSTREAM of the
--      dropped row or of a row that just became producible can change; the
--      rest stay non-producible without being asked.
--   3. Known supports. The rows of a known atom lying inside the constrained set
--      stay non-producible (an atom is a support), and so does whatever stays
--      blocked when a stronger row is dropped instead.
--
-- Note the two kinds of "blocked": a row with no live producer forces its
-- consumers to zero, but a row that merely cannot be net-produced (a conserved
-- loop, say) still carries balanced flow -- its consumers stay live, and it must
-- stay in the LP as a constraint. Only the first kind kills columns.
--
-- What is left to decide are the CANDIDATES. Their fate depends on their
-- ancestors only, so the LP rows are the candidates plus their ancestors, cut
-- into connected pieces; a piece without a candidate needs no LP at all.

---Reduce the question in flight. Fills q.blocked (rows already known
---non-producible) and q.cores (the LPs that decide the candidates).
---@param job EssentialSearch
---@param q table
local function propagate(job, q)
    local st = job.structure
    local col_ptr, col_row = st.col_ptr, st.col_row
    local row_ptr, row_pos, row_col, s, sign = job.row_ptr, job.row_pos, job.row_col, job.s, job.sign
    local gen = job.gen
    local drop = q.drop
    local work = 0

    -- state: nil = may be imported at will, 1 = undetermined, 2 = producible,
    -- 3 = blocked with no live producer
    local state, K = {}, {}
    for _, i in ipairs(q.support) do
        if i ~= drop then
            state[i] = 1
            K[#K + 1] = i
        end
    end

    -- neg[j]: negative entries of column j on rows not shown producible.
    -- pos[i]: live columns with a positive entry on row i.
    local touched, neg, pos = {}, {}, {}
    for _, i in ipairs(K) do
        local producers = 0
        for at = row_ptr[i], row_ptr[i + 1] - 1 do
            local j = row_col[at]
            local count = neg[j]
            if not count then
                count = 0
                touched[#touched + 1] = j
            end
            if sign * s[row_pos[at]] < 0 then
                neg[j] = count + 1
            else
                neg[j] = count
                producers = producers + 1
            end
        end
        pos[i] = producers
        work = work + row_ptr[i + 1] - row_ptr[i]
    end

    -- Forward pass. `ready` holds rows about to be released, `fired` columns
    -- whose last constrained input was released.
    local ready, ready_n, ready_at = {}, 0, 1
    local fired, fired_n, fired_at = {}, 0, 1
    local generated = drop ~= 0 and gen[drop]
    if generated then
        for _, i in ipairs(generated) do
            ready_n = ready_n + 1
            ready[ready_n] = i
        end
    end
    for _, j in ipairs(touched) do
        if neg[j] == 0 then
            fired_n = fired_n + 1
            fired[fired_n] = j
        end
    end
    local released = {}
    while true do
        if ready_at <= ready_n then
            local i = ready[ready_at]
            ready_at = ready_at + 1
            if state[i] == 1 then
                state[i] = 2
                released[#released + 1] = i
                for at = row_ptr[i], row_ptr[i + 1] - 1 do
                    if sign * s[row_pos[at]] < 0 then
                        local j = row_col[at]
                        local count = neg[j] - 1
                        neg[j] = count
                        if count == 0 then
                            fired_n = fired_n + 1
                            fired[fired_n] = j
                        end
                    end
                end
                work = work + row_ptr[i + 1] - row_ptr[i]
                generated = gen[i]
                if generated then
                    for _, k in ipairs(generated) do
                        if state[k] == 1 then
                            ready_n = ready_n + 1
                            ready[ready_n] = k
                        end
                    end
                    work = work + #generated
                end
            end
        elseif fired_at <= fired_n then
            local j = fired[fired_at]
            fired_at = fired_at + 1
            for e = col_ptr[j], col_ptr[j + 1] - 1 do
                local i = col_row[e]
                if state[i] == 1 and sign * s[e] > 0 then
                    ready_n = ready_n + 1
                    ready[ready_n] = i
                end
            end
            work = work + col_ptr[j + 1] - col_ptr[j]
        else
            break
        end
    end

    -- Backward pass.
    local dead = {}
    local queue, tail, head = {}, 0, 1
    for _, i in ipairs(K) do
        if state[i] == 1 and pos[i] == 0 then
            state[i] = 3
            tail = tail + 1
            queue[tail] = i
        end
    end
    while head <= tail do
        local i = queue[head]
        head = head + 1
        for at = row_ptr[i], row_ptr[i + 1] - 1 do
            if sign * s[row_pos[at]] < 0 then
                local j = row_col[at]
                if not dead[j] then
                    dead[j] = true
                    for e = col_ptr[j], col_ptr[j + 1] - 1 do
                        local k = col_row[e]
                        if state[k] == 1 and sign * s[e] > 0 then
                            local count = pos[k] - 1
                            pos[k] = count
                            if count == 0 then
                                state[k] = 3
                                tail = tail + 1
                                queue[tail] = k
                            end
                        end
                    end
                    work = work + col_ptr[j + 1] - col_ptr[j]
                end
            end
        end
        work = work + row_ptr[i + 1] - row_ptr[i]
    end

    -- Candidates: undetermined rows that can still change. With no dropped row
    -- (the question about the whole matrix) that is all of them.
    local candidate = {}
    local undetermined = 0
    if drop == 0 then
        for _, i in ipairs(K) do
            if state[i] == 1 then
                candidate[i] = true
                undetermined = undetermined + 1
            end
        end
    else
        -- Downstream of the dropped row or of a released row, through live columns.
        local walk, walk_n, walk_at = { drop }, 1, 1
        for _, i in ipairs(released) do
            walk_n = walk_n + 1
            walk[walk_n] = i
        end
        while walk_at <= walk_n do
            local a = walk[walk_at]
            walk_at = walk_at + 1
            for at = row_ptr[a], row_ptr[a + 1] - 1 do
                if sign * s[row_pos[at]] < 0 then
                    local j = row_col[at]
                    if not dead[j] then
                        for e = col_ptr[j], col_ptr[j + 1] - 1 do
                            local b = col_row[e]
                            if state[b] == 1 and not candidate[b] and sign * s[e] > 0 then
                                candidate[b] = true
                                undetermined = undetermined + 1
                                walk_n = walk_n + 1
                                walk[walk_n] = b
                            end
                        end
                        work = work + col_ptr[j + 1] - col_ptr[j]
                    end
                end
            end
            work = work + row_ptr[a + 1] - row_ptr[a]
        end
        -- Known supports inside the constrained rows stay blocked.
        if undetermined > 0 then
            for _, atom in ipairs(job.atoms) do
                local fits = true
                for _, i in ipairs(atom) do
                    if not state[i] then
                        fits = false
                        break
                    end
                end
                if fits then
                    for _, i in ipairs(atom) do
                        if candidate[i] then
                            candidate[i] = nil
                            undetermined = undetermined - 1
                        end
                    end
                end
                work = work + #atom
            end
            local comp = job.comp
            local stronger = comp and #q.support == #comp and job.gens_of[drop]
            if comp and stronger then
                local prefix = concat(comp, ",") .. "|"
                for _, j in ipairs(stronger) do
                    local left = job.memo[prefix .. j]
                    for _, i in ipairs(left) do
                        if candidate[i] then
                            candidate[i] = nil
                            undetermined = undetermined - 1
                        end
                    end
                    work = work + #left
                end
            end
        end
    end

    local blocked = {}
    for _, i in ipairs(K) do
        local verdict = state[i]
        if verdict == 3 or (verdict == 1 and not candidate[i]) then blocked[#blocked + 1] = i end
    end
    q.blocked = blocked
    q.cores = {}
    q.ci = 1
    job.work = job.work + work + 2 * #K
    if undetermined == 0 then return end

    -- LP rows: the candidates and their ancestors (the undetermined inputs of
    -- the live columns producing them, transitively).
    work = 0
    local member = {}
    local walk, walk_n, walk_at = {}, 0, 1
    for _, i in ipairs(K) do
        if candidate[i] then
            member[i] = true
            walk_n = walk_n + 1
            walk[walk_n] = i
        end
    end
    local producer = {}
    while walk_at <= walk_n do
        local b = walk[walk_at]
        walk_at = walk_at + 1
        for at = row_ptr[b], row_ptr[b + 1] - 1 do
            if sign * s[row_pos[at]] > 0 then
                local j = row_col[at]
                if not dead[j] and not producer[j] then
                    producer[j] = true
                    for e = col_ptr[j], col_ptr[j + 1] - 1 do
                        local a = col_row[e]
                        if state[a] == 1 and not member[a] and sign * s[e] < 0 then
                            member[a] = true
                            walk_n = walk_n + 1
                            walk[walk_n] = a
                        end
                    end
                    work = work + col_ptr[j + 1] - col_ptr[j]
                end
            end
        end
        work = work + row_ptr[b + 1] - row_ptr[b]
    end

    -- Connected pieces: rows linked through a column producing one of them.
    local parent = {}
    for k = 1, walk_n do parent[walk[k]] = walk[k] end
    local function find(i)
        while parent[i] ~= i do
            parent[i] = parent[parent[i]]
            i = parent[i]
        end
        return i
    end
    sort(touched)
    local core_cols = {}
    for _, j in ipairs(touched) do
        if producer[j] then
            core_cols[#core_cols + 1] = j
            local anchor
            for e = col_ptr[j], col_ptr[j + 1] - 1 do
                local i = col_row[e]
                if member[i] then
                    local root = find(i)
                    if not anchor then
                        anchor = root
                    elseif root ~= anchor then
                        -- Keep the smaller index as the root, for a stable layout.
                        if root < anchor then anchor, root = root, anchor end
                        parent[root] = anchor
                    end
                end
            end
            work = work + col_ptr[j + 1] - col_ptr[j]
        end
    end
    local cores, core_of_root = q.cores, {}
    for _, i in ipairs(K) do
        if member[i] then
            local root = find(i)
            local core = core_of_root[root]
            if not core then
                core = { rows = {}, trows = {}, cols = {} }
                core_of_root[root] = core
                cores[#cores + 1] = core
            end
            core.rows[#core.rows + 1] = i
            if candidate[i] then core.trows[#core.trows + 1] = i end
        end
    end
    for _, j in ipairs(core_cols) do
        for e = col_ptr[j], col_ptr[j + 1] - 1 do
            local i = col_row[e]
            if member[i] then
                local cols = core_of_root[find(i)].cols
                cols[#cols + 1] = j
                break
            end
        end
    end
    job.work = job.work + work + 2 * walk_n
end

---One step of the support question in flight: reduce it, hand each core to the
---LP memo or start its LP, then record the answer.
---@param job EssentialSearch
---@param q table job.q
local function query_advance(job, q)
    if not q.cores then
        job.stats.queries = job.stats.queries + 1
        propagate(job, q)
        return
    end
    local core = q.cores[q.ci]
    if core then
        local key = concat(core.rows, ",") .. "/" .. concat(core.trows, ",") .. "/" .. concat(core.cols, ",")
        local hit = job.lp_memo[key]
        if hit then
            local blocked = q.blocked
            for _, i in ipairs(hit) do blocked[#blocked + 1] = i end
            if q.counted then q.counted = nil else job.stats.lp_hits = job.stats.lp_hits + 1 end
            q.ci = q.ci + 1
        else
            q.counted = true
            job.lp = { key = key, rows = core.rows, trows = core.trows, cols = core.cols, strategy = 1, stage = "build" }
        end
        job.work = job.work + #core.rows + #core.cols
        return
    end
    local out = q.blocked
    sort(out)
    job.memo[q.key] = out
    job.q = nil
    job.work = job.work + #out + 1
end

-- ---------------------------------------------------------------------------
-- Search: the atoms, by an explicit stack machine
-- ---------------------------------------------------------------------------
--
-- Supports are sorted row-index lists and are never modified once built, so a
-- list may be shared between frames, memo entries and atoms -- or not shared at
-- all after a save/load round trip; nothing compares lists by identity.
--
-- The only expensive operation is a support question, and its memo is also the
-- channel that returns its answer: a frame that needs one asks `step`, which
-- either returns the memoized answer or schedules the question and returns nil;
-- the frame then simply runs the same instruction again once the answer exists.

---The rows of `support` other than `drop` that stay non-producible when
---everything outside `support`, and `drop`, may be imported at will -- the
---largest support inside `support` avoiding `drop`. Returns nil after scheduling
---the question when the answer is not known yet (or after flagging an abort
---when the budget is spent).
---@param job EssentialSearch
---@param support integer[]
---@param drop integer? Row index, nil for none.
---@return integer[]?
local function step(job, support, drop)
    if drop then
        -- Rows that generate each other give the same answer: ask about one of them.
        drop = job.rep[drop] or drop
    end
    local key = concat(support, ",") .. "|" .. (drop or 0)
    local hit = job.memo[key]
    if hit then return hit end
    if job.work - job.side_work > job.budget then
        job.abort = true
        return nil
    end
    job.q = { key = key, support = support, drop = drop or 0 }
    return nil
end

---@param job EssentialSearch
---@param frame table
local function push(job, frame)
    local stack = job.stack
    stack[#stack + 1] = frame
end

---Finish the top frame, leaving `value` in the return register.
---@param job EssentialSearch
---@param value integer[]|false
local function finish(job, value)
    local stack = job.stack
    stack[#stack] = nil
    job.ret = value
end

---True when every element of sorted list `a` is in sorted list `b`.
local function is_subset(a, b)
    local nb = #b
    local at = 1
    for _, i in ipairs(a) do
        while at <= nb and b[at] < i do at = at + 1 end
        if at > nb or b[at] ~= i then return false end
        at = at + 1
    end
    return true
end

---The rows of an atom worth branching on. Freeing a row that generates another
---member frees at least as much as freeing that member does, so its subtree can
---only fail where the weaker member's fails: keep one row per class, and of
---those only the ones that generate no other.
---@param job EssentialSearch
---@param atom integer[]
---@return integer[]
local function branch_set(job, atom)
    local rep = job.rep
    local comp = assert(job.comp)
    local reps = {}
    for _, j in ipairs(atom) do
        if rep[j] == j then reps[#reps + 1] = j end
    end
    if #reps <= 1 then return reps end
    local out = {}
    for _, j in ipairs(reps) do
        -- Memoized by the static pass: the rows of the component j does not generate.
        local left = to_set(job.memo[concat(comp, ",") .. "|" .. j])
        local weakest = true
        for _, k in ipairs(reps) do
            if k ~= j and not left[k] then
                weakest = false
                break
            end
        end
        if weakest then out[#out + 1] = j end
    end
    job.work = job.work + #reps * (#reps + #comp)
    if #out == 0 then return reps end
    return out
end

---Record an atom (once) and mark its rows covered.
---@param job EssentialSearch
---@param atom integer[]
---@return integer index Position of the atom in job.atoms.
local function add_atom(job, atom)
    local key = concat(atom, ",")
    local index = job.atom_keys[key]
    if not index then
        index = #job.atoms + 1
        job.atom_keys[key] = index
        job.atoms[index] = atom
        job.branch[index] = branch_set(job, atom)
        for _, i in ipairs(atom) do
            job.covered[i] = true
            local at = job.atoms_at[i]
            if not at then
                at = {}
                job.atoms_at[i] = at
            end
            at[#at + 1] = index
        end
    end
    return index
end

---Split the maximal support into independent components. A column constrains
---potentials only when it produces one of these rows (a column that merely
---consumes them is destroyed by every potential), so rows are linked through
---the producing columns alone; the potential cone is then a product over the
---components, and every atom lies inside one of them.
---@param job EssentialSearch
---@param n0 integer[]
---@return integer[][] comps Smallest first, so a spent budget loses the hardest ones only.
local function components_of(job, n0)
    local st = job.structure
    local col_ptr, col_row, s, sign = st.col_ptr, st.col_row, job.s, job.sign
    local inside = to_set(n0)
    local parent = {}
    for _, i in ipairs(n0) do parent[i] = i end
    local function find(i)
        while parent[i] ~= i do
            parent[i] = parent[parent[i]]
            i = parent[i]
        end
        return i
    end
    local work = 0
    for j = 1, #st.cols do
        local first, last = col_ptr[j], col_ptr[j + 1] - 1
        local produces = false
        for e = first, last do
            if inside[col_row[e]] and sign * s[e] > 0 then
                produces = true
                break
            end
        end
        if produces then
            local anchor
            for e = first, last do
                local i = col_row[e]
                if inside[i] then
                    local root = find(i)
                    if not anchor then
                        anchor = root
                    elseif root ~= anchor then
                        if root < anchor then anchor, root = root, anchor end
                        parent[root] = anchor
                    end
                end
            end
        end
        work = work + 2 * (last - first + 1)
    end
    local comps, comp_of_root = {}, {}
    for _, i in ipairs(n0) do
        local root = find(i)
        local c = comp_of_root[root]
        if not c then
            c = #comps + 1
            comp_of_root[root] = c
            comps[c] = {}
        end
        local comp = comps[c]
        comp[#comp + 1] = i
    end
    sort(comps, function(a, b)
        if #a ~= #b then return #a < #b end
        return a[1] < b[1]
    end)
    job.work = job.work + work + #n0
    return comps
end

---Close the current side: turn row indices into material keys.
---@param job EssentialSearch
local function finish_side(job)
    local rows = job.structure.rows
    local covered = job.covered
    local nonproducible, essential, unknown = {}, {}, {}
    for _, i in ipairs(assert(job.n0)) do
        nonproducible[#nonproducible + 1] = rows[i]
        if covered[i] then essential[#essential + 1] = rows[i] end
    end
    sort(job.unknown)
    for _, i in ipairs(job.unknown) do
        if not covered[i] and not job.derived[i] then unknown[#unknown + 1] = rows[i] end
    end
    local atoms = {}
    for index, atom in ipairs(job.atoms) do
        local names = {}
        for k, i in ipairs(atom) do names[k] = rows[i] end
        atoms[index] = names
    end
    job.sides[SIDE_NAMES[job.side]] = {
        nonproducible = nonproducible,
        essential = essential,
        unknown = unknown,
        atoms = atoms,
        complete = #unknown == 0,
    }
end

---Frame "side": the maximal support, its components, then one search per component.
---@param job EssentialSearch
---@param frame table
local function exec_side(job, frame)
    if frame.pc == 0 then
        local all = frame.all
        if not all then
            all = {}
            for i = 1, #job.structure.rows do all[i] = i end
            frame.all = all
        end
        local n0 = step(job, all, nil)
        if not n0 then return end
        frame.all = nil
        job.n0 = n0
        job.comps = components_of(job, n0)
        frame.pc, frame.ci = 1, 1
        return
    end
    local comp = assert(job.comps)[frame.ci]
    if not comp then
        finish(job, false)
        finish_side(job)
        return
    end
    frame.ci = frame.ci + 1
    job.comp = comp
    push(job, { kind = "comp", pc = 0, pos = 1 })
end

---Group the rows of the current component into classes of rows that generate
---each other (each producible once the other may be imported). A support holds
---a class entirely or not at all, and freeing any member gives the same answer,
---so the search works on one representative per class (the smallest index).
---@param job EssentialSearch
---@param comp integer[] job.comp
local function build_classes(job, comp)
    local rep, memo = job.rep, job.memo
    local prefix = concat(comp, ",") .. "|"
    local left = {}
    for _, j in ipairs(comp) do left[j] = to_set(memo[prefix .. j]) end
    for a = 1, #comp do
        local j = comp[a]
        if not rep[j] then
            rep[j] = j
            local left_j = left[j]
            for b = a + 1, #comp do
                local k = comp[b]
                if not rep[k] and not left_j[k] and not left[k][j] then rep[k] = j end
            end
        end
    end
    job.work = job.work + 2 * #comp * #comp
end

---Frame "comp": the search of one component.
---  pc 0  static pass: what each row generates on its own (one question per row;
---        the search would ask most of them anyway). Then the classes.
---  pc 1  look for an atom through every class no atom found so far contains.
---  pc 2  a row was refuted: it is derived, and so is everything it generates
---        (the derived set is closed).
---@param job EssentialSearch
---@param frame table
local function exec_comp(job, frame)
    local comp = assert(job.comp)
    local pc = frame.pc
    if pc == 0 then
        local j = comp[frame.pos]
        if j then
            local left = step(job, comp, j)
            if left then
                -- What j generates on its own, for the seeds of later questions.
                local stays = to_set(left)
                local generated = {}
                for _, k in ipairs(comp) do
                    if k ~= j and not stays[k] then
                        generated[#generated + 1] = k
                        local by = job.gens_of[k]
                        if not by then
                            by = {}
                            job.gens_of[k] = by
                        end
                        by[#by + 1] = j
                    end
                end
                job.gen[j] = generated
                job.work = job.work + 2 * #comp
                frame.pos = frame.pos + 1
            end
            return
        end
        build_classes(job, comp)
        frame.pc, frame.pos = 1, 1
    elseif pc == 1 then
        local i = comp[frame.pos]
        if not i then
            finish(job, false)
        elseif job.rep[i] ~= i or job.covered[i] or job.derived[i] then
            frame.pos = frame.pos + 1
        else
            frame.pc = 2
            push(job, { kind = "atom", i = i, support = comp, pc = 0 })
        end
    else
        if not job.ret then
            local derived = job.derived
            local left = to_set(job.memo[concat(comp, ",") .. "|" .. comp[frame.pos]])
            for _, k in ipairs(comp) do
                if not left[k] then derived[k] = true end
            end
            job.work = job.work + 2 * #comp
        end
        frame.pc, frame.pos = 1, frame.pos + 1
    end
end

---Of the child supports of a branching, keep those that still hold row i and
---are not inside another one: an atom found in a smaller support lies in the
---larger one too, and a larger support with no atom through i leaves none for
---the smaller. Largest first.
---@param i integer
---@param kids integer[][]
---@return integer[][]
local function maximal_children(i, kids)
    local order = {}
    for index, kid in ipairs(kids) do
        for _, k in ipairs(kid) do
            if k == i then
                order[#order + 1] = index
                break
            end
        end
    end
    sort(order, function(a, b)
        local na, nb = #kids[a], #kids[b]
        if na ~= nb then return na > nb end
        return a < b
    end)
    local kept = {}
    for _, index in ipairs(order) do
        local kid = kids[index]
        local inside = false
        for _, other in ipairs(kept) do
            if is_subset(kid, other) then
                inside = true
                break
            end
        end
        if not inside then kept[#kept + 1] = kid end
    end
    return kept
end

---Frame "atom": an atom containing row i inside `support`, or false when none
---exists. An atom cannot contain another atom, so when dropping i leaves a
---non-empty support (holding some atom a2 without i), the atom we look for must
---miss a member of a2: branch on which one.
---  pc 0  entry; pc 1 / 2  a descend returned; pc 3  ask for the child supports;
---  pc 4  next child; pc 5  a child returned.
---@param job EssentialSearch
---@param frame table
local function exec_atom(job, frame)
    local i, support = frame.i, frame.support
    local pc = frame.pc
    if pc == 0 then
        local inside = to_set(support)
        job.work = job.work + #support
        if not inside[i] then return finish(job, false) end
        if job.fail[i .. "|" .. concat(support, ",")] then return finish(job, false) end
        local at = job.atoms_at[i]
        if at then
            for _, index in ipairs(at) do
                local atom = job.atoms[index]
                if contains_all(inside, atom) then return finish(job, atom) end
            end
        end
        local without = step(job, support, i)
        if not without then return end
        if #without == 0 then
            -- Every atom inside this support contains i: any minimal support will do.
            frame.pc = 1
            push(job, { kind = "descend", support = support, essential = {}, pos = 1 })
            return
        end
        -- Branch on the known atom inside `without` with the fewest rows to try.
        local wset = to_set(without)
        local best, best_size
        for index, atom in ipairs(job.atoms) do
            if contains_all(wset, atom) then
                local size = #job.branch[index]
                if not best or size < best_size then best, best_size = index, size end
            end
        end
        job.work = job.work + #without + #job.atoms
        if best then
            frame.a2, frame.bi, frame.kids, frame.pc = best, 1, {}, 3
        else
            frame.pc = 2
            push(job, { kind = "descend", support = without, essential = {}, pos = 1 })
        end
    elseif pc == 1 then
        -- A descend always returns a support.
        finish(job, job.atoms[add_atom(job, job.ret --[[@as integer[] ]])])
    elseif pc == 2 then
        frame.a2, frame.bi, frame.kids, frame.pc = add_atom(job, job.ret --[[@as integer[] ]]), 1, {}, 3
    elseif pc == 3 then
        local j = job.branch[frame.a2][frame.bi]
        if j then
            local child = step(job, support, j)
            if child then
                frame.kids[frame.bi] = child
                frame.bi = frame.bi + 1
            end
            return
        end
        frame.kids = maximal_children(i, frame.kids)
        frame.ki, frame.pc = 1, 4
        job.work = job.work + #support
    elseif pc == 4 then
        local child = frame.kids[frame.ki]
        if not child then
            job.fail[i .. "|" .. concat(support, ",")] = true
            return finish(job, false)
        end
        frame.pc = 5
        push(job, { kind = "atom", i = i, support = child, pc = 0 })
    else
        if job.ret then return finish(job, job.ret) end
        frame.ki, frame.pc = frame.ki + 1, 4
    end
end

---Frame "descend": walk down from a support to some minimal support inside it.
---A class whose removal leaves nothing stays that way in every smaller support,
---so each class is tested at most once.
---@param job EssentialSearch
---@param frame table
local function exec_descend(job, frame)
    local support = frame.support
    local j = support[frame.pos]
    if not j then return finish(job, support) end
    if job.rep[j] ~= j or frame.essential[j] then
        frame.pos = frame.pos + 1
        return
    end
    local smaller = step(job, support, j)
    if not smaller then return end
    if #smaller > 0 then
        frame.support, frame.pos = smaller, 1
    else
        frame.essential[j] = true
        frame.pos = frame.pos + 1
    end
end

local EXEC = { side = exec_side, comp = exec_comp, atom = exec_atom, descend = exec_descend }

---The budget ran out: drop the search frames of the current component and
---leave it, and every component not reached yet, unknown.
---@param job EssentialSearch
local function unwind(job)
    local stack = job.stack
    local unknown = job.unknown
    for depth = #stack, 2, -1 do
        if stack[depth].kind == "comp" then
            for _, i in ipairs(assert(job.comp)) do unknown[#unknown + 1] = i end
        end
        stack[depth] = nil
    end
    local side = stack[1]
    if side.pc == 0 then
        -- Not even the maximal support is known: nothing can be said about this side.
        job.n0 = side.all
        for _, i in ipairs(side.all) do unknown[#unknown + 1] = i end
        side.all = nil
        job.comps = {}
        side.pc, side.ci = 1, 1
    else
        local comps = assert(job.comps)
        for c = side.ci, #comps do
            for _, i in ipairs(comps[c]) do unknown[#unknown + 1] = i end
        end
        side.ci = #comps + 1
    end
    job.abort = nil
    job.ret = false
end

---@param job EssentialSearch
---@param side integer
local function start_side(job, side)
    job.side = side
    job.sign = side == 1 and 1 or -1
    job.side_work = job.work
    job.memo, job.lp_memo = {}, {}
    job.atoms, job.atom_keys, job.atoms_at, job.branch, job.covered, job.fail = {}, {}, {}, {}, {}, {}
    job.rep, job.derived, job.gen, job.gens_of = {}, {}, {}, {}
    job.n0, job.comps, job.comp, job.unknown = nil, nil, nil, {}
    job.stack = { { kind = "side", pc = 0 } }
    job.ret = false
end

---Drop everything but the structure, the results and the counters.
---@param job EssentialSearch
local function complete(job)
    job.done = true
    for _, name in ipairs(SEARCH_FIELDS) do job[name] = nil end
end

-- ---------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------

---Start classifying a structure. The returned job is plain data: keep it in
---`storage` and feed it to M.advance until it reports done.
---@param structure EssentialStructure
---@param options { budget: number?, sides: EssentialSideName[]? }? budget: work allowed per side before the rest is reported unknown (default M.default_budget). sides: which sides to classify (default both).
---@return EssentialJob
function M.begin(structure, options)
    local first_side, last_side = 1, 2
    if options and options.sides then
        local want = {}
        for _, name in ipairs(options.sides) do want[name] = true end
        if not want.import then first_side = 2 end
        if not want.dump then last_side = 1 end
    end
    ---@type EssentialJob
    local job = {
        structure = structure,
        budget = options and options.budget or M.default_budget,
        work = 0,
        done = false,
        sides = {},
        stats = { queries = 0, lps = 0, lp_hits = 0, attempts = 0, pivots = 0, uncertified = 0 },
        first_side = first_side,
        last_side = last_side,
        side = first_side,
    }
    ---@cast job EssentialSearch
    build_scratch(job)
    start_side(job, first_side)
    return job
end

---Move a job forward by roughly `work` units (it stops at the first natural
---boundary at or past that amount; the overshoot is at most one simplex pivot
---or one propagation pass). Deterministic: the same job and the same `work`
---always end in the same state.
---@param job EssentialJob
---@param work number
---@return boolean done
function M.advance(job, work)
    if job.done then return true end
    ---@cast job EssentialSearch
    local limit = job.work + work
    while job.work < limit do
        local lp, q = job.lp, job.q
        if lp then
            local stage = lp.stage
            if stage == "build" then
                lp_build(job, lp)
            elseif stage == "pivot" then
                lp_pivot(job, lp, limit)
            else
                lp_conclude(job, lp)
            end
        elseif q then
            query_advance(job, q)
        elseif job.abort then
            unwind(job)
        else
            local stack = job.stack
            local frame = stack[#stack]
            if frame then
                job.work = job.work + 1
                EXEC[frame.kind](job, frame)
            elseif job.side < job.last_side then
                start_side(job, job.side + 1)
            else
                complete(job)
                return true
            end
        end
    end
    return job.done
end

---Classify in one go (tests and research probes; the mod advances a job by ticks).
---@param structure EssentialStructure
---@param options { budget: number?, sides: EssentialSideName[]? }?
---@return EssentialJob job A finished job.
function M.classify(structure, options)
    local job = M.begin(structure, options)
    M.advance(job, math.huge)
    return job
end

---Materials whose escape on one side can be removed without losing
---feasibility: every intermediate that is neither essential nor unknown.
---@param job EssentialJob A finished job.
---@param side EssentialSideName
---@return table<string, true>
function M.derived(job, side)
    local result = assert(job.sides[side], "side not classified")
    local keep = {}
    for _, key in ipairs(result.essential) do keep[key] = true end
    for _, key in ipairs(result.unknown) do keep[key] = true end
    local derived = {}
    for _, key in ipairs(job.structure.rows) do
        if not keep[key] then derived[key] = true end
    end
    return derived
end

return M
