const SIZE_LABELS = {
  personal: "Personal",
  mediana: "Mediana",
  grande: "Grande"
}

export function formatPizzaHalfSizeLabel(size) {
  return SIZE_LABELS[size] || size || ""
}

export function isPizzaProduct(product) {
  return (product?.productType || product?.product_type) === "pizza"
}

export function pizzaAllowsHalfAndHalf(product) {
  return isPizzaProduct(product)
    && (product?.allowHalfAndHalf === true || product?.allow_half_and_half === true)
}

export function productRequiresHalfRecipe(product) {
  return product?.inventoryTrackingEnabled === true
    || product?.inventory_tracking_enabled === true
    || product?.recipeRequiredForSale === true
    || product?.recipe_required_for_sale === true
}

export function activeVariantForSize(product, size) {
  if (!product || !size) return null
  return (product.variants || []).find((variant) => {
    const active = variant.isActive === true || variant.is_active === true
    return active && variant.size === size && Number(variant.price || 0) > 0
  }) || null
}

export function variantCanBeHalf(product, variant) {
  if (!variant) return false
  if (!productRequiresHalfRecipe(product)) return true
  return Boolean(variant.recipeId || variant.recipe_id)
}

export function listHalfPizzaChoices(products, primary, size) {
  if (!primary || !size) return []
  const primaryId = String(primary.id || primary.productId || "")
  return (products || [])
    .filter((product) => {
      if (!isPizzaProduct(product)) return false
      if (String(product.id || product.productId || "") === primaryId) return false
      if (product.estado === "inactivo" || product.active === false) return false
      const variant = activeVariantForSize(product, size)
      return variantCanBeHalf(product, variant)
    })
    .sort((left, right) => String(left.nombre || left.name || "").localeCompare(
      String(right.nombre || right.name || ""),
      "es"
    ))
}

export function computePizzaHalfUnitPrice(primaryVariant, secondaryVariant, extras = 0) {
  const base = Math.max(
    Number(primaryVariant?.price || 0),
    Number(secondaryVariant?.price || 0)
  )
  const extraTotal = Number(extras || 0)
  return base + (Number.isFinite(extraTotal) ? extraTotal : 0)
}

export function formatPizzaHalfName(primaryName, secondaryName, sizeLabel) {
  const left = String(primaryName || "Pizza").trim()
  const right = String(secondaryName || "Pizza").trim()
  const size = String(sizeLabel || "").trim()
  return size ? `${left} / ${right} - ${size}` : `${left} / ${right}`
}
