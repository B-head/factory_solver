---@diagnostic disable: undefined-global
-- Stratify probe_lpneed_corpus's per-query log by how many elastics are ALREADY
-- OPEN, instead of pooling every query into one rate.
--
--   nopen = ngrp - ncl = |placed| for that query.
--
-- The pooled numbers (the recorded "loop 79% / prune 60%") average over a range
-- the axis was never split on, and the split is where the answer lives: a prune
-- query at nopen=0 is a different question from the same query at nopen=12.
-- Split further by the ORACLE's direction -- o=infeasible is the "this escape is
-- necessary" side, o=feasible is the "not necessary" side, which is the side a
-- candidate-set reduction would need.
--
-- ⚠️ Run ONE CORPUS AT A TIME. probe_lpneed_corpus's `fid` is the dump's
-- BASENAME, and all 309 pyanodon basenames also exist in the vanilla set, so
-- concatenating both logs silently cross-joins ngrp between corpora and yields
-- negative nopen. The probe cannot tell them apart; the caller must.
--
--   luajit tests/research/probe_lpneed_corpus.lua <dump>  >> lq_<corpus>.txt   (per dump)
--   luajit tests/research/aggregate_lpneed_ncl.lua lq_<corpus>.txt

local path = assert(arg[1], "usage: aggregate_lpneed_ncl.lua <one corpus's lq log>")

local ngrp, tol = {}, {}
for line in io.lines(path) do
    local s, g, t = line:match("^lqS seed=(%S+) ngrp=(%d+).* tol=(%S+) fin=")
    if s then ngrp[s], tol[s] = tonumber(g), tonumber(t) end
end

local Q, skipped = {}, 0
for line in io.lines(path) do
    local seed, kind, ncl, verdict, tier, reason, k, o, art, agree =
        line:match("^lq seed=(%S+) q=%d+ kind=(%S+) g=%S+ ncl=(%d+) s=(%a+)/(%d+)/(%S+) k=(%S+) o=(%S+) art=(%S+) agree=(%S+)")
    if seed then
        if not ngrp[seed] then
            skipped = skipped + 1
        else
            local nopen = ngrp[seed] - tonumber(ncl)
            assert(nopen >= 0, "negative nopen for " .. seed ..
                " -- basename collision: aggregate ONE corpus at a time")
            Q[#Q + 1] = { kind = kind, nopen = nopen, verdict = verdict, tier = tonumber(tier),
                reason = reason, k = tonumber(k), o = o, art = tonumber(art),
                agree = agree, tol = tol[seed] }
        end
    end
end
print(("parsed %d queries%s"):format(#Q, skipped > 0 and (" (" .. skipped .. " unjoined)") or ""))

-- agree: "1" = static decided and matched, "0" = static decided and differed,
-- "u" = static undecided (or oracle stuck). "decided" = 1 or 0.
local function rate(t) local n = t.dec + t.und + t.wrong; return n, 100 * (t.dec + t.wrong) / math.max(n, 1) end

print("\n######## decide rate vs nopen, by direction ########")
for _, kind in ipairs({ "loop", "prune" }) do
    for _, o in ipairs({ "infeasible", "feasible" }) do
        local by, T = {}, { dec = 0, und = 0, wrong = 0 }
        for _, q in ipairs(Q) do
            if q.kind == kind and q.o == o then
                local t = by[q.nopen] or { dec = 0, und = 0, wrong = 0 }
                by[q.nopen] = t
                local f = (q.agree == "1" and "dec") or (q.agree == "0" and "wrong") or "und"
                t[f] = t[f] + 1; T[f] = T[f] + 1
            end
        end
        if next(by) then
            print(("\n=== kind=%s  oracle=%s  (%s side) ==="):format(kind, o,
                o == "infeasible" and "NECESSARY" or "NOT-necessary"))
            print(("%8s %8s %8s %8s %8s %9s %9s"):format("nopen", "n", "dec", "und", "wrong", "decided%", "correct%"))
            local ks = {}
            for k in pairs(by) do ks[#ks + 1] = k end
            table.sort(ks)
            for _, k in ipairs(ks) do
                local t = by[k]
                local n, r = rate(t)
                if n >= 5 then
                    print(("%8d %8d %8d %8d %8d %8.1f%% %8.1f%%"):format(k, n, t.dec, t.und, t.wrong, r, 100 * t.dec / n))
                end
            end
            local n, r = rate(T)
            print(("%8s %8d %8d %8d %8d %8.1f%% %8.1f%%"):format("ALL", n, T.dec, T.und, T.wrong, r, 100 * T.dec / math.max(n, 1)))
        end
    end
end

-- Every `wrong` has o=feasible, so art <= tol by construction; the question is
-- how far under. Clustered near 1 = the residual violation is REAL and the
-- relative ART_TOL simply calls it feasible (a threshold disagreement, not an
-- IPM-dust artifact, and not a static error). art ~ 0 = the LP found an exact
-- solution and the static is genuinely wrong.
print("\n######## `wrong` queries: art / tol ########")
local bands = { { 0.5, 1.0, "0.5 - 1.0 (borderline)" }, { 0.1, 0.5, "0.1 - 0.5" },
    { 0.01, 0.1, "0.01 - 0.1" }, { 1e-3, 0.01, "1e-3 - 0.01" },
    { 1e-6, 1e-3, "1e-6 - 1e-3" }, { -1, 1e-6, "< 1e-6 (art ~ EXACT 0)" } }
local cnt, nw = {}, 0
for _, q in ipairs(Q) do
    if q.agree == "0" then
        nw = nw + 1
        local r = (q.tol or 0) > 0 and q.art / q.tol or 0
        for i, b in ipairs(bands) do
            if r > b[1] and r <= b[2] then cnt[i] = (cnt[i] or 0) + 1; break end
        end
    end
end
for i, b in ipairs(bands) do print(("   %-26s %5d / %d"):format(b[3], cnt[i] or 0, nw)) end

-- Does the NOT-necessary side's cone shrink as more elastics open? Opening one
-- adds a column, so the prior is that it grows -- and a growing cone is exactly
-- what tier 3 cannot close.
print("\n######## NOT-necessary side, undecided: nullity vs nopen ########")
print(("%8s %8s %10s %8s %8s"):format("nopen", "n", "mean k", "min k", "max k"))
local by = {}
for _, q in ipairs(Q) do
    if q.o == "feasible" and q.agree == "u" and q.k then
        local t = by[q.nopen] or { n = 0, s = 0, mn = math.huge, mx = -1 }
        by[q.nopen] = t
        t.n = t.n + 1; t.s = t.s + q.k
        t.mn = math.min(t.mn, q.k); t.mx = math.max(t.mx, q.k)
    end
end
local ks = {}
for k in pairs(by) do ks[#ks + 1] = k end
table.sort(ks)
for _, k in ipairs(ks) do
    local t = by[k]
    if t.n >= 5 then print(("%8d %8d %10.2f %8d %8d"):format(k, t.n, t.s / t.n, t.mn, t.mx)) end
end

print("\n######## reason distribution (oracle / static verdict / tier / reason) ########")
local R = {}
for _, q in ipairs(Q) do
    local key = q.o .. "  " .. q.verdict .. "/" .. q.tier .. "/" .. q.reason
    R[key] = (R[key] or 0) + 1
end
local rk = {}
for k in pairs(R) do rk[#rk + 1] = k end
table.sort(rk, function(a, b) return R[a] > R[b] end)
for i = 1, math.min(#rk, 12) do print(("   %-52s %5d"):format(rk[i], R[rk[i]])) end
