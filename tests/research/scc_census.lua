---@diagnostic disable: undefined-global
-- SCC intrinsic-feasibility census + P2 partition predictor, as a reusable
-- module (the per-SCC drive of probe_scc_class_auto.lua / probe_partition_pred
-- lifted out of the print loop so a placement pipeline can consume it).
--
-- Given an SCC's violation-group bases and two feasibility callbacks -- a
-- static tier-1/2 decision and a dust-safe LP oracle -- it returns:
--   * min_keep  the intrinsic minimum number of elastics the SCC needs,
--   * witness   ONE concrete minimal element (a base-list of size min_keep),
--   * class     the P2 verdict ("I(2x2)" partition, "mk0", "mk1(n)",
--               "overlap", "dblfail", "V(broken)", or a budget stub),
--   * blocks    for a Class-I partition, the interchangeable-alternative
--               blocks (base-lists), one per witness member; nil otherwise.
--
-- The static/oracle split is the whole speed story (project_lpneed_
-- classification): infeasible keep-combos are proven by propagation, only the
-- feasible boundary pays the LP. Every "feasible" verdict the module acts on
-- is oracle-backed, so witness/blocks are LP-certified, never static-only.
local M = {}

local function comb(items, k, cb)
    local n = #items
    if k > n then return end
    if k == 0 then cb({}); return end
    local idxs = {}
    for i = 1, k do idxs[i] = i end
    while true do
        local pick = {}
        for i = 1, k do pick[i] = items[idxs[i]] end
        if cb(pick) then return end
        local i = k
        while i >= 1 and idxs[i] == n - k + i do i = i - 1 end
        if i < 1 then return end
        idxs[i] = idxs[i] + 1
        for j = i + 1, k do idxs[j] = idxs[j - 1] + 1 end
    end
end
local function nCk(n, k)
    local r = 1
    for i = 1, k do r = r * (n - i + 1) / i end
    return r
end
M.comb, M.nCk = comb, nCk

---Census one SCC.
---@param blist string[] the SCC's violation-group bases, caller-ordered
---(descending base flow is best so the first feasible combo lands early).
---@param cb {static: fun(closed: table<string,true>): string, oracle: fun(closed: table<string,true>): boolean?, kmax: integer?, combo_budget: number?, lp_budget: number?}
---@return {nb: integer, min_keep: integer?, witness: string[]?, class: string, blocks: string[][]?, pfeas: number?, vchk: string?, qs: integer, ql: integer}
function M.census_scc(blist, cb)
    local KMAX = cb.kmax or 6
    local COMBO_BUDGET = cb.combo_budget or 40000
    local LP_BUDGET = cb.lp_budget or 600
    local nb = #blist
    local qs, ql = 0, 0

    -- query(keep_set): is keeping ONLY keep_set (closing the rest of the SCC)
    -- feasible? static infeasible short-circuits with no LP; static feasible is
    -- still LP-confirmed (soundness) but not charged to ql.
    local function query(keep_set)
        local inkeep, closed = {}, {}
        for _, b in ipairs(keep_set) do inkeep[b] = true end
        for _, b in ipairs(blist) do
            if not inkeep[b] then closed[b] = true end
        end
        local sv = cb.static(closed)
        if sv == "infeasible" then qs = qs + 1; return false end
        ql = ql + 1
        local f = cb.oracle(closed)
        if sv == "feasible" then qs = qs + 1; ql = ql - 1 end
        return f == true
    end

    -- min_keep scan, first-feasible stop.
    local W, kstar, lp_hit = nil, nil, false
    for k = 0, math.min(nb, KMAX) do
        if nCk(nb, k) > COMBO_BUDGET then break end
        comb(blist, k, function(pick)
            if query(pick) then W, kstar = pick, k; return true end
            if ql > LP_BUDGET then lp_hit = true; return true end
        end)
        if W or lp_hit then break end
    end

    local res = { nb = nb, min_keep = kstar, witness = W, qs = qs, ql = ql,
        class = "-", blocks = nil, pfeas = nil, vchk = nil }
    if not W then
        res.class = lp_hit and "budget_scan" or "mk_none"
        return res
    elseif kstar == 0 then
        res.class = "mk0"; res.blocks = {}
        return res
    elseif kstar == 1 then
        local block, nfe = {}, 0
        for _, b in ipairs(blist) do
            if query({ b }) then block[#block + 1] = b; nfe = nfe + 1 end
        end
        res.class = ("mk1(%d)"):format(nfe)
        res.blocks = { block } -- single block: pick any one feasible singleton
        res.pfeas = nfe
        res.qs, res.ql = qs, ql
        return res
    end

    -- kstar >= 2: exchange discovery of candidate blocks.
    local inW = {}
    for _, w in ipairs(W) do inW[w] = true end
    local cand, owner = {}, {}
    for _, w in ipairs(W) do cand[w] = { w } end
    for _, b in ipairs(blist) do
        if not inW[b] then
            for _, w in ipairs(W) do
                local t = {}
                for _, x in ipairs(W) do if x ~= w then t[#t + 1] = x end end
                t[#t + 1] = b
                if query(t) then
                    cand[w][#cand[w] + 1] = b
                    owner[b] = (owner[b] == nil) and w or false
                end
                if ql > LP_BUDGET then break end
            end
        end
        if ql > LP_BUDGET then break end
    end
    res.qs, res.ql = qs, ql
    if ql > LP_BUDGET then res.class = "budget_swap"; return res end

    local overlap = false
    for _, o in pairs(owner) do if o == false then overlap = true; break end end
    if overlap then res.class = "overlap"; return res end

    -- partition hypothesis: double-swap spot checks.
    local sizes, prod, blocks = {}, 1, {}
    for _, w in ipairs(W) do
        sizes[#sizes + 1] = #cand[w]; prod = prod * #cand[w]; blocks[#blocks + 1] = cand[w]
    end
    table.sort(sizes)
    local ok2, checked = true, 0
    for i = 1, #W do
        for j = i + 1, #W do
            if checked >= 8 or not ok2 then break end
            local bi, bj = cand[W[i]][2], cand[W[j]][2]
            if bi and bj then
                local t = { bi, bj }
                for _, x in ipairs(W) do if x ~= W[i] and x ~= W[j] then t[#t + 1] = x end end
                checked = checked + 1
                if not query(t) then ok2 = false end
            end
        end
        if checked >= 8 or not ok2 then break end
    end
    res.qs, res.ql = qs, ql
    if not ok2 then res.class = "dblfail"; return res end

    -- V-check: a feasible (k*+1)-set covering all blocks-but-not-a-superset is a
    -- broken prediction (a missed k* element or Class-V minimal-new set).
    local vchk = "skip"
    if kstar + 1 <= nb and nCk(nb, kstar + 1) <= COMBO_BUDGET then
        local broken, vbudget = 0, false
        comb(blist, kstar + 1, function(pick)
            local inpick = {}
            for _, b in ipairs(pick) do inpick[b] = true end
            local covers = true
            for _, w in ipairs(W) do
                local hit = false
                for _, b in ipairs(cand[w]) do if inpick[b] then hit = true; break end end
                if not hit then covers = false; break end
            end
            if covers then return end
            if query(pick) then broken = broken + 1 end
            if ql > LP_BUDGET then vbudget = true; return true end
        end)
        vchk = vbudget and "budget" or (broken > 0 and ("broken(%d)"):format(broken) or "ok")
    end
    res.qs, res.ql = qs, ql
    if vchk == "broken(0)" or vchk == "ok" or vchk == "skip" or vchk == "budget" then
        res.class = ("I(%s)"):format(table.concat(sizes, "x"))
        res.blocks = blocks
        res.pfeas = prod
        res.vchk = vchk
    else
        res.class = "V(" .. vchk .. ")"
        res.vchk = vchk
    end
    return res
end

return M
