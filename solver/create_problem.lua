local tn = require "manage/typed_name"
local problem_generator = require "solver/problem_generator"
local material_cycles = require "solver/material_cycles"
local vk = require "solver/var_key"
local fs_log = require "fs_log"

local log = fs_log.for_module("solver.create_problem")

local slack_cost = 0
-- Per-kind price of one unit of a material. A "unit" differs in natural magnitude
-- by kind: items count in pieces, fluids are conventionally ~10x denser per recipe
-- slot (vanilla writes 10 water per 1 plate), and <heat> is in joules at ~10 MW
-- scale (a heat exchanger turns 10 MJ/s of heat into ~100 steam/s). This is used
-- as a small COST on a user source recipe's product -- it sits well below
-- elastic_cost, so it only breaks material-efficiency ties (the LP prefers the
-- chain that draws less raw input) without competing with the penalties. The
-- escape / elastic variables get the SAME per-kind normalization, but folded into
-- their subject-term COEFFICIENT (amount_weight_of below) instead of their cost.
local source_cost_item = 1
local source_cost_fluid = 0.1
local source_cost_heat = 100 / 10e6

-- Per-kind amount_per_second COEFFICIENT weight on the escape / elastic variables
-- (|initial_source| / |final_sink| / |shortage_source| / |surplus_sink| /
-- |elastic| / headroom). The reciprocal of source_cost above: it denominates each
-- such variable in normalized "slot units" by making its material-row coefficient
-- amount_weight_of(kind) instead of 1, so the physical flow is amount_weight * x.
-- A uniform per-class cost then weighs one slot-unit equally across kinds, so
-- fluids and <heat> no longer carry an item-scaled penalty per physical unit (and
-- <heat>, in joules, no longer dominates the objective by seven orders of
-- magnitude). This REPLACES the old per-kind cost that sat on |initial_source|:
-- that variable's objective is unchanged (cost * x = source_cost * physical), while
-- the other five classes gain the same magnitude normalization. The cost side of
-- the cost ladder stays uniform per class (default_class_cost / class_cost).
local amount_weight_item = 1
local amount_weight_fluid = 10
local amount_weight_heat = 10e6 / 100

local elastic_cost = 2 ^ 10
local target_cost = 2 ^ 20

-- Default base LINEAR objective cost per steerable variable class (PrimalKind) --
-- the single source of truth for the flat tiers of the cost ladder. The
-- `class_cost` option (CreateProblemOptions) overrides any entry per build. The
-- per-kind magnitude difference is NOT in these costs: it rides the subject-term
-- coefficient (amount_weight_of) instead, so every entry here is a flat per-class
-- tier. `recipe` is the one class resolved at its emission site with a special
-- fallback (the recipe_epsilon tier plus the per-key jitter and, on a source
-- line, the product's source_cost). The structural slacks (`slack`, the research
-- `linf_peak`) carry no steering cost and are not configurable here.
local default_class_cost = {
    bridge = slack_cost,
    initial_source = source_cost_item,
    final_sink = slack_cost,
    surplus_sink = elastic_cost,
    shortage_source = elastic_cost,
    elastic = target_cost,
    headroom = target_cost,
}

-- Tiny tie-break cost on every non-bridge recipe variable. It collapses the
-- degenerate optima the three boundary costs (source / sink / target) cannot
-- see: net-zero futile cycles (barrel fill <-> empty, temperature-bridge
-- round-trips, productivity recirculation) and free terminal byproduct
-- overproduction consume no net raw input, so source_cost is blind to them and
-- the interior-point method otherwise inflates them arbitrarily on the
-- degenerate face. Any eps > 0 makes running a pointless recipe strictly
-- costly, so the LP drops it to (near) zero.
--
-- The value is graded empirically against the problem-definition reference
-- solver (tests/research/probe_eps_reference.lua): this flat eps is the LP's
-- proxy for the definition's machine-count tier, so the right size is the one
-- whose solutions land on the reference's machine-minimal vertex. Too small and
-- eps*(excess futile flow) sinks below the IPM's relative tolerance against the
-- big source/elastic/target tiers, so the solver stops enforcing machine
-- minimization on degenerate faces -- the previously-shipped 2^-10 left up to
-- ~5x excess machines on such a vertex (reference-graded: 336 of 1660 corpus
-- problems worse than gold at the machine tier). 2^-6 recovers that -- 88 corpus
-- problems move closer to the gold answer for 10 benign regressions (all sub-1%
-- / tolerance-noise violation wiggles, none at the target tier) -- with no change
-- in solve count or IPM iterations.
--
-- Measured on a BINARY scale, the safe window's upper edge is ~2^-6: at 2^-5 the
-- override of source_cost's material-efficiency tie-break starts to bite (the
-- first target-tier regressions appear and violation regressions climb from 14
-- at 2^-5 to 56 at 2^-2). The old decimal "1e-2" bound was conservative; 2^-6 =
-- 0.0156 sits just above it yet grades clean. The lower edge is the failure mode
-- 2^-10 itself showed -- too small to clear tolerance against the big tiers.
--
-- It extends the power-of-two ladder: recipe_epsilon 2^-6 < source 2^0 < elastic
-- 2^10 < target 2^20. The 2^6 = 64x gap below source_cost still keeps it under
-- the material-efficiency and reachability gating -- the corpus regressions above
-- are tolerance noise, not real efficiency losses.
--
-- Note this leaves an interior-point "dust" residual of ~tolerance/eps on a
-- recipe driven to zero (it parks at x ~ mu/s instead of exactly 0); the 2^-6
-- value shrinks that dust ~16x versus the old 2^-10. On real (large, richly-
-- connected) problems the dust is negligible against the actual flows; it is only
-- visible, relative to flow, on tiny synthetic chains with an isolated dead-end
-- recipe -- see the activity_floor handling in tests/cases/lp_scale_invariance.lua.
local recipe_epsilon = 2 ^ -6

-- Recipe/bridge face regularizer for the target_only_objective build (the
-- target-rescue stage 1). The stage is a pure measurement solve -- "how little
-- target violation can this build reach?" -- so the regularizer only has to
-- keep the optimal face bounded for the IPM (futile zero-cost loops would
-- drift); it must never compete with one violation unit. Same value as the
-- reference solver's stage epsilon, validated corpus-wide by
-- tests/research/probe_target_rescue.lua.
local target_rescue_epsilon = 2 ^ -20

-- Per-recipe tie-break jitter. The flat recipe_epsilon above collapses futile
-- activity, but it leaves genuine ties degenerate: when several recipes are
-- equally good (identical conversion ratios, or whole equivalent sub-chains) the
-- optimal face stays multi-dimensional and the interior-point method returns its
-- analytic centre -- flow split across the tied recipes. The same problem can
-- then yield a different split under a different presolve formulation (the
-- degeneracy divergence noted in project_proportional_row_reduction). Perturbing
-- each recipe's epsilon by a tiny recipe-specific amount shrinks that face to a
-- single vertex, so the LP has one canonical optimum independent of formulation.
--
-- The perturbation is a *pure deterministic hash of the variable key*, never RNG.
-- This matters twice over:
--   * Multiplayer: the cost feeds storage (the solution), so it must be
--     bit-identical on every client. A pure function of the key has no seed, no
--     generator state, and no table-iteration-order dependence, so it cannot
--     desync. (game.create_random_generator would instead need a persisted seed
--     AND a deterministic recipe ordering to map draws onto recipes.)
--   * Cross-interpreter: the headless suite runs on both PUC-Lua and LuaJIT and
--     must agree. Every intermediate in key_unit_hash stays < 2^53, so the
--     arithmetic is exact in IEEE-754 double on either VM (no overflow divergence).
--
-- jitter_strength keeps the perturbation a small fraction of recipe_epsilon: big
-- enough to separate tied optima past the IPM's relative tolerance (~1e-6),
-- small enough that it never competes with the flat epsilon's futile-collapse
-- or, one tier up, with source_cost's material-efficiency tie-break. At 2^-4 an
-- effective epsilon lands in [2^-6, 2^-6 + 2^-10) ~= [0.0156, 0.0166): at the
-- upper edge of the binary safe window (see recipe_epsilon above), ~64x below
-- source_cost = 1, and the ~6% relative spread between two recipes clears IPM
-- tolerance. It cannot flip the flat epsilon's activity ranking either -- the
-- gaps there are factors (5 vs 10 lines), which a <=1 jitter can never invert.
local jitter_strength = 2 ^ -4

---Deterministic [0,1) hash of a variable key. FNV-1a-style polynomial over the
---bytes, reduced mod 2^28 each step so that h * prime + byte stays < 2^48 (<<
---2^53), i.e. exact in IEEE-754 double on every conforming Lua VM. Pure: no RNG,
---no os/time, no table order -- safe to feed storage under lockstep. Collisions
---(two recipes sharing an epsilon) only leave that one pair mutually degenerate,
---which is harmless for a tie-break.
---@param key string variable key (the recipe's content-addressed name)
---@return number jitter in [0, 1)
local function key_unit_hash(key)
    local modulus = 2 ^ 28
    local h = 2166136261 % modulus
    for i = 1, #key do
        h = (h * 1000003 + string.byte(key, i)) % modulus
    end
    return h / modulus
end

---Source-cost tier of a material, read from the typed value's own fields rather
---than by parsing its variable-name string.
---@param value NormalizedAmount|TypedName
---@return number
local function source_cost_of(value)
    if value.type == "virtual_material" and value.name == "<heat>" then
        return source_cost_heat
    elseif value.type == "fluid" then
        return source_cost_fluid
    else
        return source_cost_item
    end
end

---Per-kind amount_per_second coefficient weight for an escape / elastic variable,
---read from the value's own fields (no name parse). The reciprocal of
---source_cost_of: a fluid unit is ~10x denser per recipe slot and <heat> is in
---joules at ~10 MW scale, so denominating the variable in normalized slot-units
---(coefficient = amount_weight) lets a uniform per-class cost weigh one slot-unit
---equally across kinds. The physical flow the variable carries is amount_weight * x.
---Works on a NormalizedAmount, a TypedName, or a Constraint (all expose type/name);
---a recipe-typed Constraint falls through to the item weight (1).
---@param value NormalizedAmount|TypedName|Constraint
---@return number
local function amount_weight_of(value)
    if value.type == "virtual_material" and value.name == "<heat>" then
        return amount_weight_heat
    elseif value.type == "fluid" then
        return amount_weight_fluid
    else
        return amount_weight_item
    end
end

---The bare-fluid aggregation |limit| dual for a temperature-carrying fluid,
---built straight from the typed value (no name parse). The bare name drops the
---temperature, so a constraint on the temperature-agnostic fluid aggregates flow
---across every variant. Returns nil for non-fluids and for bare (untemperatured)
---fluids -- matching the old string check "starts with fluid/ and contains @".
---@param value NormalizedAmount|TypedName
---@return string?
local function bare_fluid_limit_of(value)
    if value.type == "fluid" and value.minimum_temperature ~= nil then
        return vk.limit(vk.material({ type = "fluid", name = value.name, quality = "normal" }))
    end
    return nil
end

---Base material identity for sibling grouping (solver/mode_compress.lua): the
---temperature window folds away so every windowed variant of a fluid shares one
---base; anything else (items, bare fluids) is its own base. Recorded on the
---violation-escape Primals as material_base so the compression groups on
---metadata instead of parsing the key string back apart (see CLAUDE.md).
---Same TypedName-field test as bare_fluid_limit_of above.
---@param value NormalizedAmount|TypedName
---@param constraint_name string The material variable key `value` was built into.
---@return string
local function base_material_of(value, constraint_name)
    if value.type == "fluid" and value.minimum_temperature ~= nil then
        return vk.material({ type = "fluid", name = value.name, quality = "normal" })
    end
    return constraint_name
end

---Base LINEAR objective cost of a variable class for this build. A
---`class_cost[kind]` override (CreateProblemOptions) wins; otherwise `fallback`
---when given (the special recipe tier / per-material initial_source default),
---else the flat default_class_cost tier for that class.
---@param class_cost table<string, number>
---@param kind PrimalKind
---@param fallback number?
---@return number
local function resolve_class_cost(class_cost, kind, fallback)
    local c = class_cost[kind]
    if c ~= nil then return c end
    if fallback ~= nil then return fallback end
    return default_class_cost[kind]
end

---Apply the per-class diagonal quadratic (class_quad[kind], CreateProblemOptions)
---to a just-added variable when one is configured. No-op otherwise, so the
---pure-LP path is untouched unless a class explicitly asks for curvature.
---@param problem Problem
---@param class_quad table<string, number>
---@param key string
---@param kind PrimalKind
local function apply_class_quad(problem, class_quad, key, kind)
    local q = class_quad[kind]
    if q and q ~= 0 then problem:set_quad(key, q) end
end

local M = {}

---@param line NormalizedProductionLine
---@return boolean
local function is_bridge_line(line)
    return line.is_bridge == true
end

---A user-placed infinite source virtual recipe (manage/virtual.lua). It has no
---ingredients and emits one material, so it behaves like a declared external
---input: its recipe variable is priced at source_cost (below elastic_cost) so
---the LP draws on it freely instead of running the producer chain, while the
---zero-ingredient shape seeds reachability and suppresses the automatic
---|shortage_source| for that material. The companion <sink> recipe needs no
---special handling -- it is an ordinary free virtual recipe (slack_cost = 0)
---that consumes a material and emits nothing.
---@param line NormalizedProductionLine
---@return boolean
local function is_source_line(line)
    return line.is_source == true
end

---Iterate every ingredient consumed by the line: real recipe ingredients first,
---then the burner fuel as a trailing pseudo-ingredient when present. The LP
---treats them uniformly (fuel is just another material flow); the separation
---only exists so the UI / totals can render the fuel slot apart from the
---Ingredients column.
---@param line NormalizedProductionLine
---@return fun(_: any, i: integer): integer?, NormalizedAmount?
---@return any
---@return integer
local function each_ingredient(line)
    local n = #line.ingredients
    return function(_, i)
        i = i + 1
        if i <= n then
            return i, line.ingredients[i]
        elseif i == n + 1 and line.fuel_ingredient then
            return i, line.fuel_ingredient
        end
    end, nil, 0
end

---Iterate every product the line emits: real recipe products first, then the
---fuel residue -- the item burnt_result (spent fuel cell) or the fluid spent_fluid
----- as a trailing pseudo-product when present. Mirror of each_ingredient on the
---production side -- the LP treats the residue as just another produced material;
---the separation only exists so it bypasses quality decomposition and the UI can
---render it apart from the recipe's own products. A line burns one fuel, so
---burnt_result (item fuel) and spent_fluid (fluid fuel) are mutually exclusive and
---share the single trailing slot. Note the spent_fluid IS a fluid at a point
---temperature, so unlike the always-item burnt_result it DOES flow through the
---temperature-bridge collection below (its [T,T] range is bridged to consumers).
---@param line NormalizedProductionLine
---@return fun(_: any, i: integer): integer?, NormalizedAmount?
---@return any
---@return integer
local function each_product(line)
    local n = #line.products
    return function(_, i)
        i = i + 1
        if i <= n then
            return i, line.products[i]
        elseif i == n + 1 then
            local residue = line.fuel_burnt_result or line.fuel_spent_fluid
            if residue then
                return i, residue
            end
        end
    end, nil, 0
end

---For every (product_range Rp, ingredient_range Ri) pair found in the production
---line set where Rp is a strict subset of Ri, emit a zero-cost virtual recipe
---that converts the Rp fluid variable into the Ri one. The LP solves the
---otherwise-disconnected variables through these bridges (e.g. steam@[165,165]
---from a boiler feeding a generator that accepts steam@[15,1000]). A point
---temperature is the degenerate range [T,T]; an Rp that equals Ri is the same LP
---variable and needs no bridge.
---@param production_lines NormalizedProductionLine[]
---@return NormalizedProductionLine[]
function M.create_temperature_bridges(production_lines)
    local product_ranges = {}     -- fluid_name -> { "min,max" -> { min, max } }
    local ingredient_ranges = {}  -- fluid_name -> { "min,max" -> { min, max } }

    local function collect(into, name, min, max)
        local r = into[name]
        if not r then
            r = {}
            into[name] = r
        end
        r[string.format("%g,%g", min, max)] = { min, max }
    end

    for _, line in ipairs(production_lines) do
        for _, product in each_product(line) do
            if product.type == "fluid" and product.minimum_temperature then
                collect(product_ranges, product.name,
                    product.minimum_temperature, product.maximum_temperature)
            end
        end
        for _, ingredient in each_ingredient(line) do
            if ingredient.type == "fluid" and ingredient.minimum_temperature then
                collect(ingredient_ranges, ingredient.name,
                    ingredient.minimum_temperature, ingredient.maximum_temperature)
            end
        end
    end

    local fluid_names = {}
    local seen = {}
    for name, _ in pairs(product_ranges) do
        if not seen[name] then seen[name] = true; fluid_names[#fluid_names + 1] = name end
    end
    for name, _ in pairs(ingredient_ranges) do
        if not seen[name] then seen[name] = true; fluid_names[#fluid_names + 1] = name end
    end
    table.sort(fluid_names)

    local bridges = {}
    for _, fluid_name in ipairs(fluid_names) do
        local p = product_ranges[fluid_name]
        local i = ingredient_ranges[fluid_name]
        if p and i then
            local p_keys = {}
            for k in pairs(p) do p_keys[#p_keys + 1] = k end
            table.sort(p_keys)

            local i_keys = {}
            for k in pairs(i) do i_keys[#i_keys + 1] = k end
            table.sort(i_keys)

            for _, p_key in ipairs(p_keys) do
                local pr = p[p_key]
                local pmin, pmax = pr[1], pr[2]
                for _, i_key in ipairs(i_keys) do
                    local ir = i[i_key]
                    local imin, imax = ir[1], ir[2]
                    -- Rp strictly inside Ri: producible fluid qualifies for the
                    -- wider acceptance range. Identical ranges are the same
                    -- variable (no bridge).
                    local subset = imin <= pmin and pmax <= imax
                    local same = pmin == imin and pmax == imax
                    if subset and not same then
                        local bridge_name = vk.bridge(fluid_name, pmin, pmax, imin, imax)
                        ---@type NormalizedProductionLine
                        local bridge_line = {
                            recipe_typed_name = {
                                type = "virtual_recipe",
                                name = bridge_name,
                                quality = "normal",
                            },
                            products = { {
                                type = "fluid",
                                name = fluid_name,
                                quality = "normal",
                                minimum_temperature = imin,
                                maximum_temperature = imax,
                                amount_per_second = 1,
                            } },
                            ingredients = { {
                                type = "fluid",
                                name = fluid_name,
                                quality = "normal",
                                minimum_temperature = pmin,
                                maximum_temperature = pmax,
                                amount_per_second = 1,
                            } },
                            power_per_second = 0,
                            pollution_per_second = 0,
                            is_bridge = true,
                        }
                        bridges[#bridges + 1] = bridge_line
                    end
                end
            end
        end
    end

    return bridges
end

---Compute the set of materials that can be produced from raw inputs
---(materials with no producer recipe in the line set) or from recipes
---with no ingredients. Materials not in this set are stuck in dead-end
---cycles and need a |shortage_source| escape hatch in the LP.
---
---`extra_seeds` lets callers inject additional seed materials (e.g. the
---deficit set from `material_cycles.find_deficit_materials`, which are
---cycle entry points that will receive a `|initial_source|` and therefore
---behave like raw inputs for reachability purposes). Without this, an
---all-in-cycle chain has an empty seed set and the BFS never fires.
---@param production_lines NormalizedProductionLine[]
---@param extra_seeds table<string, true>?
---@return table<string, true> reachable
function M.compute_reachable_materials(production_lines, extra_seeds)
    local has_producer = {} ---@type table<string, true>
    for _, line in ipairs(production_lines) do
        for _, product in each_product(line) do
            has_producer[tn.typed_name_to_variable_name(product)] = true
        end
    end

    local reachable = {} ---@type table<string, true>
    for _, line in ipairs(production_lines) do
        for _, ingredient in each_ingredient(line) do
            local name = tn.typed_name_to_variable_name(ingredient)
            if not has_producer[name] then
                reachable[name] = true
            end
        end
    end
    if extra_seeds then
        for name in pairs(extra_seeds) do
            reachable[name] = true
        end
    end

    local fired = {} ---@type table<integer, true>
    repeat
        local changed = false
        for i, line in ipairs(production_lines) do
            if not fired[i] then
                local all_ingredients_reachable = true
                for _, ingredient in each_ingredient(line) do
                    if not reachable[tn.typed_name_to_variable_name(ingredient)] then
                        all_ingredients_reachable = false
                        break
                    end
                end
                if all_ingredients_reachable then
                    fired[i] = true
                    for _, product in each_product(line) do
                        local name = tn.typed_name_to_variable_name(product)
                        if not reachable[name] then
                            reachable[name] = true
                            changed = true
                        end
                    end
                end
            end
        end
    until not changed

    return reachable
end

---Research only (tilted-cost experiment): like compute_reachable_materials but
---records the BFS layer at which each material first became reachable. Seeds
---(materials with no producer + extra_seeds) are depth 0; a product becomes
---reachable one layer past the deepest of its recipe's ingredients. Materials
---never reached are absent from the result (treat as depth = infinity). This is
---the "distance from raw" signal a depth-based shortage tilt would ride on.
---@param production_lines NormalizedProductionLine[]
---@param extra_seeds table<string, true>?
---@return table<string, integer> depth
function M.compute_reachability_depth(production_lines, extra_seeds)
    local has_producer = {} ---@type table<string, true>
    for _, line in ipairs(production_lines) do
        for _, product in each_product(line) do
            has_producer[tn.typed_name_to_variable_name(product)] = true
        end
    end

    local depth = {} ---@type table<string, integer>
    for _, line in ipairs(production_lines) do
        for _, ingredient in each_ingredient(line) do
            local name = tn.typed_name_to_variable_name(ingredient)
            if not has_producer[name] then depth[name] = 0 end
        end
    end
    if extra_seeds then
        for name in pairs(extra_seeds) do depth[name] = 0 end
    end

    local fired = {} ---@type table<integer, true>
    repeat
        local changed = false
        for i, line in ipairs(production_lines) do
            if not fired[i] then
                local all_reachable, max_in = true, 0
                for _, ingredient in each_ingredient(line) do
                    local d = depth[tn.typed_name_to_variable_name(ingredient)]
                    if d == nil then all_reachable = false break end
                    if d > max_in then max_in = d end
                end
                if all_reachable then
                    fired[i] = true
                    for _, product in each_product(line) do
                        local name = tn.typed_name_to_variable_name(product)
                        if depth[name] == nil then
                            depth[name] = max_in + 1
                            changed = true
                        end
                    end
                end
            end
        end
    until not changed

    return depth
end

---Backward dual of compute_reachable_materials: the set of materials whose
---surplus can be drained, for free, to a zero-cost terminal sink. Seeds with the
---materials that own a free |final_sink| -- pure products (produced, never
---consumed) and any caller-supplied `extra_seeds` (the constrained / pinned
---materials, which also get a free final_sink) -- then fires recipes BACKWARD:
---a line all of whose products are already drainable lets every one of its
---ingredients drain through it (run the recipe, its outputs leave for free), so
---those ingredients become drainable too. A zero-product line (a user `<sink>`
---virtual recipe) fires vacuously, which is correct -- it IS a free drain.
---
---Research only: the sink-side analogue of reachability gating. An A/B sweep
---(project_sink_side_reachability_gating) showed gating |surplus_sink| on this
---is NOT solution-preserving -- topological drainability is not economical
---drainability, because draining a material's surplus down its consumer chain
---costs the consumers' own inputs, which may be dearer than just dumping it. So
---surplus_sink stays unconditional in shipped builds; this exists to reproduce
---that measurement, never wired on in-engine.
---@param production_lines NormalizedProductionLine[]
---@param extra_seeds table<string, true>?
---@return table<string, true> drainable
function M.compute_drainable_materials(production_lines, extra_seeds)
    local has_producer = {} ---@type table<string, true>
    local has_consumer = {} ---@type table<string, true>
    for _, line in ipairs(production_lines) do
        for _, product in each_product(line) do
            has_producer[tn.typed_name_to_variable_name(product)] = true
        end
        for _, ingredient in each_ingredient(line) do
            has_consumer[tn.typed_name_to_variable_name(ingredient)] = true
        end
    end

    local drainable = {} ---@type table<string, true>
    for name in pairs(has_producer) do
        if not has_consumer[name] then
            drainable[name] = true
        end
    end
    if extra_seeds then
        for name in pairs(extra_seeds) do
            drainable[name] = true
        end
    end

    local fired = {} ---@type table<integer, true>
    repeat
        local changed = false
        for i, line in ipairs(production_lines) do
            if not fired[i] then
                local all_products_drainable = true
                for _, product in each_product(line) do
                    if not drainable[tn.typed_name_to_variable_name(product)] then
                        all_products_drainable = false
                        break
                    end
                end
                if all_products_drainable then
                    fired[i] = true
                    for _, ingredient in each_ingredient(line) do
                        local name = tn.typed_name_to_variable_name(ingredient)
                        if not drainable[name] then
                            drainable[name] = true
                            changed = true
                        end
                    end
                end
            end
        end
    until not changed

    return drainable
end

---Compute the set of recipes whose LP variables are connected (via shared
---material flows or recipe limit duals) to at least one user Constraint.
---Lines outside this set would only contribute negative-cost slack to the LP
---without any anchor pulling them back, so the IPM would push their
---variables to the clamp ceiling (2^52) and emit nonsense quantities to the
---UI. Pruning them keeps the LP tight and lets the UI gray them out.
---
---The connectivity graph mirrors the subject-term pairs create_problem
---would emit if it built the whole problem unconditionally:
---  - recipe ↔ each product / ingredient material variable
---  - recipe ↔ |limit|<material> for each product (production aggregation)
---  - recipe ↔ |limit|<bare-fluid> for each fluid product variant (only
---    on non-bridge lines, matching the bare_fluid aggregation rule)
---  - recipe ↔ |limit|<recipe> for non-bridge lines (so a Constraint that
---    pins the recipe variable itself anchors the line)
---  - <material> ↔ |limit|<material> and <material> ↔ |limit|<bare-fluid>:
---    `|initial_source|` and `|shortage_source|` always link these in the
---    actual LP (the source slack contributes to both the equivalence dual
---    and the limit aggregation), so a bare-fluid Constraint must be able
---    to reach a consumer-only recipe that has no direct |limit| edge.
---@param all_lines NormalizedProductionLine[]
---@param constraints Constraint[]
---@return table<integer, true> active_line_indices Indices into `all_lines`.
---@return table<string, true> inactive_recipe_variables Recipe variable names of inactive lines (includes bridges).
function M.compute_active_lines(all_lines, constraints)
    local adjacency = {} ---@type table<string, table<string, true>>
    local function link(a, b)
        local sa = adjacency[a]
        if not sa then sa = {}; adjacency[a] = sa end
        sa[b] = true
        local sb = adjacency[b]
        if not sb then sb = {}; adjacency[b] = sb end
        sb[a] = true
    end

    local recipe_vars = {} ---@type string[]
    local seen_materials = {} ---@type table<string, true>
    local function touch_material(value, material_var)
        if seen_materials[material_var] then return end
        seen_materials[material_var] = true
        link(material_var, vk.limit(material_var))
        local bare_limit = bare_fluid_limit_of(value)
        if bare_limit then
            link(material_var, bare_limit)
        end
    end

    for i, line in ipairs(all_lines) do
        local recipe_var = tn.typed_name_to_variable_name(line.recipe_typed_name)
        recipe_vars[i] = recipe_var
        local bridge = is_bridge_line(line)

        for _, value in each_product(line) do
            local material_var = tn.typed_name_to_variable_name(value)
            link(recipe_var, material_var)
            link(recipe_var, vk.limit(material_var))
            local bare_limit = bare_fluid_limit_of(value)
            if bare_limit and not bridge then
                link(recipe_var, bare_limit)
            end
            touch_material(value, material_var)
        end
        for _, value in each_ingredient(line) do
            local material_var = tn.typed_name_to_variable_name(value)
            link(recipe_var, material_var)
            touch_material(value, material_var)
        end
        if not bridge then
            link(recipe_var, vk.limit(recipe_var))
        end
    end

    local visited = {} ---@type table<string, true>
    local queue = {} ---@type string[]
    for _, c in ipairs(constraints) do
        local anchor = vk.limit(tn.typed_name_to_variable_name(c))
        if not visited[anchor] then
            visited[anchor] = true
            queue[#queue + 1] = anchor
        end
    end

    local head = 1
    while head <= #queue do
        local node = queue[head]
        head = head + 1
        local neighbors = adjacency[node]
        if neighbors then
            for n, _ in pairs(neighbors) do
                if not visited[n] then
                    visited[n] = true
                    queue[#queue + 1] = n
                end
            end
        end
    end

    local active = {} ---@type table<integer, true>
    local inactive_vars = {} ---@type table<string, true>
    for i, recipe_var in ipairs(recipe_vars) do
        if visited[recipe_var] then
            active[i] = true
        else
            inactive_vars[recipe_var] = true
        end
    end
    return active, inactive_vars
end

-- Serializers below emit loadable Lua so an in-game solve can be captured
-- verbatim and dropped into a headless test fixture. `load()`-ing the string
-- reconstructs the exact NormalizedProductionLine[] / Constraint[] create_problem
-- received, which matters for reachability work where the active/inactive line
-- split and the precise per-second amounts decide the LP shape. %.17g keeps the
-- round-trip lossless; %q keeps names/qualities valid under any future escaping.

---@param n number
---@return string
local function num_literal(n)
    return string.format("%.17g", n)
end

---@param amount NormalizedAmount
---@return string
local function amount_literal(amount)
    local parts = {
        string.format("type = %q", amount.type),
        string.format("name = %q", amount.name),
        string.format("quality = %q", amount.quality),
        "amount_per_second = " .. num_literal(amount.amount_per_second),
    }
    if amount.minimum_temperature ~= nil then
        parts[#parts + 1] = "minimum_temperature = " .. num_literal(amount.minimum_temperature)
    end
    if amount.maximum_temperature ~= nil then
        parts[#parts + 1] = "maximum_temperature = " .. num_literal(amount.maximum_temperature)
    end
    return "{ " .. table.concat(parts, ", ") .. " }"
end

---@param amounts NormalizedAmount[]
---@param indent string
---@return string
local function amounts_literal(amounts, indent)
    if #amounts == 0 then return "{}" end
    local lines = { "{" }
    for _, a in ipairs(amounts) do
        lines[#lines + 1] = indent .. "  " .. amount_literal(a) .. ","
    end
    lines[#lines + 1] = indent .. "}"
    return table.concat(lines, "\n")
end

---Serialize NormalizedProductionLine[] to a `load()`-able Lua chunk that
---`return`s an equivalent array. See the serializer note above.
---@param production_lines NormalizedProductionLine[]
---@return string
function M.dump_normalized_lines(production_lines)
    local out = { "return {" }
    for _, line in ipairs(production_lines) do
        local rtn = line.recipe_typed_name
        out[#out + 1] = "  {"
        out[#out + 1] = string.format(
            "    recipe_typed_name = { type = %q, name = %q, quality = %q },",
            rtn.type, rtn.name, rtn.quality)
        out[#out + 1] = "    products = " .. amounts_literal(line.products, "    ") .. ","
        out[#out + 1] = "    ingredients = " .. amounts_literal(line.ingredients, "    ") .. ","
        if line.fuel_ingredient then
            out[#out + 1] = "    fuel_ingredient = " .. amount_literal(line.fuel_ingredient) .. ","
        end
        if line.fuel_burnt_result then
            out[#out + 1] = "    fuel_burnt_result = " .. amount_literal(line.fuel_burnt_result) .. ","
        end
        if line.fuel_spent_fluid then
            out[#out + 1] = "    fuel_spent_fluid = " .. amount_literal(line.fuel_spent_fluid) .. ","
        end
        out[#out + 1] = "    power_per_second = " .. num_literal(line.power_per_second) .. ","
        out[#out + 1] = "    pollution_per_second = " .. num_literal(line.pollution_per_second) .. ","
        if line.is_source then out[#out + 1] = "    is_source = true," end
        if line.is_sink then out[#out + 1] = "    is_sink = true," end
        out[#out + 1] = "  },"
    end
    out[#out + 1] = "}"
    return table.concat(out, "\n")
end

---Serialize Constraint[] to a `load()`-able Lua chunk. Paired with
---dump_normalized_lines, this captures the full create_problem input.
---@param constraints Constraint[]
---@return string
function M.dump_constraints(constraints)
    local out = { "return {" }
    for _, c in ipairs(constraints) do
        local parts = {
            string.format("type = %q", c.type),
            string.format("name = %q", c.name),
            string.format("quality = %q", c.quality),
            string.format("limit_type = %q", c.limit_type),
            "limit_amount_per_second = " .. num_literal(c.limit_amount_per_second),
        }
        if c.minimum_temperature ~= nil then
            parts[#parts + 1] = "minimum_temperature = " .. num_literal(c.minimum_temperature)
        end
        if c.maximum_temperature ~= nil then
            parts[#parts + 1] = "maximum_temperature = " .. num_literal(c.maximum_temperature)
        end
        out[#out + 1] = "  { " .. table.concat(parts, ", ") .. " },"
    end
    out[#out + 1] = "}"
    return table.concat(out, "\n")
end

---Switches for the produced-AND-consumed (cycle-material) escape hatch
---preprocessing. The three gating fields (deficit_seeding / catalyst_closure /
---reachability_gating) DEFAULT OFF, so the default build is the PLAIN problem;
---the gated solver paths (the legacy norm, the cascade) turn them on explicitly,
---and the standalone headless solve worker (tests/solve_problem) toggles them
---from env vars to ablate one mechanism at a time on a fixed corpus.
---NEVER read from os.getenv in here -- create_problem runs in-engine under the
---Factorio sandbox (os stripped) and on the deterministic-lockstep path, so the
---toggles must arrive as an argument, decided by the Factorio-free caller.
---@class CreateProblemOptions
---@field deficit_seeding boolean?      Default FALSE (plain). Seed find_deficit_materials' raw deficits as |initial_source| cycle entry points. On: enable that seeding -- the gated solver paths (the legacy norm and the cascade) turn it on explicitly.
---@field catalyst_closure boolean?     Default FALSE (plain). Run the catalyst-loop closure loop that seeds still-unreachable primer candidates one at a time. On: enable the loop -- the gated solver paths turn it on explicitly.
---@field reachability_gating boolean?  Default FALSE (plain). HARD gate: deny |shortage_source| to reachable materials (they must run their chain). Default (off) is the un-gated plain problem -- every produced+consumed material gets a flat |shortage_source|. On: deny the hatch to reachable materials (the legacy gated path). The shipped build also offers a SOFT replacement via reachability_soft_gate_k (below); the hard gate is retained for the A/B and for fixtures that still assert the deny-the-hatch behaviour.
---@field reachability_soft_gate_k number?  SOFT gate (the shipped replacement for the hard reachability_gating): instead of denying the hatch to a reachable material, emit its |shortage_source| at elastic_cost * k (k >> 1), so running the chain beats the penalised import. Reproduces the gate as a cost using create_problem's OWN reachability verdict (active lines + deficit seeds + catalyst closure). k must stay below target_cost/elastic_cost (= 2^10) so a reachable shortage never undercuts target relaxation; the shipped value is 256. Applies only to reachable, non-deficit materials; unreachable materials keep the flat elastic_cost hatch (their import-vs-fabricate is observe_price's job via shortage_cost_overrides). nil leaves the hatch flat.
---@field shortage_cost_overrides table<string, number>?  Per-material multiplier on the |shortage_source| objective (cost = elastic_cost * mult), keyed by material variable name. Plain string-keyed table, storage-safe and deterministic. Applied regardless of gating and takes precedence over reachability_soft_gate_k. This is solver/observe_price's production channel: it reprices the unreachable self-sustaining catalyst shortages so the placed cycle fabricates instead of penalty-importing. Absent materials keep their gate/flat cost. nil leaves costs unchanged.
---@field surplus_cost_overrides table<string, number>?  Per-material multiplier on the |surplus_sink| objective (cost = the surplus_sink class base * mult), keyed by material variable name -- the dump-side mirror of shortage_cost_overrides, storage-safe and deterministic the same way. The essential-set norm's channel (manage/pre_solve.lua M.essential_step / solver/essential_set.lua): a dump the line set structurally cannot avoid is priced at the source tier instead of the waste tier. Absent materials keep the flat cost. nil leaves costs unchanged.
---@field shortage_cost_fn (fun(constraint_name: string, is_reachable: boolean): number)?  Research only. When set (and reachability_gating is off so the hatch is un-gated), the un-gated |shortage_source| objective is priced by this callback instead of the flat elastic_cost -- the hook for the tilted-cost experiment. is_reachable is create_problem's OWN reachability verdict (the same set the gate uses: active lines + deficit seeds + catalyst closure), so a "soft gate" can lift only reachable materials and leave unreachable ones their cheap import hatch. The caller may also close over any precomputed signal (e.g. M.compute_reachability_depth). nil leaves the flat elastic_cost in place.
---@field deficit_exclude table<string, true>?  Research only. Materials never to seed as deficits / closure primers, even when the heuristics pick them. Lets a probe ask the leave-one-out reachability question -- is a seeded material reachable WITHOUT its own seed (a seed otherwise extends reachability to itself, so the shipped build cannot answer it). The excluded material keeps its plain |shortage_source| hatch, so shortage_cost_fn fires for it and reports the leave-one-out verdict. nil excludes nothing.
---@field surplus_cost_fn (fun(constraint_name: string): number)?  Research only. Re-prices the |surplus_sink| (over-production / byproduct disposal) objective instead of the flat elastic_cost. Lowering surplus relative to shortage tests the "byproduct disposal is bookkeeping, not real economic cost" hypothesis: a chain whose cost is byproduct-dominated should beat the import, while a raw-dominated chain (genuine resource spend) is unaffected. nil leaves the flat elastic_cost in place.
---@field surplus_sink_gating boolean?   Default FALSE -- this is NOT shipped behaviour, a research probe (project_sink_side_reachability_gating). When on, gate |surplus_sink| on drainability (the backward dual of reachability): a material that can shed surplus to a free terminal sink loses its penalised over-production escape. Measured to change ~21% of the corpus and break convergence on a few, so it ships OFF; the switch only exists to reproduce that A/B. Off (default): every produced+consumed non-bridge material gets a |surplus_sink|.
---@field target_only_objective boolean?  Target-rescue stage 1 (manage/pre_solve.lua M.target_rescue_step): re-cost the finished build so the target elastics (cost 1) are the ONLY objective; recipe/bridge keep a tiny face regularizer so the optimal face stays bounded for the IPM, everything else is free. The solve's summed |elastic| is T_min -- the least target violation this build can structurally reach (mirrors the reference solver's lexicographic stage 1). Build-only switch: combine with target_budget on the NEXT build to lock the optimum in.
---@field target_budget number?  Target-rescue lock (manage/pre_solve.lua M.target_rescue_step): add one upper-limit row capping the summed target elastics at this value, so the solve keeps the stage-1 target optimum no matter how expensive the violations the chain forces. This fixes the all-zero target collapse: a single weighted LP trades the target against violations at the finite exchange rate target_cost / elastic_cost = 2^10, so any problem needing > 1024 violation units per target unit was rationally abandoned (T relaxed in full -- the trade is linear, hence all-or-nothing). 30/1678 corpus problems before the rescue, 0 after. nil adds no row.
---@field recipe_epsilon number?  Override the flat recipe/bridge cost tier (the futile-loop tie-break; shipped default 2^-6). Used by the cascade stages indirectly (they overwrite recipe costs anyway) and by the machine-polish-vs-plain-epsilon research comparison. The per-key jitter scales as a fraction of this. nil keeps the shipped tier.
---@field bridge_jitter number?  Override the width of the temperature bridges' key-hash tie-break (a bridge costs its class base + bridge_jitter * hash in [0, 1)). The essential-set norm's channel (manage/pre_solve.lua ESSENTIAL_BRIDGE_JITTER): its raw input is priced as low as the default width, so the default lets the routing tie-break decide between plans. nil keeps the default, recipe_epsilon * jitter_strength (2^-10 at the shipped tier).
---@field hatch_exclude table<string, true>?  Cascade deletion final (solver/cascade.lua, also probe_vp_rescue) and the L2 mode compression (manage/pre_solve.lua M.l2_compress_step): materials whose import hatches (intermediate |initial_source| / |shortage_source|) are omitted from the build entirely. Only sound once a stage solve has PROVEN the material's import can be ~zero (that solution witnesses feasibility, so elastic necessity is not violated) -- the deletion encodes the ~zero face structurally, where a ~zero budget row over live hatch variables is numerically hostile to the IPM interior. (The mode compression relaxes the ~zero form of the witness: it deletes a sibling channel whose group keeps a live channel of the same base material and kind, so the finished baseline witnesses that the flow has a surviving channel to fold onto.) Deficit seeds still count for reachability; only the hatch variables disappear. nil omits nothing.
---@field supply_costs table<string, number>?  Intermediates that may be brought in like a raw input, with the objective cost of a slot unit (manage/pre_solve.lua apply_purchase_allowed, the player's "may be bought" marker), keyed by material variable name. Each gets an |initial_source| at that cost INSTEAD of the |shortage_source| the gates would give or deny it, and seeds reachability, so under reachability_gating what is made from it counts as reachable. hatch_exclude still wins: a material named in both has no import. nil supplies nothing.
---@field sink_exclude table<string, true>?  L2 mode compression (manage/pre_solve.lua M.l2_compress_step, solver/mode_compress.lua): materials whose |surplus_sink| dump escape is omitted from the build -- the dump-side mirror of hatch_exclude, under the same sibling-witness soundness rule. nil omits nothing.
---@field import_quad number?  Legacy shorthand for class_quad.shortage_source (below): a diagonal convex quadratic on every |shortage_source| import column, so the material's marginal import cost becomes (linear shortage cost) + import_quad * x -- it RISES with import quantity (project_import_fabricate_convex, the QP route). Folded into class_quad at build time; an explicit class_quad.shortage_source wins. nil / 0 = pure linear (LP) import. (Measured negative for import-vs-fabricate -- the lever is the cost level, not its shape -- but the set_quad/has_quad machinery is a general IPM-native QP capability.)
---@field class_cost table<PrimalKind, number>?  Override the base LINEAR objective cost of an entire variable class, keyed by Primal.kind: "recipe" / "bridge" / "initial_source" / "final_sink" / "surplus_sink" / "shortage_source" / "elastic" / "headroom" (see default_class_cost for the defaults this replaces). The value REPLACES that class's base tier; the structural extras still layer on top of it -- the per-recipe jitter and a source line's product source_cost (recipe), and the per-material shortage/surplus mechanisms (soft gate, overrides, callbacks), which now scale the class base rather than the hardcoded tier. `recipe`'s fallback is the recipe_epsilon option; `initial_source`'s is the per-material source_cost_of. The structural slacks ("slack" / "linf_peak") are not steerable and ignore this. nil leaves every default.
---@field class_quad table<PrimalKind, number>?  Diagonal convex quadratic coefficient (the ½·q·x² curvature) placed on EVERY variable of a class, keyed by Primal.kind (same keys as class_cost). q must be >= 0 to stay convex; the first nonzero flips problem.has_quad (the QP Newton path). import_quad is the shortage_source shorthand and is merged in here. nil leaves every class purely linear.

---Create linear programming problems.
---@param solution_name string
---@param constraints Constraint[]
---@param production_lines NormalizedProductionLine[]
---@param forced_imports table<string, true>?  Material variable names to seed as |initial_source| imports when unreachable (in addition to the heuristic deficits). The diagnose-then-reclassify pass fills this with the AVOIDABLE cheats from a first solve (see M.diagnose_avoidable_cheats). nil leaves behaviour unchanged.
---@param options CreateProblemOptions?  Research ablation switches for the cycle-material escape-hatch preprocessing; nil (the in-engine default) leaves every mechanism on.
---@return Problem
function M.create_problem(solution_name, constraints, production_lines, forced_imports, options)
    local problem = problem_generator.new(solution_name)

    -- Cycle-material escape-hatch switches. ALL DEFAULT OFF: with no options the
    -- build is the PLAIN problem -- un-gated and with no cycle-entry seeding, so
    -- every produced+consumed material gets both a |surplus_sink| and a flat
    -- |shortage_source| (the produced-only / consumed-only materials get a
    -- |final_sink| / |initial_source| respectively). The gated solver paths (the
    -- legacy norm and the cascade) turn these on explicitly. Read once here so
    -- the gated sites below stay readable.
    options = options or {}
    local opt_deficit_seeding = options.deficit_seeding == true
    local opt_catalyst_closure = options.catalyst_closure == true
    local opt_reachability_gating = options.reachability_gating == true
    -- Research probe; unlike the three above it defaults OFF (the shipped build
    -- never gates surplus_sink), so only an explicit `true` from the headless
    -- worker turns it on.
    local opt_surplus_sink_gating = options.surplus_sink_gating == true
    -- Research probe (tilted-cost experiment): callback that re-prices the
    -- un-gated |shortage_source| objective. nil leaves the flat elastic_cost.
    local opt_shortage_cost_fn = options.shortage_cost_fn
    local opt_surplus_cost_fn = options.surplus_cost_fn
    -- Soft gate (shipped gating replacement) and observe_price's per-material
    -- overrides. Both re-price the |shortage_source| objective on the same
    -- (un-gated) hatch; overrides win over the soft gate, the soft gate lifts
    -- reachable materials, unreachable ones stay flat.
    local opt_soft_gate_k = options.reachability_soft_gate_k
    local opt_shortage_cost_overrides = options.shortage_cost_overrides
    -- The dump-side mirror of shortage_cost_overrides (the essential-set norm):
    -- a per-material multiplier on the |surplus_sink| objective.
    local opt_surplus_cost_overrides = options.surplus_cost_overrides
    -- Research probe (machine-polish vs plain-epsilon comparison): overrides
    -- the flat recipe_epsilon tier. nil keeps the shipped 2^-10; the per-key
    -- jitter scales with it (it is a fraction OF the tier).
    local opt_recipe_epsilon = options.recipe_epsilon or recipe_epsilon
    -- The width of the bridges' tie-break jitter (see the bridge branch below).
    -- nil keeps the default width, a fraction of the recipe tier.
    local opt_bridge_jitter = options.bridge_jitter or (opt_recipe_epsilon * jitter_strength)
    -- Research probe (the Vp rescue's hatch-deletion final): materials whose
    -- import hatches (intermediate |initial_source| / |shortage_source|) are
    -- omitted entirely. Only sound when a stage solve has already PROVEN the
    -- material's import can be ~zero (the stage solution is the witness, so
    -- elastic necessity is not violated): deletion encodes that face
    -- structurally, where a ~zero budget row over live variables is
    -- numerically hostile to the IPM's interior point. Deficit seeds still
    -- count for reachability; only the hatch variables disappear.
    local opt_hatch_exclude = options.hatch_exclude
    -- L2 mode compression (solver/mode_compress.lua): the dump-side mirror of
    -- hatch_exclude -- materials whose |surplus_sink| escape is omitted so the
    -- L2 spread over sibling dump channels folds onto the group's winner.
    local opt_sink_exclude = options.sink_exclude
    -- The player's "may be bought" materials: an |initial_source| at the given
    -- cost, whatever the gates say about the material.
    local opt_supply_costs = options.supply_costs or {}
    -- Research probe (project_import_fabricate_convex, QP route): a convex
    -- quadratic on every |shortage_source| import column, so its marginal cost
    -- rises with quantity. Set via problem:set_quad; nil/0 = pure linear (LP).
    local opt_import_quad = options.import_quad

    -- Per-class cost overrides (CreateProblemOptions). class_cost replaces a
    -- class's base linear tier (see resolve_class_cost / default_class_cost);
    -- class_quad puts a diagonal convex quadratic on every variable of a class
    -- (see apply_class_quad). Both are keyed by Primal.kind. import_quad is the
    -- legacy shortage_source-only quad shorthand: fold it into a private copy of
    -- class_quad so there is ONE quad code path (an explicit class_quad entry for
    -- shortage_source wins). Empty tables when unset, so the resolvers below stay
    -- branch-free and the no-options build is byte-identical to before.
    local opt_class_cost = options.class_cost or {}
    local opt_class_quad = {}
    if options.class_quad then
        for k, v in pairs(options.class_quad) do opt_class_quad[k] = v end
    end
    if opt_import_quad and opt_import_quad ~= 0 and opt_class_quad.shortage_source == nil then
        opt_class_quad.shortage_source = opt_import_quad
    end

    -- The constraints + normalized lines are the minimal data needed to replay
    -- this in-game solve as a headless fixture, so they log at debug (the bulky
    -- LP internals -- cost/limit/subject/primal -- sit one level lower at trace).
    -- Guarded because the dumps build O(lines) strings eagerly: fs_log args are
    -- evaluated by the caller even when the level would filter the emit. Enable
    -- with `/factory-solver-log-level debug` (or trace for the LP internals too).
    if fs_log.is_enabled("debug") then
        log.debug("-- create_problem input '%s' --", solution_name)
        log.debug("constraints:\n%s", M.dump_constraints(constraints))
        log.debug("normalized lines:\n%s", M.dump_normalized_lines(production_lines))
    end

    local bridges = M.create_temperature_bridges(production_lines)
    -- Bridges are not part of solution.production_lines but their flows do
    -- need to net out in the Final Products / Basic Ingredients panels.
    -- Attach the structured bridge lines so report.get_total_amounts can fold
    -- the LP-solved flows back in without parsing variable-name strings.
    problem.bridges = bridges
    -- Consumer-side acceptance-range fluid variables exist only as bridge
    -- targets: a real recipe product always carries a point temperature
    -- (raw_product_to_amount / resolve_bare_fluid_product give min == max), so
    -- the only thing that ever credits a range variable (min ~= max) is a
    -- temperature bridge. Physically the factory emits fluid at a definite
    -- temperature, never "a range", so a range variable must never carry a
    -- surplus. Collect these so the surplus_sink loop below can deny them an
    -- elastic over-production sink (see the comment there).
    local bridge_target_variables = {} ---@type table<string, true>
    for _, bridge in ipairs(bridges) do
        for _, product in ipairs(bridge.products) do
            bridge_target_variables[tn.typed_name_to_variable_name(product)] = true
        end
    end
    local all_lines = {}
    for _, line in ipairs(production_lines) do all_lines[#all_lines + 1] = line end
    for _, line in ipairs(bridges) do all_lines[#all_lines + 1] = line end

    local active_line_indices, inactive_recipe_variables = M.compute_active_lines(all_lines, constraints)
    problem.inactive_recipe_variables = inactive_recipe_variables

    -- Materials the user pinned with a Constraint. A pinned material is a
    -- genuine requested output even when an in-set recipe also consumes it, so
    -- the produced+consumed branch below grants it a |final_sink| it would
    -- otherwise only get as a terminal product -- otherwise the LP produces the
    -- pinned amount only to dump it all back through the penalised
    -- |surplus_sink|, and nothing actually leaves the factory.
    local constrained_materials = {} ---@type table<string, true>
    for _, c in ipairs(constraints) do
        constrained_materials[tn.typed_name_to_variable_name(c)] = true
    end

    -- Identify cycle materials that need external supply and seed reachability
    -- with them, so the |initial_source| we add downstream behaves like a raw
    -- input. Filter to materials not already reachable through the open
    -- boundary -- an iron-ore that already has a mining recipe doesn't need
    -- a second free supply line just because it also participates in a cycle.
    local pre_reachable = M.compute_reachable_materials(all_lines)
    local raw_deficits, _, seed_candidates = material_cycles.find_deficit_materials(all_lines)
    local deficits = {} ---@type table<string, true>
    if opt_deficit_seeding then
        for name in pairs(raw_deficits) do
            if not pre_reachable[name] then deficits[name] = true end
        end
    end

    -- Diagnose-then-reclassify imports. A first solve found these materials
    -- being fabricated via |shortage_source| even though their recipe set CAN
    -- produce them (export_feasible) -- an AVOIDABLE cheat the cost tiers
    -- preferred over an inefficient real chain. Seed them so they get an
    -- |initial_source| import (and become reachability seeds), which prices in
    -- well below the shortage penalty so the second solve runs the chain or
    -- imports cheaply instead of fabricating. Unavoidable cheats (a material no
    -- flow can produce) are never put here and keep their escape hatch. Filtered
    -- to unreachable names for the same reason as the heuristic deficits.
    if forced_imports then
        for name in pairs(forced_imports) do
            if not pre_reachable[name] then deficits[name] = true end
        end
    end

    -- What the player allows to be bought is an entry point of the line set
    -- too. Not filtered to unreachable names: the player asked for this one, so
    -- it gets its import even where the recipes could make it.
    for name in pairs(opt_supply_costs) do deficits[name] = true end

    -- Research-only leave-one-out hole (see CreateProblemOptions): drop the
    -- excluded materials from the seed set before reachability is derived.
    local opt_deficit_exclude = options.deficit_exclude
    if opt_deficit_exclude then
        for name in pairs(opt_deficit_exclude) do deficits[name] = nil end
    end

    local reachable = M.compute_reachable_materials(all_lines, deficits)

    -- Catalyst-loop closure (purely additive over the mass-losing deficits
    -- above). A closed catalyst cycle turns on materials the net-flow heuristic
    -- cannot flag -- net-zero catalysts (sb-oxide in the antimony purex loop),
    -- or self-sustaining loops that still cannot bootstrap from zero (the
    -- limestone slacked-lime cycle, the tuuphra biological loop). Their
    -- materials stay unreachable even after the deficits are seeded, so the LP
    -- falls back to |shortage_source| to fabricate the demanded product. Seed
    -- the still-unreachable primer candidates one at a time, recomputing
    -- reachability after each, so we never add a seed a previous one already
    -- unblocked (the chicken-and-egg pair only needs one primer; the quality
    -- cascade's downstream tiers become reachable on their own and are never
    -- seeded). Cases that already reach their whole chain skip this loop
    -- entirely -- there is nothing left unreachable to pick.
    while opt_catalyst_closure do
        local pick = nil
        for name in pairs(seed_candidates) do
            if not reachable[name] and not deficits[name]
                and not (opt_deficit_exclude and opt_deficit_exclude[name])
                and (not pick or name < pick) then
                pick = name
            end
        end
        if not pick then break end
        deficits[pick] = true
        reachable = M.compute_reachable_materials(all_lines, deficits)
    end

    -- Sink-side dual of the reachability gate (research probe; off unless the
    -- worker turns it on). A material that can drain its surplus to a free
    -- terminal sink does not also need the penalised |surplus_sink|; one that is
    -- stuck does. Seed with the pinned/constrained materials (they own a free
    -- |final_sink| like the pure products the BFS already seeds itself).
    local drainable = opt_surplus_sink_gating
        and M.compute_drainable_materials(all_lines, constrained_materials)
        or {}

    local included_products, included_ingresients = {}, {} ---@type table<string, true>, table<string, true>
    for i, line in ipairs(all_lines) do
        if not active_line_indices[i] then
            goto continue_line
        end
        local objective_name = tn.typed_name_to_variable_name(line.recipe_typed_name)
        local bridge = is_bridge_line(line)

        for _, value in each_product(line) do
            local constraint_name = tn.typed_name_to_variable_name(value)
            included_products[constraint_name] = value

            local amount = value.amount_per_second
            problem:add_subject_term(objective_name, constraint_name, amount)
            problem:add_subject_term(objective_name, vk.limit(constraint_name), amount)

            -- Skip bridges from the bare-fluid aggregation: a bridge re-labels
            -- single-T flow as range-T (or vice versa) without creating any new
            -- fluid, so counting both the boiler's steam@165 product and the
            -- bridge's steam@[15,1000] product would double the bare-fluid total.
            local bare_limit = bare_fluid_limit_of(value)
            if bare_limit and not bridge then
                problem:add_subject_term(objective_name, bare_limit, amount)
            end
        end

        for _, value in each_ingredient(line) do
            local constraint_name = tn.typed_name_to_variable_name(value)
            included_ingresients[constraint_name] = value

            local amount = value.amount_per_second
            problem:add_subject_term(objective_name, constraint_name, -amount)
        end

        if bridge then
            -- A bridge only re-labels one fluid temperature range as another; it
            -- creates no material, so it carries no base cost (a bridge hop must
            -- stay free relative to source/elastic, or the LP would skip a needed
            -- temperature conversion). But when several bridges can route the same
            -- fluid they are all cost-0 and the LP is indifferent between them --
            -- a degenerate face whose free dimension lives entirely on the bridge
            -- variables. The interior-point method picks its analytic centre cold,
            -- so the realized bridge flows drift across warm-started re-solves
            -- (the seed26-class "temperature plumbing wobble": measured ~0.29 wide
            -- on the explorer corpus, three orders above the recipe wobble). The
            -- recipe jitter above cannot reach it -- bridges take neither the base
            -- epsilon nor that jitter. So give each bridge the SAME deterministic
            -- key-hash jitter, WITHOUT the recipe_epsilon base: a distinct
            -- small cost in [0, recipe_epsilon * jitter_strength) that picks one
            -- canonical routing without pricing the hop. Three orders below
            -- source_cost, so it never makes the LP skip a bridge.
            --
            -- It is not infinitesimal, though: at the shipped tier the width is
            -- 2^-10 per slot unit (it was 2^-14 until recipe_epsilon moved from
            -- 2^-10 to 2^-6 and took this fraction of it along), i.e. a
            -- sixteenth of a machine per unit bridged, and a bridge carries
            -- whole fluid flows. Where a build prices something that low on
            -- purpose the routing tie-break outweighs it, so such a build
            -- narrows the width (options.bridge_jitter; the essential norm does,
            -- see ESSENTIAL_BRIDGE_JITTER in manage/pre_solve.lua).
            local bridge_base = resolve_class_cost(opt_class_cost, "bridge")
            local bridge_cost = bridge_base + opt_bridge_jitter * key_unit_hash(objective_name)
            problem:add_objective(objective_name, bridge_cost, true, "bridge")
            apply_class_quad(problem, opt_class_quad, objective_name, "bridge")
        else
            -- A user source recipe is priced at source_cost on its product so
            -- the LP treats it like a declared external input rather than a
            -- free fountain. Sinks (and every other virtual recipe) stay at
            -- slack_cost = 0.
            -- Flat epsilon plus a per-recipe hash jitter (both inside the
            -- recipe_epsilon tier) so genuinely tied recipes resolve to one
            -- canonical vertex instead of an analytic-centre split.
            local recipe_tier = resolve_class_cost(opt_class_cost, "recipe", opt_recipe_epsilon)
            local recipe_cost = recipe_tier * (1 + jitter_strength * key_unit_hash(objective_name))
            if is_source_line(line) and line.products[1] then
                recipe_cost = source_cost_of(line.products[1]) + recipe_cost
            end
            problem:add_objective(objective_name, recipe_cost, true, "recipe")
            problem:add_subject_term(objective_name, vk.limit(objective_name), 1)
            apply_class_quad(problem, opt_class_quad, objective_name, "recipe")
        end
        ::continue_line::
    end

    for constraint_name, value in pairs(included_products) do
        if not included_ingresients[constraint_name] then
            goto continue
        end
        included_products[constraint_name] = nil
        included_ingresients[constraint_name] = nil

        problem:add_equivalence_constraint(constraint_name, 0)

        -- A bridge-target range variable gets no surplus_sink. Otherwise the LP
        -- is indifferent between leaving over-production on the producer's point
        -- variable or on the consumer's range variable (both priced at
        -- elastic_cost), and the interior-point solver centers the surplus
        -- across both -- leaking a range temperature ("15-100") into Final
        -- Products even though fluid physically leaves at a single temperature.
        -- Denying the range an over-production sink forces the bridge flow to
        -- equal consumption exactly, so every surplus stays on the physical
        -- point variable (which keeps its own surplus_sink as a category-1
        -- producer/consumer). Underproduction is still relaxed by the
        -- shortage_source / initial_source escape hatches added below.
        if not bridge_target_variables[constraint_name]
            and not (opt_surplus_sink_gating and drainable[constraint_name])
            and not (opt_sink_exclude and opt_sink_exclude[constraint_name]) then
            local elastic_name = vk.surplus_sink(constraint_name)
            local surplus_cost = resolve_class_cost(opt_class_cost, "surplus_sink")
            -- Per-material override (the essential-set norm): scales the class
            -- base, so it composes with a class_cost.surplus_sink override.
            if opt_surplus_cost_overrides then
                local mult = opt_surplus_cost_overrides[constraint_name]
                if mult then surplus_cost = surplus_cost * mult end
            end
            -- Research-only callback, authoritative when set (headless ablation).
            if opt_surplus_cost_fn then
                surplus_cost = opt_surplus_cost_fn(constraint_name)
            end
            problem:add_objective(elastic_name, surplus_cost, false, "surplus_sink", constraint_name)
            problem.primals[elastic_name].material_base = base_material_of(value, constraint_name)
            problem:add_subject_term(elastic_name, constraint_name, -amount_weight_of(value))
            apply_class_quad(problem, opt_class_quad, elastic_name, "surplus_sink")
        end
        -- Cycle entry points identified by find_deficit_materials get a
        -- |initial_source| at source_cost: they are the natural external
        -- inputs of the cycle (think cu/normal + ir/normal in a quality
        -- recycling chain with no copper / iron producer registered).
        -- Without this, an all-in-cycle chain has no way to start and the
        -- LP would have to lean on |shortage_source| at penalty cost,
        -- producing solutions that look "OK" numerically but hide the
        -- external input behind the slack-vs-source distinction. source_cost
        -- is far below elastic_cost so the shortage gate is unaffected.
        if opt_hatch_exclude and opt_hatch_exclude[constraint_name] then --[[
            Deletion mode (research): no import hatch at all for this
            intermediate -- see opt_hatch_exclude above. ]]
        elseif deficits[constraint_name] then
            local slack_name = vk.initial_source(constraint_name)
            local w = amount_weight_of(value)
            local supply_cost = opt_supply_costs[constraint_name]
                or resolve_class_cost(opt_class_cost, "initial_source")
            problem:add_objective(slack_name, supply_cost, false, "initial_source", constraint_name)
            problem:add_subject_term(slack_name, constraint_name, w)
            problem:add_subject_term(slack_name, vk.limit(constraint_name), w)

            local bare_limit = bare_fluid_limit_of(value)
            if bare_limit then
                problem:add_subject_term(slack_name, bare_limit, w)
            end
            apply_class_quad(problem, opt_class_quad, slack_name, "initial_source")
        elseif not (opt_reachability_gating and reachable[constraint_name]) then
            -- |shortage_source| is the import-vs-fabricate escape. Reachable
            -- materials (reachable from raw inputs or promoted deficits) must run
            -- their producer chain rather than pay elastic_cost to fabricate
            -- intermediates (the Fulgora-scrap wrong-solution). The shipped build
            -- enforces that as a SOFT gate (reachability_soft_gate_k): the hatch
            -- exists but is priced at elastic_cost*k so the chain wins. The legacy
            -- HARD gate (opt_reachability_gating) instead denies the hatch
            -- entirely and is kept for the A/B; when it is on, reachable materials
            -- skip this branch. Materials in dead-end / mass-losing cycles the
            -- deficit heuristic did not catch stay unreachable and keep the flat
            -- hatch -- their import-vs-fabricate is observe_price's job, repriced
            -- per material through shortage_cost_overrides.
            local elastic_name = vk.shortage_source(constraint_name)
            local is_reachable = reachable[constraint_name] == true
            -- The base tier (class_cost override, else elastic_cost). The soft
            -- gate and the per-material override scale THIS base, so they compose
            -- with a class_cost.shortage_source override (identical to the old
            -- elastic_cost when none is set).
            local shortage_base = resolve_class_cost(opt_class_cost, "shortage_source")
            local shortage_cost = shortage_base
            if opt_soft_gate_k and is_reachable then
                shortage_cost = shortage_base * opt_soft_gate_k
            end
            -- Per-material override (observe_price) takes precedence over the gate.
            if opt_shortage_cost_overrides then
                local mult = opt_shortage_cost_overrides[constraint_name]
                if mult then shortage_cost = shortage_base * mult end
            end
            -- Research-only callback, authoritative when set (headless ablation).
            if opt_shortage_cost_fn then
                shortage_cost = opt_shortage_cost_fn(constraint_name, is_reachable)
            end
            local w = amount_weight_of(value)
            problem:add_objective(elastic_name, shortage_cost, false, "shortage_source", constraint_name)
            problem.primals[elastic_name].material_base = base_material_of(value, constraint_name)
            problem:add_subject_term(elastic_name, constraint_name, w)
            problem:add_subject_term(elastic_name, vk.limit(constraint_name), w)

            local bare_limit = bare_fluid_limit_of(value)
            if bare_limit then
                problem:add_subject_term(elastic_name, bare_limit, w)
            end

            -- Convex curvature on this import column so its marginal cost rises
            -- with import quantity (class_quad.shortage_source, or the import_quad
            -- shorthand folded into it). No cap row, so no IPM-convergence tax;
            -- the L2 norm uses M.shape_l2 (a post-pass) instead.
            apply_class_quad(problem, opt_class_quad, elastic_name, "shortage_source")
        end
        ::continue::
    end

    for constraint_name, value in pairs(included_products) do
        problem:add_equivalence_constraint(constraint_name, 0)

        local slack_name = vk.final_sink(constraint_name)
        problem:add_objective(slack_name, resolve_class_cost(opt_class_cost, "final_sink"), false, "final_sink", constraint_name)
        problem:add_subject_term(slack_name, constraint_name, -amount_weight_of(value))
        apply_class_quad(problem, opt_class_quad, slack_name, "final_sink")
    end

    for constraint_name, value in pairs(included_ingresients) do
        problem:add_equivalence_constraint(constraint_name, 0)

        local slack_name = vk.initial_source(constraint_name)
        local w = amount_weight_of(value)
        problem:add_objective(slack_name, resolve_class_cost(opt_class_cost, "initial_source"), false, "initial_source", constraint_name)
        problem:add_subject_term(slack_name, constraint_name, w)
        problem:add_subject_term(slack_name, vk.limit(constraint_name), w)

        local bare_limit = bare_fluid_limit_of(value)
        if bare_limit then
            problem:add_subject_term(slack_name, bare_limit, w)
        end
        apply_class_quad(problem, opt_class_quad, slack_name, "initial_source")
    end

    for _, constraint in ipairs(constraints) do
        local constraint_material = tn.typed_name_to_variable_name(constraint)
        local constraint_name = vk.limit(constraint_material)
        local limit = constraint.limit_amount_per_second

        if constraint.limit_type == "upper" then
            -- The cap's pos_slack is the headroom (limit - production); pricing it
            -- at target_cost pulls production UP to the cap -- the cap is a target,
            -- not merely a bound (see tests/cases/lp_constraint_types.lua). It is
            -- neither a passive |slack| (it carries the objective) nor an |elastic|
            -- (it fills a ceiling instead of relaxing a demand), so it gets its own
            -- "headroom" kind, with .material set, so target readers count it
            -- alongside elastic and map it back to the constrained material.
            local slack_name = problem:add_upper_limit_constraint(constraint_name, limit, amount_weight_of(constraint))
            problem:update_objective_cost(slack_name, resolve_class_cost(opt_class_cost, "headroom"))
            local pull = problem.primals[slack_name]
            pull.kind = "headroom"
            pull.material = constraint_material
            apply_class_quad(problem, opt_class_quad, slack_name, "headroom")
        elseif constraint.limit_type == "lower" then
            problem:add_lower_limit_constraint(constraint_name, limit)

            -- target_cost (not elastic_cost) so the bound dominates the
            -- surplus_sink ledger: a producer chain that emits many
            -- unclearable by-products costs O(N) * elastic_cost per unit
            -- of target, which used to outweigh elastic_cost paid once on
            -- the bound itself. The LP would then satisfy the user's
            -- `lower` by activating the elastic and parking every recipe
            -- at zero (observed on Fulgora with electromagnetic-science-
            -- pack lower=0.5). Mirrors the target_cost slack on `upper`.
            local elastic_name = vk.elastic(constraint_name)
            problem:add_objective(elastic_name, resolve_class_cost(opt_class_cost, "elastic"), false, "elastic", constraint_material)
            problem:add_subject_term(elastic_name, constraint_name, amount_weight_of(constraint))
            apply_class_quad(problem, opt_class_quad, elastic_name, "elastic")
        elseif constraint.limit_type == "equal" then
            problem:add_equivalence_constraint(constraint_name, limit)

            local elastic_name = vk.elastic(constraint_name)
            problem:add_objective(elastic_name, resolve_class_cost(opt_class_cost, "elastic"), false, "elastic", constraint_material)
            problem:add_subject_term(elastic_name, constraint_name, amount_weight_of(constraint))
            apply_class_quad(problem, opt_class_quad, elastic_name, "elastic")
        else
            assert()
        end
    end

    -- Target rescue (see CreateProblemOptions): the budget row locks the summed
    -- target elastics at stage 1's optimum; the stage-1 re-cost makes them the
    -- only objective. Last so every elastic above already exists.
    if options.target_budget then
        local budget_name = vk.target_budget()
        problem:add_upper_limit_constraint(budget_name, options.target_budget)
        for key, primal in pairs(problem.primals) do
            -- headroom (an upper cap's pull-slack) is a target variable too --
            -- the reference's stage-1 is_target counts elastic OR headroom -- so
            -- the row that locks the target tier must cap both, or a lower stage
            -- could shed an upper cap's fill to save machines / imports.
            if primal.kind == "elastic" or primal.kind == "headroom" then
                problem:add_subject_term(key, budget_name, 1)
            end
        end
    end
    if options.target_only_objective then
        for _, primal in pairs(problem.primals) do
            if primal.kind == "elastic" or primal.kind == "headroom" then
                primal.cost = 1
            elseif primal.kind == "recipe" or primal.kind == "bridge" then
                primal.cost = target_rescue_epsilon
            else
                primal.cost = 0
            end
        end
    end

    return problem
end

---Diagnose the AVOIDABLE cheats in a converged solve: materials the LP
---fabricated through |shortage_source| (or relaxed a constraint on via
---|elastic|) even though their recipe set can actually produce them
---(material_cycles.export_feasible). These are the ones a second solve should
---import rather than fabricate -- the cost tiers preferred the cheap shortage
---over an inefficient but valid real chain. UNAVOIDABLE cheats (no recipe flow
---makes the material -- a fabricated dead-end intermediate, or a base resource
---only the prototype layer knows is suppliable) are left out so they keep the
---escape hatch. Feed the result back as create_problem's `forced_imports` and
---re-solve.
---
---`x` is the packed primal map (variable name -> value) from a finished solve;
---`primals` is the matching Problem.primals, read for each variable's class.
---@param x table<string, number>
---@param primals table<string, Primal>
---@param production_lines NormalizedProductionLine[]
---@param epsilon number?  treat |x| below this as zero (default 1e-6)
---@return table<string, true> avoidable  material variable names to re-import
function M.diagnose_avoidable_cheats(x, primals, production_lines, epsilon)
    epsilon = epsilon or 1e-6

    -- Collect the materials that carry a non-zero cheat, deduped. Each escape
    -- variable's Primal records the base material key it stands in for (both
    -- shortage_source and elastic set .material), so read it off the metadata
    -- instead of stripping the prefix off the variable name. A bare |elastic|
    -- without a material maps to no single material and is skipped.
    local cheated = {} ---@type table<string, true>
    for name, value in pairs(x) do
        if math.abs(value) > epsilon then
            local p = primals[name]
            if p and (p.kind == "shortage_source" or p.kind == "elastic") and p.material then
                cheated[p.material] = true
            end
        end
    end

    -- export_feasible must see the SAME graph create_problem solved: a cycle that
    -- closes only through a temperature bridge (the limestone slacked-lime loop,
    -- produced @[10,10] / consumed @[10,100]) is not a cycle in the bare line set,
    -- so build the bridges here too before testing.
    local all_lines = {}
    for _, line in ipairs(production_lines) do all_lines[#all_lines + 1] = line end
    for _, line in ipairs(M.create_temperature_bridges(production_lines)) do
        all_lines[#all_lines + 1] = line
    end

    local avoidable = {} ---@type table<string, true>
    for material in pairs(cheated) do
        if material_cycles.export_feasible(all_lines, material) then
            avoidable[material] = true
        end
    end
    return avoidable
end

---Diagnose the PAPER targets in a converged solve: material targets the plan
---covers by bringing the target material in and letting it out again, with no
---recipe making or using it.
---
---The |limit| row of a material target counts what the recipes make PLUS every
---import of that material (see the limit terms in M.create_problem), so that a
---target on a raw input reads as an input budget and a loop's own makeup counts
---towards what the loop puts out. The same row is therefore also satisfied by
---an import that goes straight back out through the material's |surplus_sink|
----- cheaper than a real plan wherever the material sits at a loop-makeup
---position whose loop costs more to run than the import. Such a plan runs
---nothing for the target: the books say "met" and the factory makes nothing.
---
---What the recipes account for is  made + max(0, imported - dumped): the amount
---they make, or -- when more is used than made -- the amount they use (the part
---of an import that is not dumped is used: the material's balance row says so,
---temperature bridges included). A target is a paper target when that is less
---than what the solve claims to deliver (the asked amount less the target's own
---relaxation) by more than the tolerance.
---
---`x` is the packed primal map from a finished solve and `primals` the matching
---Problem.primals; the import / dump / relaxation variables are found by their
---class and material, never by name.
---@param x table<string, number>
---@param primals table<string, Primal>
---@param constraints Constraint[]
---@param production_lines NormalizedProductionLine[] The user lines (a temperature bridge only relabels a fluid, it makes nothing).
---@param rel number Tolerance relative to the delivered amount.
---@param abs number Absolute tolerance, per second.
---@return table<string, true> materials Material variable keys the paper targets cover (every temperature variant of a bare-fluid target); empty when there is none.
function M.diagnose_paper_targets(x, primals, constraints, production_lines, rel, abs)
    -- Solver units per material key: what is brought in, what is let out, and
    -- how far each target was relaxed.
    local imported, dumped, relaxed = {}, {}, {} ---@type table<string, number>, table<string, number>, table<string, number>
    for key, primal in pairs(primals) do
        local material = primal.material
        local value = material and math.abs(x[key] or 0) or 0
        if value > 0 then
            ---@cast material string
            local kind = primal.kind
            if kind == "shortage_source" or kind == "initial_source" then
                imported[material] = (imported[material] or 0) + value
            elseif kind == "surplus_sink" then
                dumped[material] = (dumped[material] or 0) + value
            elseif kind == "elastic" or kind == "headroom" then
                relaxed[material] = (relaxed[material] or 0) + value
            end
        end
    end

    local paper = {} ---@type table<string, true>
    for _, constraint in ipairs(constraints) do
        local kind = constraint.type
        if kind == "item" or kind == "fluid" or kind == "virtual_material" then
            local target = tn.typed_name_to_variable_name(constraint)
            -- A bare fluid target covers every temperature variant (the bare
            -- |limit| row of M.create_problem).
            local bare = kind == "fluid" and constraint.minimum_temperature == nil
            local function covers(value)
                if bare then return value.type == "fluid" and value.name == constraint.name end
                return tn.typed_name_to_variable_name(value) == target
            end

            local made = 0
            local keys = {} ---@type table<string, number>
            for _, line in ipairs(production_lines) do
                local rate = math.max(0, x[tn.typed_name_to_variable_name(line.recipe_typed_name)] or 0)
                for _, value in each_product(line) do
                    if covers(value) then
                        keys[tn.typed_name_to_variable_name(value)] = amount_weight_of(value)
                        made = made + rate * value.amount_per_second
                    end
                end
                for _, value in each_ingredient(line) do
                    if covers(value) then
                        keys[tn.typed_name_to_variable_name(value)] = amount_weight_of(value)
                    end
                end
            end
            local net_import = 0
            for key, weight in pairs(keys) do
                net_import = net_import + weight * ((imported[key] or 0) - (dumped[key] or 0))
            end

            local delivered = constraint.limit_amount_per_second - amount_weight_of(constraint) * (relaxed[target] or 0)
            local accounted = made + math.max(0, net_import)
            if accounted < delivered - (rel * math.abs(delivered) + abs) then
                for key in pairs(keys) do paper[key] = true end
            end
        end
    end
    return paper
end

---Shape the L2 ("balanced") norm onto a freshly-built ungated baseline problem
---(solver_norm == "l2"; see manage/pre_solve.lua). This is exactly the research
---QP cost structure (tests/research/probe_amount_dump.lua build_qp): the two
---violation elastics (|shortage_source| import + |surplus_sink| dump) drop to a
---pure diagonal convex quadratic (linear cost 0, set_quad = quad), and the
---legitimate ports (|initial_source| / |final_sink|) drop to cost 0. The optimum
---then minimizes the L2 norm of the import/dump imbalance, spreading it evenly
---across equivalent channels instead of L1's concentrate-into-one.
---
---Two things make this build the chain instead of cheating by importing what it
---could make (verified on a buildable chain + seed_143):
---  * the ports are FREE, so building (a recipe consuming a free raw) is cheaper
---    than the quadratic import -- with the ports left at source_cost the import
---    undercut the build and L2 leaked buildable imports;
---  * the L2 build uses a TINY recipe_epsilon (manage/pre_solve.lua), so the
---    build-vs-import crossover (quad*x = recipe cost) sits at a negligible x.
---Targets (kinds "elastic" / "headroom") are left at their target_cost tier so
---they are still met first. Flips problem.has_quad (the QP Newton path).
---
---`floor` (default 0) is a small LINEAR cost kept on each violation alongside the
---quad -- the elastic-net L1 admixture. The pure quad has zero marginal cost at
---the origin, so a 0-optimal violation parks at the analytic-centre dust instead
---of snapping to 0; a floor above the IPM zero-resolution threshold sqrt(mu) gives
---it a reduced cost the dual-certified zero-purification can act on. It is
---negligible against the quad for real (non-zero) violations, so the L2 optimum is
---unchanged; it only bites near 0. See manage/pre_solve.lua (VIOLATION_FLOOR) for
---why the quad is also scaled up rather than relying on the floor alone.
---@param problem Problem  A freshly built ungated baseline.
---@param quad number  The diagonal quadratic coefficient on each violation (research QUAD0 = 2).
---@param floor number?  Linear cost retained on each violation elastic (default 0).
function M.shape_l2(problem, quad, floor)
    floor = floor or 0
    for key, p in pairs(problem.primals) do
        if p.kind == "shortage_source" or p.kind == "surplus_sink" then
            p.cost = floor
            problem:set_quad(key, quad)
        elseif p.kind == "initial_source" or p.kind == "final_sink" then
            p.cost = 0
        end
    end
end

---The L2 violation-lock grouping key: one lock row per (kind, base material)
---group, NOT per violation column. Two reasons the coarser grain is the right
---one: (1) it is the SAME grouping the mode-compression fold uses
---(solver/mode_compress.lua M.plan -- keep the two in sync), so folding a
---group's sibling channels onto its winner re-routes flow WITHIN one group and
---never trips a lock; (2) the problem definition's violation ledger is per
---material -- letting stage 2 redistribute a fixed violation total across one
---fluid's temperature variants is exactly the degeneracy the fold collapses
---anyway, while the group total stays pinned.
---@param p Primal a shortage_source / surplus_sink primal
---@return string
local function violation_group_key(p)
    return p.kind .. "|" .. (p.material_base or p.material)
end

---The |coefficient| of a violation column on its material row: the per-kind
---amount weight, so coefficient * x is the PHYSICAL flow (mirrors the
---mode-compression plan's physical read).
---@param problem Problem
---@param key string
---@param p Primal
---@return number
local function violation_weight(problem, key, p)
    local terms = problem.subject_terms[key]
    return math.abs((terms and p.material and terms[p.material]) or 1)
end

---Measure the per-group violation caps for the L2 two-stage solve from a
---finished stage-1 (measurement) build: cap = the group's physical violation
---total at the stage-1 optimum, plus an IPM margin (relative residual + an
---absolute floor when the optimum is 0 -- the same shape as the target-rescue
---budget). Groups whose optimum is 0 are included ON PURPOSE: their abs-floor
---cap is what stops stage 2 from opening a violation channel the measurement
---never used. Per-variable pinning was rejected for the group grain above;
---the strict convexity of the violation quad makes the stage-1 violation
---vector (hence every group total) unique even where the recipe face is
---degenerate, so the caps are well-defined.
---@param problem Problem The finished stage-1 build.
---@param x table<string, number> The converged primal values (PackedVariables.x).
---@param margin_rel number
---@param margin_abs number
---@return table<string, number> caps Physical-unit cap per violation group key.
function M.plan_violation_locks(problem, x, margin_rel, margin_abs)
    local caps = {}
    for key, p in pairs(problem.primals) do
        if (p.kind == "shortage_source" or p.kind == "surplus_sink") and p.material then
            local group = violation_group_key(p)
            local phys = violation_weight(problem, key, p) * (x[key] or 0)
            caps[group] = (caps[group] or 0) + phys
        end
    end
    for group, total in pairs(caps) do
        caps[group] = total + math.max(total * margin_rel, margin_abs)
    end
    return caps
end

---Apply the measured violation caps to a freshly built + shape_l2'd problem:
---one upper-limit row per group present in THIS build, with each member
---violation column entering at its physical weight. A rebuild may carry fewer
---members than the measurement (the mode-compression fold excludes group
---losers via hatch_exclude / sink_exclude); the survivors still route into
---their group's row, so the fold's winner absorbs the group total without
---tripping the cap. Groups with no member in this build are skipped.
---
---Why the lock exists: the single weighted L2 objective trades the recipe
---tier against the violation quad at the finite rate eps*M (M = machines per
---product unit), which on machine-heavy chains buys real violation with
---machines -- breaking the problem definition's V >> M lexicography (the
---PyBlock guar report: 11% of an Exact target imported). The caps restore the
---tiers: stage 2 minimizes machines only AMONG the violation-optimal answers.
---@param problem Problem A stage-2 build (create_problem + shape_l2).
---@param caps table<string, number> From M.plan_violation_locks.
function M.apply_violation_locks(problem, caps)
    local added = {}
    for key, p in pairs(problem.primals) do
        if (p.kind == "shortage_source" or p.kind == "surplus_sink") and p.material then
            local group = violation_group_key(p)
            local cap = caps[group]
            if cap then
                local row = vk.l2_lock(group)
                if not added[group] then
                    problem:add_upper_limit_constraint(row, cap)
                    added[group] = true
                end
                problem:add_subject_term(key, row, violation_weight(problem, key, p))
            end
        end
    end
end

---Shape an L∞ ("leveled" / min-max) stage onto a freshly-built ungated baseline
---problem (the solver_norm == "linf" path; see manage/pre_solve.lua M.linf_step).
---Two lexicographic stages over the SAME violation elastics the L1 build already
---priced (|shortage_source| imports + |surplus_sink| dumps):
---
---  "minmax": minimize the PEAK violation. A single peak primal t is added with
---            cost 1 and pulled up to the largest violation by one cap row per
---            violation column (t - x_v >= 0 => t >= x_v). Every other column
---            drops to a tiny uniform epsilon floor (recipe_epsilon), so t
---            dominates the objective (min peak) while the floor keeps the face
---            bounded -- no free import/dump wash through the zero-cost ports.
---            The solve's t value is the least achievable peak, t_min.
---  "capped": LEAVE the build's normal L1 elastic_cost in place (t gets cost 0)
---            and add t <= t_cap (t_cap = t_min + margin). Minimizing then picks,
---            among all solutions whose peak stays under the cap, the least-total
---            (and machine-lean via the recipe tier) one -- the leveled answer.
---
---The target budget (tier-1) is threaded separately as create_problem's
---target_budget option on both stage builds, so targets are still met first.
---@param problem Problem  A freshly built ungated baseline (linear elastic_cost).
---@param stage "minmax"|"capped"
---@param t_cap number?  The locked peak budget; required (and only used) for "capped".
function M.shape_minmax(problem, stage, t_cap)
    local peak = vk.linf_peak()
    -- Collect the violation columns BEFORE adding any new primal (the cap-row
    -- slacks and the peak would otherwise show up in this scan).
    local violations = {}
    for key, p in pairs(problem.primals) do
        if p.kind == "shortage_source" or p.kind == "surplus_sink" then
            violations[#violations + 1] = key
        end
    end

    problem:add_objective(peak, stage == "minmax" and 1 or 0, false, "linf_peak")
    for _, v in ipairs(violations) do
        -- t - x_v >= 0  (=> t >= x_v): a >= row with the peak at +1, the
        -- violation at -1. The row's negative slack carries the gap.
        local row = vk.linf_cap(v)
        problem:add_lower_limit_constraint(row, 0)
        problem:add_subject_term(peak, row, 1)
        problem:add_subject_term(v, row, -1)
    end

    if stage == "minmax" then
        -- Re-cost to lexicographic targets >> peak >> flows. t (cost 1) governs
        -- the peak; the target elastics (kinds "elastic" / "headroom") keep their
        -- built target_cost tier so meeting the targets still dominates t; every
        -- other non-slack column drops to a uniform recipe_epsilon floor, which
        -- bounds the face and resolves the degenerate wash toward minimal flow
        -- without competing with t.
        for key, p in pairs(problem.primals) do
            if key == peak then
                -- keep cost 1
            elseif p.kind == "elastic" or p.kind == "headroom" then
                -- target relaxation: leave the build's target_cost tier intact.
            elseif p.kind == "slack" then
                p.cost = 0
            else
                p.cost = recipe_epsilon
            end
        end
    else
        -- Capped: keep the build's normal L1 costs; lock the peak under t_cap.
        local budget = vk.linf_cap_budget()
        problem:add_upper_limit_constraint(budget, t_cap or 0)
        problem:add_subject_term(peak, budget, 1)
    end
end

-- Cost tiers exported so solver/observe_price.lua can compute its ceiling
-- (target_cost / (elastic_cost * qty)) and its per-material shortage multipliers
-- against the same constants the LP is priced with, instead of duplicating them.
M.elastic_cost = elastic_cost
M.amount_weight_of = amount_weight_of
M.key_unit_hash = key_unit_hash
M.target_cost = target_cost

return M
