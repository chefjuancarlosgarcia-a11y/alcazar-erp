import { checklistAreasMatch } from "../utils/checklistRunDisplay.js"
import { getChecklistOperationalDate } from "../utils/checklistOperationalStatus.js"

export const CHECKLIST_HISTORY_PAGE_SIZE = 20
export const CHECKLIST_BUCKET_PAGE_SIZE = 40
export const CHECKLIST_SUBMIT_RELOADS_MODULE = false

const RUN_SUMMARY_SELECT = "*, checklist_templates(title, description, frequency, shift_context, backup_profile_id, supervisor_profile_id), checklist_run_items(count)"
const RUN_SUMMARY_FALLBACK = "*, checklist_templates(title, description, frequency, shift_context, backup_profile_id, supervisor_profile_id)"
const RUN_DETAIL_SELECT = "*, checklist_templates(title, description, frequency, shift_context, primary_replacement_profile_id, secondary_replacement_profile_id, coverage_escalation_profile_id, backup_profile_id, auto_coverage_enabled, auto_coverage_wait_minutes, supervisor_profile_id), checklist_run_items(*)"

const PROFILE_DIRECTORY_ROLES = new Set([
  "admin",
  "gerente_general",
  "gerente",
  "supervisor",
  "encargado_area",
  "recursos_humanos",
  "rrhh"
])

export function roleNeedsChecklistProfileDirectory(role) {
  return PROFILE_DIRECTORY_ROLES.has(String(role || ""))
}

export function shapeChecklistSummaryRun(run) {
  if (!run) return run
  const embed = Array.isArray(run.checklist_run_items) ? run.checklist_run_items : []
  const countRow = embed.length === 1 && embed[0] && Object.prototype.hasOwnProperty.call(embed[0], "count") && !embed[0].id
  const loadedItems = embed.filter((item) => item?.id)
  const itemTotal = countRow
    ? Number(embed[0].count || 0)
    : Number(run.item_total ?? loadedItems.length ?? 0)
  return {
    ...run,
    item_total: itemTotal,
    checklist_run_items: countRow ? [] : loadedItems
  }
}

export function checklistRunHasItems(run) {
  return (run?.checklist_run_items || []).some((item) => item?.id)
}

export function countLoadedChecklistItems(runs = []) {
  return (runs || []).reduce((sum, run) => (
    sum + (run?.checklist_run_items || []).filter((item) => item?.id).length
  ), 0)
}

function sortRunItems(run) {
  if (!run) return run
  const items = [...(run.checklist_run_items || [])]
  items.sort((left, right) => Number(left.item_order || 0) - Number(right.item_order || 0))
  return { ...run, checklist_run_items: items, item_total: items.filter((item) => item?.id).length || run.item_total || items.length }
}

export function upsertChecklistRun(runs, nextRun) {
  if (!nextRun?.id) return runs || []
  const current = runs || []
  const shaped = checklistRunHasItems(nextRun) ? sortRunItems(nextRun) : shapeChecklistSummaryRun(nextRun)
  const exists = current.some((run) => run.id === nextRun.id)
  if (!exists) return [shaped, ...current]
  return current.map((run) => {
    if (run.id !== nextRun.id) return run
    const items = checklistRunHasItems(shaped) ? shaped.checklist_run_items : run.checklist_run_items
    return { ...run, ...shaped, checklist_run_items: items || [] }
  })
}

export function mergeOperationalDayRuns(current, incoming, operationalToday) {
  const today = String(operationalToday || "").slice(0, 10)
  const incomingIds = new Set((incoming || []).map((run) => run.id))
  const kept = (current || []).filter((run) => {
    if (incomingIds.has(run.id)) return false
    return String(run.run_date || "").slice(0, 10) !== today
  })
  const mergedIncoming = (incoming || []).map((run) => {
    const previous = (current || []).find((item) => item.id === run.id)
    if (checklistRunHasItems(previous)) {
      return {
        ...run,
        checklist_run_items: previous.checklist_run_items,
        item_total: previous.checklist_run_items.length
      }
    }
    return run
  })
  return [...mergedIncoming, ...kept]
}

function note(trace, entry) {
  if (Array.isArray(trace)) trace.push(entry)
}

async function selectRunSummaries(db, select, filters) {
  let query = db.from("checklist_runs").select(select, filters.count ? { count: filters.count } : undefined)
  filters.clauses.forEach(([op, column, value]) => {
    query = query[op](column, value)
  })
  if (filters.order) query = query.order(filters.order.column, { ascending: filters.order.ascending })
  if (filters.range) query = query.range(filters.range[0], filters.range[1])
  const first = await query
  if (!first.error || select === RUN_SUMMARY_FALLBACK) return { ...first, select }
  let fallback = db.from("checklist_runs").select(RUN_SUMMARY_FALLBACK, filters.count ? { count: filters.count } : undefined)
  filters.clauses.forEach(([op, column, value]) => {
    fallback = fallback[op](column, value)
  })
  if (filters.order) fallback = fallback.order(filters.order.column, { ascending: filters.order.ascending })
  if (filters.range) fallback = fallback.range(filters.range[0], filters.range[1])
  const second = await fallback
  return { ...second, select: RUN_SUMMARY_FALLBACK }
}

export const CHECKLIST_TODAY_PAGE_SIZE = 60

export async function listOperationalDaySummaries(db, date = getChecklistOperationalDate(), trace = null, options = {}) {
  const operationalToday = date || getChecklistOperationalDate()
  const limit = Number(options.limit || CHECKLIST_TODAY_PAGE_SIZE)
  const { data, error } = await selectRunSummaries(db, RUN_SUMMARY_SELECT, {
    clauses: [["eq", "run_date", operationalToday]],
    order: { column: "created_at", ascending: false },
    range: [0, Math.max(0, limit - 1)]
  })
  const shaped = (data || []).map(shapeChecklistSummaryRun)
  const itemRows = countLoadedChecklistItems(shaped)
  note(trace, {
    step: "hoy",
    filter: operationalToday,
    requests: 1,
    runRows: shaped.length,
    itemRows,
    select: "summary"
  })
  return { data: shaped, error: error || null, itemRows }
}

export async function getChecklistRunWithItems(db, runId, trace = null) {
  const { data, error } = await db
    .from("checklist_runs")
    .select(RUN_DETAIL_SELECT)
    .eq("id", runId)
    .single()
  const shaped = data ? sortRunItems(data) : null
  note(trace, {
    step: "abrir",
    runId,
    requests: 1,
    itemRows: shaped?.checklist_run_items?.length || 0,
    select: "detail"
  })
  return { data: shaped, error: error || null }
}

export async function enterChecklistHoy(db, now = new Date()) {
  const operationalToday = getChecklistOperationalDate(now)
  const trace = []
  let generationError
  let generationReturn = null
  try {
    const generated = await db.rpc("generate_due_checklist_runs", { p_target_date: operationalToday })
    generationError = generated?.error || null
    generationReturn = generated?.data ?? null
  } catch (error) {
    generationError = error
  }
  note(trace, {
    step: "generar",
    returned: generationReturn,
    usedAsNewRunProof: false,
    error: generationError?.message || null
  })
  const listed = await listOperationalDaySummaries(db, operationalToday, trace, { limit: CHECKLIST_TODAY_PAGE_SIZE })
  const data = listed.data || []
  return {
    data,
    truncated: data.length >= CHECKLIST_TODAY_PAGE_SIZE,
    error: listed.error || null,
    generationError,
    diagnostics: {
      operationalToday,
      requests: trace,
      itemRows: countLoadedChecklistItems(data),
      runRows: data.length,
      firstRunRows: data.length,
      sawRunAfterEmptyEntry: data.length > 0,
      heavyHistoryReload: false
    }
  }
}

const OVERDUE_STATUSES = ["pending", "in_progress", "overdue", "rejected"]

export async function loadChecklistBucket(db, bucket, { page = 0, pageSize = CHECKLIST_BUCKET_PAGE_SIZE, now = new Date() } = {}, trace = null) {
  const operationalToday = getChecklistOperationalDate(now)
  const from = page * pageSize
  const to = from + pageSize - 1
  const completed = bucket === "completed"
  const { data, error, count } = await selectRunSummaries(db, RUN_SUMMARY_SELECT, {
    count: "exact",
    clauses: completed
      ? [["eq", "status", "completed"]]
      : [["lt", "run_date", operationalToday], ["in", "status", OVERDUE_STATUSES]],
    order: completed
      ? { column: "completed_at", ascending: false }
      : { column: "run_date", ascending: false },
    range: [from, to]
  })
  const shaped = (data || []).map(shapeChecklistSummaryRun)
  note(trace, {
    step: bucket,
    page,
    requests: 1,
    runRows: shaped.length,
    itemRows: countLoadedChecklistItems(shaped),
    total: count ?? shaped.length
  })
  return { data: shaped, total: count ?? shaped.length, error: error || null, page, pageSize }
}

export async function searchChecklistHistory(db, { date = "", area = "", page = 0, pageSize = CHECKLIST_HISTORY_PAGE_SIZE } = {}, trace = null) {
  if (!date) {
    return { data: [], total: 0, error: null, itemRows: 0, page, pageSize }
  }
  const fetchSize = 100
  const collected = []
  let requests = 0
  let error = null
  while (requests < 20) {
    const offset = requests * fetchSize
    const result = await selectRunSummaries(db, RUN_SUMMARY_SELECT, {
      count: "exact",
      clauses: [["eq", "run_date", date]],
      order: { column: "created_at", ascending: false },
      range: [offset, offset + fetchSize - 1]
    })
    requests += 1
    if (result.error) {
      error = result.error
      break
    }
    const shaped = (result.data || []).map(shapeChecklistSummaryRun)
    collected.push(...shaped)
    const available = result.count ?? collected.length
    if (!shaped.length || collected.length >= available) break
  }
  const matched = area
    ? collected.filter((run) => checklistAreasMatch(run.area, area))
    : collected
  const start = page * pageSize
  const pageRows = matched.slice(start, start + pageSize)
  const itemRows = countLoadedChecklistItems(pageRows)
  note(trace, {
    step: "historial",
    date,
    area,
    page,
    requests,
    runRows: pageRows.length,
    itemRows,
    total: matched.length
  })
  return { data: pageRows, total: matched.length, error, itemRows, page, pageSize }
}

function checklistItemIsMissing(item) {
  const jsonValue = item.response_json && Object.keys(item.response_json).length > 0
  const answeredNo = String(item.response_text || "").toLowerCase() === "no"
  const hasValue = item.checked || item.response_text || item.response_number != null || item.response_date || item.response_time || item.photo_url || jsonValue
  const missingRequired = item.is_required && !hasValue
  const missingPhoto = (item.response_type === "photo" || item.requires_photo || (item.require_photo_on_no && answeredNo)) && !item.photo_url
  const missingComment = (item.requires_comment || (item.require_comment_on_no && answeredNo)) && !item.comment
  return missingRequired || missingPhoto || missingComment
}

export async function submitChecklistRun(db, runId, trace = []) {
  const current = await getChecklistRunWithItems(db, runId, trace)
  if (current.error) return { data: null, error: current.error, moduleReload: false }
  const missing = (current.data?.checklist_run_items || []).filter(checklistItemIsMissing)
  if (missing.length) {
    return { data: null, error: { message: "Completa los items obligatorios antes de finalizar." }, moduleReload: false }
  }
  const submitResult = await db.rpc("submit_checklist_run_for_review", { p_run_id: runId })
  note(trace, { step: "enviar", requests: 1, moduleReload: false, itemRows: 0 })
  if (submitResult?.error) return { data: null, error: submitResult.error, moduleReload: false }
  const after = await getChecklistRunWithItems(db, runId, trace)
  await db.rpc("mark_checklist_notifications_read", { p_run_id: runId })
  note(trace, { step: "marcar-leidas", requests: 1, moduleReload: false, itemRows: 0 })
  return { data: after.data, error: after.error || null, moduleReload: false }
}
