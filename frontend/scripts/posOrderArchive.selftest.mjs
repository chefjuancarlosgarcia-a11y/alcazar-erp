import assert from "node:assert/strict"
import {
  actorLabel,
  eventPhrase,
  isActiveOrderStatus,
  itemDetailLines,
  orderPlaceLabel,
  orderStatusLabel
} from "../src/utils/posOrderArchive.js"

assert.equal(orderStatusLabel("sent_to_cashier"), "Pago en proceso")
assert.equal(orderStatusLabel("paid"), "Pagada")
assert.equal(isActiveOrderStatus("open"), true)
assert.equal(isActiveOrderStatus("paid"), false)
assert.equal(orderPlaceLabel({ sales_channel: "dine_in", table_name: "Mesa 4" }), "Mesa 4")
assert.equal(orderPlaceLabel({ sales_channel: "delivery", table_name: "" }), "Delivery")
assert.equal(actorLabel(""), "Sin actor registrado")
assert.equal(actorLabel(" Ana "), "Ana")
assert.equal(eventPhrase({ description: "Se envió a cocina.", event_type: "sent_to_production" }), "Se envió a cocina.")
assert.equal(eventPhrase({ description: "", event_type: "order_paid" }), "Se registró el pago.")
assert.deepEqual(
  itemDetailLines({ product_name: "Pizza", notes: "[Para: Ana] sin cebolla", modifiers: ["extra queso"], selected_options: [{ name: "Borde" }] }),
  ["sin cebolla", "extra queso", "Borde"]
)

console.log("posOrderArchive.selftest ok")
