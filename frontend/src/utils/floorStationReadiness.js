export function countActiveStationDevices(stations, devices, stationType) {
  const activeStationIds = new Set(
    (stations || [])
      .filter((station) => station?.status === "active" && station?.station_type === stationType)
      .map((station) => station.id)
  )
  return (devices || []).filter((device) => (
    device?.status === "active" && activeStationIds.has(device.station_id)
  )).length
}

export function floorStationReadinessGaps(readiness) {
  const gaps = []
  if (!readiness?.stationsEnabled) gaps.push("Estaciones operativas están apagadas.")
  if (!readiness?.stationPosEnabled) gaps.push("El POS de estación está apagado.")
  if (!readiness?.activePosDevices) gaps.push("No hay un dispositivo POS activo.")
  if (!readiness?.activeCashDevices) gaps.push("No hay un dispositivo de caja activo.")
  return gaps
}

export function floorStationEnableConfirmMessage(readiness) {
  const gaps = floorStationReadinessGaps(readiness)
  const lines = [
    "Al encender, mesero, servicio y caja dejan de vender y cobrar desde su usuario.",
    "Solo podrán hacerlo en una estación enrolada, con PIN y asignación.",
    "Administración y supervisor conservan Punto de Venta y Caja.",
    "",
    `Estaciones operativas: ${readiness?.stationsEnabled ? "encendidas" : "apagadas"}`,
    `POS de estación: ${readiness?.stationPosEnabled ? "encendido" : "apagado"}`,
    `Dispositivos POS activos: ${readiness?.activePosDevices || 0}`,
    `Dispositivos de caja activos: ${readiness?.activeCashDevices || 0}`
  ]
  if (gaps.length) {
    lines.push(
      "",
      "Todavía falta:",
      ...gaps,
      "",
      "Si enciendes ahora, el piso no podrá vender ni cobrar hasta completar eso."
    )
  }
  lines.push("", "¿Encender de todos modos?")
  return lines.join("\n")
}
