import { supabase } from "../lib/supabase"
import { mapExtraGroup } from "../utils/posSimpleExtras"

const GROUP_COLUMNS = `
  id,
  name,
  sort_order,
  required,
  selection_mode,
  min_selections,
  max_selections,
  is_active,
  choices:pos_extra_choices(
    id,
    group_id,
    name,
    sort_order,
    price,
    recipe_id,
    is_active,
    max_portions
  )
`

function isMissingRelationError(error) {
  const message = String(error?.message || "")
  return /does not exist|could not find|schema cache|PGRST/i.test(message)
}

async function selectLinks(productIds) {
  const rows = []
  for (let index = 0; index < productIds.length; index += 80) {
    const slice = productIds.slice(index, index + 80)
    const { data, error } = await supabase
      .from("pos_product_extra_groups")
      .select(`product_id, group:pos_extra_groups(${GROUP_COLUMNS})`)
      .in("product_id", slice)
    if (error) return { data: [], error }
    rows.push(...(data || []))
  }
  return { data: rows, error: null }
}

export async function listPosExtraGroups() {
  const { data, error } = await supabase
    .from("pos_extra_groups")
    .select(GROUP_COLUMNS)
    .order("sort_order", { ascending: true })
  if (error) {
    if (isMissingRelationError(error)) return { data: [], error: null }
    return { data: [], error }
  }
  return { data: (data || []).map(mapExtraGroup), error: null }
}

export async function loadExtraGroupsByProduct(productIds) {
  const ids = [...new Set((productIds || []).filter(Boolean))]
  const byProduct = new Map()
  if (!ids.length) return { byProduct, error: null }
  const { data, error } = await selectLinks(ids)
  if (error) {
    if (isMissingRelationError(error)) return { byProduct, error: null }
    return { byProduct, error }
  }
  for (const row of data || []) {
    if (!row?.product_id || !row.group) continue
    const current = byProduct.get(row.product_id) || []
    current.push(mapExtraGroup(row.group))
    byProduct.set(row.product_id, current)
  }
  return { byProduct, error: null }
}

export function attachExtraGroups(products, byProduct) {
  return (products || []).map((product) => {
    const groups = byProduct?.get?.(product.id) || product.extraGroups || product.extra_groups || []
    return {
      ...product,
      extraGroups: groups,
      extra_groups: groups
    }
  })
}

export async function saveSimpleProductExtras(productId, assignment) {
  if (!productId) return { error: { message: "Platillo no guardado." } }
  const mode = assignment?.mode || "none"
  if (mode === "none") {
    const removed = await supabase.from("pos_product_extra_groups").delete().eq("product_id", productId)
    return { error: removed.error || null, groupId: null }
  }

  let groupId = assignment.groupId || null
  if (mode === "new") {
    const name = String(assignment.groupName || "").trim()
    if (!name) return { error: { message: "Escribe el nombre del grupo de extras." } }
    const created = await supabase.from("pos_extra_groups").insert({
      name,
      selection_mode: "multiple",
      required: false,
      min_selections: 0,
      max_selections: null,
      is_active: true
    }).select("id").single()
    if (created.error) return { error: created.error }
    groupId = created.data.id
  }
  if (!groupId) return { error: { message: "Selecciona un grupo de extras." } }

  const existingLinks = await supabase
    .from("pos_product_extra_groups")
    .select("group_id")
    .eq("product_id", productId)
  if (existingLinks.error) return { error: existingLinks.error }
  const stale = (existingLinks.data || []).map((row) => row.group_id).filter((id) => id !== groupId)
  if (stale.length) {
    const removed = await supabase
      .from("pos_product_extra_groups")
      .delete()
      .eq("product_id", productId)
      .in("group_id", stale)
    if (removed.error) return { error: removed.error }
  }
  const linked = (existingLinks.data || []).some((row) => row.group_id === groupId)
  if (!linked) {
    const link = await supabase.from("pos_product_extra_groups").insert({
      product_id: productId,
      group_id: groupId
    })
    if (link.error) return { error: link.error }
  }

  const choices = assignment.choices || []
  for (let index = 0; index < choices.length; index += 1) {
    const choice = choices[index]
    const name = String(choice.name || "").trim()
    if (!name) continue
    const payload = {
      group_id: groupId,
      name,
      price: Number(choice.price || 0),
      recipe_id: choice.recipeId || null,
      is_active: choice.isActive === true,
      max_portions: Math.max(1, Math.trunc(Number(choice.maxPortions ?? choice.max_portions ?? 1) || 1)),
      sort_order: index
    }
    const saved = choice.id
      ? await supabase.from("pos_extra_choices").update(payload).eq("id", choice.id)
      : await supabase.from("pos_extra_choices").insert(payload)
    if (saved.error) return { error: saved.error, groupId }
  }
  return { error: null, groupId }
}
