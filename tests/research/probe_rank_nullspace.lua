---@diagnostic disable: undefined-global
-- Rank/null-space analysis of SCC internal recipe matrix.
--   * A[m][r] = coefficient of material m in recipe r's mass balance
--   * rank(A) computed via partial-pivot Gaussian elimination with tolerance
--   * dim null(A^T) = n_materials - rank(A) = # conservation laws
--   * left null-space vectors extracted -> "groups" via support pattern
--
-- Two variants:
--   (a) Base-level rows: fold temperature variants of same base to 1 row
--   (b) Variant-level rows: exact LP granularity (default)
--
--   luajit probe_rank_nullspace.lua <dump> [level=variant|base]
io.stdout:setvbuf('no')
require "tests/headless_env"
local cp = require "solver/create_problem"
local problem_dump = require "tests/problem_dump"
local PATH = arg[1]
local LEVEL = arg[2] or "variant"
local fid = (PATH or "?"):match("[^/\\]+$") or "?"
local prob = assert(problem_dump.load_problem(PATH))

local function norm_mat(m)
    m = m:gsub("@%[.-%]$", "")
    local t, rest = m:match("^([^/]+)/(.+)$")
    if t == "item" then rest = rest:gsub("/[^/]+$", "") end
    return (t or "?") .. "/" .. (rest or m)
end
local anchor = {}
for _, c in ipairs(prob.constraints) do
    anchor[#anchor + 1] = { type = c.type, name = c.name, quality = c.quality,
        limit_type = "lower", limit_amount_per_second = 0 }
end
local p = cp.create_problem("l2", anchor, prob.normalized_lines, nil,
    { reachability_gating = false, deficit_seeding = false, catalyst_closure = false,
        surplus_sink_gating = false, recipe_epsilon = 2 ^ -10 })

local free = {}
for _, pr in pairs(p.primals) do
    if (pr.kind == "initial_source" or pr.kind == "final_sink") and pr.material then
        free[pr.material] = true
    end
end

-- Build adj to find SCCs (same as other probes)
local adj = {}
for key, pr in pairs(p.primals) do
    if pr.kind == "recipe" or pr.kind == "bridge" then
        local ps, is = {}, {}
        for cname, coef in pairs(p.subject_terms[key] or {}) do
            if cname:sub(1, 1) ~= "|" and not cname:find("^forcerec/") then
                if coef > 0 then ps[#ps + 1] = cname elseif coef < 0 then is[#is + 1] = cname end
            end
        end
        for _, a in ipairs(is) do
            if not free[a] then
                adj[a] = adj[a] or {}
                for _, b in ipairs(ps) do if not free[b] then adj[a][b] = true end end
            end
        end
    end
end
local nodes = {}
for m in pairs(adj) do nodes[m] = true; for w in pairs(adj[m]) do nodes[w] = true end end
local idx, low, stk, instk, order, sccid, sccsize = {}, {}, {}, {}, 0, {}, {}
local nscc_all = 0
for s in pairs(nodes) do
    if not free[s] and not idx[s] then
        local work = { { s, false } }
        while #work > 0 do
            local top = work[#work]
            local v, started = top[1], top[2]
            if not started then
                order = order + 1; idx[v] = order; low[v] = order
                stk[#stk + 1] = v; instk[v] = true; top[2] = true
            end
            local pushed = false
            if adj[v] then
                for w in pairs(adj[v]) do
                    if not idx[w] then work[#work + 1] = { w, false }; pushed = true; break
                    elseif instk[w] and idx[w] < low[v] then low[v] = idx[w] end
                end
            end
            if not pushed then
                if adj[v] then
                    for w in pairs(adj[v]) do
                        if instk[w] and low[w] < low[v] then low[v] = low[w] end
                    end
                end
                if low[v] == idx[v] then
                    nscc_all = nscc_all + 1
                    while true do
                        local u = stk[#stk]; stk[#stk] = nil; instk[u] = false
                        sccid[u] = nscc_all
                        sccsize[nscc_all] = (sccsize[nscc_all] or 0) + 1
                        if u == v then break end
                    end
                end
                work[#work] = nil
            end
        end
    end
end
local scc_members = {}
for m, id in pairs(sccid) do
    if sccsize[id] >= 2 then
        scc_members[id] = scc_members[id] or {}
        scc_members[id][#scc_members[id] + 1] = m
    end
end

-- Numerical rank via partial-pivot Gaussian elimination.
-- Also returns the reduced echelon form so we can extract null(A^T) basis.
local function rank_and_null(rows_names, cols_names, entries)
    -- entries: {(row_idx, col_idx) -> coef}
    -- Build dense matrix (nrows × ncols)
    local n = #rows_names
    local m = #cols_names
    local A = {}
    for i = 1, n do
        A[i] = {}
        for j = 1, m do A[i][j] = 0 end
    end
    for key, v in pairs(entries) do
        local i, j = key:match("^(%d+),(%d+)$")
        A[tonumber(i)][tonumber(j)] = v
    end
    -- Track linear combinations of ORIGINAL rows: I (identity) that transforms with A
    local L = {}
    for i = 1, n do
        L[i] = {}
        for k = 1, n do L[i][k] = (i == k) and 1 or 0 end
    end
    -- Row-reduce A (simultaneously reduce L)
    local pivot_rows = {}   -- pivot_rows[col_j] = row_i (which row has pivot in col j)
    local zero_rows = {}    -- indices of rows that became all-zero (null space basis in L)
    local TOL = 1e-9
    local rank = 0
    local row_ptr = 1
    for j = 1, m do
        if row_ptr > n then break end
        -- Find pivot in column j (rows from row_ptr onwards)
        local pivot_row = nil
        local pivot_val = TOL
        for i = row_ptr, n do
            if math.abs(A[i][j]) > pivot_val then
                pivot_val = math.abs(A[i][j])
                pivot_row = i
            end
        end
        if pivot_row then
            -- Swap rows pivot_row and row_ptr
            if pivot_row ~= row_ptr then
                A[pivot_row], A[row_ptr] = A[row_ptr], A[pivot_row]
                L[pivot_row], L[row_ptr] = L[row_ptr], L[pivot_row]
            end
            local pivot = A[row_ptr][j]
            -- Normalize row (optional; for numerical stability keep as-is)
            -- Eliminate other rows
            for i = 1, n do
                if i ~= row_ptr and math.abs(A[i][j]) > TOL then
                    local factor = A[i][j] / pivot
                    for k = j, m do A[i][k] = A[i][k] - factor * A[row_ptr][k] end
                    for k = 1, n do L[i][k] = L[i][k] - factor * L[row_ptr][k] end
                end
            end
            pivot_rows[j] = row_ptr
            rank = rank + 1
            row_ptr = row_ptr + 1
        end
    end
    -- After elimination, rows with all-zero A rows correspond to left null-space vectors
    -- Their L-vectors give the null vector coefficients
    for i = 1, n do
        local all_zero = true
        for j = 1, m do if math.abs(A[i][j]) > TOL then all_zero = false; break end end
        if all_zero then
            zero_rows[#zero_rows + 1] = L[i]
        end
    end
    return rank, zero_rows
end

-- For each nontrivial SCC:
for id, ms in pairs(scc_members) do
    -- Row labels: variant-level or base-level
    local row_labels = {}
    local row_idx = {}  -- variant_name -> row_idx
    if LEVEL == "base" then
        local seen_bases = {}
        for _, m in ipairs(ms) do
            local b = norm_mat(m)
            if not seen_bases[b] then
                seen_bases[b] = true
                row_labels[#row_labels + 1] = b
            end
        end
        table.sort(row_labels)
        for i, b in ipairs(row_labels) do
            for _, m in ipairs(ms) do
                if norm_mat(m) == b then row_idx[m] = i end
            end
        end
    else
        table.sort(ms)
        for i, m in ipairs(ms) do
            row_labels[#row_labels + 1] = m
            row_idx[m] = i
        end
    end
    local n = #row_labels

    -- Collect all recipes touching at least 1 SCC material
    local col_labels = {}
    local col_idx = {}
    for key, pr in pairs(p.primals) do
        if pr.kind == "recipe" or pr.kind == "bridge" then
            local touch = false
            for cname in pairs(p.subject_terms[key] or {}) do
                if row_idx[cname] then touch = true; break end
            end
            if touch then
                col_labels[#col_labels + 1] = key
                col_idx[key] = #col_labels
            end
        end
    end
    -- Sort cols for determinism
    table.sort(col_labels)
    col_idx = {}
    for i, key in ipairs(col_labels) do col_idx[key] = i end

    -- Build entries
    local entries = {}
    for _, key in ipairs(col_labels) do
        local cj = col_idx[key]
        for cname, coef in pairs(p.subject_terms[key] or {}) do
            local ri = row_idx[cname]
            if ri then
                local k = tostring(ri) .. "," .. tostring(cj)
                entries[k] = (entries[k] or 0) + coef
            end
        end
    end

    if n >= 2 then
        local rank, nullbasis = rank_and_null(row_labels, col_labels, entries)
        local n_null = n - rank

        -- Format null vector supports (top few non-zero entries)
        local nullstrs = {}
        for _, v in ipairs(nullbasis) do
            local nonzero = {}
            local max_abs = 0
            for i, val in ipairs(v) do
                if math.abs(val) > 1e-6 then
                    if math.abs(val) > max_abs then max_abs = math.abs(val) end
                end
            end
            for i, val in ipairs(v) do
                if math.abs(val) > 1e-6 * max_abs and math.abs(val) > 1e-8 then
                    local rl = row_labels[i]
                    local short = rl:gsub("^[^/]+/", ""):gsub("@%[.-%]$", "")
                    nonzero[#nonzero + 1] = string.format("%s:%.3g", short, val / max_abs)
                end
            end
            nullstrs[#nullstrs + 1] = "{" .. table.concat(nonzero, ",") .. "}"
        end

        io.write(string.format(
            "rn seed=%s scc_id=%d n=%d ncols=%d rank=%d n_null=%d nulls=%s\n",
            fid, id, n, #col_labels, rank, n_null,
            (#nullstrs > 0) and table.concat(nullstrs, "|") or "-"))
    end
end
