---@diagnostic disable: undefined-global
-- Which plans do the combinations of the two markers give?
--
--   luajit tests/research/probe_marker_variety.lua <list.tsv> <outdir> i/n [maxplaces]
--
-- list.tsv: one explorer dump a line, "<corpus label><tab><path>". Shard i of n.
--
-- A "place" is an intermediate that can carry a marker: "may be bought" where
-- the plain build (every hatch open) has a |shortage_source|, "may be left
-- over" where it has a |surplus_sink|. For a problem with at most `maxplaces`
-- places (default 12) every one of the 2^places combinations is solved through
-- the shipped pump (pre_solve.forwerd_solve) under SWEEP_NORM (default
-- "essential"). SWEEP_BUY / SWEEP_LEFT set another price of a marked unit
-- (pre_solve.purchase_allowance / surplus_allowance, the knobs the module
-- exports for probes).
--
-- One JSON file per problem: the plain LP (`lp`: per variable its kind, material
-- and row coefficients; per row its limit), the places (`purchase_slots`,
-- `surplus_slots`), the distinct plans (`plans`: state and machines per recipe
-- and bridge) and, per combination, the plan it gave (`combos`, indexed by a bit
-- mask: purchase places first, then surplus places).
--
-- tests/research/marker_variety_pareto.py reads these files, enumerates every
-- vertex plan of the plain LP and says which of them the combinations reached;
-- tests/research/marker_variety_tables.py adds the problems up. Record:
-- docs/research/marker-variety.md. Run from the repo root.
package.path = "./?.lua;" .. package.path
require "tests/headless_env"
local fs_log = require "fs_log"
local json = require "manage/json"
local pre_solve = require "manage/pre_solve"
local create_problem = require "solver/create_problem"
local tn = require "manage/typed_name"
local A = require "tests/audit/audit_lib"
fs_log.set_sink(function() end)
local si, sn = arg[3]:match("(%d+)/(%d+)"); si, sn = tonumber(si), tonumber(sn)
local maxslots = tonumber(arg[4] or "12")
local NORM = os.getenv("SWEEP_NORM") or "essential"
-- other prices of a marked unit (research knobs the shipped module exports; nothing in the repository changes)
if os.getenv("SWEEP_BUY") then pre_solve.purchase_allowance[NORM] = assert(tonumber(os.getenv("SWEEP_BUY"))) end
if os.getenv("SWEEP_LEFT") then pre_solve.surplus_allowance[NORM] = assert(tonumber(os.getenv("SWEEP_LEFT"))) end

local function pump(prob, markers)
  local function list(m) return (m and #m > 0) and m or nil end
  local s = { name = "sweep", constraints = prob.constraints, production_lines = {}, solver_state = "ready", solver_norm = NORM,
    surplus_allowed = list(markers.surplus_allowed), purchase_allowed = list(markers.purchase_allowed) }
  local saved = pre_solve.to_normalized_production_lines
  pre_solve.to_normalized_production_lines = function() return prob.lines end
  local steps = 0
  local ok, err = pcall(function()
    while s.solver_state == "ready" or s.solver_state == "calculating" do
      pre_solve.forwerd_solve({}, s); steps = steps + 1
      if steps > 60000 then error("livelock") end
    end
  end)
  pre_solve.to_normalized_production_lines = saved
  if not ok then return nil, "errored: " .. tostring(err) end
  return s, tostring(s.solver_state)
end

local function sorted_keys(t)
  local k = {}
  for key in pairs(t) do k[#k + 1] = key end
  table.sort(k)
  return k
end

local n = 0
for line in io.lines(arg[1]) do
  n = n + 1
  local corpus, path = line:match("([^\t]+)\t([^\t]+)")
  if (n - 1) % sn == si - 1 then
    local stem = path:match("[^/]+$"):gsub("%.lua$", "")
    local outp = arg[2] .. "/" .. corpus .. "__" .. stem .. ".json"
    local rec = { corpus = corpus, path = path, norm = NORM, buy = pre_solve.purchase_allowance[NORM], left = pre_solve.surplus_allowance[NORM] }
    local t0 = os.clock()
    local ok, err = pcall(function()
      local prob = A.load_dump(path, corpus)
      rec.id = prob.id
      -- the plain build: every hatch open, no price that matters here
      local plain = create_problem.create_problem("plain", prob.constraints, prob.lines, nil, {})
      local prim, dual = {}, {}
      for k, v in pairs(plain.primals) do
        local t = {}
        for d, c in pairs(plain.subject_terms[k] or {}) do if plain.duals[d] then t[d] = c end end
        prim[k] = { kind = v.kind, mat = v.material, base = v.material_base, t = t }
      end
      for k, v in pairs(plain.duals) do dual[k] = v.limit end
      rec.lp = { primals = prim, duals = dual }
      -- typed names of the materials, by variable key
      local typed = {}
      for _, l in ipairs(prob.all_lines) do
        for _, side in ipairs({ l.products or {}, l.ingredients or {} }) do
          for _, v in ipairs(side) do typed[tn.typed_name_to_variable_name(v)] = v end
        end
      end
      local mbase = {}
      for k, v in pairs(typed) do mbase[k] = v.type .. "/" .. v.name .. "/" .. tostring(v.quality or "normal") end
      rec.mbase = mbase
      local pslots, sslots = {}, {}
      for _, k in ipairs(sorted_keys(plain.primals)) do
        local v = plain.primals[k]
        if v.kind == "shortage_source" then pslots[#pslots + 1] = v.material end
        if v.kind == "surplus_sink" then sslots[#sslots + 1] = v.material end
      end
      table.sort(pslots); table.sort(sslots)
      rec.purchase_slots, rec.surplus_slots = json.array(pslots), json.array(sslots)
      for _, k in ipairs(pslots) do assert(typed[k], "no typed name for " .. k) end
      for _, k in ipairs(sslots) do assert(typed[k], "no typed name for " .. k) end
      local np, ns = #pslots, #sslots
      assert(np + ns <= maxslots, "too many slots: " .. (np + ns))
      local labels = {}
      for _, l in ipairs(prob.all_lines) do labels[tn.typed_name_to_variable_name(l.recipe_typed_name)] = l.is_bridge and "bridge" or "recipe" end
      local plans, index, combos, states = {}, {}, {}, {}
      for mask = 0, 2 ^ (np + ns) - 1 do
        local m = { purchase_allowed = {}, surplus_allowed = {} }
        for b = 0, np - 1 do if math.floor(mask / 2 ^ b) % 2 == 1 then m.purchase_allowed[#m.purchase_allowed + 1] = typed[pslots[b + 1]] end end
        for b = 0, ns - 1 do if math.floor(mask / 2 ^ (np + b)) % 2 == 1 then m.surplus_allowed[#m.surplus_allowed + 1] = typed[sslots[b + 1]] end end
        local s, state = pump(prob, m)
        local sig, x = state, {}
        if s and s.raw_variables and s.raw_variables.x then
          local parts = {}
          for _, k in ipairs(sorted_keys(labels)) do
            local v = s.raw_variables.x[k] or 0
            x[k] = v
            parts[#parts + 1] = string.format("%.4e", v < 1e-9 and 0 or v)
          end
          sig = state .. "|" .. table.concat(parts, ",")
        end
        if not index[sig] then
          plans[#plans + 1] = { state = state, x = x }
          index[sig] = #plans
        end
        combos[#combos + 1] = index[sig]
      end
      rec.plans, rec.combos = json.array(plans), json.array(combos)
    end)
    if not ok then rec.error = tostring(err) end
    rec.seconds = os.clock() - t0
    local f = assert(io.open(outp, "w")); f:write(json.encode(rec)); f:close()
    io.write(corpus, "/", stem, " ", ok and (#rec.plans .. " plans of " .. #rec.combos) or rec.error, string.format(" %.1fs", rec.seconds), "\n"); io.flush()
  end
end
