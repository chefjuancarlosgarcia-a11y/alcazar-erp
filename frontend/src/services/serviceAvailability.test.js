import assert from "node:assert/strict"
import test from "node:test"
import { readFileSync } from "node:fs"
import { resolveAttendanceDeviceGate, DEVICE_PENDING_AUTHORIZATION_LABEL } from "./attendanceDeviceGate.js"
import {
  SERVICE_UNAVAILABLE_MESSAGE,
  createProfileLoadCoalescer,
  presentServiceOutage,
  resolveConnectionFailure
} from "./serviceAvailability.js"
import { ROLE_PERMISSIONS } from "../utils/authModulePermissions.js"

const gatewayError = { message: "Error code 522", status: 522 }
const fetchError = { message: "TypeError: Failed to fetch" }

function outageFromFailure(error, httpStatus, sessionState) {
  const failure = resolveConnectionFailure(error, httpStatus)
  assert.ok(failure)
  return presentServiceOutage({
    session: sessionState.session,
    user: sessionState.user,
    profileError: failure.profileError,
    serviceUnavailable: failure.serviceUnavailable
  })
}

test("522 and Failed to fetch show the outage on login, protected routes, and an open session", () => {
  for (const error of [gatewayError, fetchError]) {
    const login = outageFromFailure(error, error.status, { session: true, user: false })
    assert.equal(login.message, SERVICE_UNAVAILABLE_MESSAGE)
    assert.equal(login.showRetry, true)
    assert.equal(login.loginReplacesForm, true)

    const protectedRoute = outageFromFailure(error, error.status, { session: true, user: false })
    assert.equal(protectedRoute.message, SERVICE_UNAVAILABLE_MESSAGE)
    assert.equal(protectedRoute.showRetry, true)
    assert.equal(protectedRoute.protectedVisible, true)

    const openSession = outageFromFailure(error, error.status, { session: true, user: true })
    assert.equal(openSession.message, SERVICE_UNAVAILABLE_MESSAGE)
    assert.equal(openSession.showRetry, true)
    assert.equal(openSession.openSessionBanner, true)
    assert.equal(openSession.loginReplacesForm, false)
  }

  assert.equal(resolveConnectionFailure({ message: "Invalid login credentials", status: 400 }, 400), null)
  assert.equal(resolveConnectionFailure({ message: "Tu usuario no tiene perfil configurado.", status: 406 }, 406), null)
})

test("retry after a connection failure restores the profile and its permissions", async () => {
  const coalescer = createProfileLoadCoalescer()
  let attempts = 0
  const remote = async () => {
    attempts += 1
    if (attempts === 1) throw fetchError
    return { id: "user-1", role: "admin" }
  }

  await assert.rejects(() => coalescer.coalesce("user-1", remote))
  const failure = resolveConnectionFailure(fetchError)
  const duringOutage = presentServiceOutage({
    session: true,
    user: false,
    profileError: failure.profileError,
    serviceUnavailable: true
  })
  assert.equal(duringOutage.protectedVisible, true)
  assert.equal(duringOutage.showRetry, true)

  const profile = await coalescer.coalesce("user-1", remote)
  const permissions = ROLE_PERMISSIONS[profile.role]
  const recovered = presentServiceOutage({
    session: true,
    user: true,
    profileError: "",
    serviceUnavailable: false
  })
  assert.equal(attempts, 2)
  assert.equal(profile.role, "admin")
  assert.ok(permissions.includes("dashboard"))
  assert.ok(permissions.includes("settings"))
  assert.equal(recovered.showRetry, false)
  assert.equal(recovered.openSessionBanner, false)
  assert.equal(recovered.protectedVisible, false)
  assert.equal(recovered.loginReplacesForm, false)
})

test("a normal sign-in stays clear and logout removes the outage", () => {
  const signedIn = presentServiceOutage({
    session: true,
    user: true,
    profileError: "",
    serviceUnavailable: false
  })
  assert.equal(signedIn.showRetry, false)
  assert.equal(signedIn.message, "")
  assert.equal(resolveConnectionFailure({ message: "Invalid login credentials", status: 400 }), null)

  const signedOut = presentServiceOutage({
    session: false,
    user: false,
    profileError: "",
    serviceUnavailable: false
  })
  assert.equal(signedOut.loginReplacesForm, false)
  assert.equal(signedOut.protectedVisible, false)
  assert.equal(signedOut.openSessionBanner, false)
})

test("kiosk pending authorization requires a confirmed pending status and recovers when authorized", () => {
  const offline = resolveAttendanceDeviceGate({
    registerError: fetchError,
    registerStatus: 522
  })
  assert.equal(offline.view, "unavailable")
  assert.equal(offline.showPendingAuthorization, false)
  assert.equal(offline.title, SERVICE_UNAVAILABLE_MESSAGE)
  assert.match(offline.message, /reintentar/i)

  const confirmedPending = resolveAttendanceDeviceGate({
    registeredDevice: { status: "pending" },
    securityStatus: { device_status: "pending", can_mark: false }
  })
  assert.equal(confirmedPending.showPendingAuthorization, true)
  assert.equal(confirmedPending.statusLabel, DEVICE_PENDING_AUTHORIZATION_LABEL)

  const statusLost = resolveAttendanceDeviceGate({
    registeredDevice: { status: "authorized" },
    statusError: gatewayError,
    statusHttpStatus: 522
  })
  assert.equal(statusLost.view, "unavailable")
  assert.equal(statusLost.showPendingAuthorization, false)

  const marking = resolveAttendanceDeviceGate({
    registeredDevice: { status: "authorized", device_name: "Tablet" },
    securityStatus: { device_status: "authorized", can_mark: true }
  })
  assert.equal(marking.view, "ready")
  assert.equal(marking.canMark, true)
  assert.equal(marking.showPendingAuthorization, false)
})

test("parallel profile loads share one execution and a failure does not block the next retry", async () => {
  const coalescer = createProfileLoadCoalescer()
  let runs = 0
  const loader = async () => {
    runs += 1
    await new Promise((resolve) => setTimeout(resolve, 15))
    if (runs === 1) throw fetchError
    return { role: "gerente", permissions: ROLE_PERMISSIONS.gerente }
  }

  const firstWave = await Promise.allSettled([
    coalescer.coalesce("same-session", loader),
    coalescer.coalesce("same-session", loader)
  ])
  assert.equal(runs, 1)
  assert.equal(firstWave[0].status, "rejected")
  assert.equal(firstWave[1].status, "rejected")

  const recovered = await coalescer.coalesce("same-session", loader)
  assert.equal(runs, 2)
  assert.equal(recovered.role, "gerente")
  assert.ok(recovered.permissions.includes("dashboard"))
})

test("outage screens keep a retry control wired to the shared presentation", () => {
  const login = readFileSync(new URL("../pages/Login.jsx", import.meta.url), "utf8")
  const protectedRoute = readFileSync(new URL("../routes/ProtectedRoute.jsx", import.meta.url), "utf8")
  const layout = readFileSync(new URL("../layouts/MainLayout.jsx", import.meta.url), "utf8")
  const terminal = readFileSync(new URL("../components/AttendanceTerminal.jsx", import.meta.url), "utf8")
  const auth = readFileSync(new URL("../context/AuthContext.jsx", import.meta.url), "utf8")

  for (const source of [login, protectedRoute, layout]) {
    assert.match(source, /presentServiceOutage/)
    assert.match(source, /Reintentar/)
  }
  assert.match(login, /outage\.loginReplacesForm/)
  assert.match(protectedRoute, /outage\.protectedVisible/)
  assert.match(layout, /outage\.openSessionBanner/)
  assert.match(terminal, /resolveAttendanceDeviceGate/)
  assert.match(terminal, /presentation\.title/)
  assert.match(terminal, /Reintentar/)
  assert.doesNotMatch(terminal, /\|\| "pending"/)
  assert.match(auth, /resolveConnectionFailure/)
  assert.match(auth, /retryConnection/)
  assert.match(auth, /loadProfileForSession\(data\.session, \{ force: true \}\)/)
  assert.match(auth, /setServiceUnavailable\(false\)/)
})
