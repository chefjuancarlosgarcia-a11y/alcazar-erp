export const SERVICE_UNAVAILABLE_MESSAGE = "Servicio temporalmente no disponible"

const TRANSIENT_HTTP_STATUS = new Set([502, 503, 504, 520, 521, 522, 523, 524, 530])

function normalizeStatus(error, httpStatus) {
  const raw = httpStatus ?? error?.status ?? error?.statusCode ?? error?.httpStatus ?? 0
  const status = Number(raw)
  return Number.isFinite(status) ? status : 0
}

function normalizeMessage(error) {
  if (!error) return ""
  if (typeof error === "string") return error
  return [error.message, error.details, error.hint, error.error_description]
    .filter(Boolean)
    .map(String)
    .join(" ")
    .trim()
}

/** Connection, gateway, or timeout failure. Postgres/RLS errors are not transient. */
export function isTransientServiceFailure(error, httpStatus = null) {
  if (!error && !httpStatus) return false
  const status = normalizeStatus(error, httpStatus)
  if (TRANSIENT_HTTP_STATUS.has(status)) return true
  if (error?.name === "AuthRetryableFetchError") return true
  const message = normalizeMessage(error).toLowerCase()
  if (!message) return false
  return (
    message.includes("failed to fetch")
    || message.includes("networkerror")
    || message.includes("network request failed")
    || message.includes("load failed")
    || message.includes("timeout")
    || message.includes("timed out")
    || message.includes("gateway")
    || message.includes("error code 522")
    || message.includes("error code: 522")
    || message.includes(" 522")
    || message.includes("econnreset")
    || message.includes("aborterror")
    || message.includes("service unavailable")
  )
}

export function resolveConnectionFailure(error, httpStatus = null) {
  if (!isTransientServiceFailure(error, httpStatus)) return null
  return {
    serviceUnavailable: true,
    profileError: SERVICE_UNAVAILABLE_MESSAGE,
    message: SERVICE_UNAVAILABLE_MESSAGE,
    interruptSession: false
  }
}

/** Shared by login, protected routes, and an already open session. */
export function presentServiceOutage({
  session = false,
  user = false,
  profileError = "",
  serviceUnavailable = false
} = {}) {
  return {
    message: serviceUnavailable ? SERVICE_UNAVAILABLE_MESSAGE : String(profileError || ""),
    showRetry: serviceUnavailable === true,
    loginReplacesForm: Boolean(session && !user && profileError),
    protectedVisible: Boolean(session && !user && profileError),
    openSessionBanner: Boolean(user && serviceUnavailable)
  }
}

export function createProfileLoadCoalescer() {
  const inflight = new Map()
  return {
    coalesce(key, loader) {
      if (!key) return Promise.resolve().then(loader)
      const existing = inflight.get(key)
      if (existing) return existing
      const promise = Promise.resolve().then(loader).finally(() => {
        if (inflight.get(key) === promise) inflight.delete(key)
      })
      inflight.set(key, promise)
      return promise
    }
  }
}
