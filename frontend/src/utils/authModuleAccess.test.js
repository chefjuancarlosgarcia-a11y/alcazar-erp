import assert from "node:assert/strict"
import test from "node:test"
import {
  applyFloorStationGate,
  canAccessModule,
  humanPosBlockedByFloorStation,
  permissionsForRole
} from "./authModulePermissions.js"
import {
  countActiveStationDevices,
  floorStationEnableConfirmMessage,
  floorStationReadinessGaps
} from "./floorStationReadiness.js"

test("ventas can access tasks and catering modules", () => {
  assert.equal(canAccessModule("ventas", "tasks"), true)
  assert.equal(canAccessModule("ventas", "catering"), true)
})

test("ventas cannot access finance or settings modules", () => {
  assert.equal(canAccessModule("ventas", "finance"), false)
  assert.equal(canAccessModule("ventas", "settings"), false)
  assert.equal(canAccessModule("ventas", "hr"), false)
  assert.equal(canAccessModule("ventas", "pos"), false)
})

test("colaborador remains blocked from catering", () => {
  assert.equal(canAccessModule("colaborador", "catering"), false)
  assert.deepEqual(permissionsForRole("colaborador"), ["hr"])
})

test("admin retains catering access", () => {
  assert.equal(canAccessModule("admin", "catering"), true)
})

test("gerente retains inventory and gains logical requisitions module", () => {
  assert.equal(canAccessModule("gerente", "inventory"), true)
  assert.equal(canAccessModule("gerente", "requisitions"), true)
})

test("floor station switch off keeps mesero and caja modules", () => {
  assert.deepEqual(applyFloorStationGate("mesero", permissionsForRole("mesero"), false), ["pos", "hr"])
  assert.deepEqual(applyFloorStationGate("caja", permissionsForRole("caja"), false), ["pos", "cash", "hr"])
  assert.equal(humanPosBlockedByFloorStation({ role: "mesero", floorOperationsRequireStation: false }), false)
})

test("floor station switch removes pos and cash from floor roles only", () => {
  assert.deepEqual(applyFloorStationGate("mesero", permissionsForRole("mesero"), true), ["hr"])
  assert.deepEqual(applyFloorStationGate("servicio", permissionsForRole("servicio"), true), ["hr"])
  assert.deepEqual(applyFloorStationGate("caja", permissionsForRole("caja"), true), ["hr"])
  assert.deepEqual(applyFloorStationGate("cajero", permissionsForRole("cajero"), true), ["hr"])
  assert.ok(applyFloorStationGate("admin", permissionsForRole("admin"), true).includes("pos"))
  assert.ok(applyFloorStationGate("admin", permissionsForRole("admin"), true).includes("cash"))
  assert.ok(applyFloorStationGate("supervisor", permissionsForRole("supervisor"), true).includes("pos"))
  assert.ok(applyFloorStationGate("gerente_general", permissionsForRole("gerente_general"), true).includes("cash"))
  assert.equal(humanPosBlockedByFloorStation({ role: "mesero", floorOperationsRequireStation: true }), true)
  assert.equal(humanPosBlockedByFloorStation({ role: "caja", floorOperationsRequireStation: true }), true)
  assert.equal(humanPosBlockedByFloorStation({ role: "admin", floorOperationsRequireStation: true }), false)
  assert.equal(humanPosBlockedByFloorStation({ role: "supervisor", floorOperationsRequireStation: true }), false)
})

test("floor station readiness counts only active devices on active stations", () => {
  const stations = [
    { id: "pos-1", status: "active", station_type: "pos" },
    { id: "pos-draft", status: "draft", station_type: "pos" },
    { id: "cash-1", status: "active", station_type: "cash" }
  ]
  const devices = [
    { station_id: "pos-1", status: "active" },
    { station_id: "pos-draft", status: "active" },
    { station_id: "cash-1", status: "revoked" }
  ]
  assert.equal(countActiveStationDevices(stations, devices, "pos"), 1)
  assert.equal(countActiveStationDevices(stations, devices, "cash"), 0)
  const gaps = floorStationReadinessGaps({
    stationsEnabled: false,
    stationPosEnabled: false,
    activePosDevices: 0,
    activeCashDevices: 0
  })
  assert.equal(gaps.length, 4)
  const message = floorStationEnableConfirmMessage({
    stationsEnabled: true,
    stationPosEnabled: true,
    activePosDevices: 1,
    activeCashDevices: 1
  })
  assert.equal(message.includes("¿Encender de todos modos?"), true)
  assert.equal(message.includes("Todavía falta:"), false)
})
