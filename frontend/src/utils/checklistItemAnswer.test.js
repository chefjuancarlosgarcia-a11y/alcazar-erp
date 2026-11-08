import assert from "node:assert/strict"
import test from "node:test"
import {
  CHECKLIST_RUN_DETAIL_SELECT_CORE,
  CHECKLIST_RUN_DETAIL_SELECT_EXTENDED,
  CHECKLIST_RUN_LIST_SELECT_CORE,
  CHECKLIST_RUN_LIST_SELECT_EXTENDED
} from "../services/checklistRunSelect.js"
import {
  checklistItemHasAnswer,
  checklistItemHasPersistedAnswer,
  checklistRunItemIsAnswered,
  isCurrentChecklistDetailRequest,
  toChecklistRunItemSummary
} from "./checklistItemAnswer.js"

function storedLikeTrigger(item) {
  const answered = checklistItemHasPersistedAnswer(item)
  return {
    ...item,
    completed_at: answered ? "2026-11-07T18:00:00.000Z" : null
  }
}

const cases = [
  ["texto", { response_text: "Listo el pase" }, true],
  ["texto en blanco", { response_text: "   " }, false],
  ["foto obligatoria con texto y foto", { response_text: "si", photo_url: "data:image/jpeg;base64,abc", requires_photo: true }, true],
  ["solo foto", { photo_url: "data:image/jpeg;base64,abc" }, true],
  ["foto en blanco", { photo_url: "  " }, false],
  ["vacío", {}, false],
  ["contestado y luego vacío", { response_text: "", photo_url: "", checked: false, response_json: {}, completed_at: null }, false],
  ["número cero", { response_number: 0 }, true],
  ["número vacío", { response_number: "" }, false],
  ["fecha", { response_date: "2026-11-07" }, true],
  ["hora", { response_time: "08:30" }, true],
  ["json vacío", { response_json: {} }, false],
  ["json con valor", { response_json: { selected: ["a"] } }, true],
  ["solo comentario", { comment: "nota" }, false],
  ["checkbox", { checked: true }, true],
  ["checkbox apagado", { checked: false }, false]
]

test("completed_at del trigger equivale al avance del ítem completo y del resumen", () => {
  for (const [label, item, expected] of cases) {
    const stored = storedLikeTrigger(item)
    const summary = toChecklistRunItemSummary({ id: label, completed_at: stored.completed_at })
    assert.equal(checklistItemHasPersistedAnswer(item), expected, label)
    assert.equal(checklistItemHasAnswer(stored), expected, `${label} completo`)
    assert.equal(checklistRunItemIsAnswered(summary), expected, `${label} resumen`)
    assert.equal(summary.photo_url, undefined)
    assert.equal(summary.response_text, undefined)
    assert.equal(summary.comment, undefined)
    assert.equal(Object.keys(summary).sort().join(","), "completed_at,id,item_summary")
  }
})

test("un resumen no se contesta por campos de un ítem completo", () => {
  const summary = {
    id: "photo-only",
    item_summary: true,
    completed_at: null,
    photo_url: "data:image/jpeg;base64,abc",
    response_text: "si",
    title: "Evidencia"
  }
  assert.equal(checklistRunItemIsAnswered(summary), false)
  assert.equal(checklistItemHasAnswer({ photo_url: "data:image/jpeg;base64,abc" }), true)
})

test("un histórico con completed_at y sin campos sigue contando en el detalle", () => {
  const historical = { id: "old", response_text: null, photo_url: null, completed_at: "2024-01-01T00:00:00.000Z" }
  assert.equal(checklistItemHasPersistedAnswer(historical), false)
  assert.equal(checklistItemHasAnswer(historical), true)
  assert.equal(checklistRunItemIsAnswered(toChecklistRunItemSummary(historical)), true)
})

test("la petición de detalle vigente ignora una respuesta tardía", () => {
  assert.equal(isCurrentChecklistDetailRequest({
    requestId: 2,
    activeRequestId: 2,
    runId: "run-b",
    selectedRunId: "run-b"
  }), true)
  assert.equal(isCurrentChecklistDetailRequest({
    requestId: 1,
    activeRequestId: 2,
    runId: "run-a",
    selectedRunId: "run-b"
  }), false)
  assert.equal(isCurrentChecklistDetailRequest({
    requestId: 2,
    activeRequestId: 2,
    runId: "run-a",
    selectedRunId: "run-b"
  }), false)
})

test("el select de listado es resumido y el de detalle pide el ítem completo", () => {
  for (const select of [CHECKLIST_RUN_LIST_SELECT_EXTENDED, CHECKLIST_RUN_LIST_SELECT_CORE]) {
    assert.match(select, /checklist_run_items\(id,completed_at\)/)
    assert.doesNotMatch(select, /checklist_run_items\(\*\)/)
    assert.doesNotMatch(select, /photo_url/)
    assert.doesNotMatch(select, /response_text/)
    assert.doesNotMatch(select, /comment/)
    assert.match(select, /checklist_templates\(title, area/)
    assert.match(select, /\bearned_points\b/)
    assert.match(select, /\bsupervisor_profile_id\b/)
  }
  assert.match(CHECKLIST_RUN_LIST_SELECT_EXTENDED, /checklist_templates\(title, area, supervisor_profile_id\)/)
  assert.equal(
    CHECKLIST_RUN_LIST_SELECT_CORE.includes("checklist_templates(title, area, supervisor_profile_id)"),
    false
  )
  for (const select of [CHECKLIST_RUN_DETAIL_SELECT_EXTENDED, CHECKLIST_RUN_DETAIL_SELECT_CORE]) {
    assert.match(select, /checklist_run_items\(\*\)/)
  }
  assert.notEqual(CHECKLIST_RUN_LIST_SELECT_EXTENDED, CHECKLIST_RUN_DETAIL_SELECT_EXTENDED)
})
