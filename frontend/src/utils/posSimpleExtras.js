export function emptyExtraAssignment() {
  return { mode: "none", groupId: "", groupName: "", choices: [] }
}

export function emptyExtraChoice() {
  return { id: "", name: "", price: "", recipeId: "", maxPortions: "1", isActive: false }
}

export function mapExtraGroup(group) {
  if (!group) return group
  const choices = (group.choices || []).map((choice) => {
    const active = choice.is_active === true || choice.isActive === true
    return {
      ...choice,
      name: choice.name || "",
      price: Number(choice.price || 0),
      recipeId: choice.recipe_id || choice.recipeId || "",
      recipe_id: choice.recipe_id || choice.recipeId || "",
      maxPortions: Math.max(1, Math.trunc(Number(choice.max_portions ?? choice.maxPortions ?? 1) || 1)),
      max_portions: Math.max(1, Math.trunc(Number(choice.max_portions ?? choice.maxPortions ?? 1) || 1)),
      isActive: active,
      is_active: active,
      sortOrder: Number(choice.sort_order ?? choice.sortOrder ?? 0)
    }
  })
  const active = group.is_active !== false && group.isActive !== false
  const selectionMode = group.selection_mode || group.selectionMode || "multiple"
  return {
    ...group,
    name: group.name || "",
    required: group.required === true,
    selectionMode,
    selection_mode: selectionMode,
    maxSelections: group.max_selections ?? group.maxSelections ?? null,
    isActive: active,
    is_active: active,
    choices
  }
}

export function mapExtraGroupsFromRows(groups) {
  return (groups || []).map(mapExtraGroup)
}

export function extraAssignmentFromProduct(product) {
  const group = (product?.extraGroups || product?.extra_groups || [])[0]
  if (!group?.id) return emptyExtraAssignment()
  return {
    mode: "existing",
    groupId: group.id,
    groupName: group.name || "",
    choices: (group.choices || []).map((choice) => ({
      id: choice.id,
      name: choice.name || "",
      price: choice.price != null && choice.price !== "" ? String(choice.price) : "",
      recipeId: choice.recipeId || choice.recipe_id || "",
      maxPortions: String(choice.maxPortions ?? choice.max_portions ?? 1),
      isActive: choice.isActive === true || choice.is_active === true
    }))
  }
}

export function saleExtraGroups(product) {
  return mapExtraGroupsFromRows(product?.extraGroups || product?.extra_groups || [])
    .filter((group) => group.isActive !== false)
    .map((group) => ({
      ...group,
      choices: (group.choices || []).filter((choice) => choice.isActive === true && String(choice.name || "").trim())
    }))
    .filter((group) => group.choices.length > 0)
}

export function productNeedsSaleConfiguration(product) {
  const type = product?.productType || product?.product_type
  const optionCount = Number(product?.activeOptionGroupsCount ?? product?.active_option_groups_count ?? 0)
  const modifiers = product?.modifierOptions || product?.modifiers || []
  const hasModifier = modifiers.some((modifier) => (
    modifier
    && modifier.isActive !== false
    && modifier.is_active !== false
  ))
  return type === "pizza"
    || (type === "configurable" && optionCount > 0)
    || saleExtraGroups(product).length > 0
    || hasModifier
    || product?.allowKitchenNotes === true
    || product?.allow_kitchen_notes === true
}

export function emptyOpenTicketAllowsFirstDish(order) {
  if (!order) return true
  if (["paid", "cancelled"].includes(order.status)) return false
  const channel = String(order.salesChannel || order.sales_channel || "dine_in").trim() || "dine_in"
  if (channel !== "dine_in") return true
  const items = Array.isArray(order.items) ? order.items : []
  if (items.some((item) => item && item.status !== "cancelled")) return true
  return items.length === 0
}

export function stationExtraGroupRows(payload) {
  let data = payload
  if (typeof data === "string") {
    try {
      data = JSON.parse(data)
    } catch {
      return []
    }
  }
  if (!data) return []
  if (Array.isArray(data)) return data
  if (data.product_id && data.group) return [data]
  return []
}

export function recipePortionCost(recipe) {
  if (!recipe) return null
  const yieldQty = Number(recipe.yield_quantity ?? recipe.yieldQuantity ?? 0)
  const estimated = Number(recipe.estimated_cost ?? recipe.estimatedCost ?? NaN)
  if (yieldQty > 0 && Number.isFinite(estimated)) return estimated / yieldQty
  if (recipe.costPerPortion != null && Number.isFinite(Number(recipe.costPerPortion))) {
    return Number(recipe.costPerPortion)
  }
  return null
}

export function formatQuetzales(amount) {
  return `Q${Number(amount || 0).toFixed(2)}`
}

export function formatExtraChipLabel(choice) {
  const name = String(choice?.name || "Extra").trim() || "Extra"
  return `${name} · +${formatQuetzales(choice?.price)}`
}

export function extraPortionQuantity(selections, choiceId) {
  const match = (selections || []).find((entry) => {
    const id = entry && typeof entry === "object"
      ? entry.choice_id || entry.choiceId || entry.id
      : entry
    return String(id || "") === String(choiceId || "")
  })
  if (!match) return 0
  if (typeof match !== "object") return 1
  const quantity = Math.trunc(Number(match.quantity ?? 1))
  return Number.isInteger(quantity) && quantity > 0 ? quantity : 1
}

export function setExtraPortion(selections, choice, quantity, group) {
  const choiceId = String(choice?.id || choice?.choice_id || "")
  const max = Math.max(1, Math.trunc(Number(choice?.maxPortions ?? choice?.max_portions ?? 1) || 1))
  const current = (selections || []).map((entry) => {
    if (entry && typeof entry === "object") {
      const id = String(entry.choice_id || entry.choiceId || entry.id || "")
      const qty = Math.max(1, Math.trunc(Number(entry.quantity ?? 1) || 1))
      return id ? { choice_id: id, quantity: qty } : null
    }
    return entry ? { choice_id: String(entry), quantity: 1 } : null
  }).filter(Boolean)
  const without = current.filter((entry) => entry.choice_id !== choiceId)
  const nextQty = Math.trunc(Number(quantity))
  if (!choiceId || !Number.isInteger(nextQty) || nextQty < 1) return without
  const mode = group?.selectionMode || group?.selection_mode || "multiple"
  let base = without
  if (mode === "single") {
    const groupChoiceIds = new Set((group?.choices || []).map((entry) => String(entry.id)))
    base = without.filter((entry) => !groupChoiceIds.has(entry.choice_id))
  }
  const maxSelections = group?.maxSelections ?? group?.max_selections
  const alreadySelected = current.some((entry) => entry.choice_id === choiceId)
  if (
    !alreadySelected
    && mode !== "single"
    && maxSelections != null
    && Number(maxSelections) > 0
    && base.length >= Number(maxSelections)
  ) {
    return current
  }
  return [...base, { choice_id: choiceId, quantity: Math.min(nextQty, max) }]
}

export function formatExtraPortionLabel(extra) {
  const name = String(extra?.choice_name || extra?.choiceName || extra?.name || "extra").trim() || "extra"
  const quantity = Math.max(1, Math.trunc(Number(extra?.quantity ?? 1) || 1))
  if (quantity <= 1) return `Extra: ${name}`
  return `+${quantity} porciones de ${name.toLowerCase()}`
}

export function previewSimpleUnitPrice(basePrice, choices, selected) {
  const portions = new Map()
  for (const entry of selected || []) {
    if (entry && typeof entry === "object") {
      const id = String(entry.choice_id || entry.choiceId || entry.id || "")
      if (!id) continue
      portions.set(id, Math.max(1, Math.trunc(Number(entry.quantity ?? 1) || 1)))
    } else if (entry) {
      portions.set(String(entry), 1)
    }
  }
  const extras = (choices || []).reduce((sum, choice) => {
    const qty = portions.get(String(choice.id))
    if (!qty) return sum
    return sum + Number(choice.price || 0) * qty
  }, 0)
  return Number(basePrice || 0) + extras
}

export function extraSelectionSignature(selections) {
  return (selections || []).map((entry) => {
    if (entry && typeof entry === "object") {
      const id = String(entry.choice_id || entry.choiceId || "")
      const quantity = Math.max(1, Math.trunc(Number(entry.quantity ?? 1) || 1))
      return id ? `${id}:${quantity}` : ""
    }
    return entry ? `${String(entry)}:1` : ""
  }).filter(Boolean).sort().join(",")
}

export function nextExtraSelections(currentSelections, choice, group) {
  const choiceId = String(choice?.id || choice?.choice_id || "")
  const currentIds = (currentSelections || []).map((entry) => {
    if (entry && typeof entry === "object") return String(entry.choice_id || entry.choiceId || entry.id || "")
    return String(entry || "")
  }).filter(Boolean)
  const selected = currentIds.includes(choiceId)
  const mode = group?.selectionMode || group?.selection_mode || "multiple"
  let nextIds = currentIds
  if (selected) {
    nextIds = currentIds.filter((id) => id !== choiceId)
  } else if (mode === "single") {
    const groupChoiceIds = new Set((group?.choices || []).map((entry) => String(entry.id)))
    nextIds = [...currentIds.filter((id) => !groupChoiceIds.has(id)), choiceId]
  } else {
    nextIds = [...currentIds, choiceId]
  }
  return nextIds.filter(Boolean).map((id) => ({ choice_id: id }))
}

export function orderLineDisplayName(baseName, item) {
  const extras = item?.selectedExtras || item?.selected_extras || []
  const names = extras.map((extra) => {
    const name = extra?.choice_name || extra?.choiceName
    if (!name) return ""
    const quantity = Math.trunc(Number(extra.quantity ?? 1) || 1)
    if (quantity > 1) return `+${quantity} porciones de ${String(name).toLowerCase()}`
    return name
  }).filter(Boolean)
  if (!names.length) return baseName
  return `${baseName} · ${names.join(", ")}`
}

export function kdsModifierLines(modifiers, notes) {
  const seen = new Set()
  const lines = []
  for (const modifier of modifiers || []) {
    const label = typeof modifier === "string" ? modifier : modifier?.name || ""
    if (!label || label === notes || seen.has(label)) continue
    seen.add(label)
    lines.push(label.startsWith("Extra:") || /^\+\d+ porciones de /.test(label) ? label : `Modificador: ${label}`)
  }
  return lines
}

export function formatExtraActivationError(error) {
  const text = String(error?.message || error || "").trim()
  if (/Extra sin receta valida/i.test(text)) {
    return "No se puede activar el extra. La receta debe estar activa, ser de producto final, tener rendimiento mayor a cero e insumos válidos."
  }
  if (/Los extras con receta solo se asignan/i.test(text)) {
    return "Los extras con receta solo se asignan a platillos simples."
  }
  return text || "No se pudo guardar el extra."
}
