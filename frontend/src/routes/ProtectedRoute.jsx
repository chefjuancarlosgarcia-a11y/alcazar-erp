import { Navigate } from "react-router-dom"
import { isOperationalStationDeviceSessionCandidate, useAuth } from "../context/AuthContext"
import { presentServiceOutage } from "../services/serviceAvailability"

function ProtectedRoute({ module, children }) {
  const {
    user,
    session,
    loading,
    profileError,
    serviceUnavailable,
    retryConnection,
    logout,
    canAccess,
    getDefaultPath,
    isStationDevice
  } = useAuth()

  const outage = presentServiceOutage({
    session: Boolean(session),
    user: Boolean(user),
    profileError,
    serviceUnavailable
  })

  if (loading) {
    return <div style={statusStyle}>Cargando sesión...</div>
  }

  if (
    session
    && (isStationDevice || isOperationalStationDeviceSessionCandidate(session.user))
  ) {
    return <Navigate to="/station/cash" replace />
  }

  if (outage.protectedVisible) {
    return (
      <div style={statusStyle}>
        <strong>{outage.message}</strong>
        {outage.showRetry ? (
          <button type="button" onClick={retryConnection} style={buttonStyle}>Reintentar</button>
        ) : null}
        <button type="button" onClick={logout} style={buttonStyle}>Cerrar sesión</button>
      </div>
    )
  }

  if (!user) {
    return <Navigate to="/login" replace />
  }

  if (module && !canAccess(module)) {
    return <Navigate to={getDefaultPath(user)} replace />
  }

  return children
}

const statusStyle = {
  minHeight: "55vh",
  display: "grid",
  placeContent: "center",
  gap: "16px",
  textAlign: "center",
  color: "#e6eef8"
}

const buttonStyle = {
  justifySelf: "center",
  minHeight: "48px",
  padding: "8px 16px",
  border: 0,
  borderRadius: "8px",
  background: "#0ea5a4",
  color: "#022c2c",
  fontWeight: 700,
  cursor: "pointer"
}

export default ProtectedRoute
