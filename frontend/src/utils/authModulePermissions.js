export const MODULES = {
  dashboard: "/dashboard",
  inventory: "/inventory",
  requisitions: "/requisitions",
  pos: "/pos",
  cash: "/cash",
  production: "/production",
  hr: "/hr",
  tasks: "/tasks",
  reports: "/reports",
  catering: "/catering",
  finance: "/finance",
  settings: "/settings",
  operations_center: "/operations-center",
  bakery: "/bakery"
}

const REQUISITIONS_MODULE = "requisitions"

function withRequisitions(permissions) {
  if (permissions.includes(REQUISITIONS_MODULE)) return permissions
  return [...permissions, REQUISITIONS_MODULE]
}

export const ROLE_PERMISSIONS = {
  admin: withRequisitions(["dashboard", "inventory", "pos", "cash", "production", "hr", "tasks", "reports", "catering", "finance", "settings", "operations_center", "bakery"]),
  ceo: ["dashboard", "inventory", "pos", "cash", "production", "hr", "tasks", "reports", "catering", "settings"],
  gerente_general: withRequisitions(["dashboard", "inventory", "pos", "cash", "production", "hr", "tasks", "reports", "catering", "finance", "settings", "operations_center", "bakery"]),
  gerente: withRequisitions(["dashboard", "inventory", "hr", "tasks", "bakery"]),
  gerente_operaciones: ["pos", "production", "hr", "catering"],
  encargado_almacen: withRequisitions(["inventory"]),
  rrhh: ["inventory", "hr", "tasks"],
  recursos_humanos: ["inventory", "hr", "tasks"],
  supervisor: withRequisitions(["dashboard", "pos", "cash", "production", "hr", "tasks", "inventory", "reports"]),
  ventas: ["tasks", "catering"],
  cajero: ["pos", "cash", "hr"],
  caja: ["pos", "cash", "hr"],
  mesero: ["pos", "hr"],
  cocinero: ["inventory", "production", "hr"],
  cocina: withRequisitions(["inventory", "production", "hr"]),
  encargado_area: withRequisitions(["inventory", "production", "hr", "tasks"]),
  barista: withRequisitions(["production", "hr"]),
  bartender: ["production", "hr"],
  pizzero: ["production", "hr"],
  pizzeria: ["production", "hr"],
  repostero: ["production", "hr"],
  panadero: ["production", "hr"],
  servicio: ["pos", "hr"],
  cafeteria: ["production", "hr"],
  limpieza: ["hr", "tasks"],
  operativo: ["hr"],
  mantenimiento: ["hr", "tasks"],
  repartidor: ["hr"],
  colaborador: ["hr"],
  contador: ["dashboard", "finance"],
  supervisor_panaderia: ["bakery", "hr"]
}

export function permissionsForRole(role) {
  return ROLE_PERMISSIONS[role] || ROLE_PERMISSIONS.colaborador
}

export function canAccessModule(role, module) {
  return permissionsForRole(role).includes(module)
}

/** Floor roles that lose human POS and cash when the admin switch is on. */
export const FLOOR_STATION_LOCKED_ROLES = ["mesero", "servicio", "caja", "cajero"]

export function isFloorStationLockedRole(role) {
  return FLOOR_STATION_LOCKED_ROLES.includes(role)
}

export function applyFloorStationGate(role, permissions, floorOperationsRequireStation) {
  const source = Array.isArray(permissions) ? permissions : []
  if (!floorOperationsRequireStation || !isFloorStationLockedRole(role)) return source
  return source.filter((module) => module !== "pos" && module !== "cash")
}

export function humanPosBlockedByFloorStation(user) {
  if (!user?.floorOperationsRequireStation) return false
  return isFloorStationLockedRole(user.role)
}

/** Roles explicitly granted the logical requisitions module in this change set. */
export const ROLES_WITH_REQUISITIONS_MODULE = [
  "admin",
  "gerente_general",
  "gerente",
  "supervisor",
  "encargado_area",
  "encargado_almacen",
  "cocina",
  "barista"
]

export function roleHasRequisitionsModule(role) {
  return ROLES_WITH_REQUISITIONS_MODULE.includes(role)
}
