-- "Nuc Sample": a real pyanodon plan of the maintainer, as an explorer-style
-- dump ({ meta, constraints, normalized_lines }) with the markers the plan was
-- shared with. 25 lines from uranium ore to nuclear samples; the only target is
-- "use 15 uranium ore a second"; 20 materials are marked "may be left over".
--
-- It is the plan the "may be bought" marker was built for
-- (docs/research/purchase-marker.md): as shared, the lines from the reactor
-- down run nothing, because past the fuel cell they need antimony oxide and
-- plastic from outside. tests/cases/marker_nuc_sample.lua pins how many lines
-- run under which markers; the audit tools read the file like any dump
-- (tests/audit/marker_reach.lua --dump, make_sheets.lua --dump).
--
-- Normalized on Factorio 2.1.28 with the pyanodon set (PyBlock 3.3.1 included),
-- default research bonuses. NOT shipped (tests/* is in info.json
-- package.ignore). Source: the maintainer's share string of 2026-12-28.
return {
  meta = { seed = 0, target_label = "uranium-ore", tolerance = 1e-7, iterate_limit = 600, step_cap = 60000 },
  constraints = {
    { type = "item", name = "uranium-ore", quality = "normal", limit_type = "lower", limit_amount_per_second = 15 },
  },
  surplus_allowed = {
    { type = "item", name = "nuclear-sample", quality = "normal" },
    { type = "fluid", name = "industrial-solvent", quality = "normal", minimum_temperature = 10, maximum_temperature = 10 },
    { type = "fluid", name = "soda-ash", quality = "normal", minimum_temperature = 10, maximum_temperature = 10 },
    { type = "item", name = "pu-238", quality = "normal" },
    { type = "item", name = "pu-242", quality = "normal" },
    { type = "item", name = "pu-239", quality = "normal" },
    { type = "item", name = "pu-240", quality = "normal" },
    { type = "item", name = "pu-241", quality = "normal" },
    { type = "item", name = "plutonium-oxide", quality = "normal" },
    { type = "item", name = "sb-oxide", quality = "normal" },
    { type = "fluid", name = "hydrofluoric-acid", quality = "normal", minimum_temperature = 10, maximum_temperature = 10 },
    { type = "fluid", name = "phosphine-gas", quality = "normal", minimum_temperature = 15, maximum_temperature = 15 },
    { type = "fluid", name = "purex-concentrate-1", quality = "normal", minimum_temperature = 10, maximum_temperature = 10 },
    { type = "item", name = "sb-hpo-pu", quality = "normal" },
    { type = "fluid", name = "sb-phosphate-2", quality = "normal", minimum_temperature = 10, maximum_temperature = 10 },
    { type = "fluid", name = "plutonium-peroxide", quality = "normal", minimum_temperature = 10, maximum_temperature = 10 },
    { type = "item", name = "plastic-bar", quality = "normal" },
    { type = "virtual_material", name = "<heat>", quality = "normal" },
    { type = "fluid", name = "phosphoric-acid", quality = "normal", minimum_temperature = 10, maximum_temperature = 10 },
    { type = "fluid", name = "phosphorous-acid", quality = "normal", minimum_temperature = 10, maximum_temperature = 10 },
  },
  normalized_lines = {
  {
    recipe_typed_name = { type = "recipe", name = "nuclear-sample", quality = "normal" },
    products = {
      { type = "item", name = "nuclear-sample", quality = "normal", amount_per_second = 0.23999999999999999 },
    },
    ingredients = {
      { type = "item", name = "automation-science-pack", quality = "normal", amount_per_second = 0.2 },
      { type = "item", name = "pu-238", quality = "normal", amount_per_second = 0.2 },
      { type = "fluid", name = "boric-acid", quality = "normal", amount_per_second = 20, minimum_temperature = 0, maximum_temperature = 10 },
      { type = "fluid", name = "industrial-solvent", quality = "normal", amount_per_second = 20, minimum_temperature = 10, maximum_temperature = 100 },
      { type = "fluid", name = "aromatics", quality = "normal", amount_per_second = 10, minimum_temperature = 10, maximum_temperature = 100 },
    },
    power_per_second = 6866666.666666667,
    pollution_per_second = 0.0033999999999999995,
  },
  {
    recipe_typed_name = { type = "recipe", name = "industrial-solvent", quality = "normal" },
    products = {
      { type = "fluid", name = "industrial-solvent", quality = "normal", amount_per_second = 10, minimum_temperature = 10, maximum_temperature = 10 },
    },
    ingredients = {
      { type = "fluid", name = "organic-solvent", quality = "normal", amount_per_second = 20, minimum_temperature = 10, maximum_temperature = 100 },
      { type = "fluid", name = "soda-ash", quality = "normal", amount_per_second = 20, minimum_temperature = 10, maximum_temperature = 100 },
      { type = "fluid", name = "syngas", quality = "normal", amount_per_second = 20, minimum_temperature = 15, maximum_temperature = 100 },
    },
    power_per_second = 1033333.3333333334,
    pollution_per_second = 0.0009999999999999998,
  },
  {
    recipe_typed_name = { type = "recipe", name = "soda-ash", quality = "normal" },
    products = {
      { type = "fluid", name = "soda-ash", quality = "normal", amount_per_second = 40, minimum_temperature = 10, maximum_temperature = 10 },
    },
    ingredients = {
      { type = "item", name = "ash", quality = "normal", amount_per_second = 10 },
      { type = "fluid", name = "water", quality = "normal", amount_per_second = 50, minimum_temperature = 15, maximum_temperature = 500 },
      { type = "fluid", name = "water-saline", quality = "normal", amount_per_second = 50, minimum_temperature = 25, maximum_temperature = 100 },
    },
    power_per_second = 1033333.3333333334,
    pollution_per_second = 0.0009999999999999998,
  },
  {
    recipe_typed_name = { type = "recipe", name = "plutonium-shuffle-2", quality = "normal" },
    products = {
      { type = "item", name = "pu-238", quality = "normal", amount_per_second = 0.0049299999999999997 },
      { type = "item", name = "pu-242", quality = "normal", amount_per_second = 0.0049299999999999997 },
    },
    ingredients = {
      { type = "item", name = "pu-239", quality = "normal", amount_per_second = 0.0049299999999999997 },
      { type = "item", name = "pu-240", quality = "normal", amount_per_second = 0.0049299999999999997 },
      { type = "fluid", name = "plutonium-peroxide", quality = "normal", amount_per_second = 0.17254999999999998, minimum_temperature = 10, maximum_temperature = 1000 },
    },
    fuel_ingredient = { type = "fluid", name = "boric-acid", quality = "normal", amount_per_second = 2.0005989074707031, minimum_temperature = 0, maximum_temperature = 10 },
    power_per_second = 0,
    pollution_per_second = 0,
  },
  {
    recipe_typed_name = { type = "recipe", name = "plutonium-seperation", quality = "normal" },
    products = {
      { type = "item", name = "pu-238", quality = "normal", amount_per_second = 0.06 },
      { type = "item", name = "pu-239", quality = "normal", amount_per_second = 1.59 },
      { type = "item", name = "pu-240", quality = "normal", amount_per_second = 0.75 },
      { type = "item", name = "pu-241", quality = "normal", amount_per_second = 0.45 },
      { type = "item", name = "pu-242", quality = "normal", amount_per_second = 1.5 },
    },
    ingredients = {
      { type = "item", name = "plutonium-oxide", quality = "normal", amount_per_second = 1 },
    },
    power_per_second = 1033333333.3333333,
    pollution_per_second = 0.0009999999999999998,
  },
  {
    recipe_typed_name = { type = "recipe", name = "plutonium", quality = "normal" },
    products = {
      { type = "item", name = "plutonium-oxide", quality = "normal", amount_per_second = 5 },
    },
    ingredients = {
      { type = "fluid", name = "plutonium-peroxide", quality = "normal", amount_per_second = 50, minimum_temperature = 10, maximum_temperature = 1000 },
      { type = "fluid", name = "ethanol", quality = "normal", amount_per_second = 25, minimum_temperature = 10, maximum_temperature = 100 },
    },
    power_per_second = 1033333.3333333334,
    pollution_per_second = 0.016666666666666665,
  },
  {
    recipe_typed_name = { type = "recipe", name = "purex-antimony-void", quality = "normal" },
    products = {
      { type = "item", name = "sb-oxide", quality = "normal", amount_per_second = 0.05 },
      { type = "item", name = "plastic-bar", quality = "normal", amount_per_second = 0.2 },
      { type = "fluid", name = "phosphorous-acid", quality = "normal", amount_per_second = 12, minimum_temperature = 10, maximum_temperature = 10 },
    },
    ingredients = {
      { type = "item", name = "plastic-bar", quality = "normal", amount_per_second = 0.3 },
      { type = "fluid", name = "sb-phosphate-2", quality = "normal", amount_per_second = 6, minimum_temperature = 10, maximum_temperature = 1000 },
      { type = "fluid", name = "purex-concentrate-1", quality = "normal", amount_per_second = 3, minimum_temperature = 10, maximum_temperature = 1000 },
    },
    power_per_second = 1033333.3333333334,
    pollution_per_second = 0.0009999999999999998,
  },
  {
    recipe_typed_name = { type = "recipe", name = "plutonium-oxidation", quality = "normal" },
    products = {
      { type = "fluid", name = "plutonium-peroxide", quality = "normal", amount_per_second = 1, minimum_temperature = 10, maximum_temperature = 10 },
      { type = "fluid", name = "sb-phosphate-2", quality = "normal", amount_per_second = 1, minimum_temperature = 10, maximum_temperature = 10 },
    },
    ingredients = {
      { type = "item", name = "sb-hpo-pu", quality = "normal", amount_per_second = 0.05 },
      { type = "fluid", name = "hydrogen-peroxide", quality = "normal", amount_per_second = 2.5, minimum_temperature = 10, maximum_temperature = 100 },
    },
    power_per_second = 258333333.33333331,
    pollution_per_second = 0.066666666666666661,
  },
  {
    recipe_typed_name = { type = "recipe", name = "antimony-phosphate", quality = "normal" },
    products = {
      { type = "item", name = "sb-hpo-pu", quality = "normal", amount_per_second = 0.1 },
      { type = "fluid", name = "purex-concentrate-1", quality = "normal", amount_per_second = 1, minimum_temperature = 10, maximum_temperature = 10 },
    },
    ingredients = {
      { type = "item", name = "sb-oxide", quality = "normal", amount_per_second = 0.05 },
      { type = "fluid", name = "sb-phosphate-1", quality = "normal", amount_per_second = 0.05, minimum_temperature = 10, maximum_temperature = 1000 },
      { type = "fluid", name = "phosphoric-acid", quality = "normal", amount_per_second = 2.5, minimum_temperature = 10, maximum_temperature = 100 },
    },
    power_per_second = 258333333.33333331,
    pollution_per_second = 0.066666666666666661,
  },
  {
    recipe_typed_name = { type = "recipe", name = "phosphoric-acid2", quality = "normal" },
    products = {
      { type = "fluid", name = "phosphoric-acid", quality = "normal", amount_per_second = 8, minimum_temperature = 10, maximum_temperature = 10 },
    },
    ingredients = {
      { type = "fluid", name = "phosphine-gas", quality = "normal", amount_per_second = 10, minimum_temperature = 15, maximum_temperature = 100 },
    },
    power_per_second = 2066666.6666666667,
    pollution_per_second = 0.016666666666666665,
  },
  {
    recipe_typed_name = { type = "recipe", name = "phosphoric-acid", quality = "normal" },
    products = {
      { type = "fluid", name = "phosphoric-acid", quality = "normal", amount_per_second = 4, minimum_temperature = 10, maximum_temperature = 10 },
      { type = "fluid", name = "phosphine-gas", quality = "normal", amount_per_second = 2, minimum_temperature = 15, maximum_temperature = 15 },
      { type = "fluid", name = "hydrofluoric-acid", quality = "normal", amount_per_second = 2, minimum_temperature = 10, maximum_temperature = 10 },
    },
    ingredients = {
      { type = "item", name = "wood", quality = "normal", amount_per_second = 2 },
      { type = "fluid", name = "phosphorous-acid", quality = "normal", amount_per_second = 8, minimum_temperature = 10, maximum_temperature = 100 },
      { type = "fluid", name = "steam", quality = "normal", amount_per_second = 24, minimum_temperature = 15, maximum_temperature = 2000 },
    },
    power_per_second = 516666.66666666669,
    pollution_per_second = 0.016666666666666665,
  },
  {
    recipe_typed_name = { type = "recipe", name = "fuel-cell-dissolve", quality = "normal" },
    products = {
      { type = "fluid", name = "sb-phosphate-1", quality = "normal", amount_per_second = 6.666666666666667, minimum_temperature = 10, maximum_temperature = 10 },
    },
    ingredients = {
      { type = "item", name = "depleted-uranium-fuel-cell", quality = "normal", amount_per_second = 0.3333333333333333 },
      { type = "item", name = "sodium-hydroxide", quality = "normal", amount_per_second = 1 },
      { type = "fluid", name = "water", quality = "normal", amount_per_second = 16.666666666666668, minimum_temperature = 15, maximum_temperature = 500 },
      { type = "fluid", name = "sulfuric-acid", quality = "normal", amount_per_second = 16.666666666666668, minimum_temperature = 25, maximum_temperature = 25 },
    },
    power_per_second = 1033333.3333333334,
    pollution_per_second = 0.0009999999999999998,
  },
  {
    recipe_typed_name = { type = "virtual_recipe", name = "<run>nuclear-reactor", quality = "normal" },
    products = {
      { type = "virtual_material", name = "<heat>", quality = "normal", amount_per_second = 2000000000 },
    },
    ingredients = {},
    fuel_ingredient = { type = "item", name = "uranium-fuel-cell", quality = "normal", amount_per_second = 0.25 },
    fuel_burnt_result = { type = "item", name = "depleted-uranium-fuel-cell", quality = "normal", amount_per_second = 0.25 },
    power_per_second = 0,
    pollution_per_second = 0,
  },
  {
    recipe_typed_name = { type = "recipe", name = "uranium-fuel-cell", quality = "normal" },
    products = {
      { type = "item", name = "uranium-fuel-cell", quality = "normal", amount_per_second = 0.08 },
    },
    ingredients = {
      { type = "item", name = "u-235", quality = "normal", amount_per_second = 0.2 },
      { type = "item", name = "u-238", quality = "normal", amount_per_second = 1 },
      { type = "item", name = "aluminium-plate", quality = "normal", amount_per_second = 0.3333333333333333 },
    },
    power_per_second = 20600000,
    pollution_per_second = 0.056666666666666661,
  },
  {
    recipe_typed_name = { type = "recipe", name = "split-yellowcake", quality = "normal" },
    products = {
      { type = "item", name = "u-235", quality = "normal", amount_per_second = 0.1 },
      { type = "item", name = "u-238", quality = "normal", amount_per_second = 0.9 },
    },
    ingredients = {
      { type = "item", name = "yellow-cake", quality = "normal", amount_per_second = 1 },
    },
    power_per_second = 1033333333.3333333,
    pollution_per_second = 0.0009999999999999998,
  },
  {
    recipe_typed_name = { type = "recipe", name = "u-rich-pulp", quality = "normal" },
    products = {
      { type = "item", name = "yellow-cake", quality = "normal", amount_per_second = 1.25 },
    },
    ingredients = {
      { type = "item", name = "iron-ore-dust", quality = "normal", amount_per_second = 0.75 },
      { type = "fluid", name = "u-pulp-03", quality = "normal", amount_per_second = 37.5, minimum_temperature = 10, maximum_temperature = 100 },
      { type = "fluid", name = "steam", quality = "normal", amount_per_second = 50, minimum_temperature = 15, maximum_temperature = 2000 },
    },
    power_per_second = 1033333.3333333334,
    pollution_per_second = -0.016666666666666665,
  },
  {
    recipe_typed_name = { type = "recipe", name = "u-pulp-03", quality = "normal" },
    products = {
      { type = "fluid", name = "u-pulp-03", quality = "normal", amount_per_second = 25, minimum_temperature = 10, maximum_temperature = 10 },
    },
    ingredients = {
      { type = "fluid", name = "u-pulp-02", quality = "normal", amount_per_second = 37.5, minimum_temperature = 10, maximum_temperature = 100 },
      { type = "fluid", name = "sulfuric-acid", quality = "normal", amount_per_second = 25, minimum_temperature = 25, maximum_temperature = 25 },
    },
    power_per_second = 516666.66666666669,
    pollution_per_second = 0.0009999999999999998,
  },
  {
    recipe_typed_name = { type = "recipe", name = "u-pulp-02", quality = "normal" },
    products = {
      { type = "fluid", name = "u-pulp-02", quality = "normal", amount_per_second = 25, minimum_temperature = 10, maximum_temperature = 10 },
    },
    ingredients = {
      { type = "fluid", name = "u-pulp-01", quality = "normal", amount_per_second = 37.5, minimum_temperature = 10, maximum_temperature = 100 },
      { type = "fluid", name = "steam", quality = "normal", amount_per_second = 75, minimum_temperature = 15, maximum_temperature = 2000 },
    },
    power_per_second = 516666.66666666669,
    pollution_per_second = 0.0009999999999999998,
  },
  {
    recipe_typed_name = { type = "recipe", name = "u-pulp-01", quality = "normal" },
    products = {
      { type = "fluid", name = "u-pulp-01", quality = "normal", amount_per_second = 25, minimum_temperature = 10, maximum_temperature = 10 },
    },
    ingredients = {
      { type = "item", name = "powdered-u", quality = "normal", amount_per_second = 2.5 },
      { type = "fluid", name = "steam", quality = "normal", amount_per_second = 75, minimum_temperature = 15, maximum_temperature = 2000 },
      { type = "fluid", name = "sulfuric-acid", quality = "normal", amount_per_second = 12.5, minimum_temperature = 25, maximum_temperature = 25 },
    },
    power_per_second = 516666.66666666669,
    pollution_per_second = 0.0009999999999999998,
  },
  {
    recipe_typed_name = { type = "recipe", name = "grade-2-u-crush", quality = "normal" },
    products = {
      { type = "item", name = "powdered-u", quality = "normal", amount_per_second = 0.25 },
      { type = "item", name = "sand", quality = "normal", amount_per_second = 0.125 },
    },
    ingredients = {
      { type = "item", name = "grade-2-u", quality = "normal", amount_per_second = 0.25 },
    },
    power_per_second = 465000,
    pollution_per_second = 0.001,
  },
  {
    recipe_typed_name = { type = "recipe", name = "grade-1-u-recrush", quality = "normal" },
    products = {
      { type = "item", name = "grade-2-u", quality = "normal", amount_per_second = 0.25 },
      { type = "item", name = "gravel", quality = "normal", amount_per_second = 0.125 },
    },
    ingredients = {
      { type = "item", name = "grade-1-u", quality = "normal", amount_per_second = 0.25 },
    },
    power_per_second = 516666.66666666669,
    pollution_per_second = 0.0009999999999999998,
  },
  {
    recipe_typed_name = { type = "recipe", name = "grade-1-u", quality = "normal" },
    products = {
      { type = "item", name = "grade-1-u", quality = "normal", amount_per_second = 0.25 },
      { type = "item", name = "stone", quality = "normal", amount_per_second = 0.25 },
      { type = "item", name = "grade-2-u", quality = "normal", amount_per_second = 0.05 },
    },
    ingredients = {
      { type = "item", name = "uranium-ore", quality = "normal", amount_per_second = 1.25 },
    },
    power_per_second = 1033333.3333333334,
    pollution_per_second = 0.016666666666666665,
  },
  {
    recipe_typed_name = { type = "recipe", name = "log-wood-fast", quality = "normal" },
    products = {
      { type = "item", name = "wood", quality = "normal", amount_per_second = 40 },
    },
    ingredients = {
      { type = "item", name = "log", quality = "normal", amount_per_second = 4 },
    },
    power_per_second = 516666.66666666669,
    pollution_per_second = 0.016666666666666665,
  },
  {
    recipe_typed_name = { type = "recipe", name = "electric-boiler-water-to-steam", quality = "normal" },
    products = {
      { type = "fluid", name = "steam", quality = "normal", amount_per_second = 60, minimum_temperature = 250, maximum_temperature = 250 },
    },
    ingredients = {
      { type = "fluid", name = "water", quality = "normal", amount_per_second = 60, minimum_temperature = 15, maximum_temperature = 500 },
    },
    power_per_second = 25833333.333333332,
    pollution_per_second = 0.066666666666666661,
  },
  {
    recipe_typed_name = { type = "recipe", name = "cool-steam-250-to-150", quality = "normal" },
    products = {
      { type = "fluid", name = "steam", quality = "normal", amount_per_second = 310, minimum_temperature = 150, maximum_temperature = 150 },
    },
    ingredients = {
      { type = "fluid", name = "steam", quality = "normal", amount_per_second = 200, minimum_temperature = 250, maximum_temperature = 2000 },
      { type = "fluid", name = "water", quality = "normal", amount_per_second = 150, minimum_temperature = 15, maximum_temperature = 500 },
    },
    power_per_second = 516666.66666666669,
    pollution_per_second = 0.0009999999999999998,
  },
},
}
