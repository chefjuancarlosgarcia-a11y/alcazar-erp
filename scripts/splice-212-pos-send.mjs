import fs from "fs"
import path from "path"

const root = path.resolve("supabase/schema")
const target = path.join(root, "212_pos_simple_extras.sql")
const sql185 = fs.readFileSync(path.join(root, "185_fix_send_pos_order_product_ambiguity.sql"), "utf8").replace(/\r\n/g, "\n")
const sql198 = fs.readFileSync(path.join(root, "198_operational_station_pos_shared_foundation.sql"), "utf8").replace(/\r\n/g, "\n")

function extract(sql, startMarker) {
  const start = sql.indexOf(startMarker)
  if (start < 0) throw new Error(`missing ${startMarker}`)
  const end = sql.indexOf("\n$$;", start)
  if (end < 0) throw new Error(`no terminator for ${startMarker}`)
  return sql.slice(start, end + 4)
}

const stock = `  for v_required in
    select
      ri.inventory_item_id as item_id,
      max(ri.ingredient_name) as ingredient_name,
      max(ri.unit) as unit,
      poi.production_area_id as area_id,
      max(ar.name) as area_name,
      sum(ri.quantity * poi.quantity) as quantity
    from public.pos_order_items poi
    join public.pos_products pop on pop.id = poi.product_id
    join public.standard_recipes sr on sr.id = poi.recipe_id
    join public.recipe_ingredients ri on ri.recipe_id = sr.id
    join public.areas ar on ar.id = poi.production_area_id
    where poi.order_id = p_order_id
      and poi.status = 'draft'
      and not poi.is_test_item
      and poi.recipe_id is not null
      and (public.evaluate_pos_inventory_deduction(pop, poi) ->> 'deduct')::boolean = true
    group by ri.inventory_item_id, poi.production_area_id
  loop`

const deduct = `  for v_required in
    select
      ri.inventory_item_id as item_id,
      max(ri.ingredient_name) as ingredient_name,
      max(ri.unit) as unit,
      poi.production_area_id as area_id,
      sum(ri.quantity * poi.quantity) as quantity
    from public.pos_order_items poi
    join public.pos_products pop on pop.id = poi.product_id
    join public.standard_recipes sr on sr.id = poi.recipe_id
    join public.recipe_ingredients ri on ri.recipe_id = sr.id
    where poi.order_id = p_order_id
      and poi.production_ticket_id = any(v_ticket_ids)
      and not poi.is_test_item
      and poi.recipe_id is not null
      and (public.evaluate_pos_inventory_deduction(pop, poi) ->> 'deduct')::boolean = true
    group by ri.inventory_item_id, poi.production_area_id
  loop`

function replaceConsumption(fn, label) {
  if (!fn.includes(stock)) throw new Error(`${label} stock block missing`)
  if (!fn.includes(deduct)) throw new Error(`${label} deduct block missing`)
  return fn
    .replace(stock, `  perform public.pos_assert_saved_extras_sellable(p_order_id);

  for v_required in
    select *
    from public.pos_send_consumption(p_order_id, null)
  loop`)
    .replace(deduct, `  for v_required in
    select *
    from public.pos_send_consumption(p_order_id, v_ticket_ids)
  loop`)
}

let pricing = extract(sql198, "create or replace function public.station_pos_compute_line_item_pricing(")
pricing = pricing.replace(
  `  p_option_selections jsonb
)`,
  `  p_option_selections jsonb,
  p_extra_selections jsonb default '[]'::jsonb
)`
)
if (!pricing.includes("p_extra_selections")) throw new Error("pricing signature not patched")
pricing = pricing.replace(
  "  v_product_name text;\nbegin",
  `  v_product_name text;
  v_extra_resolved jsonb;
  v_extra_snapshot jsonb := '[]'::jsonb;
begin`
)
const extrasBlock = `  v_extra_snapshot := '[]'::jsonb;
  if v_product.product_type = 'simple' then
    v_extra_resolved := public.pos_resolve_simple_extras(
      p_product_id,
      coalesce(p_extra_selections, '[]'::jsonb)
    );
    v_delta_total := v_delta_total + coalesce((v_extra_resolved ->> 'extras_total')::numeric, 0);
    v_extra_snapshot := coalesce(v_extra_resolved -> 'selected_extras', '[]'::jsonb);
  elsif p_extra_selections is not null
    and jsonb_typeof(p_extra_selections) <> 'null'
    and p_extra_selections not in ('[]'::jsonb, '{}'::jsonb) then
    perform public.pos_resolve_simple_extras(p_product_id, p_extra_selections);
  end if;

  if v_has_absolute then`
if (!pricing.includes("  if v_has_absolute then")) throw new Error("pricing price branch missing")
pricing = pricing.replace("  if v_has_absolute then", extrasBlock)
pricing = pricing.replace(
  `    'selected_options', v_selected_options,`,
  `    'selected_options', v_selected_options,
    'selected_extras', v_extra_snapshot,`
)
pricing = `drop function if exists public.station_pos_compute_line_item_pricing(uuid, uuid, jsonb, jsonb);

${pricing}

revoke all on function public.station_pos_compute_line_item_pricing(uuid, uuid, jsonb, jsonb, jsonb)
  from public, anon, authenticated, service_role;
`

let addItem = extract(sql198, "create or replace function public.add_station_pos_order_item(")
addItem = addItem.replace(
  `  p_idempotency_key text
)`,
  `  p_idempotency_key text,
  p_extra_selections jsonb default '[]'::jsonb
)`
)
if (!addItem.includes("p_extra_selections jsonb")) throw new Error("add_station signature not patched")
addItem = addItem.replace(
  `      'option_selections', coalesce(p_option_selections, '{}'::jsonb)`,
  `      'option_selections', coalesce(p_option_selections, '{}'::jsonb),
      'extra_selections', coalesce(p_extra_selections, '[]'::jsonb)`
)
addItem = addItem.replace(
  `    p_product_id, p_variant_id, p_modifier_ids, p_option_selections
  );`,
  `    p_product_id, p_variant_id, p_modifier_ids, p_option_selections, p_extra_selections
  );`
)
addItem = addItem.replace(
  `    notes, modifiers, selected_options,`,
  `    notes, modifiers, selected_options, selected_extras,`
)
addItem = addItem.replace(
  `    coalesce(v_pricing -> 'selected_options', '[]'::jsonb),`,
  `    coalesce(v_pricing -> 'selected_options', '[]'::jsonb),
    coalesce(v_pricing -> 'selected_extras', '[]'::jsonb),`
)
const allow = `if sqlerrm in ('STATION_POS_PRICING_GAP', 'Producto no disponible.', 'Variante no disponible.',
      'Modificador invalido.', 'Opcion invalida.', 'Seleccion de opciones incompleta.',
      'Seleccion de opciones invalida.', 'Modificadores invalidos.', 'Cantidad invalida.',
      'La orden POS no existe.') then`
const allowNext = `if sqlerrm in ('STATION_POS_PRICING_GAP', 'Producto no disponible.', 'Variante no disponible.',
      'Modificador invalido.', 'Opcion invalida.', 'Seleccion de opciones incompleta.',
      'Seleccion de opciones invalida.', 'Modificadores invalidos.', 'Cantidad invalida.',
      'La orden POS no existe.', 'Extra no disponible.', 'Extra sin receta valida.',
      'El extra no pertenece a este platillo.', 'Seleccion de extras invalida.',
      'Seleccion de extras incompleta.', 'Los extras con receta solo aplican a platillos simples.') then`
if (!addItem.includes(allow)) throw new Error("add_station exception list missing")
addItem = addItem.replace(allow, allowNext)
addItem = `drop function if exists public.add_station_pos_order_item(text, uuid, uuid, numeric, text, uuid, jsonb, jsonb, text);

${addItem}

revoke all on function public.add_station_pos_order_item(text, uuid, uuid, numeric, text, uuid, jsonb, jsonb, text, jsonb) from public, anon;
grant execute on function public.add_station_pos_order_item(text, uuid, uuid, numeric, text, uuid, jsonb, jsonb, text, jsonb) to authenticated;
`

const classic = replaceConsumption(
  extract(sql185, "create or replace function public.send_pos_order_to_production(p_order_id uuid)"),
  "classic send"
)
const operator = replaceConsumption(
  extract(sql198, "create or replace function public.send_pos_order_to_production_for_operator("),
  "operator send"
)

const appendix = `

-- ---------------------------------------------------------------------------
-- Send and station pricing. Base consumption stays quantity * units.
-- Extra consumption is batch quantity / yield * units, only for simple dishes.
-- ---------------------------------------------------------------------------

${classic}

revoke all on function public.send_pos_order_to_production(uuid) from public;
grant execute on function public.send_pos_order_to_production(uuid) to authenticated;

${operator}

revoke all on function public.send_pos_order_to_production_for_operator(uuid, uuid) from public, anon, authenticated, service_role;

${pricing}
${addItem}
`

let current = fs.readFileSync(target, "utf8")
const marker = "-- Send and station pricing. Base consumption stays quantity * units."
const markerAt = current.indexOf(marker)
if (markerAt >= 0) {
  current = current.slice(0, current.lastIndexOf("\n-- ---------------------------------------------------------------------------\n", markerAt)).trimEnd() + "\n"
}
fs.writeFileSync(target, current.trimEnd() + "\n" + appendix)
console.log("appended", appendix.length, "chars")
