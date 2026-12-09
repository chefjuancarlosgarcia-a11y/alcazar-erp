import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { dirname, resolve } from "node:path"
import test from "node:test"
import { fileURLToPath } from "node:url"
import { getProductSaleState } from "./posImplementationMode.js"
import {
  extraPortionQuantity,
  extraSelectionSignature,
  formatExtraActivationError,
  formatExtraChipLabel,
  formatExtraPortionLabel,
  kdsModifierLines,
  nextExtraSelections,
  orderLineDisplayName,
  emptyOpenTicketAllowsFirstDish,
  previewSimpleUnitPrice,
  productNeedsSaleConfiguration,
  recipePortionCost,
  setExtraPortion,
  stationExtraGroupRows
} from "./posSimpleExtras.js"

const root = dirname(fileURLToPath(import.meta.url))

test("salad extra chip shows the additional price apart from the dish", () => {
  assert.equal(formatExtraChipLabel({ name: "Agregar pollo", price: 10 }), "Agregar pollo · +Q10.00")
  assert.equal(previewSimpleUnitPrice(65, [{ id: "chicken", price: 10 }], []), 65)
  assert.equal(previewSimpleUnitPrice(65, [{ id: "chicken", price: 10 }], ["chicken"]), 75)
})

test("recipe portion cost stays independent from the sale price", () => {
  assert.equal(recipePortionCost({ estimated_cost: 80, yield_quantity: 10, costPerPortion: 999 }), 8)
  assert.equal(recipePortionCost({ yield_quantity: 0, estimatedCost: 80 }), null)
})

test("two salads price one double chicken portion and keep the old line as one", () => {
  const chicken = { id: "chicken", name: "Pollo", price: 9.96, maxPortions: 4 }
  const group = { selection_mode: "multiple", max_selections: 1, choices: [chicken, { id: "bread", maxPortions: 1 }] }
  const doubled = setExtraPortion([], chicken, 2, group)
  assert.deepEqual(doubled, [{ choice_id: "chicken", quantity: 2 }])
  assert.equal(extraPortionQuantity(doubled, "chicken"), 2)
  assert.equal(setExtraPortion(doubled, chicken, 0, group).length, 0)
  assert.equal(setExtraPortion(doubled, { id: "bread", maxPortions: 1 }, 1, group).length, 1)
  assert.equal(setExtraPortion([{ choice_id: "chicken", quantity: 1 }], { id: "chicken", maxPortions: 1 }, 2, group)[0].quantity, 1)
  const withChicken = Number(previewSimpleUnitPrice(65, [chicken], doubled).toFixed(2))
  const plain = previewSimpleUnitPrice(65, [chicken], [])
  assert.equal(withChicken, 84.92)
  assert.equal(Number((withChicken + plain).toFixed(2)), 149.92)
  assert.equal(formatExtraPortionLabel({ choice_name: "Pollo", quantity: 2 }), "+2 porciones de pollo")
  assert.equal(formatExtraPortionLabel({ choice_name: "Pollo" }), "Extra: Pollo")
  assert.deepEqual(kdsModifierLines(["+2 porciones de pollo", "Sin cebolla"], ""), [
    "+2 porciones de pollo",
    "Modificador: Sin cebolla"
  ])
  assert.notEqual(
    extraSelectionSignature([{ choice_id: "chicken", quantity: 1 }]),
    extraSelectionSignature([{ choice_id: "chicken", quantity: 2 }])
  )
  assert.equal(
    orderLineDisplayName("Ensalada del Huerto prueba", { selected_extras: [{ choice_name: "Pollo", quantity: 2 }] }),
    "Ensalada del Huerto prueba · +2 porciones de pollo"
  )
})

test("two salads with different extras stay identifiable", () => {
  const plain = orderLineDisplayName("Ensalada del Huerto prueba", { selected_extras: [] })
  const withChicken = orderLineDisplayName("Ensalada del Huerto prueba", {
    selected_extras: [{ choice_name: "Agregar pollo", price: 10 }]
  })
  assert.equal(plain, "Ensalada del Huerto prueba")
  assert.equal(withChicken, "Ensalada del Huerto prueba · Agregar pollo")
  assert.notEqual(plain, withChicken)
  assert.equal(extraSelectionSignature([]), extraSelectionSignature([{ choice_id: "" }]))
  assert.notEqual(
    extraSelectionSignature([]),
    extraSelectionSignature([{ choice_id: "chicken" }])
  )
})

test("draft extra toggle adds and removes the chicken choice", () => {
  const group = { selection_mode: "single", choices: [{ id: "chicken" }, { id: "bread" }] }
  const added = nextExtraSelections([], { id: "chicken" }, group)
  assert.deepEqual(added, [{ choice_id: "chicken" }])
  const removed = nextExtraSelections(added, { id: "chicken" }, group)
  assert.deepEqual(removed, [])
})

test("KDS prints the extra once and keeps other modifiers labeled", () => {
  const lines = kdsModifierLines(
    ["Extra: Agregar pollo", "Extra: Agregar pollo", "Sin cebolla", "[Para: Ana]"],
    "[Para: Ana]"
  )
  assert.deepEqual(lines, ["Extra: Agregar pollo", "Modificador: Sin cebolla"])
})

test("station sale loads official recipes and shows one blocker", () => {
  const pos = readFileSync(resolve(root, "../pages/POS.jsx"), "utf8")
  assert.equal((pos.match(/getActiveRecipes\(\)/g) || []).length, 3)
  const blocked = getProductSaleState(
    { inventoryTrackingEnabled: true },
    {
      active: true,
      productType: "simple",
      area: { id: "cocina" },
      category: { id: "entradas" },
      productionReady: false,
      issues: ["Sin receta válida"],
      testItem: false
    },
    "strict"
  )
  assert.equal(blocked.saleAllowed, false)
  assert.deepEqual(blocked.issues, ["Sin receta válida"])
  const ready = getProductSaleState(
    { inventoryTrackingEnabled: true },
    {
      active: true,
      productType: "simple",
      area: { id: "cocina" },
      category: { id: "entradas" },
      productionReady: true,
      issues: [],
      recipe: { id: "base", active: true, links: [{ pos_product_id: "ensalada" }] },
      testItem: false
    },
    "strict"
  )
  assert.equal(ready.saleAllowed, true)
})

test("invalid recipe activation uses the server message", () => {
  const message = formatExtraActivationError({ message: "Extra sin receta valida." })
  assert.match(message, /No se puede activar el extra/)
  assert.match(message, /rendimiento mayor a cero/)
})

test("an empty station ticket can open the extra selector", () => {
  assert.equal(emptyOpenTicketAllowsFirstDish(null), true)
  assert.equal(emptyOpenTicketAllowsFirstDish({ status: "open", sales_channel: "dine_in", items: [] }), true)
  assert.equal(emptyOpenTicketAllowsFirstDish({
    status: "open",
    sales_channel: "dine_in",
    items: [{ status: "cancelled" }]
  }), false)
  const rows = stationExtraGroupRows(JSON.stringify([
    { product_id: "salad", group: { name: "Pollo Extra" } }
  ]))
  assert.equal(rows.length, 1)
  assert.equal(rows[0].group.name, "Pollo Extra")
})

test("search and station catalog wait for the extra selector", () => {
  const salad = {
    productType: "simple",
    extraGroups: [{
      is_active: true,
      choices: [{ id: "chicken", name: "Agregar pollo", price: 10, is_active: true }]
    }]
  }
  assert.equal(productNeedsSaleConfiguration(salad), true)
  assert.equal(productNeedsSaleConfiguration({ productType: "simple", extraGroups: [] }), false)
  const search = readFileSync(resolve(root, "../components/PosProductQuickSearch.jsx"), "utf8")
  const pos = readFileSync(resolve(root, "../pages/POS.jsx"), "utf8")
  const station = readFileSync(resolve(root, "../services/stationPosService.js"), "utf8")
  const migration = readFileSync(resolve(root, "../../../supabase/schema/214_station_pos_extra_groups_read.sql"), "utf8")
  assert.match(search, /productNeedsSaleConfiguration/)
  assert.match(pos, /abrirConfiguracionProducto\(product, quantity\)/)
  assert.match(pos, /createPortal\(/)
  assert.match(pos, /confirmarAgregarItem\(itemPendiente, pendingSaleQuantity\)/)
  assert.match(station, /list_station_pos_extra_groups/)
  assert.match(migration, /resolve_station_pos_operator_context/)
  assert.match(migration, /revoke all on function public.list_station_pos_extra_groups/)
  assert.doesNotMatch(migration, /max_portions/)
  const portions = readFileSync(resolve(root, "../../../supabase/schema/226_pos_extra_portions.sql"), "utf8")
  assert.match(portions, /max_portions/)
  assert.match(portions, /'max_portions', choice.max_portions/)
  assert.match(pos, /El máximo de porciones de cada extra es compartido/)
  assert.match(pos, /setExtraPortion/)
})

test("POS, station and KDS wire the extra helpers", () => {
  const pos = readFileSync(resolve(root, "../pages/POS.jsx"), "utf8")
  const station = readFileSync(resolve(root, "../services/stationPosService.js"), "utf8")
  const classic = readFileSync(resolve(root, "../services/posOrdersService.js"), "utf8")
  const kds = readFileSync(resolve(root, "../pages/Production.jsx"), "utf8")
  const migration = readFileSync(resolve(root, "../../../supabase/schema/213_pos_simple_extras_ui.sql"), "utf8")
  assert.match(pos, /formatExtraChipLabel/)
  assert.match(pos, /updateOrderItemExtras/)
  assert.match(pos, /saveSimpleProductExtras/)
  assert.match(station, /p_extra_selections/)
  assert.match(station, /updateOrderItemExtras/)
  assert.match(classic, /selected_extras/)
  assert.match(kds, /kdsModifierLines/)
  assert.match(migration, /p_extra_selections jsonb/)
  assert.match(migration, /Extra: /)
})
