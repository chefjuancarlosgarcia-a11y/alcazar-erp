import { isTransientServiceFailure, SERVICE_UNAVAILABLE_MESSAGE } from "./serviceAvailability.js"

export const DEVICE_PENDING_AUTHORIZATION_LABEL = "Dispositivo pendiente de autorización"

function safeErrorMessage(error, fallback) {
  const message = String(error?.message || "").replace(/\s+/g, " ").trim()
  if (!message || message.startsWith("<") || message.length > 240) return fallback
  return message
}

function pendingPresentation(message) {
  return {
    view: "pending",
    showPendingAuthorization: true,
    canMark: false,
    statusLabel: DEVICE_PENDING_AUTHORIZATION_LABEL,
    title: "Este dispositivo aún no está autorizado para registrar asistencia.",
    message: message || "Solicita a Administración que autorice esta tablet o terminal desde Recursos Humanos → Dispositivos de marcaje."
  }
}

function blockedPresentation(message) {
  return {
    view: "blocked",
    showPendingAuthorization: false,
    canMark: false,
    statusLabel: "Bloqueado",
    title: "Este dispositivo está bloqueado para marcaje.",
    message: message || "Contacta a Administración si necesitas rehabilitar este equipo."
  }
}

function unavailablePresentation() {
  return {
    view: "unavailable",
    showPendingAuthorization: false,
    canMark: false,
    statusLabel: null,
    title: SERVICE_UNAVAILABLE_MESSAGE,
    message: "No hay conexión con el servicio. Puedes reintentar cuando vuelva."
  }
}

/**
 * Pending authorization is shown only when a successful Supabase response
 * confirms device status "pending". Connection failures stay on the retry screen.
 */
export function resolveAttendanceDeviceGate({
  registerError = null,
  registerStatus = null,
  registeredDevice = null,
  statusError = null,
  statusHttpStatus = null,
  securityStatus = null
} = {}) {
  let presentation
  if (registerError) {
    presentation = isTransientServiceFailure(registerError, registerStatus)
      ? unavailablePresentation()
      : {
          view: "error",
          showPendingAuthorization: false,
          canMark: false,
          statusLabel: null,
          title: "No se pudo verificar el dispositivo",
          message: safeErrorMessage(registerError, "No se pudo registrar el dispositivo de marcaje.")
        }
  } else if (statusError) {
    if (registeredDevice?.status === "pending") {
      presentation = pendingPresentation(securityStatus?.message)
    } else if (registeredDevice?.status === "blocked") {
      presentation = blockedPresentation(securityStatus?.message)
    } else if (isTransientServiceFailure(statusError, statusHttpStatus)) {
      presentation = unavailablePresentation()
    } else {
      presentation = {
        view: "error",
        showPendingAuthorization: false,
        canMark: false,
        statusLabel: null,
        title: "No se pudo verificar el dispositivo",
        message: safeErrorMessage(statusError, "No se pudo validar la seguridad del dispositivo.")
      }
    }
  } else {
    const confirmedStatus = securityStatus?.device_status || registeredDevice?.status || null
    if (securityStatus?.can_mark === true) {
      presentation = {
        view: "ready",
        showPendingAuthorization: false,
        canMark: true,
        statusLabel: null,
        title: "",
        message: ""
      }
    } else if (confirmedStatus === "blocked") {
      presentation = blockedPresentation(securityStatus?.message)
    } else if (confirmedStatus === "pending") {
      presentation = pendingPresentation(securityStatus?.message)
    } else {
      presentation = {
        view: "restricted",
        showPendingAuthorization: false,
        canMark: false,
        statusLabel: confirmedStatus || "No confirmado",
        title: "Este dispositivo no puede registrar asistencia.",
        message: securityStatus?.message || "No se pudo confirmar la autorización del dispositivo."
      }
    }
  }

  return presentation
}
