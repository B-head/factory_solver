---@diagnostic disable: undefined-global
-- Canonical import / dump legitimacy by LP duality: the "essential set".
--
-- The tier-2 question "which intermediates may a plan legitimately import?" was
-- answered so far by order-sensitive machinery (the reference's greatest-fixpoint
-- phases, the legacy reachability gate + deficit seeding + catalyst closure, the
-- sparse-placement prune). This module computes the order-INDEPENDENT object those
-- were approximating.
--
-- Definitions (A = net production per unit rate, rows = intermediates, i.e. the
-- materials both produced and consumed in the line set; columns = recipes and
-- temperature bridges; raws and pure products are free and carry no row):
--
--   closure   cl(S) = S plus every intermediate that some x >= 0 net-produces
--             while no intermediate outside S goes negative (dumping is allowed).
--             cl is a closure operator; cl({}) is "producible from raws alone".
--   potential p >= 0 with A^T p <= 0: a weighting of materials that EVERY recipe
--             weakly destroys. Farkas: i is outside cl(S) iff some potential
--             vanishing on S has p_i > 0. Supports of potentials are union-closed.
--   atom      an inclusion-minimal non-empty support.
--   root set  S with cl(S) = everything: importing S (plus raws) lets the set make
--             every intermediate. S is a root set iff it meets every atom, so the
--             minimal root sets are the minimal transversals of the atoms.
--   ESSENTIAL the union of the atoms = the union of all minimal root sets. A
--             material outside it is DERIVED: any import of it can be replaced by
--             fabrication from more-upstream imports (a "defeat"). Gating every
--             derived import is always feasible (pick any root set inside).
--
-- The dump side is the exact mirror (A -> -A): materials the set cannot net-absorb.
--
-- Deciding "is i essential" is NP-complete in general (functional-dependency key
-- search embeds: essential = prime attribute, Lucchesi-Osborn 1978), which is why
-- every greedy / fixpoint / static law was either order-sensitive or incomplete.
-- Real line sets are small: the search below is exact, with a query budget.
--
-- Cone queries are solved by a dense tableau simplex from the slack basis (the
-- cone LP has no interior point, which an interior-point method handles badly);
-- every answer is checked against its primal witness and its dual potential.
--
-- Research module: nothing shipped requires it.

require "tests/headless_env"

local create_problem = require "solver/create_problem"

local M = {}

---The plain structural build every query reads (no heuristic gates or seeds).
M.OPTS = { deficit_seeding = false, catalyst_closure = false, reachability_gating = false }

local COST_EPS = 1e-9
-- Feasibility tolerance of the certificate checks, on the equilibrated matrix.
local FEAS_TOL = tonumber(os.getenv("FS_FEAS_TOL") or "") or 1e-6
-- { pivot threshold, Bland's rule from the start }
local STRATEGIES = { { 1e-7, false }, { 1e-5, false }, { 1e-9, false }, { 1e-7, true }, { 1e-9, true } }

---@class EssentialDenseStructure
---@field rows string[] Intermediate material keys, sorted.
---@field row_index table<string, integer>
---@field cols string[] Recipe / bridge primal keys, sorted.
---@field A number[][] A[i][j]: net production of row i by column j at unit rate (unscaled).
---@field S number[][] The equilibrated copy the simplex pivots on (S = R * A * C * sign).
---@field sign number +1 for the import side, -1 for the dump-side mirror.
---@field queries integer Cone queries solved so far.
---@field uncertified integer Queries whose witness / potential check failed.

---Extract the intermediates x structure-columns matrix from a built plain problem.
---@param problem Problem
---@param sign number? +1 (default) import side; -1 dump-side mirror.
---@return EssentialDenseStructure
function M.structure(problem, sign)
    sign = sign or 1
    local rows, row_index = {}, {}
    for _, p in pairs(problem.primals) do
        if p.kind == "shortage_source" and p.material and not row_index[p.material] then
            row_index[p.material] = true
            rows[#rows + 1] = p.material
        end
    end
    table.sort(rows)
    for i, key in ipairs(rows) do row_index[key] = i end

    local cols = {}
    for key, p in pairs(problem.primals) do
        if p.kind == "recipe" or p.kind == "bridge" then cols[#cols + 1] = key end
    end
    table.sort(cols)

    local m, n = #rows, #cols
    local A = {}
    for i = 1, m do
        local row = {}
        for j = 1, n do row[j] = 0 end
        A[i] = row
    end
    for j, key in ipairs(cols) do
        for dual, coefficient in pairs(problem.subject_terms[key] or {}) do
            local i = row_index[dual]
            if i then A[i][j] = coefficient end
        end
    end

    -- Equilibrate: alternate column / row max-abs normalization. Scaling a column
    -- rescales that recipe's rate and scaling a row rescales that material's unit;
    -- neither changes which materials are producible.
    local S = {}
    for i = 1, m do
        local row = {}
        for j = 1, n do row[j] = sign * A[i][j] end
        S[i] = row
    end
    for _ = 1, 3 do
        for j = 1, n do
            local mx = 0
            for i = 1, m do local a = math.abs(S[i][j]); if a > mx then mx = a end end
            if mx > 0 then for i = 1, m do S[i][j] = S[i][j] / mx end end
        end
        for i = 1, m do
            local mx = 0
            for j = 1, n do local a = math.abs(S[i][j]); if a > mx then mx = a end end
            if mx > 0 then for j = 1, n do S[i][j] = S[i][j] / mx end end
        end
    end

    return { rows = rows, row_index = row_index, cols = cols, A = A, S = S, sign = sign, queries = 0, uncertified = 0 }
end

---One simplex attempt at a cone query: which rows outside `free` are
---net-producible when the rows in `free` may be imported at will.
---
---  maximize sum t_i   s.t.  -(S x)_i + t_i <= 0,  t_i <= 1   (i not in free),  x, t >= 0
---
---The slack basis is feasible, so no phase 1 is needed. At the optimum t_i is 1 on
---the producible rows and 0 elsewhere, and the duals of the first row block are a
---potential p (S^T p <= 0) with p_i >= 1 on every non-producible row -- so the
---answer carries both certificates.
---@param st EssentialDenseStructure
---@param free table<integer, true> Row indices importable at will.
---@param pivot_eps number Smallest tableau entry accepted as a pivot.
---@param bland_only boolean Use Bland's rule from the first pivot.
---@return table<integer, true> shown_producible Rows certified producible by the witness.
---@return table<integer, true> shown_blocked Rows certified not producible by the potential.
---@return table<integer, true> guess Rows the final tableau reads as producible (uncertified).
---@return string why What kept the attempt from certifying everything, for diagnostics.
local function cone_attempt(st, free, pivot_eps, bland_only)
    local S = st.S
    local m, n = #st.rows, #st.cols
    local F = {}
    for i = 1, m do if not free[i] then F[#F + 1] = i end end
    local f = #F
    if f == 0 then return {}, {}, {}, "empty" end

    -- Columns: x (1..n), t (n+1..n+f), slack of block 1 (n+f+1..n+2f), slack of
    -- block 2 (n+2f+1..n+3f), rhs. Rows: block 1 (1..f), block 2 (f+1..2f), then
    -- the objective row (reduced costs; negative = improving).
    local N = n + 3 * f
    local rhs = N + 1
    local R = 2 * f
    local T = {}
    for r = 1, R + 1 do
        local row = {}
        for c = 1, rhs do row[c] = 0 end
        T[r] = row
    end
    local basis = {}
    for k = 1, f do
        local i = F[k]
        local row = T[k]
        local Si = S[i]
        for j = 1, n do row[j] = -Si[j] end
        row[n + k] = 1
        row[n + f + k] = 1
        basis[k] = n + f + k
        local cap = T[f + k]
        cap[n + k] = 1
        cap[n + 2 * f + k] = 1
        cap[rhs] = 1
        basis[f + k] = n + 2 * f + k
        T[R + 1][n + k] = -1
    end

    local obj = T[R + 1]
    local max_iter = 2000 + 50 * N
    local finished = false
    -- Dantzig pricing with a largest-pivot tie-break is the numerically safe default;
    -- every row of block 1 has a zero right-hand side, so the walk is heavily
    -- degenerate, and after a run of non-improving pivots the rule falls back to
    -- Bland's (lowest index in, lowest basis index out), which cannot cycle.
    local stalled, bland = 0, bland_only
    local last_value = 0
    local banned = {}
    for _ = 1, max_iter do
        -- sum t cannot exceed f: once every t sits at its cap the answer is final.
        if obj[rhs] >= f - 1e-9 then finished = true; break end
        local enter
        if bland then
            for c = 1, N do
                if obj[c] < -COST_EPS and not banned[c] then enter = c; break end
            end
        else
            local best = -COST_EPS
            for c = 1, N do
                if obj[c] < best and not banned[c] then best, enter = obj[c], c end
            end
        end
        if not enter then finished = true; break end

        local min_ratio = math.huge
        for r = 1, R do
            local a = T[r][enter]
            if a > pivot_eps then
                local ratio = T[r][rhs] / a
                if ratio < min_ratio then min_ratio = ratio end
            end
        end
        if min_ratio == math.huge then
            -- The objective is bounded, so an improving column with no usable pivot
            -- is round-off in its reduced cost (or in its entries): set it aside.
            banned[enter] = true
            goto continue_iteration
        end

        local leave
        if bland then
            local leave_basis = math.huge
            for r = 1, R do
                local a = T[r][enter]
                if a > pivot_eps then
                    local ratio = T[r][rhs] / a
                    if ratio <= min_ratio + 1e-12 and basis[r] < leave_basis then
                        leave, leave_basis = r, basis[r]
                    end
                end
            end
        else
            local best_pivot = 0
            for r = 1, R do
                local a = T[r][enter]
                if a > pivot_eps then
                    local ratio = T[r][rhs] / a
                    if ratio <= min_ratio + 1e-12 and a > best_pivot then
                        leave, best_pivot = r, a
                    end
                end
            end
        end

        local prow = T[leave]
        local piv = prow[enter]
        for c = 1, rhs do prow[c] = prow[c] / piv end
        prow[enter] = 1
        for r = 1, R + 1 do
            if r ~= leave then
                local row = T[r]
                local factor = row[enter]
                if factor ~= 0 then
                    for c = 1, rhs do row[c] = row[c] - factor * prow[c] end
                    row[enter] = 0
                end
            end
        end
        basis[leave] = enter
        -- Right-hand sides are non-negative by construction; clamp the round-off.
        for r = 1, R do
            if T[r][rhs] < 0 then T[r][rhs] = 0 end
        end

        do
            local value = obj[rhs]
            if value > last_value + 1e-9 then
                last_value, stalled, bland = value, 0, bland_only
            else
                stalled = stalled + 1
                if stalled > 30 + R then bland = true end
            end
        end
        ::continue_iteration::
    end

    -- Read the primal (x, t) and the dual potential p.
    local x, t = {}, {}
    for j = 1, n do x[j] = 0 end
    for k = 1, f do t[k] = 0 end
    for r = 1, R do
        local b = basis[r]
        local v = T[r][rhs]
        if b <= n then x[b] = v elseif b <= n + f then t[b - n] = v end
    end
    -- Certificates, on the equilibrated matrix. The witness x is valid when it
    -- keeps every constrained row non-negative; the potential p is valid when it
    -- is non-negative and destroyed by every column. Each row then needs exactly
    -- one of the two: net >= 1/2 under a valid witness (producible) or p >= 1/2
    -- under a valid potential (not producible). A run that stops early because
    -- every t reached its cap has no optimal duals, and needs none.
    local primal_ok = true
    local net = {}
    for k = 1, f do
        local Si = S[F[k]]
        local sum = 0
        for j = 1, n do sum = sum + Si[j] * x[j] end
        net[k] = sum
        if sum < -FEAS_TOL then primal_ok = false end
    end
    local dual_ok = finished
    local p = {}
    for k = 1, f do
        p[k] = obj[n + f + k]
        if p[k] < -FEAS_TOL then dual_ok = false end
    end
    if dual_ok then
        for j = 1, n do
            local dot = 0
            for k = 1, f do dot = dot + S[F[k]][j] * p[k] end
            if dot > FEAS_TOL then dual_ok = false; break end
        end
    end
    local shown_producible, shown_blocked, guess = {}, {}, {}
    for k = 1, f do
        local i = F[k]
        if primal_ok and net[k] >= 0.5 then shown_producible[i] = true end
        if dual_ok and p[k] >= 0.5 then shown_blocked[i] = true end
        if t[k] > 0.5 then guess[i] = true end
    end
    local why = (not finished) and "unfinished" or (not primal_ok) and "primal" or (not dual_ok) and "dual" or "gap"
    return shown_producible, shown_blocked, guess, why
end

---One cone query with its certificates. A dense tableau can lose accuracy on the
---widest-ranging line sets, so the query is attempted under several pivoting
---strategies (looser / stricter pivot threshold, then pure Bland) and the first
---attempt whose own witness and potential cover every row exactly once wins.
---Certificates of different attempts are deliberately not mixed: with yields
---down to 1e-5 in real recipe data, a witness that passes the tolerance while
---cheating a blocked row by a hair does occur, and only the potential of the
---same basis exposes it. `st.uncertified` counts the queries no attempt could
---certify; those fall back to the first attempt's reading.
---@param st EssentialDenseStructure
---@param free table<integer, true>
---@return table<integer, true> producible
---@return boolean certified
local function cone_query(st, free)
    st.queries = st.queries + 1
    local m = #st.rows
    local first_guess, first_why
    for _, strategy in ipairs(STRATEGIES) do
        local shown_producible, shown_blocked, guess, why = cone_attempt(st, free, strategy[1], strategy[2])
        local complete = true
        for i = 1, m do
            if not free[i] and (shown_producible[i] == nil) == (shown_blocked[i] == nil) then complete = false; break end
        end
        if complete then return shown_producible, true end
        if not first_guess then first_guess, first_why = guess, why end
    end
    st.uncertified = st.uncertified + 1
    st.fail_reasons = st.fail_reasons or {}
    st.fail_reasons[first_why or "?"] = (st.fail_reasons[first_why or "?"] or 0) + 1
    return first_guess, false
end

M.cone_query = cone_query

-- Supports are handled as sorted index arrays with a string key for memoization.
local function set_key(list)
    return table.concat(list, ",")
end

local function to_list(set)
    local list = {}
    for i in pairs(set) do list[#list + 1] = i end
    table.sort(list)
    return list
end

local function to_set(list)
    local set = {}
    for _, i in ipairs(list) do set[i] = true end
    return set
end

---@class EssentialFinder
---@field st EssentialDenseStructure
---@field budget integer
---@field N0 integer[] Rows not producible from raws alone (the maximal support).
---@field atoms integer[][] Minimal supports found so far.

---Thrown (as a table) when the query budget runs out.
local BUDGET = { budget_exceeded = true }

---@param st EssentialDenseStructure
---@param budget integer? Maximum cone queries (default 6000).
---@return EssentialFinder
function M.finder(st, budget)
    local self = { st = st, budget = budget or 6000, memo = {}, atoms = {}, atom_keys = {}, fail = {} }
    local m = #st.rows

    ---The maximal support of potentials vanishing off `support` and at `drop`:
    ---everything in `support` minus `drop` that is still not producible.
    local function step(support, drop)
        local key = set_key(support) .. "|" .. tostring(drop or 0)
        local hit = self.memo[key]
        if hit then return hit end
        if st.queries >= self.budget then error(BUDGET) end
        local free = {}
        for i = 1, m do free[i] = true end
        for _, i in ipairs(support) do free[i] = nil end
        if drop then free[drop] = true end
        local producible = cone_query(st, free)
        local out = {}
        for _, i in ipairs(support) do
            if i ~= drop and not producible[i] then out[#out + 1] = i end
        end
        self.memo[key] = out
        return out
    end
    self.step = step

    local all = {}
    for i = 1, m do all[i] = i end
    self.N0 = step(all, nil)

    ---Walk down from a support to some minimal support inside it.
    local function descend(support)
        local essential = {}
        while true do
            local moved = false
            for _, j in ipairs(support) do
                if not essential[j] then
                    local smaller = step(support, j)
                    if #smaller > 0 then
                        support = smaller
                        moved = true
                        break
                    end
                    essential[j] = true
                end
            end
            if not moved then return support end
        end
    end
    self.descend = descend

    local function add_atom(atom)
        local key = set_key(atom)
        if not self.atom_keys[key] then
            self.atom_keys[key] = true
            self.atoms[#self.atoms + 1] = atom
        end
        return atom
    end

    local function contains_all(support_set, atom)
        for _, i in ipairs(atom) do
            if not support_set[i] then return false end
        end
        return true
    end

    ---An atom containing row i inside `support`, or nil when none exists. An atom
    ---cannot contain another atom, so when dropping i leaves a non-empty support
    ---(holding some atom a2 without i), the atom we look for must miss a member of
    ---a2: branch on which one.
    local function atom_containing(i, support)
        local sset = to_set(support)
        if not sset[i] then return nil end
        local fkey = i .. "|" .. set_key(support)
        if self.fail[fkey] then return nil end
        for _, atom in ipairs(self.atoms) do
            if contains_all(sset, atom) then
                for _, k in ipairs(atom) do if k == i then return atom end end
            end
        end
        local without = step(support, i)
        if #without == 0 then
            return add_atom(descend(support))
        end
        local wset = to_set(without)
        local a2
        for _, atom in ipairs(self.atoms) do
            if contains_all(wset, atom) then a2 = atom; break end
        end
        if not a2 then a2 = add_atom(descend(without)) end
        for _, j in ipairs(a2) do
            local smaller = step(support, j)
            local found = atom_containing(i, smaller)
            if found then return found end
        end
        self.fail[fkey] = true
        return nil
    end
    self.atom_containing = function(i) return atom_containing(i, self.N0) end

    return self
end

---@class EssentialResult
---@field rows string[]
---@field nonproducible table<string, true> Not producible from raws alone.
---@field essential table<string, true> Union of the atoms (legitimate import / dump candidates).
---@field derived table<string, true> Every other intermediate.
---@field atoms string[][] Atoms as sorted material-key lists (those found while covering; complete with all_atoms).
---@field queries integer
---@field uncertified integer
---@field complete boolean False when the query budget ran out (essential is then a subset).

---Classify every intermediate of a line set.
---@param constraints Constraint[]
---@param lines NormalizedProductionLine[]
---@param opts { sign: number?, budget: integer?, all_atoms: boolean? }?
---@return EssentialResult
function M.classify(constraints, lines, opts)
    opts = opts or {}
    local problem = create_problem.create_problem("essential", constraints, lines, nil, M.OPTS)
    local st = M.structure(problem, opts.sign)
    local finder
    local complete = true
    local ok, err = pcall(function()
        finder = M.finder(st, opts.budget)
        local covered = {}
        for _, i in ipairs(finder.N0) do
            if not covered[i] then
                finder.atom_containing(i)
                for _, atom in ipairs(finder.atoms) do
                    for _, k in ipairs(atom) do covered[k] = true end
                end
            end
        end
        if opts.all_atoms then
            -- Complete the list: look for a support holding no known atom.
            local function search(support, seen)
                local key = set_key(support)
                if #support == 0 or seen[key] then return nil end
                seen[key] = true
                local sset = to_set(support)
                local inside
                for _, atom in ipairs(finder.atoms) do
                    local all_in = true
                    for _, k in ipairs(atom) do if not sset[k] then all_in = false; break end end
                    if all_in then inside = atom; break end
                end
                if not inside then return finder.descend(support) end
                for _, j in ipairs(inside) do
                    local found = search(finder.step(support, j), seen)
                    if found then return found end
                end
                return nil
            end
            while true do
                local found = search(finder.N0, {})
                if not found then break end
                local key = set_key(found)
                if finder.atom_keys[key] then break end
                finder.atom_keys[key] = true
                finder.atoms[#finder.atoms + 1] = found
            end
        end
    end)
    if not ok then
        if type(err) == "table" and err.budget_exceeded then complete = false else error(err, 0) end
    end

    local result = {
        rows = st.rows, nonproducible = {}, essential = {}, derived = {}, atoms = {},
        queries = st.queries, uncertified = st.uncertified, complete = complete,
        fail_reasons = st.fail_reasons,
    }
    if finder then
        for _, i in ipairs(finder.N0 or {}) do result.nonproducible[st.rows[i]] = true end
        for _, atom in ipairs(finder.atoms) do
            local names = {}
            for _, i in ipairs(atom) do
                names[#names + 1] = st.rows[i]
                result.essential[st.rows[i]] = true
            end
            result.atoms[#result.atoms + 1] = names
        end
    end
    for _, key in ipairs(st.rows) do
        if not result.essential[key] then result.derived[key] = true end
    end
    table.sort(result.atoms, function(a, b)
        if #a ~= #b then return #a < #b end
        return table.concat(a, ",") < table.concat(b, ",")
    end)
    return result
end

---Materials whose import hatch can be removed without losing feasibility: every
---derived row when the search completed; otherwise only the rows producible from
---raws alone, which is a sound subset however far the search got.
---@param result EssentialResult
---@return table<string, true>
function M.gated(result)
    if result.complete then return result.derived end
    local gated = {}
    for _, key in ipairs(result.rows) do
        if not result.nonproducible[key] then gated[key] = true end
    end
    return gated
end

return M
