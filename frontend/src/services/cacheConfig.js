/** TTL presets for in-memory query cache (milliseconds). */
export const CACHE_TTL = {
  /** Productos, proveedores, áreas */
  CATALOG: 5 * 60_000,
  /** Roles, unidades, branding */
  REFERENCE: 10 * 60_000,
  /** Catálogo auxiliar en reportes */
  REPORT_CATALOG: 2 * 60_000
}

/** Cache key prefixes and identifiers (`entity:variant`). */
export const CACHE_KEYS = {
  AREAS_PREFIX: "areas:",
  ROLES_PREFIX: "roles:",
  ROLES_ACTIVE: "roles:active",
  ROLES_ALL: "roles:all",
  ROLES_CATEGORIES: "roles:categories",
  SUPPLIERS_PREFIX: "suppliers:",
  SUPPLIERS_ACTIVE: "suppliers:active",
  INVENTORY_CATEGORIES_PREFIX: "inventory-categories:",
  INVENTORY_CATEGORIES_ALL: "inventory-categories:all",
  INVENTORY_CATEGORIES_ACTIVE: "inventory-categories:active",
  CONFIG_PREFIX: "config:",
  BRANDING: "config:branding",
  UNITS_INVENTORY: "units:inventory",
  UNITS_ITEM_PREFIX: "units:item:",
  POS_PRODUCTS_PREFIX: "pos-products:",
  POS_PRODUCTS_ALL: "pos-products:all",
  POS_PRODUCTS_ACTIVE: "pos-products:active",
  POS_PRODUCTS_PRODUCTION: "pos-products:production-ready",
  POS_PRODUCTS_REPORT: "pos-products:report",
  EXECUTIVE_DASHBOARD: "reports:executive-dashboard",
  COMMAND_CENTER_SNAPSHOT: "reports:command-center-snapshot",
  TASK_ASSIGNABLE_PROFILES: "tasks:assignable-profiles",
  CHECKLIST_PROFILES: "checklists:profiles"
}

export function unitsItemCacheKey(itemId) {
  return `${CACHE_KEYS.UNITS_ITEM_PREFIX}${itemId}`
}
