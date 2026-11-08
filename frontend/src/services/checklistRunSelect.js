/**
 * Selects de checklist_runs.
 * El listado no pide respuestas, comentarios ni photo_url.
 * El detalle pide la corrida completa y solo se usa al abrir un id.
 *
 * Pendiente, fuera de este cambio:
 * - Paginación real. PostgREST sigue aplicando su tope; la pantalla pagina en memoria.
 * - Realtime. Un cambio en checklist_runs o checklist_run_items vuelve a cargar el listado.
 * Esta separación no resuelve esos dos puntos.
 */

const RUN_LIST_COLUMNS = [
  "id",
  "template_id",
  "run_date",
  "created_at",
  "updated_at",
  "area",
  "assigned_profile_id",
  "assigned_role",
  "original_assigned_profile_id",
  "supervisor_profile_id",
  "status",
  "due_time",
  "started_at",
  "completed_at",
  "completed_by",
  "completion_timing",
  "submitted_at",
  "replaced_at",
  "replacement_reason",
  "replacement_notes",
  "earned_points",
  "total_points",
  "assignment_source"
].join(", ")

const LIST_TEMPLATE_EXTENDED = "checklist_templates(title, area, supervisor_profile_id)"
const LIST_TEMPLATE_CORE = "checklist_templates(title, area)"
const LIST_ITEMS = "checklist_run_items(id,completed_at)"

const DETAIL_TEMPLATE_EXTENDED = "checklist_templates(title, description, frequency, shift_context, primary_replacement_profile_id, secondary_replacement_profile_id, coverage_escalation_profile_id, backup_profile_id, auto_coverage_enabled, auto_coverage_wait_minutes, supervisor_profile_id)"
const DETAIL_TEMPLATE_CORE = "checklist_templates(title, description, frequency, shift_context, backup_profile_id, supervisor_profile_id)"
const DETAIL_ITEMS = "checklist_run_items(*)"

export const CHECKLIST_RUN_LIST_SELECT_EXTENDED = `${RUN_LIST_COLUMNS}, ${LIST_TEMPLATE_EXTENDED}, ${LIST_ITEMS}`
export const CHECKLIST_RUN_LIST_SELECT_CORE = `${RUN_LIST_COLUMNS}, ${LIST_TEMPLATE_CORE}, ${LIST_ITEMS}`
export const CHECKLIST_RUN_DETAIL_SELECT_EXTENDED = `*, ${DETAIL_TEMPLATE_EXTENDED}, ${DETAIL_ITEMS}`
export const CHECKLIST_RUN_DETAIL_SELECT_CORE = `*, ${DETAIL_TEMPLATE_CORE}, ${DETAIL_ITEMS}`
