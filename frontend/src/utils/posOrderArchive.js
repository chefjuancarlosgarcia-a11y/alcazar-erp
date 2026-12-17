export const ACTIVE_ORDER_STATUSES = ["open", "sent", "awaiting_bill", "sent_to_cashier", "partially_paid"]

const ORDER_STATUS_LABELS = {
  open: "En servicio",
  sent: "En servicio",
  awaiting_bill: "Esperando cuenta",
  sent_to_cashier: "Pago en proceso",
  partially_paid: "Pago en proceso",
  payment_in_progress: "Pago en proceso",
  paid: "Pagada",
  cancelled: "Cancelada"
}

const ITEM_STATUS_LABELS = {
  draft: "Nuevo",
  sent_to_production: "Enviado",
  in_production: "En producción",
  ready: "Listo",
  prepared: "Preparado",
  served: "Servido",
  paid: "Pagado",
  cancelled: "Cancelado",
  error: "Error",
  pending: "Pendiente",
  problem: "Problema"
}

const TICKET_STATUS_LABELS = {
  pending: "Pendiente",
  in_production: "En producción",
  ready: "Listo",
  served: "Servido",
  problem: "Problema",
  cancelled: "Cancelado"
}

const CHANNEL_LABELS = {
  dine_in: "Salón",
  takeout: "Para llevar",
  delivery: "Delivery",
  online: "En línea"
}

const EVENT_FALLBACK = {
  order_created: "Se abrió la orden.",
  service_opened: "Se abrió el servicio.",
  item_added: "Se agregó un producto.",
  item_updated: "Se actualizó un producto.",
  item_removed: "Se quitó un producto.",
  item_cancelled: "Se canceló un producto.",
  draft_cleared: "Se limpiaron los productos sin enviar.",
  sent_to_production: "Se envió a cocina.",
  ticket_created: "Se creó un ticket de cocina.",
  bill_requested: "Se solicitó la cuenta.",
  sent_to_cashier: "Se envió la cuenta a caja.",
  order_paid: "Se registró el pago.",
  partial_payment: "Se registró un pago parcial.",
  table_released: "Se liberó la mesa.",
  service_cancelled: "Se canceló el servicio.",
  production_in_production: "Cocina empezó a preparar.",
  production_ready: "Cocina marcó listo.",
  production_served: "Se marcó servido.",
  production_cancelled: "Cocina canceló el producto.",
  production_error: "Cocina reportó un problema."
}

export function isActiveOrderStatus(status) {
  return ACTIVE_ORDER_STATUSES.includes(status)
}

export function orderStatusLabel(status) {
  return ORDER_STATUS_LABELS[status] || "En servicio"
}

export function itemStatusLabel(status) {
  return ITEM_STATUS_LABELS[status] || status || "Nuevo"
}

export function ticketStatusLabel(status) {
  return TICKET_STATUS_LABELS[status] || itemStatusLabel(status)
}

export function channelLabel(channel) {
  return CHANNEL_LABELS[channel] || CHANNEL_LABELS.dine_in
}

export function orderPlaceLabel(row) {
  const channel = row?.sales_channel || "dine_in"
  const tableName = String(row?.table_name || "").trim()
  if (channel === "dine_in") return tableName || row?.area_name || "Salón"
  const channelName = channelLabel(channel)
  return tableName ? `${channelName} · ${tableName}` : channelName
}

export function orderBadgeTone(status) {
  if (status === "paid" || status === "served") return "success"
  if (status === "cancelled" || status === "error" || status === "problem") return "danger"
  if (status === "awaiting_bill" || status === "sent_to_cashier" || status === "partially_paid" || status === "ready") return "warning"
  return "info"
}

export function formatQuetzales(value) {
  const amount = Number(value || 0)
  return `Q${amount.toFixed(2)}`
}

export function formatServiceTime(value) {
  if (!value) return "—"
  const date = new Date(value)
  if (Number.isNaN(date.getTime())) return "—"
  return date.toLocaleString("es-GT", { dateStyle: "short", timeStyle: "short" })
}

export function guatemalaToday(now = new Date()) {
  return new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Guatemala",
    year: "numeric",
    month: "2-digit",
    day: "2-digit"
  }).format(now)
}

export function openMinutes(createdAt, now = Date.now()) {
  const start = new Date(createdAt).getTime()
  if (!Number.isFinite(start)) return null
  return Math.max(0, Math.floor((now - start) / 60000))
}

export function actorLabel(name) {
  const text = String(name || "").trim()
  return text || "Sin actor registrado"
}

export function eventPhrase(event) {
  const description = String(event?.description || "").trim()
  if (description) return description
  return EVENT_FALLBACK[event?.event_type] || "Movimiento de servicio"
}

export function itemDetailLines(item) {
  const lines = []
  const notes = String(item?.notes || "").replace(/^\[Para: [^\]]+\]\s*/, "").trim()
  if (notes) lines.push(notes)
  const modifiers = Array.isArray(item?.modifiers) ? item.modifiers : []
  modifiers.forEach((modifier) => {
    if (!modifier) return
    if (typeof modifier === "string") lines.push(modifier)
    else lines.push(modifier.name || modifier.label || "")
  })
  const options = Array.isArray(item?.selected_options) ? item.selected_options : []
  options.forEach((option) => {
    if (!option) return
    if (typeof option === "string") lines.push(option)
    else lines.push(option.name || option.choice_name || option.label || "")
  })
  const variant = item?.product_variant_name || item?.selected_size
  if (variant && !String(item?.product_name || "").toLowerCase().includes(String(variant).toLowerCase())) {
    lines.unshift(String(variant))
  }
  return lines.map((line) => String(line).trim()).filter(Boolean)
}
