-- LP-free (static) feasibility decision for a create_problem build in
-- standard form (Ax = b, x >= 0; inequalities carry explicit slack columns).
--
-- Shipped use: the sparse-placement prune (manage/pre_solve.lua
-- M.placement_step) asks "closing this escape -- still feasible?" for every
-- opening it placed. This module answers the same question WITHOUT a Phase-I
-- solve for the large share of queries it can close in linear/closed form,
-- and reports "undecided" for the rest (which then pay the LP). The verdict is
-- a mathematical fact, independent of table iteration order (an order-
-- dependence bug in the research prototype was fixed; the port preserves it),
-- so it is multiplayer-deterministic: every client computes the same keep/drop
-- and writes the same solution.placement. The research provenance and corpus
-- validation live in tests/research/lpneed_static.lua + probe_batch_static.lua
-- (project_lpneed_classification / project_batch_static_acceleration).
--
-- The decision runs in three tiers; the tier that closes the verdict is the
-- classification the research is after ("which necessity questions need an
-- LP and which do not"):
--   tier 1  PROPAGATION -- single-row-column projection (turns slack/escape
--           columns into row senses), weighted union-find over 2-live
--           b=0 equality rows (rigid ratio chains; a ratio conflict or a
--           same-sign row zeroes the component against its floors), and
--           1-live row bounds. Linear passes, no linear algebra.
--   tier 2  ELIMINATION -- Gaussian elimination on the residual equality
--           rows. Nullity 0 = unique solution, check signs/bounds;
--           nullity 1 = one free parameter, intersect the interval every
--           bound and residual inequality row imposes on it. Closed form,
--           still no optimization.
--   tier 3  nullity >= 2 -- the verdict is a genuine cone-intersection
--           question; the module answers "undecided" and reports the
--           residual dimensions. This is the class where a Phase-I LP is
--           irreplaceable.
--
-- Soundness contract: "infeasible" and "feasible" verdicts must agree with
-- the Phase-I oracle; "undecided" is the only allowed cop-out. The fixture
-- probe (probe_lpneed_fixture.lua) and the corpus probe pin this.
--
-- The module never parses variable-key strings (CLAUDE.md): it walks
-- problem.primals / problem.duals / problem.subject_terms generically, so
-- window rows, forcerec floors, target anchors and escapes all enter as
-- what they are -- rows and nonnegative columns.
local M = {}

local INF = math.huge

---@class LpneedResult
---@field verdict "infeasible"|"feasible"|"undecided"
---@field tier integer 1|2|3 (tier that closed -- 3 = undecided)
---@field reason string
---@field nullity integer? residual nullity (tier >= 2)
---@field res_rows integer? residual equality rows fed to elimination
---@field res_vars integer? residual variables fed to elimination
---@field passes integer propagation passes run

-- ---------------------------------------------------------------------------
-- Weighted union-find: col = weight * scalar(root), weight > 0.
-- ---------------------------------------------------------------------------
local function uf_new()
    return { parent = {}, weight = {}, size = {} }
end
local function uf_find(uf, x)
    local p = uf.parent[x]
    if p == nil then return x, 1 end
    local root, w = uf_find(uf, p)
    -- path compress
    local wx = uf.weight[x] * w
    uf.parent[x] = root
    uf.weight[x] = wx
    return root, wx
end
---Link a = ratio * b (ratio > 0). Returns "ok" | "conflict" | "same".
local function uf_union(uf, a, b, ratio, tol)
    local ra, wa = uf_find(uf, a)
    local rb, wb = uf_find(uf, b)
    if ra == rb then
        -- existing: a = wa*t, b = wb*t; claim a = ratio*b -> wa = ratio*wb
        local claim = ratio * wb
        if math.abs(wa - claim) <= tol * math.max(math.abs(wa), math.abs(claim)) then
            return "same"
        end
        return "conflict"
    end
    -- a = ratio*b: wa*t_ra = ratio*wb*t_rb -> t_ra = (ratio*wb/wa) * t_rb
    uf.parent[ra] = rb
    uf.weight[ra] = ratio * wb / wa
    uf.size[rb] = (uf.size[rb] or 1) + (uf.size[ra] or 1)
    return "ok"
end

-- ---------------------------------------------------------------------------
-- The decision.
-- ---------------------------------------------------------------------------
---@param problem Problem A finished build (create_problem [+ floors]); costs ignored.
---@param opts {free_rows: table<string, true>?}? free_rows = duals to treat
---as unconstrained (dropped). The corpus probe passes the rows whose Phase-I
---artificials the shipped pipeline IGNORES (everything that is neither a
---violation-group variant row nor target machinery nor a floor), so the
---static question matches the pipeline's "mapped art only" verdict.
---@return LpneedResult
function M.decide(problem, opts)
    local EPS = 1e-9
    local free_rows = (opts and opts.free_rows) or {}
    local trace = opts and opts.trace
    local function tr(...)
        if trace then trace[#trace + 1] = table.concat({...}, " ") end
    end

    -- Load rows (duals) and columns (primals); drop terms whose dual does
    -- not exist (create_problem writes speculative vk.limit terms that the
    -- matrix generation would drop the same way). Rows are equilibrated by
    -- their largest |coefficient| so tolerances are scale-free.
    local rows = {} ---@type table<string, {b: number, sense: string, terms: table<string, number>}>
    local row_keys = {}
    for key, dual in pairs(problem.duals) do
        if not free_rows[key] then
            rows[key] = { b = dual.limit or 0, sense = "eq", terms = {} }
            row_keys[#row_keys + 1] = key
        end
    end
    table.sort(row_keys)
    local col_rows = {} ---@type table<string, table<string, true>>
    local col_keys = {}
    for key in pairs(problem.primals) do
        col_keys[#col_keys + 1] = key
        col_rows[key] = {}
    end
    table.sort(col_keys)
    for _, ckey in ipairs(col_keys) do
        for row, coefficient in pairs(problem.subject_terms[ckey] or {}) do
            if rows[row] and coefficient ~= 0 then
                rows[row].terms[ckey] = coefficient
                col_rows[ckey][row] = true
            end
        end
    end
    for _, rkey in ipairs(row_keys) do
        local r = rows[rkey]
        local m = 0
        for _, c in pairs(r.terms) do
            local a = math.abs(c)
            if a > m then m = a end
        end
        if m > 0 and m ~= 1 then
            for ckey, c in pairs(r.terms) do r.terms[ckey] = c / m end
            r.b = r.b / m
        end
    end

    local uf = uf_new()
    local fixed = {} ---@type table<string, number> col -> value
    local lb, ub = {}, {} ---@type table<string, number> ROOT scalar bounds
    local dropped_row = {} ---@type table<string, true>
    local dropped_col = {} ---@type table<string, true>
    -- closed_cols: primal keys treated as absent (e.g. the escapes of closed
    -- violation groups) so an enumeration probe can reuse ONE build across
    -- combos instead of rebuilding with hatch/sink excludes every time.
    if opts and opts.closed_cols then
        for key in pairs(opts.closed_cols) do dropped_col[key] = true end
    end

    local function root_bounds(root)
        return lb[root] or 0, ub[root] or INF
    end

    ---Effective form of a row over component roots: map root -> coefficient,
    ---plus the constant moved to b. nil if the row is dropped.
    local function effective(rkey)
        local r = rows[rkey]
        local eff, b = {}, r.b
        for ckey, c in pairs(r.terms) do
            if not dropped_col[ckey] then
                if fixed[ckey] ~= nil then
                    b = b - c * fixed[ckey]
                else
                    local root, w = uf_find(uf, ckey)
                    if fixed[root] ~= nil then
                        b = b - c * w * fixed[root]
                    else
                        eff[root] = (eff[root] or 0) + c * w
                    end
                end
            end
        end
        -- cancelled coefficients are dust
        local live = {}
        local n = 0
        for root, c in pairs(eff) do
            if math.abs(c) > EPS then
                live[root] = c
                n = n + 1
            end
        end
        return live, b, n
    end

    ---Fix a component scalar to a value; every member col >= 0 holds by
    ---weight > 0. Returns error string or nil.
    local function fix_root(root, value)
        local l, u = root_bounds(root)
        if value < -EPS then return "forced_negative" end
        if value < l - EPS or value > u + EPS then return "floor_conflict" end
        fixed[root] = math.max(value, 0)
        return nil
    end

    local function tighten(root, newlb, newub)
        local l, u = root_bounds(root)
        if newlb and newlb > l then l = newlb end
        if newub and newub < u then u = newub end
        lb[root], ub[root] = l, u
        if l > u + EPS then return "bound_conflict" end
        if fixed[root] and (fixed[root] < l - EPS or fixed[root] > u + EPS) then
            return "floor_conflict"
        end
        return nil
    end

    -- ---------------- tier 1: propagation ----------------
    local passes = 0
    local verdict_reason = nil
    local verdict_row = nil
    while true do
        passes = passes + 1
        local fired = false

        -- (1) single-row column projection: a live column incident to
        -- exactly one live row, with default bounds, projects out and
        -- relaxes the row's sense.
        for _, ckey in ipairs(col_keys) do
            if not dropped_col[ckey] and fixed[ckey] == nil then
                local root, w = uf_find(uf, ckey)
                if fixed[root] == nil then
                    -- component-level incidence: rows any member touches
                    local live_rows, nlive = nil, 0
                    -- cheap path: this col's own rows; correctness needs the
                    -- whole component's rows, so only project TRUE singleton
                    -- components. "root == ckey" alone is NOT enough: a
                    -- component ROOT passes that test while other columns are
                    -- linked into it, and projecting it would pretend the
                    -- shared component scalar can absorb a row on its own
                    -- (found as an order-dependent false-feasible on the
                    -- corpus: a rigid-loop root projected out of a
                    -- temperature-window row).
                    if root == ckey and (uf.size[ckey] or 1) == 1 then
                        local sole
                        for rkey in pairs(col_rows[ckey]) do
                            if not dropped_row[rkey] then
                                -- the row may have cancelled this col via
                                -- another member; check effective presence
                                local livef = effective(rkey)
                                if livef[root] then
                                    nlive = nlive + 1
                                    sole = rkey
                                    if nlive > 1 then break end
                                end
                            end
                        end
                        local l, u = root_bounds(root)
                        if nlive <= 1 and u == INF then
                            if nlive == 0 then
                                tr("dropcol0", ckey)
                                dropped_col[ckey] = true
                                fired = true
                            else
                                local livef, b = effective(sole)
                                local a = livef[root]
                                local r = rows[sole]
                                -- project: exists t in [l, inf): rest + a*t SENSE b
                                local newb = b - a * l
                                if r.sense == "eq" then
                                    r.sense = a > 0 and "le" or "ge"
                                elseif (r.sense == "ge" and a > 0) or (r.sense == "le" and a < 0) then
                                    r.sense = "free"
                                end
                                -- write back: remove col, adjust b in ORIGINAL scale
                                -- (effective() already folded fixes into b; rows store
                                -- original terms, so emulate by moving the col's term
                                -- into a b shift on the stored row)
                                local c_orig = r.terms[ckey]
                                r.terms[ckey] = nil
                                r.b = r.b - (c_orig or 0) * 0 -- col contributes via root only when l>0:
                                -- stored-term removal loses a*l; keep senses exact by
                                -- shifting r.b when l > 0 (a is effective = c_orig here
                                -- since singleton component, weight 1)
                                if l > 0 and c_orig then r.b = r.b - c_orig * l end
                                tr("project", ckey, "from", sole, "a=" .. tostring(a), "sense->" .. r.sense, "l=" .. tostring(l))
                                dropped_col[ckey] = true
                                if r.sense == "free" then dropped_row[sole] = true end
                                fired = true
                            end
                        end
                    end
                end
            end
        end

        -- (2) row rules on effective forms
        for _, rkey in ipairs(row_keys) do
            if not dropped_row[rkey] then
                local r = rows[rkey]
                local live, b, n = effective(rkey)
                if n == 0 then
                    local bad
                    if r.sense == "eq" then bad = math.abs(b) > EPS
                    elseif r.sense == "ge" then bad = b > EPS
                    elseif r.sense == "le" then bad = b < -EPS
                    else bad = false end
                    if bad then
                        verdict_reason = "empty_row"
                        verdict_row = rkey
                        break
                    end
                    tr("emptyrow", rkey)
                    dropped_row[rkey] = true
                    fired = true
                elseif n == 1 then
                    local root, a = next(live)
                    local err
                    if r.sense == "eq" then
                        err = fix_root(root, b / a)
                    elseif (r.sense == "ge" and a > 0) or (r.sense == "le" and a < 0) then
                        err = tighten(root, b / a, nil)
                    elseif (r.sense == "ge" and a < 0) or (r.sense == "le" and a > 0) then
                        err = tighten(root, nil, b / a)
                    end
                    if err then
                        verdict_reason = err
                        verdict_row = rkey
                        break
                    end
                    tr("onelive", rkey, r.sense, "root=" .. tostring((next(live))), "a=" .. tostring(select(2, next(live))), "b=" .. tostring(b))
                    dropped_row[rkey] = true
                    fired = true
                elseif n == 2 and r.sense == "eq" and math.abs(b) <= EPS then
                    local r1, a1 = next(live)
                    local r2, a2 = next(live, r1)
                    if a1 * a2 < 0 then
                        -- a1*t1 + a2*t2 = 0 -> t1 = (-a2/a1) * t2, ratio > 0
                        local st = uf_union(uf, r1, r2, -a2 / a1, EPS)
                        if st == "conflict" then
                            -- component forced to zero: t1 = t2 = 0
                            local e1 = fix_root(select(1, uf_find(uf, r1)), 0)
                            if e1 then
                                verdict_reason = "ratio_conflict_floor"
                                verdict_row = rkey
                                break
                            end
                        elseif st == "ok" then
                            -- merge bounds onto the surviving root
                            local nr, nw1 = uf_find(uf, r1)
                            local _, nw2 = uf_find(uf, r2)
                            -- old bounds were on r1/r2 as roots: t_old = w * t_new
                            local function carry(oldroot, w)
                                local l, u = lb[oldroot], ub[oldroot]
                                lb[oldroot], ub[oldroot] = nil, nil
                                local err
                                if l and l > 0 then err = tighten(nr, l / w, nil) end
                                if not err and u and u < INF then err = tighten(nr, nil, u / w) end
                                return err
                            end
                            local err = (r1 ~= nr) and carry(r1, nw1) or nil
                            if not err and r2 ~= nr then err = carry(r2, nw2) end
                            if err then
                                verdict_reason = err
                                verdict_row = rkey
                                break
                            end
                        end
                        tr("uflink", rkey)
                        dropped_row[rkey] = true
                        fired = true
                    else
                        -- same sign, b = 0 -> both zero
                        local e1 = fix_root(r1, 0)
                        local e2 = not e1 and fix_root(r2, 0) or nil
                        if e1 or e2 then
                            verdict_reason = e1 or e2
                            verdict_row = rkey
                            break
                        end
                        tr("samesign0", rkey)
                        dropped_row[rkey] = true
                        fired = true
                    end
                end
            end
        end
        if verdict_reason then
            return { verdict = "infeasible", tier = 1, reason = verdict_reason,
                detail = verdict_row, passes = passes }
        end
        if not fired then break end
        if passes > 10000 then break end
    end

    -- collect residual
    local res_rows = {} ---@type {key: string, live: table<string, number>, b: number, sense: string}[]
    local var_set = {}
    for _, rkey in ipairs(row_keys) do
        if not dropped_row[rkey] then
            local live, b, n = effective(rkey)
            if n > 0 then
                res_rows[#res_rows + 1] = { key = rkey, live = live, b = b, sense = rows[rkey].sense }
                for root in pairs(live) do var_set[root] = true end
            end
        end
    end
    if #res_rows == 0 then
        -- nothing binds; every free component can sit anywhere in [lb, ub]
        -- (tighten() already rejected empty boxes)
        return { verdict = "feasible", tier = 1, reason = "propagated", passes = passes }
    end

    -- ---------------- tier 2: per-component elimination ----------------
    -- Residual rows sharing no variable are independent subproblems: decide
    -- each on its own (single row = exact interval arithmetic; otherwise
    -- Gaussian elimination, nullity <= 1 closes in closed form). The system
    -- verdict: any component infeasible -> infeasible; else any undecided ->
    -- undecided; else feasible.
    local comp_uf = {} ---@type table<string, string> var -> comp root
    local function cfind(v)
        local p = comp_uf[v]
        if p == nil or p == v then return v end
        local r = cfind(p)
        comp_uf[v] = r
        return r
    end
    for _, rr in ipairs(res_rows) do
        local first
        for root in pairs(rr.live) do
            if not first then
                first = cfind(root)
            else
                local r = cfind(root)
                if r ~= first then comp_uf[r] = first end
            end
        end
    end
    local comp_rows = {} ---@type table<string, table[]>
    for _, rr in ipairs(res_rows) do
        local root = cfind((next(rr.live)))
        local list = comp_rows[root]
        if not list then
            list = {}
            comp_rows[root] = list
        end
        list[#list + 1] = rr
    end
    local comp_keys = {}
    for k in pairs(comp_rows) do comp_keys[#comp_keys + 1] = k end
    table.sort(comp_keys)

    ---Decide one component. Returns verdict, reason, nullity.
    local function decide_component(rlist)
        local var_seen, vars = {}, {}
        for _, rr in ipairs(rlist) do
            for root in pairs(rr.live) do
                if not var_seen[root] then
                    var_seen[root] = true
                    vars[#vars + 1] = root
                end
            end
        end
        table.sort(vars)
        local vidx = {}
        for i, v in ipairs(vars) do vidx[v] = i end
        local nv = #vars

        -- single row: interval arithmetic is exact
        if #rlist == 1 then
            local rr = rlist[1]
            local slo, shi = 0, 0
            for root, c in pairs(rr.live) do
                local l, u = root_bounds(root)
                if c > 0 then
                    slo = slo + c * l
                    shi = (shi == INF or u == INF) and INF or shi + c * u
                else
                    shi = shi + c * l
                    slo = (slo == -INF or u == INF) and -INF or slo + c * u
                end
            end
            local ok
            if rr.sense == "eq" then
                ok = rr.b >= slo - EPS and rr.b <= shi + EPS
            elseif rr.sense == "ge" then
                ok = shi >= rr.b - EPS
            elseif rr.sense == "le" then
                ok = slo <= rr.b + EPS
            else
                ok = true
            end
            if ok then return "feasible", "row_interval", nil end
            return "infeasible", "row_interval_empty", nil
        end

        -- Gaussian on the component's equality rows
        local A, rhs, ineq = {}, {}, {}
        for _, rr in ipairs(rlist) do
            if rr.sense == "eq" then
                local rowv = {}
                for j = 1, nv do rowv[j] = 0 end
                for root, c in pairs(rr.live) do rowv[vidx[root]] = c end
                A[#A + 1] = rowv
                rhs[#A] = rr.b
            elseif rr.sense ~= "free" then
                ineq[#ineq + 1] = rr
            end
        end
        local m = #A
        local rank = 0
        local pivot_col_of = {}
        for col = 1, nv do
            if rank >= m then break end
            local best, besti = 0, nil
            for i = rank + 1, m do
                local a = math.abs(A[i][col])
                if a > best then best, besti = a, i end
            end
            if best > EPS then
                rank = rank + 1
                A[rank], A[besti] = A[besti], A[rank]
                rhs[rank], rhs[besti] = rhs[besti], rhs[rank]
                local piv = A[rank][col]
                for j = col, nv do A[rank][j] = A[rank][j] / piv end
                rhs[rank] = rhs[rank] / piv
                for i = 1, m do
                    if i ~= rank then
                        local f = A[i][col]
                        if math.abs(f) > 0 then
                            for j = col, nv do A[i][j] = A[i][j] - f * A[rank][j] end
                            rhs[i] = rhs[i] - f * rhs[rank]
                        end
                    end
                end
                pivot_col_of[rank] = col
            end
        end
        for i = rank + 1, m do
            if math.abs(rhs[i]) > EPS then
                return "infeasible", "gauss_inconsistent", nv - rank
            end
        end
        local nullity = nv - rank
        local function bounds_of(i)
            return root_bounds(vars[i])
        end

        if nullity == 0 then
            local x = {}
            for i = 1, rank do x[pivot_col_of[i]] = rhs[i] end
            for i = 1, nv do
                local l, u = bounds_of(i)
                local v = x[i] or 0
                if v < l - EPS or v > u + EPS or v < -EPS then
                    return "infeasible", "unique_out_of_bounds", 0
                end
            end
            for _, rr in ipairs(ineq) do
                local s = -rr.b
                for root, c in pairs(rr.live) do s = s + c * (x[vidx[root]] or 0) end
                if (rr.sense == "ge" and s < -EPS) or (rr.sense == "le" and s > EPS) then
                    return "infeasible", "unique_ineq_violated", 0
                end
            end
            return "feasible", "nullity0", 0
        end

        if nullity == 1 then
            local freecol = nil
            local ispivot = {}
            for i = 1, rank do ispivot[pivot_col_of[i]] = true end
            for j = 1, nv do
                if not ispivot[j] then freecol = j break end
            end
            local x0, d = {}, {}
            for j = 1, nv do x0[j], d[j] = 0, 0 end
            d[freecol] = 1
            for i = 1, rank do
                x0[pivot_col_of[i]] = rhs[i]
                d[pivot_col_of[i]] = -A[i][freecol]
            end
            local zlo, zhi = -INF, INF
            local function clamp(lo, hi)
                if lo and lo > zlo then zlo = lo end
                if hi and hi < zhi then zhi = hi end
            end
            for j = 1, nv do
                local l, u = bounds_of(j)
                if math.abs(d[j]) <= EPS then
                    if x0[j] < l - EPS or x0[j] > u + EPS then
                        return "infeasible", "interval_empty", 1
                    end
                elseif d[j] > 0 then
                    clamp((l - x0[j]) / d[j], u < INF and (u - x0[j]) / d[j] or nil)
                else
                    clamp(u < INF and (u - x0[j]) / d[j] or nil, (l - x0[j]) / d[j])
                end
            end
            for _, rr in ipairs(ineq) do
                local s0, sd = -rr.b, 0
                for root, c in pairs(rr.live) do
                    local j = vidx[root]
                    s0 = s0 + c * x0[j]
                    sd = sd + c * d[j]
                end
                if math.abs(sd) <= EPS then
                    if (rr.sense == "ge" and s0 < -EPS) or (rr.sense == "le" and s0 > EPS) then
                        return "infeasible", "interval_empty", 1
                    end
                elseif rr.sense == "ge" then
                    if sd > 0 then clamp(-s0 / sd, nil) else clamp(nil, -s0 / sd) end
                elseif rr.sense == "le" then
                    if sd > 0 then clamp(nil, -s0 / sd) else clamp(-s0 / sd, nil) end
                end
            end
            if zlo > zhi + EPS then
                return "infeasible", "interval_empty", 1
            end
            return "feasible", "nullity1", 1
        end

        return "undecided", "nullity_" .. nullity, nullity
    end

    local worst_nullity, n_und = 0, 0
    local total_vars = 0
    for _ in pairs(var_set) do total_vars = total_vars + 1 end
    local total_rows = #res_rows
    local und_reason = nil
    local und_comp = nil
    for _, ck in ipairs(comp_keys) do
        local verdict, reason, nullity = decide_component(comp_rows[ck])
        if verdict == "infeasible" then
            return { verdict = "infeasible", tier = 2, reason = reason,
                nullity = nullity, res_rows = total_rows, res_vars = total_vars, passes = passes }
        elseif verdict == "undecided" then
            n_und = n_und + 1
            if (nullity or 0) > worst_nullity then
                worst_nullity = nullity or 0
                und_reason = reason
                und_comp = comp_rows[ck]
            end
        end
    end
    if n_und > 0 then
        -- ---------------- tier 3: cone intersection = LP territory ----------------
        local residual = nil
        if opts and opts.want_residual and und_comp then
            residual = {}
            for _, rr in ipairs(und_comp) do
                local parts = {}
                for root, c in pairs(rr.live) do parts[#parts + 1] = ("%+.4g*%s"):format(c, root) end
                table.sort(parts)
                residual[#residual + 1] = ("%s %s %s = %.4g"):format(rr.key, rr.sense, table.concat(parts, " "), rr.b)
            end
        end
        return { verdict = "undecided", tier = 3, reason = und_reason or "nullity_?",
            nullity = worst_nullity, res_rows = total_rows, res_vars = total_vars, passes = passes,
            residual = residual }
    end
    return { verdict = "feasible", tier = 2, reason = "components",
        nullity = worst_nullity, res_rows = total_rows, res_vars = total_vars, passes = passes }
end

return M
