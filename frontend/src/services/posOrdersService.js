import { supabase } from "../lib/supabase"
import { formatSupabaseError, withTimeout } from "./productionTicketsService"

const orderSelect = `*, items:pos_order_items(*), customer:customers(*), customer_address:customer_addresses(*)`
const floorOrderSelect = `id, table_id, status, sales_channel, total, created_at, waiter_name, items:pos_order_items(id, status)`

function mapOrderItem(row) {
  if (!row) return null
  return {
    ...row,
    lineId: row.id,
    productId: row.product_id,
    id: row.product_id,
    productName: row.product_name,
    nombre: row.product_name,
    quantity: Number(row.quantity || 0),
    cantidad: Number(row.quantity || 0),
    unitPrice: Number(row.unit_price || 0),
    precio: Number(row.unit_price || 0),
    recipeId: row.recipe_id || "",
    productionAreaId: row.production_area_id || "",
    areaProduccion: row.production_area_id || "",
    productionReady: row.production_ready === true,
    isTestItem: row.is_test_item === true,
    is_test_item: row.is_test_item === true,
    inventoryConsumed: row.inventory_consumed === true,
    ticketId: row.production_ticket_id || "",
    productVariantId: row.product_variant_id || "",
    productVariantName: row.product_variant_name || "",
    selectedSize: row.selected_size || "",
    halfProductId: row.half_product_id || "",
    half_product_id: row.half_product_id || null,
    selectedOptions: row.selected_options || [],
    selected_options: row.selected_options || [],
    modificaciones: row.notes || "",
    modifiers: row.modifiers || []
  }
}

function mapOrder(row) {
  if (!row) return row
  return {
    ...row,
    tableId: row.table_id,
    tableName: row.table_name,
    mesaId: row.table_id,
    mesa: row.table_name?.replace(/^Mesa\s+/i, "") || row.table_name,
    areaId: row.area_id,
    area: row.area_name,
    usuarioNombre: row.waiter_name || "POS",
    ownerProfileId: row.owner_profile_id || row.waiter_id || null,
    waiterId: row.waiter_id || null,
    estado: row.status === "sent" ? "en preparacion" : row.status,
    mesaKey: `${row.area_id || ""}:${row.table_id || ""}`,
    total: Number(row.total || 0),
    items: (row.items || []).map(mapOrderItem)
  }
}

async function queryOrder(query, label) {
  const { data, error } = await withTimeout(query, 10000, label)
  return {
    data: mapOrder(data),
    error,
    message: error ? formatSupabaseError(error) : ""
  }
}

const POS_TABLE_SERVICE_ACTIVE_STATUSES = ["open", "sent", "awaiting_bill", "sent_to_cashier", "partially_paid"]

export function createPosRpcIdempotencyKey() {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID()
  }
  return `${Date.now()}-${Math.random().toString(16).slice(2)}`
}

function extractRpcErrorText(error) {
  if (!error) return ""
  let text = String(error.message || "").trim()
  for (let i = 0; i < 3; i += 1) {
    const nested = text.match(/^message:\s*(.+)$/i)
    if (!nested) break
    text = nested[1].trim()
    const pipeIdx = text.indexOf(" | details:")
    if (pipeIdx >= 0) text = text.slice(0, pipeIdx).trim()
  }
  return text
}

export function mapPosTableServiceError(error) {
  const text = extractRpcErrorText(error)
  const codeHint = String(error?.code || "")
  if (/POS_TABLE_PENDING_RELEASE/i.test(text)) {
    return {
      code: "POS_TABLE_PENDING_RELEASE",
      message: "Esta mesa tiene un servicio pendiente de cierre. Un supervisor o el titular debe liberarla antes de abrir uno nuevo.",
      userMessage: "Mesa pendiente de cierre. Solicita liberación antes de continuar."
    }
  }
  if (/POS_TABLE_IN_BILLING/i.test(text)) {
    return {
      code: "POS_TABLE_IN_BILLING",
      message: "La mesa tiene una orden en flujo de cobro.",
      userMessage: "La mesa está en cobro. Completa o revierte el flujo de caja antes de abrir otro servicio."
    }
  }
  if (/POS_IDEMPOTENCY_FINGERPRINT_MISMATCH/i.test(text)) {
    return {
      code: "POS_IDEMPOTENCY_FINGERPRINT_MISMATCH",
      message: "La clave de idempotencia ya se usó con otros parámetros.",
      userMessage: "Conflicto de reintento. Vuelve a intentar la acción desde el inicio."
    }
  }
  if (/POS_RELEASE_NOT_OWNER/i.test(text)) {
    return {
      code: "POS_RELEASE_NOT_OWNER",
      message: "Solo el titular del servicio puede liberar esta mesa en este escenario.",
      userMessage: "No eres el titular del servicio. Pide al mesero responsable o a un supervisor."
    }
  }
  if (/POS_RELEASE_REQUIRES_SUPERVISOR/i.test(text)) {
    return {
      code: "POS_RELEASE_REQUIRES_SUPERVISOR",
      message: "Esta liberación requiere supervisor, gerente general o administrador autenticado.",
      userMessage: "Se requiere un usuario con rol supervisor o superior para liberar este servicio."
    }
  }
  if (/POS_RELEASE_BLOCKED_PAYMENTS/i.test(text)) {
    return {
      code: "POS_RELEASE_BLOCKED_PAYMENTS",
      message: "Órdenes con pagos registrados no se liberan por este flujo.",
      userMessage: "Hay pagos registrados. Usa el flujo de caja; esta mesa no se puede liberar aquí."
    }
  }
  if (/POS_RELEASE_REASON_REQUIRED/i.test(text)) {
    return {
      code: "POS_RELEASE_REASON_REQUIRED",
      message: "Indica un motivo de al menos 10 caracteres.",
      userMessage: "Escribe un motivo de liberación (mínimo 10 caracteres)."
    }
  }
  if (/POS_IDEMPOTENCY_KEY_REQUIRED/i.test(text)) {
    return {
      code: "POS_IDEMPOTENCY_KEY_REQUIRED",
      message: "Falta clave de idempotencia.",
      userMessage: "Error interno de idempotencia. Recarga e intenta de nuevo."
    }
  }
  if (/No tienes permiso/i.test(text)) {
    return { code: "POS_FORBIDDEN", message: text, userMessage: text }
  }
  if (/STATION_POS_ORDER_OWNER_MISMATCH/i.test(text)) {
    return {
      code: "STATION_POS_ORDER_OWNER_MISMATCH",
      message: text,
      userMessage: "Esta mesa está siendo atendida por otro mesero."
    }
  }
  if (/STATION_POS_ORDER_NOT_OPEN/i.test(text) || codeHint === "STATION_POS_ORDER_NOT_OPEN") {
    return {
      code: "STATION_POS_ORDER_NOT_OPEN",
      message: text,
      userMessage: "La comanda ya no está abierta. Actualiza la mesa."
    }
  }
  if (/STATION_POS_AUDIT_ACTOR_INVALID/i.test(text) || codeHint === "STATION_POS_AUDIT_ACTOR_INVALID") {
    return {
      code: "STATION_POS_AUDIT_ACTOR_INVALID",
      message: text,
      userMessage: "No se pudo atribuir la operación al mesero. Bloquea la sesión e ingresa nuevamente."
    }
  }
  if (/STATION_POS_PRICING_GAP/i.test(text)) {
    return {
      code: "STATION_POS_PRICING_GAP",
      message: text,
      userMessage: "Selecciona un tamaño de pizza antes de agregarla."
    }
  }
  if (/PIN o acceso no valido/i.test(text)) {
    return {
      code: "STATION_POS_SESSION_INVALID",
      message: text,
      userMessage: "Sesión expirada. Vuelve a ingresar tu PIN."
    }
  }
  if (/Operacion no permitida/i.test(text) || codeHint === "P0001") {
    return {
      code: "STATION_POS_FORBIDDEN",
      message: text,
      userMessage: "Operación no permitida en esta estación. Actualiza la mesa e intenta nuevamente."
    }
  }
  return {
    code: codeHint || "POS_RPC_ERROR",
    message: text,
    userMessage: text || "No se pudo completar la operación. Intenta nuevamente."
  }
}

export async function getOpenOrderByTable(tableId) {
  return queryOrder(
    supabase.from("pos_orders").select(orderSelect).eq("table_id", String(tableId)).in("status", POS_TABLE_SERVICE_ACTIVE_STATUSES).order("created_at", { ascending: false }).limit(1).maybeSingle(),
    "cargar orden abierta POS"
  )
}

export async function getActiveOrdersForTables(tableIds = []) {
  const ids = [...new Set((tableIds || []).map((id) => String(id)).filter(Boolean))]
  if (!ids.length) return { data: [], error: null, message: "" }
  const { data, error } = await withTimeout(
    supabase.from("pos_orders").select(floorOrderSelect).in("table_id", ids).in("status", POS_TABLE_SERVICE_ACTIVE_STATUSES).order("created_at", { ascending: false }),
    15000,
    "cargar ordenes activas por mesa"
  )
  if (error) return { data: [], error, message: formatSupabaseError(error) }
  const seen = new Set()
  const deduped = (data || []).filter((row) => {
    const tableKey = String(row.table_id)
    if (seen.has(tableKey)) return false
    seen.add(tableKey)
    return true
  }).map(mapOrder)
  return { data: deduped, error: null, message: "" }
}

const cashierPendingSelect = `id, status, total, subtotal, sales_channel, table_id, table_name, area_id, area_name, waiter_id, waiter_name, delivery_notes, created_at, updated_at, customer:customers(id, full_name, phone, email, notes), customer_address:customer_addresses(id, address, reference, notes, google_maps_url), items:pos_order_items(id, product_id, product_name, quantity, unit_price, status, quantity_paid, notes)`

export async function listCashierPendingOrders() {
  const { data, error } = await withTimeout(
    supabase.from("pos_orders").select(cashierPendingSelect).in("status", ["sent_to_cashier", "partially_paid"]).order("updated_at", { ascending: false }),
    10000,
    "cargar cuentas pendientes de caja"
  )
  if (error) return { data: [], error, message: formatSupabaseError(error) }
  return { data: (data || []).map(mapOrder), error: null, message: "" }
}

export async function getTableOrderHistory(tableId) {
  const { data, error } = await withTimeout(
    supabase.from("pos_orders").select(orderSelect).eq("table_id", String(tableId)).order("created_at", { ascending: false }).limit(30),
    10000,
    "cargar historial POS"
  )
  return { data: (data || []).map(mapOrder), error }
}

export const getOrdersByTable = getTableOrderHistory

export async function getOrderWithItems(orderId) {
  return queryOrder(
    supabase.from("pos_orders").select(orderSelect).eq("id", orderId).single(),
    "cargar detalle de orden POS"
  )
}

export async function listPosOrderArchive({
  from = null,
  to = null,
  scope = "active",
  channel = null,
  search = null,
  limit = 50,
  offset = 0
} = {}) {
  const { data, error } = await withTimeout(
    supabase.rpc("list_pos_order_archive", {
      p_from: from,
      p_to: to,
      p_scope: scope,
      p_channel: channel,
      p_search: search,
      p_limit: limit,
      p_offset: offset
    }),
    15000,
    "listar comandas"
  )
  return { data: data || null, error, message: error ? formatSupabaseError(error) : "" }
}

export async function getPosOrderDossier(orderId) {
  if (!orderId) return { data: null, error: new Error("La orden POS no existe."), message: "La orden POS no existe." }
  const { data, error } = await withTimeout(
    supabase.rpc("get_pos_order_dossier", { p_order_id: orderId }),
    15000,
    "cargar ficha de comanda"
  )
  return { data: data || null, error, message: error ? formatSupabaseError(error) : "" }
}

export async function getOrderEvents(orderId) {
  if (!orderId) return { data: [], error: null }
  const { data, error } = await withTimeout(
    supabase.from("pos_order_events").select("*").eq("order_id", orderId).order("created_at", { ascending: false }),
    10000,
    "cargar historial operativo POS"
  )
  return { data: data || [], error }
}

export async function getTableOrderEvents(tableId) {
  const { data, error } = await withTimeout(
    supabase
      .from("pos_order_events")
      .select("*, order:pos_orders!inner(table_id)")
      .eq("order.table_id", String(tableId))
      .order("created_at", { ascending: false })
      .limit(40),
    10000,
    "cargar historial de mesa POS"
  )
  return { data: data || [], error }
}

export async function recordOrderEvent(orderId, eventType, description) {
  const { error } = await withTimeout(
    supabase.rpc("record_pos_order_event", {
      p_order_id: orderId,
      p_event_type: eventType,
      p_description: description
    }),
    10000,
    "registrar evento POS"
  )
  return { error }
}

export async function openPosTableService(tableData, { idempotencyKey } = {}) {
  const key = idempotencyKey || createPosRpcIdempotencyKey()
  const tableId = String(tableData.tableId || tableData.mesaId || "")
  const { data, error } = await withTimeout(
    supabase.rpc("open_pos_table_service", {
      p_table_id: tableId,
      p_table_name: tableData.tableName || `Mesa ${tableData.mesaNumero || ""}`,
      p_area_id: tableData.areaId || null,
      p_area_name: tableData.areaName || tableData.areaNombre || null,
      p_sales_channel: tableData.salesChannel || "dine_in",
      p_customer_id: tableData.customerId || null,
      p_customer_address_id: tableData.customerAddressId || null,
      p_delivery_notes: tableData.deliveryNotes || null,
      p_external_source: tableData.externalSource || null,
      p_external_order_id: tableData.externalOrderId || null,
      p_idempotency_key: key
    }),
    15000,
    "abrir servicio de mesa POS"
  )
  if (error) {
    const mapped = mapPosTableServiceError(error)
    return { data: null, error, message: mapped.userMessage, ...mapped, idempotencyKey: key }
  }
  const orderId = data?.order_id
  if (!orderId) {
    return {
      data: null,
      error: new Error("Supabase no devolvió order_id al abrir servicio."),
      message: "No se pudo abrir el servicio de mesa.",
      idempotencyKey: key
    }
  }
  const orderResult = await getOrderWithItems(orderId)
  return {
    ...orderResult,
    openMeta: data,
    idempotencyKey: key,
    created: data?.created === true,
    reused: data?.reused === true
  }
}

export async function releasePosTableService(orderId, reason, { idempotencyKey } = {}) {
  const key = idempotencyKey || createPosRpcIdempotencyKey()
  const { data, error } = await withTimeout(
    supabase.rpc("release_pos_table_service", {
      p_order_id: orderId,
      p_reason: reason,
      p_idempotency_key: key,
      p_force_supervisor: false
    }),
    15000,
    "liberar servicio de mesa POS"
  )
  if (error) {
    const mapped = mapPosTableServiceError(error)
    return { data: null, error, message: mapped.userMessage, ...mapped, idempotencyKey: key }
  }
  return { data, error: null, message: "", idempotencyKey: key }
}

/** Legacy SELECT+INSERT — conservado para canales no mesa y módulos externos. POS dine-in usa openPosTableService. */
export async function createOrGetOpenOrder(tableData, currentUser) {
  const existing = await getOpenOrderByTable(tableData.tableId || tableData.mesaId)
  if (existing.error || existing.data) return existing
  return queryOrder(
    supabase.from("pos_orders").insert({
      table_id: String(tableData.tableId || tableData.mesaId),
      table_name: tableData.tableName || `Mesa ${tableData.mesaNumero || ""}`,
      area_id: tableData.areaId || null,
      area_name: tableData.areaName || tableData.areaNombre || null,
      sales_channel: tableData.salesChannel || "dine_in",
      customer_id: tableData.customerId || null,
      customer_address_id: tableData.customerAddressId || null,
      delivery_notes: tableData.deliveryNotes || null,
      assigned_driver_id: tableData.assignedDriverId || null,
      external_source: tableData.externalSource || null,
      external_order_id: tableData.externalOrderId || null,
      waiter_id: currentUser.id,
      waiter_name: currentUser.name || currentUser.username || "POS",
      owner_profile_id: currentUser.id,
      status: "open"
    }).select(orderSelect).single(),
    "crear orden POS"
  )
}

export async function updateOrderNotes(orderId, notes = "") {
  return queryOrder(
    supabase.from("pos_orders").update({ notes: notes || null }).eq("id", orderId).select(orderSelect).single(),
    "guardar notas de orden POS"
  )
}

export async function updateOrderSalesChannel(orderId, payload = {}) {
  const update = {}
  if (payload.salesChannel !== undefined) update.sales_channel = payload.salesChannel
  if (payload.customerId !== undefined) update.customer_id = payload.customerId
  if (payload.customerAddressId !== undefined) update.customer_address_id = payload.customerAddressId
  if (payload.deliveryNotes !== undefined) update.delivery_notes = payload.deliveryNotes
  if (payload.assignedDriverId !== undefined) update.assigned_driver_id = payload.assignedDriverId
  if (payload.externalSource !== undefined) update.external_source = payload.externalSource
  if (payload.externalOrderId !== undefined) update.external_order_id = payload.externalOrderId
  if (payload.notes !== undefined) update.notes = payload.notes
  return queryOrder(
    supabase.from("pos_orders").update(update).eq("id", orderId).select(orderSelect).single(),
    "guardar canal de venta POS"
  )
}

export async function linkOrderBillingCustomer(orderId, { customerId = null, customerAddressId = null } = {}) {
  if (!orderId) return { data: null, error: new Error("Orden no encontrada."), message: "Orden no encontrada." }
  return queryOrder(
    supabase.from("pos_orders").update({
      customer_id: customerId || null,
      customer_address_id: customerAddressId || null
    }).eq("id", orderId).select(orderSelect).single(),
    "vincular cliente a orden POS"
  )
}

export async function addItemToOrder(orderId, product, quantity = 1, notesOrOptions = "") {
  const options = typeof notesOrOptions === "string"
    ? { notes: notesOrOptions }
    : (notesOrOptions || {})
  const unitPrice = Number(options.unitPrice ?? product.price ?? product.precio ?? 0)
  const modifiers = Array.isArray(options.modifiers) ? options.modifiers.filter(Boolean) : []
  const selectedOptions = Array.isArray(options.selectedOptions) ? options.selectedOptions : []
  const { data, error } = await withTimeout(
    supabase.from("pos_order_items").insert({
      order_id: orderId,
      product_id: product.productId || product.id,
      product_name: options.productName || product.productName || product.nombre || product.name,
      quantity: Number(quantity),
      unit_price: unitPrice,
      total_price: unitPrice * Number(quantity),
      recipe_id: options.recipeId || product.recipeId || product.recipe_id,
      production_area_id: options.productionAreaId || product.productionAreaId || product.production_area_id || product.areaProduccion,
      production_ready: options.productionReady ?? (product.productionReady === true),
      is_test_item: product.isTestItem === true || product.is_test_item === true,
      notes: options.notes || null,
      modifiers,
      selected_options: selectedOptions,
      product_variant_id: options.productVariantId || null,
      product_variant_name: options.productVariantName || null,
      selected_size: options.selectedSize || null,
      half_product_id: options.halfProductId || null
    }).select().single(),
    10000,
    "agregar producto a orden POS"
  )
  return {
    data: mapOrderItem(data),
    error,
    message: error ? formatSupabaseError(error) : ""
  }
}

export async function updateOrderItemQuantity(itemId, quantity, unitPrice) {
  const { data, error } = await withTimeout(
    supabase.from("pos_order_items").update({
      quantity: Number(quantity),
      total_price: Number(quantity) * Number(unitPrice || 0)
    }).eq("id", itemId).eq("status", "draft").select().single(),
    10000,
    "actualizar cantidad POS"
  )
  return {
    data: mapOrderItem(data),
    error,
    message: error ? formatSupabaseError(error) : ""
  }
}

export async function removeOrderItem(itemId) {
  const { error } = await withTimeout(
    supabase.from("pos_order_items").delete().eq("id", itemId).eq("status", "draft"),
    10000,
    "eliminar item POS"
  )
  return { error, message: error ? formatSupabaseError(error) : "" }
}

export async function cancelDraftItem(itemId) {
  const { error } = await withTimeout(
    supabase.rpc("cancel_pos_order_draft_item", { p_item_id: itemId }),
    10000,
    "cancelar producto nuevo POS"
  )
  return { error }
}

export async function clearDraftItems(orderId) {
  const { data, error } = await withTimeout(
    supabase.rpc("clear_pos_order_draft_items", { p_order_id: orderId }),
    10000,
    "limpiar productos nuevos POS"
  )
  return { data: Number(data || 0), error }
}

export async function updateOrderItemNotes(itemId, notes) {
  const { data, error } = await withTimeout(
    supabase.from("pos_order_items").update({
      notes: notes || null
    }).eq("id", itemId).eq("status", "draft").select().single(),
    10000,
    "actualizar modificaciones POS"
  )
  return {
    data: mapOrderItem(data),
    error,
    message: error ? formatSupabaseError(error) : ""
  }
}

export async function getOrderItems(orderId) {
  const { data, error } = await withTimeout(
    supabase.from("pos_order_items").select("*").eq("order_id", orderId).order("created_at"),
    10000,
    "refrescar items POS"
  )
  return { data: (data || []).map(mapOrderItem), error }
}

export async function sendOrderToProduction(orderId) {
  const payload = { p_order_id: orderId }
  console.log("[POS/KDS] payload", payload)
  try {
    const { data, error } = await withTimeout(
      supabase.rpc("send_pos_order_to_production", payload),
      10000,
      "enviar orden y consumir inventario"
    )
    if (error) {
      console.error("[POS/KDS] rpc error", error, formatSupabaseError(error))
      return { data: null, error, message: formatSupabaseError(error) }
    }
    console.log("[POS/KDS] rpc result", data)
    return { data, error: null, message: "" }
  } catch (error) {
    console.error("[POS/KDS] rpc error", error)
    return { data: null, error, message: error.message }
  }
}

async function runOrderAction(functionName, args, label) {
  const { data, error } = await withTimeout(
    supabase.rpc(functionName, args),
    10000,
    label
  )
  return { data: mapOrder(data), error, message: error ? formatSupabaseError(error) : "" }
}

export async function markOrderItemServed(itemId) {
  const { error } = await withTimeout(
    supabase.rpc("mark_pos_order_item_served", { p_item_id: itemId }),
    10000,
    "marcar producto servido"
  )
  return { error, message: error ? formatSupabaseError(error) : "" }
}

export async function requestOrderBill(orderId) {
  return runOrderAction("request_pos_order_bill", { p_order_id: orderId }, "solicitar cuenta POS")
}

export async function sendOrderToCashier(orderId) {
  return runOrderAction("send_pos_order_to_cashier", { p_order_id: orderId }, "enviar cuenta a caja")
}

export async function getPosOrderPaymentStatus(orderId) {
  const { data, error } = await withTimeout(
    supabase.rpc("get_pos_order_payment_status", { p_order_id: orderId }),
    10000,
    "consultar pagos parciales POS"
  )
  return { data: data || null, error, message: error ? formatSupabaseError(error) : "" }
}

export async function createPosSplitPayment({ orderId, items, methods, paidByLabel = "" }) {
  const { data, error } = await withTimeout(
    supabase.rpc("create_pos_split_payment", {
      p_order_id: orderId,
      p_items: items,
      p_methods: methods,
      p_paid_by_label: paidByLabel || null
    }),
    15000,
    "registrar subcuenta POS"
  )
  return { data: data || null, error, message: error ? formatSupabaseError(error) : "" }
}

export async function clearLegacyPOSOrders() {
  localStorage.removeItem("posOrders")
  localStorage.removeItem("posOrdenes")
}
