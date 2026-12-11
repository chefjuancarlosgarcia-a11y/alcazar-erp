/**
 * Componente oficial de registro de asistencia.
 * Rutas: /hr?section=asistencia (terminal) y /kiosk (modo kiosco).
 */
import { useEffect, useMemo, useRef, useState } from "react"
import { BRANDING } from "../branding"
import {
  getAttendanceMarkingState,
  getAttendanceMarks,
  getAttendanceSecurityStatus,
  getAttendanceTerminalProfiles,
  getMarkRegistrationMessage,
  getOrRegisterAttendanceDevice,
  getSchedulePreviewMessage,
  registerAttendanceMark,
  uploadAttendanceEvidence,
  validateEmployeeScheduleForMarking
} from "../services/attendanceService"
import { resolveAttendanceDeviceGate } from "../services/attendanceDeviceGate"
import { SERVICE_UNAVAILABLE_MESSAGE } from "../services/serviceAvailability"
import {
  buildAttendanceDevicePayload,
  formatAttendanceDeviceLabel,
  getOrCreateAttendanceDeviceId,
  inferAttendanceDeviceType,
  resolveAttendanceDeviceName,
  shortenAttendanceDeviceId
} from "../utils/attendanceDevice"
import "./AttendanceTerminal.css"

const MARK_LABELS = {
  entrada: "Entrada",
  salida_comida: "Salida a comida",
  regreso_comida: "Regreso de comida",
  salida_final: "Salida final"
}

const MIN_PHOTO_BYTES = 4096
const MARKING_STATE_REFRESH_MS = 60000
const ATTENDANCE_TERMINAL_DEBUG = import.meta.env.DEV
  || (typeof window !== "undefined" && window.localStorage?.getItem("ATTENDANCE_TERMINAL_DEBUG") === "1")

function AttendanceTerminal({ kiosk = false }) {
  const videoRef = useRef(null)
  const canvasRef = useRef(null)
  const streamRef = useRef(null)
  const previewUrlRef = useRef("")
  const [profiles, setProfiles] = useState([])
  const [marks, setMarks] = useState([])
  const [selected, setSelected] = useState(null)
  const [pin, setPin] = useState("")
  const [message, setMessage] = useState("")
  const [error, setError] = useState("")
  const [scheduleWarning, setScheduleWarning] = useState("")
  const [loading, setLoading] = useState(true)
  const [saving, setSaving] = useState(false)
  const [cameraReady, setCameraReady] = useState(false)
  const [cameraError, setCameraError] = useState("")
  const [observation, setObservation] = useState("")
  const [deviceId] = useState(() => getOrCreateAttendanceDeviceId())
  const [registeredDevice, setRegisteredDevice] = useState(null)
  const [securityStatus, setSecurityStatus] = useState(null)
  const [securityLoading, setSecurityLoading] = useState(true)
  const [devicePresentation, setDevicePresentation] = useState(null)
  const [pendingMarkType, setPendingMarkType] = useState("")
  const [photoPhase, setPhotoPhase] = useState("live")
  const [capturedBlob, setCapturedBlob] = useState(null)
  const [previewUrl, setPreviewUrl] = useState("")
  const [scheduleValidation, setScheduleValidation] = useState(null)
  const [markingStatesByType, setMarkingStatesByType] = useState({})
  const [markingStatesLoading, setMarkingStatesLoading] = useState(false)

  const userAgent = typeof navigator !== "undefined" ? navigator.userAgent : ""
  const suggestedDeviceName = resolveAttendanceDeviceName(userAgent)
  const canMark = securityStatus?.can_mark === true

  useEffect(() => {
    initializeSecurity()
    return () => stopCamera()
  }, [])

  useEffect(() => {
    if (canMark) refresh()
  }, [canMark])

  useEffect(() => {
    if (selected && canMark) startCamera()
    else resetPhotoCapture()
    return () => stopCamera()
  }, [selected, canMark])

  useEffect(() => () => {
    if (previewUrlRef.current) URL.revokeObjectURL(previewUrlRef.current)
  }, [])

  const selectedMarks = useMemo(() => (
    marks.filter((mark) => String(mark.employee_id) === String(selected?.id))
  ), [marks, selected])

  const markingEntrada = markingStatesByType.entrada
  const markingSalidaComida = markingStatesByType.salida_comida
  const markingRegresoComida = markingStatesByType.regreso_comida
  const markingSalidaFinal = markingStatesByType.salida_final
  const shiftDisplayState = markingSalidaComida || markingEntrada || {}

  const hasOpenEntry = shiftDisplayState?.has_open_entry === true
  const hasOpenMeal = shiftDisplayState?.has_open_meal === true

  const canMarkEntrada = markingEntrada?.allowed_for_entrada !== false
    && markingEntrada?.allowed !== false
    && !markingEntrada?.error
  const canMarkSalidaComida = markingSalidaComida?.allowed === true
  const canMarkRegresoComida = markingRegresoComida?.allowed === true
  const canMarkSalidaFinal = markingSalidaFinal?.allowed === true

  const allowedActions = useMemo(() => ({
    entrada: {
      allowed: canMarkEntrada && !markingStatesLoading,
      disabledReasons: [
        saving ? "saving" : null,
        markingStatesLoading ? "markingStatesLoading" : null,
        !canMarkEntrada ? "backend:allowed_for_entrada=false" : null
      ].filter(Boolean)
    },
    salida_comida: {
      allowed: canMarkSalidaComida && !markingStatesLoading,
      disabledReasons: [
        saving ? "saving" : null,
        markingStatesLoading ? "markingStatesLoading" : null,
        !canMarkSalidaComida ? "backend:allowed!=true" : null
      ].filter(Boolean)
    },
    regreso_comida: {
      allowed: canMarkRegresoComida && !markingStatesLoading,
      disabledReasons: [
        saving ? "saving" : null,
        markingStatesLoading ? "markingStatesLoading" : null,
        !canMarkRegresoComida ? "backend:allowed!=true" : null
      ].filter(Boolean)
    },
    salida_final: {
      allowed: canMarkSalidaFinal && !markingStatesLoading,
      disabledReasons: [
        saving ? "saving" : null,
        markingStatesLoading ? "markingStatesLoading" : null,
        !canMarkSalidaFinal ? "backend:allowed!=true" : null
      ].filter(Boolean)
    }
  }), [
    canMarkEntrada,
    canMarkRegresoComida,
    canMarkSalidaComida,
    canMarkSalidaFinal,
    markingStatesLoading,
    saving
  ])

  const currentOpenShift = useMemo(() => {
    if (!hasOpenEntry) return null
    return {
      open_entry_marked_at: markingEntrada?.open_entry_marked_at || null,
      open_entry_labor_date: markingEntrada?.open_entry_labor_date || markingEntrada?.labor_date || null,
      overnight_shift: shiftDisplayState?.overnight_shift === true,
      has_open_meal: hasOpenMeal,
      today_authorized_overtime: markingEntrada?.today_authorized_overtime === true,
      reason_code: markingEntrada?.reason_code || null,
      reason: markingEntrada?.reason || null
    }
  }, [hasOpenEntry, hasOpenMeal, markingEntrada, shiftDisplayState?.overnight_shift])

  const nextExpectedMark = useMemo(() => {
    if (!hasOpenEntry) return "entrada"
    if (hasOpenMeal) return "regreso_comida"
    return "salida_comida o salida_final"
  }, [hasOpenEntry, hasOpenMeal])

  async function loadMarkingStates(employeeId) {
    if (!employeeId) return null
    setMarkingStatesLoading(true)
    const markTypes = ["entrada", "salida_comida", "regreso_comida", "salida_final"]
    const results = await Promise.all(
      markTypes.map(async (markType) => {
        const { data, error } = await getAttendanceMarkingState(employeeId, markType)
        return [markType, error ? { error: error.message, allowed: false } : (data || {})]
      })
    )
    const byType = Object.fromEntries(results)
    setMarkingStatesByType(byType)
    setScheduleValidation(byType.entrada || null)
    setMarkingStatesLoading(false)
    return byType
  }

  useEffect(() => {
    if (!ATTENDANCE_TERMINAL_DEBUG || !selected?.id) return

    console.log({
      backendState: markingStatesByType,
      hasOpenEntry,
      hasOpenMeal,
      allowedActions,
      currentOpenShift,
      nextExpectedMark
    })

    console.groupCollapsed(`[ATTENDANCE_TERMINAL_DEBUG] ${selected.fullName}`)
    console.log("selectedEmployee", {
      id: selected.id,
      fullName: selected.fullName,
      areaName: selected.areaName
    })
    console.log("markingStateByType", markingStatesByType)
    console.log("allowedActions", allowedActions)
    console.log("selectedMarks", selectedMarks.map((mark) => ({
      id: mark.id,
      mark_type: mark.mark_type,
      marked_at: mark.marked_at,
      related_mark_id: mark.related_mark_id,
      labor_date: mark.labor_date
    })))
    console.groupEnd()
  }, [
    selected,
    markingStatesByType,
    allowedActions,
    currentOpenShift,
    nextExpectedMark,
    hasOpenEntry,
    hasOpenMeal,
    selectedMarks
  ])

  async function refreshMarkingState(employeeId = selected?.id) {
    if (!employeeId || !canMark) return null
    return loadMarkingStates(employeeId)
  }

  useEffect(() => {
    if (!selected?.id || !canMark) return undefined
    const timer = window.setInterval(async () => {
      const marksResult = await getAttendanceMarks(false)
      if (!marksResult.error) setMarks(marksResult.data || [])
      await refreshMarkingState(selected.id)
    }, MARKING_STATE_REFRESH_MS)
    return () => window.clearInterval(timer)
  }, [selected?.id, canMark])

  async function initializeSecurity() {
    setSecurityLoading(true)
    setError("")
    const devicePayload = buildAttendanceDevicePayload("")
    try {
      const registerResult = await getOrRegisterAttendanceDevice({
        deviceId,
        deviceName: suggestedDeviceName,
        userAgent: devicePayload.userAgent,
        deviceType: inferAttendanceDeviceType(devicePayload.userAgent)
      })
      if (registerResult.error) {
        setRegisteredDevice(null)
        setSecurityStatus(null)
        setDevicePresentation(resolveAttendanceDeviceGate({
          registerError: registerResult.error,
          registerStatus: registerResult.status
        }))
        return
      }
      setRegisteredDevice(registerResult.data)

      const statusResult = await getAttendanceSecurityStatus({
        deviceId,
        userAgent: devicePayload.userAgent
      })
      if (statusResult.error) {
        setSecurityStatus(null)
        setDevicePresentation(resolveAttendanceDeviceGate({
          registeredDevice: registerResult.data,
          statusError: statusResult.error,
          statusHttpStatus: statusResult.status
        }))
        return
      }
      setSecurityStatus(statusResult.data || null)
      setDevicePresentation(resolveAttendanceDeviceGate({
        registeredDevice: registerResult.data,
        securityStatus: statusResult.data || null
      }))
    } catch (caught) {
      setRegisteredDevice(null)
      setSecurityStatus(null)
      setDevicePresentation(resolveAttendanceDeviceGate({
        registerError: caught instanceof Error ? caught : { message: "Failed to fetch" }
      }))
    } finally {
      setSecurityLoading(false)
      setLoading(false)
    }
  }

  async function refresh() {
    if (!canMark) return
    setLoading(true)
    const [profilesResult, marksResult] = await Promise.all([
      getAttendanceTerminalProfiles(),
      getAttendanceMarks(false)
    ])
    if (profilesResult.error || marksResult.error) {
      setError(profilesResult.error?.message || marksResult.error?.message || "No se pudo cargar la terminal.")
    } else {
      setProfiles((profilesResult.data || []).map(normalizeProfile))
      setMarks(marksResult.data || [])
      setError("")
    }
    setLoading(false)
  }

  async function startCamera() {
    setCameraError("")
    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        video: {
          facingMode: "user",
          width: { ideal: 1280 },
          height: { ideal: 720 }
        },
        audio: false
      })
      streamRef.current = stream
      if (videoRef.current) {
        videoRef.current.srcObject = stream
        await videoRef.current.play()
      }
      setCameraReady(true)
    } catch {
      setCameraReady(false)
      setCameraError("No se pudo acceder a la cámara. Revisa permisos del navegador.")
    }
  }

  function stopCamera() {
    streamRef.current?.getTracks().forEach((track) => track.stop())
    streamRef.current = null
    setCameraReady(false)
  }

  function resetPhotoCapture() {
    if (previewUrlRef.current) {
      URL.revokeObjectURL(previewUrlRef.current)
      previewUrlRef.current = ""
    }
    setPreviewUrl("")
    setCapturedBlob(null)
    setPhotoPhase("live")
    setPendingMarkType("")
  }

  function clearPreview() {
    if (previewUrlRef.current) {
      URL.revokeObjectURL(previewUrlRef.current)
      previewUrlRef.current = ""
    }
    setPreviewUrl("")
    setCapturedBlob(null)
    setPhotoPhase("live")
    if (selected && canMark && !streamRef.current) startCamera()
  }

  function selectMarkType(markType) {
    setPendingMarkType(markType)
    setError("")
    if (photoPhase === "preview") clearPreview()
  }

  async function handleSelectEmployee(profile) {
    setSelected(profile)
    setError("")
    setMessage("")
    setScheduleWarning("")
    setScheduleValidation(null)
    setMarkingStatesByType({})
    setPendingMarkType("")
    resetPhotoCapture()
    const marksResult = await getAttendanceMarks(false)
    if (!marksResult.error) setMarks(marksResult.data || [])
    const byType = await loadMarkingStates(profile.id)
    const validation = byType?.entrada || null
    if (validation?.reason_code === "open_entry") {
      setScheduleWarning(validation?.reason || "Turno abierto pendiente de cierre.")
      setError("")
    } else {
      const preview = getSchedulePreviewMessage(validation)
      if (preview) setScheduleWarning(preview)
    }
  }

  async function ensureScheduleAllowed(markType = pendingMarkType) {
    if (!selected?.id) return false
    const validation = await validateEmployeeScheduleForMarking(selected.id, markType || null)
    await loadMarkingStates(selected.id)
    if (markType === "entrada" && validation?.reason_code === "open_entry") {
      setScheduleWarning(validation?.reason || "Turno abierto pendiente de cierre.")
      setError("Registra salida final del turno abierto antes de marcar una nueva entrada.")
      return false
    }
    setError("")
    const preview = getSchedulePreviewMessage(validation)
    setScheduleWarning(preview)
    return true
  }

  async function takePhoto() {
    if (!canMark) {
      setError(securityStatus?.message || "Este dispositivo no esta autorizado para marcaje.")
      return
    }
    if (!await ensureScheduleAllowed(pendingMarkType)) return
    if (!pendingMarkType) {
      setError("Selecciona primero el tipo de marcaje.")
      return
    }
    if (!/^\d{4}$/.test(pin)) {
      setError("Ingresa tu PIN de 4 dígitos.")
      return
    }
    if (!cameraReady) {
      setError("La cámara debe estar activa para tomar la foto.")
      return
    }
    setError("")
    try {
      const blob = await capturePhotoBlob(videoRef.current, canvasRef.current)
      if (!blob || blob.size < MIN_PHOTO_BYTES) {
        throw new Error("La imagen capturada no es válida. Intenta tomar la foto nuevamente.")
      }
      stopCamera()
      if (previewUrlRef.current) URL.revokeObjectURL(previewUrlRef.current)
      const nextUrl = URL.createObjectURL(blob)
      previewUrlRef.current = nextUrl
      setCapturedBlob(blob)
      setPreviewUrl(nextUrl)
      setPhotoPhase("preview")
    } catch (caught) {
      setError(caught?.message || "No se pudo capturar la foto.")
    }
  }

  async function confirmPhotoAndMark() {
    if (!canMark) {
      setError(securityStatus?.message || "Este dispositivo no esta autorizado para marcaje.")
      return
    }
    if (!await ensureScheduleAllowed(pendingMarkType)) return
    if (!selected || !pendingMarkType || !capturedBlob) {
      setError("Debes tomar y confirmar una foto antes de marcar.")
      return
    }
    if (!/^\d{4}$/.test(pin)) {
      setError("Ingresa tu PIN de 4 dígitos.")
      return
    }
    if (capturedBlob.size < MIN_PHOTO_BYTES) {
      setError("La imagen capturada no es válida. Intenta tomar la foto nuevamente.")
      clearPreview()
      return
    }

    setSaving(true)
    setError("")
    setMessage("")
    try {
      const upload = await uploadAttendanceEvidence(capturedBlob, selected.id)
      if (upload.error) throw upload.error
      const devicePayload = buildAttendanceDevicePayload(observation)
      const result = await registerAttendanceMark({
        employeeId: selected.id,
        pin,
        markType: pendingMarkType,
        photoPath: upload.data.path,
        deviceId,
        deviceName: registeredDevice?.device_name || devicePayload.deviceName,
        observation: devicePayload.observation
      })
      if (result.error) throw result.error
      const mark = result.data
      setMessage(getMarkRegistrationMessage(mark, MARK_LABELS[pendingMarkType]))
      setPin("")
      setObservation("")
      resetPhotoCapture()
      await refresh()
      window.setTimeout(() => {
        setSelected(null)
        setMessage("")
      }, 1800)
    } catch (caught) {
      setError(caught?.message || "No se pudo registrar el marcaje.")
    } finally {
      setSaving(false)
    }
  }

  function handleChangeEmployee() {
    resetPhotoCapture()
    stopCamera()
    setSelected(null)
    setPin("")
    setObservation("")
    setError("")
    setMessage("")
    setScheduleWarning("")
    setScheduleValidation(null)
    setMarkingStatesByType({})
  }

  function renderSecurityGate() {
    const presentation = devicePresentation || {
      view: "unavailable",
      showPendingAuthorization: false,
      title: SERVICE_UNAVAILABLE_MESSAGE,
      message: "No hay conexión con el servicio. Puedes reintentar cuando vuelva.",
      statusLabel: null
    }
    const showDeviceMeta = presentation.view === "pending" || presentation.view === "blocked"

    return (
      <section className="attendance-panel attendance-security-gate">
        <div className="attendance-security-icon" aria-hidden="true">{presentation.view === "blocked" ? "🔒" : presentation.view === "pending" ? "🔒" : "⚠"}</div>
        <h2>{presentation.title}</h2>
        <p>{presentation.message}</p>
        {showDeviceMeta && (
          <div className="attendance-security-meta">
            <div><span>ID del dispositivo</span><strong>{shortenAttendanceDeviceId(deviceId)}</strong></div>
            <div><span>Nombre sugerido</span><strong>{registeredDevice?.device_name || suggestedDeviceName}</strong></div>
            <div><span>Tipo detectado</span><strong>{formatAttendanceDeviceLabel(registeredDevice?.user_agent || userAgent)}</strong></div>
            {presentation.showPendingAuthorization || presentation.view === "blocked" ? (
              <div><span>Estado</span><strong>{presentation.statusLabel}</strong></div>
            ) : null}
          </div>
        )}
        <button type="button" className="attendance-security-retry" onClick={initializeSecurity} disabled={securityLoading}>
          {securityLoading ? "Verificando..." : "Reintentar"}
        </button>
      </section>
    )
  }

  return (
    <main className={`attendance-terminal ${kiosk ? "kiosk" : ""}`}>
      <section className="attendance-shell">
        <header className="attendance-brand">
          <div className="attendance-logo">{BRANDING.logo}</div>
          <div>
            <h1>{BRANDING.appName}</h1>
            <p>Terminal de marcaje</p>
          </div>
        </header>

        {message && <div className="attendance-success">{message}</div>}
        {scheduleWarning && !error && <div className="attendance-warning">{scheduleWarning}</div>}
        {error && <div className="attendance-error">{error}</div>}

        {securityLoading ? (
          <section className="attendance-panel"><p className="attendance-empty">Verificando dispositivo autorizado...</p></section>
        ) : devicePresentation?.view !== "ready" ? (
          renderSecurityGate()
        ) : !selected ? (
          <section className="attendance-panel">
            <div className="attendance-panel-head">
              <h2>Selecciona tu perfil</h2>
              <span>Dispositivo {shortenAttendanceDeviceId(deviceId)} · Autorizado</span>
            </div>
            {loading ? <p className="attendance-empty">Cargando colaboradores...</p> : (
              <div className="attendance-employee-grid">
                {profiles.map((profile) => (
                  <button type="button" key={profile.id} className="attendance-employee" onClick={() => handleSelectEmployee(profile)}>
                    {profile.avatarUrl ? <img src={profile.avatarUrl} alt="" /> : <span>{initials(profile.fullName)}</span>}
                    <strong>{profile.fullName}</strong>
                    <small>{profile.areaName || "Sin área"}</small>
                    {!profile.pinConfigured && <em>Sin PIN</em>}
                  </button>
                ))}
                {!profiles.length && <p className="attendance-empty">No hay colaboradores activos disponibles.</p>}
              </div>
            )}
          </section>
        ) : (
          <section className="attendance-mark-panel">
            <div className="attendance-profile">
              <button type="button" onClick={handleChangeEmployee}>Cambiar colaborador</button>
              {selected.avatarUrl ? <img src={selected.avatarUrl} alt="" /> : <span>{initials(selected.fullName)}</span>}
              <div>
                <h2>{selected.fullName}</h2>
                <p>
                  {selected.areaName || "Sin area"} ·{" "}
                  {markingStatesLoading
                    ? "Consultando estado..."
                    : hasOpenEntry
                      ? hasOpenMeal
                        ? "En comida"
                        : shiftDisplayState?.overnight_shift
                          ? "Entrada activa (turno anterior)"
                          : "Entrada activa"
                      : "Fuera de turno"}
                </p>
              </div>
            </div>

            <label className="attendance-pin">
              PIN
              <input value={pin} onChange={(event) => setPin(event.target.value.replace(/\D/g, "").slice(0, 4))} type="password" inputMode="numeric" maxLength={4} placeholder="••••" autoFocus />
            </label>

            <div className="attendance-actions attendance-actions-select">
              <button type="button" className={`entry ${pendingMarkType === "entrada" ? "selected" : ""}`} disabled={saving || markingStatesLoading || !canMarkEntrada} onClick={() => selectMarkType("entrada")}>Entrada</button>
              <button type="button" className={`meal ${pendingMarkType === "salida_comida" ? "selected" : ""}`} disabled={saving || markingStatesLoading || !canMarkSalidaComida} onClick={() => selectMarkType("salida_comida")}>Salida a comida</button>
              <button type="button" className={`meal ${pendingMarkType === "regreso_comida" ? "selected" : ""}`} disabled={saving || markingStatesLoading || !canMarkRegresoComida} onClick={() => selectMarkType("regreso_comida")}>Regreso de comida</button>
              <button type="button" className={`exit ${pendingMarkType === "salida_final" ? "selected" : ""}`} disabled={saving || markingStatesLoading || !canMarkSalidaFinal} onClick={() => selectMarkType("salida_final")}>Salida final</button>
            </div>

            {(shiftDisplayState?.allowed || shiftDisplayState?.allowed_for_completion || shiftDisplayState?.classification) && shiftDisplayState?.schedule_status && (
              <p className="attendance-pending-mark">
                Horario{shiftDisplayState?.labor_date ? ` (${shiftDisplayState.labor_date})` : ""}:{" "}
                <strong>{shiftDisplayState.schedule_status === "draft" ? "Borrador" : "Publicado"}</strong>
                {shiftDisplayState?.overnight_shift && hasOpenEntry
                  ? " · turno abierto de día anterior"
                  : shiftDisplayState?.overnight_shift
                    ? " · turno cruza medianoche"
                    : ""}
              </p>
            )}

            {hasOpenEntry && (
              <p className={`attendance-pending-mark${shiftDisplayState?.overnight_shift ? " attendance-open-shift-warning" : ""}`}>
                {markingEntrada?.reason_code === "open_entry"
                  ? markingEntrada?.reason
                  : markingSalidaComida?.reason || "Turno abierto pendiente de cierre. Puedes registrar comida o salida final."}
                {" "}Si no puedes cerrarlo, solicita a RRHH cerrar este turno (Marcaciones extraordinarias → Turnos abiertos).
              </p>
            )}

            {markingEntrada?.today_authorized_overtime && !hasOpenEntry && (
              <p className="attendance-pending-mark">
                Tiempo extraordinario autorizado para hoy. Puedes marcar entrada.
              </p>
            )}

            {pendingMarkType && (
              <p className="attendance-pending-mark">
                Marcaje seleccionado: <strong>{MARK_LABELS[pendingMarkType]}</strong>
              </p>
            )}

            <div className={`attendance-camera ${photoPhase === "preview" ? "preview-mode" : ""}`}>
              {photoPhase === "live" ? (
                <>
                  <video ref={videoRef} autoPlay playsInline muted />
                  <div className="attendance-camera-guide" aria-hidden="true">
                    <div className="attendance-camera-frame" />
                    <p>Centra tu rostro aquí</p>
                  </div>
                  <p className="attendance-camera-instructions">
                    Coloca tu rostro dentro del recuadro y evita tapar la cámara.
                  </p>
                </>
              ) : (
                <img src={previewUrl} alt="Vista previa del marcaje" className="attendance-photo-preview" />
              )}
              <canvas ref={canvasRef} />
              {cameraError && <div className="attendance-camera-alert">{cameraError}</div>}
              {saving && <div className="attendance-saving">Guardando marcaje...</div>}
            </div>

            <div className="attendance-photo-actions">
              {photoPhase === "live" ? (
                <button type="button" className="attendance-capture-btn" disabled={saving || !cameraReady || !pendingMarkType} onClick={takePhoto}>
                  Tomar foto
                </button>
              ) : (
                <>
                  <button type="button" className="attendance-confirm-btn" disabled={saving || !capturedBlob} onClick={confirmPhotoAndMark}>
                    {pendingMarkType ? `Usar foto y marcar ${MARK_LABELS[pendingMarkType]}` : "Usar foto y marcar"}
                  </button>
                  <button type="button" className="attendance-retake-btn" disabled={saving} onClick={clearPreview}>
                    Tomar nuevamente
                  </button>
                </>
              )}
            </div>

            <label className="attendance-pin">
              Observacion opcional
              <input value={observation} onChange={(event) => setObservation(event.target.value)} type="text" maxLength={160} placeholder="Ej. olvide marcar comida" />
            </label>
          </section>
        )}
      </section>
    </main>
  )
}

function normalizeProfile(profile) {
  return {
    id: profile.id,
    employeeCode: profile.employee_code || "",
    fullName: profile.full_name || "Colaborador",
    avatarUrl: profile.avatar_url || "",
    areaName: profile.area_name || "",
    pinConfigured: profile.pin_configured === true
  }
}

function capturePhotoBlob(video, canvas) {
  return new Promise((resolve, reject) => {
    if (!video || !canvas) {
      reject(new Error("Cámara no disponible."))
      return
    }
    const width = video.videoWidth || 960
    const height = video.videoHeight || 720
    if (!width || !height) {
      reject(new Error("La cámara aún no está lista. Espera un momento e intenta de nuevo."))
      return
    }
    canvas.width = width
    canvas.height = height
    const context = canvas.getContext("2d")
    context.drawImage(video, 0, 0, width, height)
    canvas.toBlob((blob) => {
      if (blob) resolve(blob)
      else reject(new Error("No se pudo capturar la foto."))
    }, "image/jpeg", 0.9)
  })
}

function initials(name) {
  return String(name || "C").split(/\s+/).slice(0, 2).map((part) => part.charAt(0).toUpperCase()).join("")
}

export default AttendanceTerminal
