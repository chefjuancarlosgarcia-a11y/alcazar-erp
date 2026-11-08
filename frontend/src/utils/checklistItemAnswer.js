/**
 * Avance de un ítem, alineado con public.checklist_run_item_has_answer
 * y con el trigger set_checklist_run_item_completion.
 *
 * El trigger escribe completed_at cuando hay respuesta persistida y lo
 * limpia al vaciarla. Una fila de listado solo trae id y completed_at:
 * no se evalúa como ítem completo.
 */

function hasText(value) {
  return String(value ?? "").trim().length > 0
}

function hasNumberAnswer(value) {
  return value != null && value !== ""
}

function hasJsonAnswer(value) {
  if (!value || typeof value !== "object") return false
  if (Array.isArray(value)) return value.length > 0
  return Object.keys(value).length > 0
}

/** Respuesta que haría que el trigger deje completed_at. No usa completed_at. */
export function checklistItemHasPersistedAnswer(item) {
  if (!item || typeof item !== "object") return false
  return Boolean(
    item.checked
    || hasText(item.response_text)
    || hasNumberAnswer(item.response_number)
    || item.response_date
    || item.response_time
    || hasText(item.photo_url)
    || hasJsonAnswer(item.response_json)
  )
}

/** Ítem completo: campos de respuesta o completed_at, como la función SQL. */
export function checklistItemHasAnswer(item) {
  if (!item || typeof item !== "object") return false
  return checklistItemHasPersistedAnswer(item) || Boolean(item.completed_at)
}

export function toChecklistRunItemSummary(item) {
  return {
    id: item?.id ?? null,
    completed_at: item?.completed_at || null,
    item_summary: true
  }
}

/**
 * Listado: solo completed_at.
 * Detalle o borrador fusionado: predicado completo.
 */
export function checklistRunItemIsAnswered(item) {
  if (!item || typeof item !== "object") return false
  if (item.item_summary === true) return Boolean(item.completed_at)
  return checklistItemHasAnswer(item)
}

export function checklistRunItemCounts(run) {
  const items = run?.checklist_run_items || []
  const done = items.filter(checklistRunItemIsAnswered).length
  const total = items.length
  const progress = total ? Math.round((done / total) * 100) : (run?.status === "completed" ? 100 : 0)
  return { done, total, progress }
}

export function isCurrentChecklistDetailRequest({ requestId, activeRequestId, runId, selectedRunId }) {
  return requestId === activeRequestId && Boolean(runId) && runId === selectedRunId
}
