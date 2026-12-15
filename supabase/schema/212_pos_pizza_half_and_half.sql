-- Pizza mitad y mitad.
-- Precio = el mayor de los dos tamaños. Inventario = media receta de cada una.
-- Apply after 211_pos_floor_occupancy_snapshot.sql and 199 station catalog.

alter table public.pos_products
  add column if not exists allow_half_and_half boolean not null default false;

comment on column public.pos_products.allow_half_and_half is
  'Si es true, el POS puede vender esta pizza mitad y mitad con otra pizza del mismo tamaño.';

alter table public.pos_order_items
  add column if not exists half_product_id uuid references public.pos_products(id),
  add column if not exists half_and_half jsonb;

alter table public.pos_order_items
  drop constraint if exists pos_order_items_half_product_distinct;

alter table public.pos_order_items
  add constraint pos_order_items_half_product_distinct
  check (half_product_id is null or half_product_id <> product_id);

comment on column public.pos_order_items.half_product_id is
  'Segunda pizza de una venta mitad y mitad. El detalle lo escribe el trigger.';

comment on column public.pos_order_items.half_and_half is
  'Snapshot de servidor: mitades, precios, recetas y food_cost. No lo arma el cliente.';

-- ---------------------------------------------------------------------------
-- Resolver
-- ---------------------------------------------------------------------------

create or replace function public.resolve_pos_pizza_half(
  p_product_id uuid,
  p_variant_id uuid,
  p_half_product_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_primary public.pos_products;
  v_secondary public.pos_products;
  v_variant public.pos_product_variants;
  v_half_variant public.pos_product_variants;
  v_recipe public.standard_recipes;
  v_primary_cost numeric := 0;
  v_secondary_cost numeric := 0;
  v_size_label text;
  v_base numeric;
  v_name text;
begin
  if p_half_product_id is null then
    raise exception 'La segunda mitad debe ser otra pizza.';
  end if;

  if p_half_product_id = p_product_id then
    raise exception 'La segunda mitad debe ser otra pizza.';
  end if;

  select * into v_primary
  from public.pos_products
  where id = p_product_id;

  if v_primary.id is null
     or v_primary.product_type is distinct from 'pizza'
     or v_primary.active is distinct from true then
    raise exception 'Producto no disponible.';
  end if;

  if coalesce(v_primary.allow_half_and_half, false) is distinct from true then
    raise exception 'Esta pizza no permite mitad y mitad.';
  end if;

  select * into v_secondary
  from public.pos_products
  where id = p_half_product_id;

  if v_secondary.id is null
     or v_secondary.product_type is distinct from 'pizza'
     or v_secondary.active is distinct from true then
    raise exception 'La otra pizza no tiene ese tamaño activo.';
  end if;

  select * into v_variant
  from public.pos_product_variants
  where id = p_variant_id
    and product_id = p_product_id
    and is_active = true
    and coalesce(price, 0) > 0;

  if v_variant.id is null then
    raise exception 'Selecciona un tamaño de pizza antes de agregarla.';
  end if;

  select * into v_half_variant
  from public.pos_product_variants
  where product_id = p_half_product_id
    and size = v_variant.size
    and is_active = true
    and coalesce(price, 0) > 0;

  if v_half_variant.id is null then
    raise exception 'La otra pizza no tiene ese tamaño activo.';
  end if;

  if coalesce(v_primary.inventory_tracking_enabled, false)
     or coalesce(v_primary.recipe_required_for_sale, false) then
    select * into v_recipe
    from public.standard_recipes
    where id = v_variant.recipe_id
      and active = true
      and recipe_type = 'final_product';
    if v_recipe.id is null then
      raise exception 'Esta pizza no tiene receta para ese tamaño.';
    end if;
  end if;

  if coalesce(v_secondary.inventory_tracking_enabled, false)
     or coalesce(v_secondary.recipe_required_for_sale, false) then
    select * into v_recipe
    from public.standard_recipes
    where id = v_half_variant.recipe_id
      and active = true
      and recipe_type = 'final_product';
    if v_recipe.id is null then
      raise exception 'La mitad seleccionada no tiene receta para ese tamaño.';
    end if;
  end if;

  if v_variant.recipe_id is not null then
    select coalesce(sr.recipe_current_cost, sr.estimated_cost, 0)
    into v_primary_cost
    from public.standard_recipes sr
    where sr.id = v_variant.recipe_id;
  end if;

  if v_half_variant.recipe_id is not null then
    select coalesce(sr.recipe_current_cost, sr.estimated_cost, 0)
    into v_secondary_cost
    from public.standard_recipes sr
    where sr.id = v_half_variant.recipe_id;
  end if;

  v_size_label := case v_variant.size
    when 'personal' then 'Personal'
    when 'mediana' then 'Mediana'
    when 'grande' then 'Grande'
    else initcap(v_variant.size)
  end;

  v_base := greatest(coalesce(v_variant.price, 0), coalesce(v_half_variant.price, 0));
  v_name := trim(v_primary.name) || ' / ' || trim(v_secondary.name) || ' - ' || v_size_label;

  return jsonb_build_object(
    'base_price', v_base,
    'product_name', v_name,
    'primary_recipe_id', v_variant.recipe_id,
    'size', v_variant.size,
    'half_and_half', jsonb_build_object(
      'size', v_variant.size,
      'price_rule', 'max',
      'food_cost', coalesce(v_primary_cost, 0) * 0.5 + coalesce(v_secondary_cost, 0) * 0.5,
      'primary', jsonb_build_object(
        'product_id', v_primary.id,
        'product_name', v_primary.name,
        'variant_id', v_variant.id,
        'recipe_id', v_variant.recipe_id,
        'price', v_variant.price,
        'factor', 0.5
      ),
      'secondary', jsonb_build_object(
        'product_id', v_secondary.id,
        'product_name', v_secondary.name,
        'variant_id', v_half_variant.id,
        'recipe_id', v_half_variant.recipe_id,
        'price', v_half_variant.price,
        'factor', 0.5
      )
    )
  );
end;
$$;

revoke all on function public.resolve_pos_pizza_half(uuid, uuid, uuid)
  from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Porciones de receta: 1 completa, o 0.5 + 0.5
-- ---------------------------------------------------------------------------

create or replace function public.pos_order_item_recipe_portions(p_item public.pos_order_items)
returns table(product_id uuid, recipe_id uuid, factor numeric)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_half jsonb := p_item.half_and_half;
  v_recipe uuid;
begin
  if p_item.half_product_id is null then
    product_id := p_item.product_id;
    recipe_id := p_item.recipe_id;
    factor := 1;
    return next;
    return;
  end if;

  if v_half is null then
    raise exception 'La línea mitad y mitad no tiene el detalle de recetas.';
  end if;

  v_recipe := nullif(v_half #>> '{primary,recipe_id}', '')::uuid;
  if v_recipe is not null then
    product_id := coalesce(nullif(v_half #>> '{primary,product_id}', '')::uuid, p_item.product_id);
    recipe_id := v_recipe;
    factor := 0.5;
    return next;
  end if;

  v_recipe := nullif(v_half #>> '{secondary,recipe_id}', '')::uuid;
  if v_recipe is not null then
    product_id := coalesce(nullif(v_half #>> '{secondary,product_id}', '')::uuid, p_item.half_product_id);
    recipe_id := v_recipe;
    factor := 0.5;
    return next;
  end if;
end;
$$;

revoke all on function public.pos_order_item_recipe_portions(public.pos_order_items)
  from public, anon, authenticated, service_role;

create or replace function public.pos_portion_should_deduct(
  p_product public.pos_products,
  p_recipe_id uuid,
  p_is_test boolean
)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_mode text := public.get_inventory_deduction_mode();
  v_recipe public.standard_recipes;
  v_ingredient_count integer := 0;
begin
  if coalesce(p_is_test, false) then
    return false;
  end if;

  if p_product.id is null then
    return false;
  end if;

  if public.is_inventory_migration_mode_active() and v_mode = 'active_recipes_only' then
    v_mode := 'disabled';
  end if;

  if v_mode = 'disabled' then
    return false;
  end if;

  if v_mode = 'strict' then
    return p_recipe_id is not null;
  end if;

  if not coalesce(p_product.inventory_tracking_enabled, false) then
    return false;
  end if;

  if coalesce(p_product.recipe_status, 'missing') <> 'active' then
    return false;
  end if;

  if p_recipe_id is null then
    return false;
  end if;

  select * into v_recipe
  from public.standard_recipes
  where id = p_recipe_id
    and active = true
    and recipe_type = 'final_product';

  if v_recipe.id is null then
    return false;
  end if;

  select count(*) into v_ingredient_count
  from public.recipe_ingredients
  where recipe_id = v_recipe.id;

  if v_ingredient_count = 0 then
    return false;
  end if;

  return true;
end;
$$;

revoke all on function public.pos_portion_should_deduct(public.pos_products, uuid, boolean)
  from public, anon, authenticated, service_role;

create or replace function public.assert_pos_pizza_half_sendable(p_item public.pos_order_items)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_size text;
  v_frozen uuid;
  v_current uuid;
begin
  if p_item.half_product_id is null then
    return;
  end if;

  v_size := coalesce(nullif(p_item.half_and_half ->> 'size', ''), nullif(p_item.selected_size, ''));
  v_frozen := nullif(p_item.half_and_half #>> '{secondary,recipe_id}', '')::uuid;

  select v.recipe_id
  into v_current
  from public.pos_product_variants v
  where v.product_id = p_item.half_product_id
    and v.size = v_size
    and v.is_active = true;

  if v_current is distinct from v_frozen then
    raise exception 'Producto % tiene variante, receta o area de produccion invalida.', p_item.product_name;
  end if;
end;
$$;

revoke all on function public.assert_pos_pizza_half_sendable(public.pos_order_items)
  from public, anon, authenticated, service_role;

create or replace function public.pos_draft_consumption_requirements(
  p_order_id uuid,
  p_ticket_ids uuid[]
)
returns table (
  item_id uuid,
  ingredient_name text,
  unit text,
  area_id text,
  area_name text,
  quantity numeric
)
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if public.get_inventory_deduction_mode() = 'strict' then
    perform public.assert_pos_pizza_half_sendable(poi)
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and not poi.is_test_item
      and poi.half_product_id is not null
      and (
        (p_ticket_ids is null and poi.status = 'draft')
        or (p_ticket_ids is not null and poi.production_ticket_id = any(p_ticket_ids))
      );
  end if;

  return query
  select
    ri.inventory_item_id,
    max(ri.ingredient_name),
    max(ri.unit),
    poi.production_area_id,
    max(ar.name),
    sum(ri.quantity * poi.quantity * portion.factor)
  from public.pos_order_items poi
  cross join lateral public.pos_order_item_recipe_portions(poi) portion
  join public.pos_products pop on pop.id = portion.product_id
  join public.standard_recipes sr on sr.id = portion.recipe_id
  join public.recipe_ingredients ri on ri.recipe_id = sr.id
  join public.areas ar on ar.id = poi.production_area_id
  where poi.order_id = p_order_id
    and not poi.is_test_item
    and portion.recipe_id is not null
    and public.pos_portion_should_deduct(pop, portion.recipe_id, poi.is_test_item)
    and (
      (p_ticket_ids is null and poi.status = 'draft')
      or (p_ticket_ids is not null and poi.production_ticket_id = any(p_ticket_ids))
    )
  group by ri.inventory_item_id, poi.production_area_id;
end;
$$;

revoke all on function public.pos_draft_consumption_requirements(uuid, uuid[])
  from public, anon, authenticated, service_role;

create or replace function public.evaluate_pos_line_inventory_deduction(
  p_product public.pos_products,
  p_item public.pos_order_items
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_portion record;
  v_pop public.pos_products;
  v_any boolean := false;
begin
  if p_item.half_product_id is null then
    return public.evaluate_pos_inventory_deduction(p_product, p_item);
  end if;

  for v_portion in
    select * from public.pos_order_item_recipe_portions(p_item)
  loop
    select * into v_pop
    from public.pos_products
    where id = v_portion.product_id;

    if public.pos_portion_should_deduct(v_pop, v_portion.recipe_id, p_item.is_test_item) then
      v_any := true;
    end if;
  end loop;

  if v_any then
    return jsonb_build_object('deduct', true, 'reason', null);
  end if;

  return public.evaluate_pos_inventory_deduction(p_product, p_item);
end;
$$;

revoke all on function public.evaluate_pos_line_inventory_deduction(public.pos_products, public.pos_order_items)
  from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- La línea guarda el nombre, las recetas y el costo. Rechaza un precio menor.
-- ---------------------------------------------------------------------------

create or replace function public.apply_pos_pizza_half_line()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolved jsonb;
  v_base numeric;
begin
  if tg_op = 'UPDATE'
     and new.half_product_id is not distinct from old.half_product_id
     and new.product_id is not distinct from old.product_id
     and new.product_variant_id is not distinct from old.product_variant_id
     and new.unit_price is not distinct from old.unit_price then
    new.half_and_half := old.half_and_half;
    new.product_name := old.product_name;
    new.recipe_id := old.recipe_id;
    return new;
  end if;

  if new.half_product_id is null then
    new.half_and_half := null;
    return new;
  end if;

  v_resolved := public.resolve_pos_pizza_half(new.product_id, new.product_variant_id, new.half_product_id);
  v_base := coalesce((v_resolved ->> 'base_price')::numeric, 0);

  if round(coalesce(new.unit_price, 0), 2) < round(v_base, 2) then
    raise exception 'El precio debe ser el de la pizza más cara.';
  end if;

  new.product_name := v_resolved ->> 'product_name';
  new.recipe_id := nullif(v_resolved ->> 'primary_recipe_id', '')::uuid;
  new.half_and_half := v_resolved -> 'half_and_half';
  if nullif(trim(coalesce(new.selected_size, '')), '') is null then
    new.selected_size := v_resolved ->> 'size';
  end if;
  return new;
end;
$$;

revoke all on function public.apply_pos_pizza_half_line()
  from public, anon, authenticated, service_role;
grant execute on function public.apply_pos_pizza_half_line() to authenticated, service_role;

drop trigger if exists pos_order_items_apply_pizza_half on public.pos_order_items;
create trigger pos_order_items_apply_pizza_half
  before insert or update on public.pos_order_items
  for each row
  execute function public.apply_pos_pizza_half_line();

-- ---------------------------------------------------------------------------
-- Catálogo: el guardado persiste el interruptor sin reescribir el RPC de 162.
-- ---------------------------------------------------------------------------

do $$
begin
  if to_regprocedure('public.save_pos_catalog_product_core(uuid,jsonb,jsonb,jsonb,jsonb)') is null then
    alter function public.save_pos_catalog_product(uuid, jsonb, jsonb, jsonb, jsonb)
      rename to save_pos_catalog_product_core;
  end if;
end
$$;

create or replace function public.save_pos_catalog_product(
  p_product_id uuid,
  p_product jsonb,
  p_variants jsonb default '[]'::jsonb,
  p_modifiers jsonb default '[]'::jsonb,
  p_option_groups jsonb default '[]'::jsonb
)
returns public.pos_products
language plpgsql
security definer
set search_path = ''
as $$
declare
  saved public.pos_products;
  v_allow boolean := coalesce((p_product ->> 'allow_half_and_half')::boolean, false);
begin
  saved := public.save_pos_catalog_product_core(
    p_product_id, p_product, p_variants, p_modifiers, p_option_groups
  );

  if saved.product_type is distinct from 'pizza' then
    v_allow := false;
  end if;

  update public.pos_products
  set allow_half_and_half = v_allow
  where id = saved.id
  returning * into saved;

  return saved;
end;
$$;

revoke all on function public.save_pos_catalog_product(uuid, jsonb, jsonb, jsonb, jsonb)
  from public, anon, authenticated, service_role;
grant execute on function public.save_pos_catalog_product(uuid, jsonb, jsonb, jsonb, jsonb) to authenticated;

revoke all on function public.save_pos_catalog_product_core(uuid, jsonb, jsonb, jsonb, jsonb)
  from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Estación: misma regla de precio. El overload de 4 argumentos no cambia.
-- ---------------------------------------------------------------------------

create or replace function public.station_pos_compute_line_item_pricing(
  p_product_id uuid,
  p_variant_id uuid,
  p_modifier_ids jsonb,
  p_option_selections jsonb,
  p_half_product_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_pricing jsonb;
  v_resolved jsonb;
  v_primary_price numeric;
  v_extras numeric;
  v_base numeric;
begin
  v_pricing := public.station_pos_compute_line_item_pricing(
    p_product_id, p_variant_id, p_modifier_ids, p_option_selections
  );

  if p_half_product_id is null then
    return v_pricing;
  end if;

  v_resolved := public.resolve_pos_pizza_half(p_product_id, p_variant_id, p_half_product_id);
  v_primary_price := coalesce((v_resolved #>> '{half_and_half,primary,price}')::numeric, 0);
  v_base := coalesce((v_resolved ->> 'base_price')::numeric, 0);
  v_extras := coalesce((v_pricing ->> 'unit_price')::numeric, 0) - v_primary_price;
  if v_extras < 0 then
    v_extras := 0;
  end if;

  return v_pricing || jsonb_build_object(
    'unit_price', v_base + v_extras,
    'total', v_base + v_extras,
    'product_name', v_resolved ->> 'product_name',
    'recipe_id', coalesce(nullif(v_resolved ->> 'primary_recipe_id', ''), v_pricing ->> 'recipe_id'),
    'half_product_id', p_half_product_id,
    'half_and_half', v_resolved -> 'half_and_half'
  );
end;
$$;

revoke all on function public.station_pos_compute_line_item_pricing(uuid, uuid, jsonb, jsonb, uuid)
  from public, anon, authenticated, service_role;

create or replace function public.add_station_pos_order_item(
  p_operator_session_token text,
  p_order_id uuid,
  p_product_id uuid,
  p_quantity numeric,
  p_notes text,
  p_variant_id uuid,
  p_modifier_ids jsonb,
  p_option_selections jsonb,
  p_idempotency_key text,
  p_half_product_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ctx jsonb;
  v_device_id uuid;
  v_station_id uuid;
  v_operator_id uuid;
  v_op_session_id uuid;
  v_actor_id uuid;
  v_fingerprint text;
  v_idem_key text;
  v_cached jsonb;
  v_order public.pos_orders;
  v_qty numeric;
  v_pricing jsonb;
  v_item public.pos_order_items;
  v_result jsonb;
  v_generic constant text := 'Operacion no permitida.';
begin
  if auth.uid() is null then
    raise exception '%', v_generic;
  end if;

  v_qty := coalesce(p_quantity, 1);
  if v_qty <= 0 then
    raise exception 'Cantidad invalida.';
  end if;

  v_fingerprint := public.station_pos_request_fingerprint(
    'add_order_item',
    jsonb_build_object(
      'order_id', p_order_id,
      'product_id', p_product_id,
      'quantity', v_qty,
      'notes', coalesce(p_notes, ''),
      'variant_id', p_variant_id,
      'modifier_ids', coalesce(p_modifier_ids, '[]'::jsonb),
      'option_selections', coalesce(p_option_selections, '{}'::jsonb),
      'half_product_id', p_half_product_id
    )
  );
  v_idem_key := public.station_pos_resolve_idempotency_key(p_idempotency_key, v_fingerprint);

  v_cached := public.station_pos_idempotency_replay_if_completed(
    p_operator_session_token, 'add_order_item', v_idem_key, v_fingerprint
  );
  if v_cached is not null then
    return v_cached;
  end if;

  v_ctx := public.resolve_station_pos_operator_context(p_operator_session_token, false);
  v_device_id := (v_ctx ->> 'device_id')::uuid;
  v_station_id := (v_ctx ->> 'station_id')::uuid;
  v_operator_id := (v_ctx ->> 'operator_profile_id')::uuid;
  v_op_session_id := (v_ctx ->> 'operator_session_id')::uuid;
  v_actor_id := v_operator_id;

  v_cached := public.station_pos_idempotency_begin(
    v_device_id, v_station_id, v_op_session_id, v_idem_key, 'add_order_item', v_fingerprint
  );
  if v_cached is not null then
    return v_cached;
  end if;

  perform public.station_pos_extend_operator_idle(v_op_session_id);
  v_order := public.station_pos_assert_order_open_for_drafts(p_order_id, v_operator_id);

  v_pricing := public.station_pos_compute_line_item_pricing(
    p_product_id, p_variant_id, p_modifier_ids, p_option_selections, p_half_product_id
  );

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, is_test_item,
    notes, modifiers, selected_options,
    product_variant_id, product_variant_name, selected_size, half_product_id, status
  ) values (
    p_order_id,
    p_product_id,
    v_pricing ->> 'product_name',
    v_qty,
    (v_pricing ->> 'unit_price')::numeric,
    (v_pricing ->> 'unit_price')::numeric * v_qty,
    nullif(v_pricing ->> 'recipe_id', '')::uuid,
    nullif(v_pricing ->> 'production_area_id', ''),
    coalesce((v_pricing ->> 'production_ready')::boolean, false),
    coalesce((v_pricing ->> 'is_test_item')::boolean, false),
    nullif(trim(coalesce(p_notes, '')), ''),
    coalesce(v_pricing -> 'modifiers', '[]'::jsonb),
    coalesce(v_pricing -> 'selected_options', '[]'::jsonb),
    p_variant_id,
    v_pricing ->> 'product_variant_name',
    v_pricing ->> 'selected_size',
    p_half_product_id,
    'draft'
  )
  returning * into v_item;

  v_result := jsonb_build_object(
    'item_id', v_item.id,
    'order_id', p_order_id,
    'quantity', v_item.quantity,
    'unit_price', v_item.unit_price,
    'total_price', v_item.total_price
  );

  perform public.station_pos_record_audit(
    p_order_id, v_operator_id, v_actor_id, v_station_id, v_device_id, v_op_session_id,
    'add_order_item', v_fingerprint, v_result
  );
  perform public.station_pos_idempotency_complete(v_device_id, v_idem_key, v_result);
  return v_result;
exception
  when others then
    if sqlerrm in ('STATION_POS_PRICING_GAP', 'Producto no disponible.', 'Variante no disponible.',
      'Modificador invalido.', 'Opcion invalida.', 'Seleccion de opciones incompleta.',
      'Seleccion de opciones invalida.', 'Modificadores invalidos.', 'Cantidad invalida.',
      'La orden POS no existe.')
      or sqlerrm like 'Esta pizza %'
      or sqlerrm like 'La segunda mitad %'
      or sqlerrm like 'La otra pizza %'
      or sqlerrm like 'La mitad seleccionada %'
      or sqlerrm like 'El precio debe %'
      or sqlerrm like 'Selecciona un tamaño %'
      or sqlerrm like 'Conflicto de idempotencia:%'
      or sqlerrm = 'Se requiere clave de idempotencia.' then
      raise;
    end if;
    raise exception '%', v_generic;
end;
$$;

revoke all on function public.add_station_pos_order_item(text, uuid, uuid, numeric, text, uuid, jsonb, jsonb, text, uuid)
  from public, anon;
grant execute on function public.add_station_pos_order_item(text, uuid, uuid, numeric, text, uuid, jsonb, jsonb, text, uuid)
  to authenticated;

-- ---------------------------------------------------------------------------
-- Catálogo de estación incluye el interruptor y el control de inventario.
-- ---------------------------------------------------------------------------

create or replace function public.get_station_pos_catalog(p_operator_session_token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_products jsonb;
begin
  if auth.uid() is null then
    raise exception 'Operacion no permitida.';
  end if;

  perform public.resolve_station_pos_operator_context(p_operator_session_token, false);

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id', p.id,
      'name', p.name,
      'description', coalesce(p.description, ''),
      'price', p.price,
      'category_id', p.category_id,
      'category_name', p.category_name,
      'recipe_id', p.recipe_id,
      'production_area_id', p.production_area_id,
      'production_area_name', coalesce(a.name, p.production_area_id),
      'production_ready', p.production_ready,
      'product_type', p.product_type,
      'is_test_item', p.is_test_item,
      'allow_kitchen_notes', p.allow_kitchen_notes,
      'allow_half_and_half', coalesce(p.allow_half_and_half, false),
      'inventory_tracking_enabled', coalesce(p.inventory_tracking_enabled, false),
      'recipe_required_for_sale', coalesce(p.recipe_required_for_sale, false),
      'sort_order', p.sort_order,
      'image_url', case
        when p.image_url is not null
          and btrim(p.image_url) <> ''
          and p.image_url not like 'data:%'
        then p.image_url
        else null
      end,
      'variants', (
        select coalesce(jsonb_agg(
          jsonb_build_object(
            'id', v.id,
            'name', v.name,
            'size', v.size,
            'price', v.price,
            'recipe_id', v.recipe_id,
            'production_area_id', v.production_area_id,
            'is_active', v.is_active,
            'sort_order', v.sort_order
          )
          order by v.sort_order, v.name
        ), '[]'::jsonb)
        from public.pos_product_variants v
        where v.product_id = p.id and v.is_active = true
      ),
      'modifiers', (
        select coalesce(jsonb_agg(
          jsonb_build_object(
            'id', m.id,
            'name', m.name,
            'modifier_type', m.modifier_type,
            'price_delta', m.price_delta,
            'sort_order', m.sort_order
          )
          order by m.sort_order, m.name
        ), '[]'::jsonb)
        from public.pos_product_modifiers m
        where m.product_id = p.id and m.is_active = true
      ),
      'option_groups', (
        select coalesce(jsonb_agg(
          jsonb_build_object(
            'id', g.id,
            'name', g.name,
            'required', g.required,
            'selection_mode', g.selection_mode,
            'min_selections', g.min_selections,
            'max_selections', g.max_selections,
            'sort_order', g.sort_order,
            'choices', (
              select coalesce(jsonb_agg(
                jsonb_build_object(
                  'id', c.id,
                  'name', c.name,
                  'price_mode', c.price_mode,
                  'price', c.price,
                  'recipe_id', c.recipe_id,
                  'sort_order', c.sort_order
                )
                order by c.sort_order, c.name
              ), '[]'::jsonb)
              from public.pos_option_choices c
              where c.group_id = g.id and c.is_active = true and trim(c.name) <> ''
            )
          )
          order by g.sort_order, g.name
        ), '[]'::jsonb)
        from public.pos_option_groups g
        where g.product_id = p.id and g.is_active = true
      )
    )
    order by p.sort_order, p.name
  ), '[]'::jsonb)
  into v_products
  from public.pos_products p
  left join public.areas a on a.id = p.production_area_id
  where p.active = true;

  return jsonb_build_object('products', v_products);
end;
$$;

revoke all on function public.get_station_pos_catalog(text)
  from public, anon, authenticated, service_role;
grant execute on function public.get_station_pos_catalog(text) to authenticated;

-- Descuento: factor 1, o 0.5 de cada receta. No suma ademas la receta completa.

create or replace function public.send_pos_order_to_production(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_pos_order public.pos_orders;
  v_item public.pos_order_items;
  v_product public.pos_products;
  v_recipe public.standard_recipes;
  v_variant public.pos_product_variants;
  v_required record;
  v_area_row record;
  v_ticket public.production_tickets;
  v_stock_before numeric;
  v_ticket_ids uuid[] := '{}'::uuid[];
  v_draft_count integer;
  v_mode text := public.get_inventory_deduction_mode();
  v_strict boolean := v_mode = 'strict';
  v_eval jsonb;
  v_skip_reason text;
  v_skipped_count integer := 0;
  v_deducted_count integer := 0;
begin
  if not public.can_operate_pos_orders() then
    raise exception 'No tienes permiso para enviar ordenes POS.';
  end if;

  select po.*
  into v_pos_order
  from public.pos_orders po
  where po.id = p_order_id
  for update;

  if v_pos_order.id is null then
    raise exception 'La orden POS no existe.';
  end if;

  if v_pos_order.status <> 'open' then
    raise exception 'Solo una orden abierta puede enviarse a produccion.';
  end if;

  select count(*)
  into v_draft_count
  from public.pos_order_items poi
  where poi.order_id = p_order_id
    and poi.status = 'draft';

  if v_draft_count = 0 then
    raise exception 'No hay productos nuevos para enviar.';
  end if;

  for v_item in
    select poi.*
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and poi.status = 'draft'
  loop
    if v_strict then
      select pop.*
      into v_product
      from public.pos_products pop
      where pop.id = v_item.product_id
        and pop.active = true
        and pop.production_ready = true;

      if v_product.id is null then
        raise exception 'Producto % no esta listo para produccion.', v_item.product_name;
      end if;

      if v_product.is_test_item then
        continue;
      end if;

      if v_item.recipe_id is null
        or v_item.production_area_id is null
        or not v_item.production_ready then
        raise exception 'Producto % no esta listo para produccion.', v_item.product_name;
      end if;

      if v_item.product_variant_id is not null then
        select ppv.*
        into v_variant
        from public.pos_product_variants ppv
        where ppv.id = v_item.product_variant_id
          and ppv.product_id = v_item.product_id
          and ppv.is_active = true;

        if v_variant.id is null then
          raise exception 'La variante seleccionada para % no esta activa.', v_item.product_name;
        end if;

        select sr.*
        into v_recipe
        from public.standard_recipes sr
        where sr.id = v_variant.recipe_id
          and sr.active = true
          and sr.recipe_type = 'final_product';

        if v_recipe.id is null
          or v_variant.recipe_id is distinct from v_item.recipe_id
          or v_variant.production_area_id is distinct from v_item.production_area_id
          or v_recipe.production_area_id is distinct from v_item.production_area_id then
          raise exception 'Producto % tiene variante, receta o area de produccion invalida.', v_item.product_name;
        end if;
      else
        select sr.*
        into v_recipe
        from public.standard_recipes sr
        where sr.id = v_item.recipe_id
          and sr.active = true
          and sr.recipe_type = 'final_product';

        if v_recipe.id is null
          or v_product.recipe_id is distinct from v_item.recipe_id
          or v_product.production_area_id is distinct from v_item.production_area_id
          or v_recipe.production_area_id is distinct from v_item.production_area_id then
          raise exception 'Producto % tiene receta o area de produccion invalida.', v_item.product_name;
        end if;
      end if;
    else
      select pop.*
      into v_product
      from public.pos_products pop
      where pop.id = v_item.product_id
        and pop.active = true;

      if v_product.id is null then
        raise exception 'Producto % no esta activo.', v_item.product_name;
      end if;

      if v_item.production_area_id is null then
        raise exception 'Producto % no tiene area KDS configurada.', v_item.product_name;
      end if;

      if not exists (
        select 1
        from public.areas ar
        where ar.id = v_item.production_area_id
          and ar.active = true
          and ar.is_production_area = true
      ) then
        raise exception 'El area KDS de % no esta activa.', v_item.product_name;
      end if;
    end if;
  end loop;

  for v_required in
    select * from public.pos_draft_consumption_requirements(p_order_id, null)
  loop
    select ai.quantity
    into v_stock_before
    from public.area_inventory ai
    where ai.item_id = v_required.item_id
      and ai.area_id = v_required.area_id
    for update;

    v_stock_before := coalesce(v_stock_before, 0);

    if v_stock_before < v_required.quantity then
      raise exception 'No hay suficiente % en %. Disponible %, requerido %.',
        v_required.ingredient_name, v_required.area_name, v_stock_before, v_required.quantity;
    end if;
  end loop;

  for v_area_row in
    select distinct poi.production_area_id as area_id
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and poi.status = 'draft'
  loop
    insert into public.production_tickets (
      order_id, table_id, table_name, area_id, area_name, waiter_id, waiter_name, status, priority, notes
    )
    select
      v_pos_order.id::text,
      v_pos_order.table_id,
      coalesce(v_pos_order.table_name, 'Orden POS'),
      ar.id,
      ar.name,
      v_pos_order.waiter_id,
      v_pos_order.waiter_name,
      'pending',
      'normal',
      v_pos_order.notes
    from public.areas ar
    where ar.id = v_area_row.area_id
      and ar.active = true
      and ar.is_production_area = true
    returning * into v_ticket;

    if v_ticket.id is null then
      raise exception 'El area de produccion % no esta activa.', v_area_row.area_id;
    end if;

    v_ticket_ids := array_append(v_ticket_ids, v_ticket.id);

    insert into public.production_ticket_items (
      ticket_id, order_item_id, product_id, product_name, quantity, notes, modifiers, status
    )
    select
      v_ticket.id,
      poi.id::text,
      poi.product_id,
      poi.product_name,
      poi.quantity,
      poi.notes,
      poi.modifiers,
      'pending'
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and poi.status = 'draft'
      and poi.production_area_id = v_area_row.area_id;

    for v_item in
      select poi.*
      from public.pos_order_items poi
      where poi.order_id = p_order_id
        and poi.status = 'draft'
        and poi.production_area_id = v_area_row.area_id
    loop
      select pop.*
      into v_product
      from public.pos_products pop
      where pop.id = v_item.product_id;

      v_eval := public.evaluate_pos_line_inventory_deduction(v_product, v_item);
      v_skip_reason := nullif(v_eval ->> 'reason', '');

      update public.pos_order_items poi
      set status = 'sent_to_production',
          inventory_consumed = coalesce((v_eval ->> 'deduct')::boolean, false),
          production_ticket_id = v_ticket.id
      where poi.id = v_item.id;

      if coalesce((v_eval ->> 'deduct')::boolean, false) then
        v_deducted_count := v_deducted_count + 1;
      else
        v_skipped_count := v_skipped_count + 1;
        if v_skip_reason is not null and v_skip_reason <> 'test_item' then
          perform public.log_pos_inventory_deduction_skip(
            v_pos_order.id,
            v_item.id,
            v_item.product_id,
            v_item.product_name,
            v_skip_reason
          );
        end if;
      end if;
    end loop;

    insert into public.pos_order_events (order_id, event_type, description, created_by)
    values (
      v_pos_order.id,
      'ticket_created',
      'Ticket creado en KDS para ' || v_ticket.area_name || '.',
      auth.uid()
    );
  end loop;

  for v_required in
    select * from public.pos_draft_consumption_requirements(p_order_id, v_ticket_ids)
  loop
    select ai.quantity
    into v_stock_before
    from public.area_inventory ai
    where ai.item_id = v_required.item_id
      and ai.area_id = v_required.area_id
    for update;

    update public.area_inventory ai
    set quantity = v_stock_before - v_required.quantity
    where ai.item_id = v_required.item_id
      and ai.area_id = v_required.area_id;

    insert into public.inventory_movements (
      item_id, movement_type, from_area_id, quantity, unit, previous_quantity,
      new_quantity, source_type, source_id, notes, performed_by
    ) values (
      v_required.item_id,
      'consumption',
      v_required.area_id,
      v_required.quantity,
      v_required.unit,
      v_stock_before,
      v_stock_before - v_required.quantity,
      'pos_order',
      v_pos_order.id::text,
      'Consumo por comanda POS',
      auth.uid()
    );
  end loop;

  if v_skipped_count > 0 then
    insert into public.pos_order_events (order_id, event_type, description, created_by)
    values (
      v_pos_order.id,
      'inventory_deduction_skipped',
      v_skipped_count::text || ' linea(s) omitieron descarga de inventario (modo implementacion).',
      auth.uid()
    );
  end if;

  update public.pos_orders po
  set sent_at = now()
  where po.id = p_order_id;

  insert into public.pos_order_events (order_id, event_type, description, created_by)
  values (
    v_pos_order.id,
    'sent_to_production',
    v_draft_count::text || ' producto(s) enviado(s) a produccion.'
      || case
        when v_deducted_count > 0 and v_skipped_count > 0 then
          ' Inventario descontado en ' || v_deducted_count::text || ' linea(s); omitido en ' || v_skipped_count::text || '.'
        when v_deducted_count > 0 then ' Inventario descontado.'
        else ' Sin descarga de inventario (modo implementacion).'
      end,
    auth.uid()
  );

  return jsonb_build_object(
    'order_id', v_pos_order.id,
    'ticket_ids', to_jsonb(v_ticket_ids),
    'items_sent', v_draft_count,
    'inventory_deducted_count', v_deducted_count,
    'inventory_skipped_count', v_skipped_count,
    'deduction_mode', v_mode,
    'inventory_consumed', v_deducted_count > 0
  );
end;
$$;

create or replace function public.send_pos_order_to_production_for_operator(p_order_id uuid, p_operator_profile_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_pos_order public.pos_orders;
  v_item public.pos_order_items;
  v_product public.pos_products;
  v_recipe public.standard_recipes;
  v_variant public.pos_product_variants;
  v_required record;
  v_area_row record;
  v_ticket public.production_tickets;
  v_stock_before numeric;
  v_ticket_ids uuid[] := '{}'::uuid[];
  v_draft_count integer;
  v_mode text := public.get_inventory_deduction_mode();
  v_strict boolean := v_mode = 'strict';
  v_eval jsonb;
  v_skip_reason text;
  v_skipped_count integer := 0;
  v_deducted_count integer := 0;
begin
  if not public.station_pos_can_operate_orders(p_operator_profile_id) then
    raise exception 'No tienes permiso para enviar ordenes POS.';
  end if;

  select po.*
  into v_pos_order
  from public.pos_orders po
  where po.id = p_order_id
  for update;

  if v_pos_order.id is null then
    raise exception 'La orden POS no existe.';
  end if;

  if v_pos_order.status <> 'open' then
    raise exception 'Solo una orden abierta puede enviarse a produccion.';
  end if;

  select count(*)
  into v_draft_count
  from public.pos_order_items poi
  where poi.order_id = p_order_id
    and poi.status = 'draft';

  if v_draft_count = 0 then
    raise exception 'No hay productos nuevos para enviar.';
  end if;

  for v_item in
    select poi.*
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and poi.status = 'draft'
  loop
    if v_strict then
      select pop.*
      into v_product
      from public.pos_products pop
      where pop.id = v_item.product_id
        and pop.active = true
        and pop.production_ready = true;

      if v_product.id is null then
        raise exception 'Producto % no esta listo para produccion.', v_item.product_name;
      end if;

      if v_product.is_test_item then
        continue;
      end if;

      if v_item.recipe_id is null
        or v_item.production_area_id is null
        or not v_item.production_ready then
        raise exception 'Producto % no esta listo para produccion.', v_item.product_name;
      end if;

      if v_item.product_variant_id is not null then
        select ppv.*
        into v_variant
        from public.pos_product_variants ppv
        where ppv.id = v_item.product_variant_id
          and ppv.product_id = v_item.product_id
          and ppv.is_active = true;

        if v_variant.id is null then
          raise exception 'La variante seleccionada para % no esta activa.', v_item.product_name;
        end if;

        select sr.*
        into v_recipe
        from public.standard_recipes sr
        where sr.id = v_variant.recipe_id
          and sr.active = true
          and sr.recipe_type = 'final_product';

        if v_recipe.id is null
          or v_variant.recipe_id is distinct from v_item.recipe_id
          or v_variant.production_area_id is distinct from v_item.production_area_id
          or v_recipe.production_area_id is distinct from v_item.production_area_id then
          raise exception 'Producto % tiene variante, receta o area de produccion invalida.', v_item.product_name;
        end if;
      else
        select sr.*
        into v_recipe
        from public.standard_recipes sr
        where sr.id = v_item.recipe_id
          and sr.active = true
          and sr.recipe_type = 'final_product';

        if v_recipe.id is null
          or v_product.recipe_id is distinct from v_item.recipe_id
          or v_product.production_area_id is distinct from v_item.production_area_id
          or v_recipe.production_area_id is distinct from v_item.production_area_id then
          raise exception 'Producto % tiene receta o area de produccion invalida.', v_item.product_name;
        end if;
      end if;
    else
      select pop.*
      into v_product
      from public.pos_products pop
      where pop.id = v_item.product_id
        and pop.active = true;

      if v_product.id is null then
        raise exception 'Producto % no esta activo.', v_item.product_name;
      end if;

      if v_item.production_area_id is null then
        raise exception 'Producto % no tiene area KDS configurada.', v_item.product_name;
      end if;

      if not exists (
        select 1
        from public.areas ar
        where ar.id = v_item.production_area_id
          and ar.active = true
          and ar.is_production_area = true
      ) then
        raise exception 'El area KDS de % no esta activa.', v_item.product_name;
      end if;
    end if;
  end loop;

  for v_required in
    select * from public.pos_draft_consumption_requirements(p_order_id, null)
  loop
    select ai.quantity
    into v_stock_before
    from public.area_inventory ai
    where ai.item_id = v_required.item_id
      and ai.area_id = v_required.area_id
    for update;

    v_stock_before := coalesce(v_stock_before, 0);

    if v_stock_before < v_required.quantity then
      raise exception 'No hay suficiente % en %. Disponible %, requerido %.',
        v_required.ingredient_name, v_required.area_name, v_stock_before, v_required.quantity;
    end if;
  end loop;

  for v_area_row in
    select distinct poi.production_area_id as area_id
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and poi.status = 'draft'
  loop
    insert into public.production_tickets (
      order_id, table_id, table_name, area_id, area_name, waiter_id, waiter_name, status, priority, notes
    )
    select
      v_pos_order.id::text,
      v_pos_order.table_id,
      coalesce(v_pos_order.table_name, 'Orden POS'),
      ar.id,
      ar.name,
      v_pos_order.waiter_id,
      v_pos_order.waiter_name,
      'pending',
      'normal',
      v_pos_order.notes
    from public.areas ar
    where ar.id = v_area_row.area_id
      and ar.active = true
      and ar.is_production_area = true
    returning * into v_ticket;

    if v_ticket.id is null then
      raise exception 'El area de produccion % no esta activa.', v_area_row.area_id;
    end if;

    v_ticket_ids := array_append(v_ticket_ids, v_ticket.id);

    insert into public.production_ticket_items (
      ticket_id, order_item_id, product_id, product_name, quantity, notes, modifiers, status
    )
    select
      v_ticket.id,
      poi.id::text,
      poi.product_id,
      poi.product_name,
      poi.quantity,
      poi.notes,
      poi.modifiers,
      'pending'
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and poi.status = 'draft'
      and poi.production_area_id = v_area_row.area_id;

    for v_item in
      select poi.*
      from public.pos_order_items poi
      where poi.order_id = p_order_id
        and poi.status = 'draft'
        and poi.production_area_id = v_area_row.area_id
    loop
      select pop.*
      into v_product
      from public.pos_products pop
      where pop.id = v_item.product_id;

      v_eval := public.evaluate_pos_line_inventory_deduction(v_product, v_item);
      v_skip_reason := nullif(v_eval ->> 'reason', '');

      update public.pos_order_items poi
      set status = 'sent_to_production',
          inventory_consumed = coalesce((v_eval ->> 'deduct')::boolean, false),
          production_ticket_id = v_ticket.id
      where poi.id = v_item.id;

      if coalesce((v_eval ->> 'deduct')::boolean, false) then
        v_deducted_count := v_deducted_count + 1;
      else
        v_skipped_count := v_skipped_count + 1;
        if v_skip_reason is not null and v_skip_reason <> 'test_item' then
          perform public.log_pos_inventory_deduction_skip(
            v_pos_order.id,
            v_item.id,
            v_item.product_id,
            v_item.product_name,
            v_skip_reason
          );
        end if;
      end if;
    end loop;

    insert into public.pos_order_events (order_id, event_type, description, created_by)
    values (
      v_pos_order.id,
      'ticket_created',
      'Ticket creado en KDS para ' || v_ticket.area_name || '.',
      p_operator_profile_id
    );
  end loop;

  for v_required in
    select * from public.pos_draft_consumption_requirements(p_order_id, v_ticket_ids)
  loop
    select ai.quantity
    into v_stock_before
    from public.area_inventory ai
    where ai.item_id = v_required.item_id
      and ai.area_id = v_required.area_id
    for update;

    update public.area_inventory ai
    set quantity = v_stock_before - v_required.quantity
    where ai.item_id = v_required.item_id
      and ai.area_id = v_required.area_id;

    insert into public.inventory_movements (
      item_id, movement_type, from_area_id, quantity, unit, previous_quantity,
      new_quantity, source_type, source_id, notes, performed_by
    ) values (
      v_required.item_id,
      'consumption',
      v_required.area_id,
      v_required.quantity,
      v_required.unit,
      v_stock_before,
      v_stock_before - v_required.quantity,
      'pos_order',
      v_pos_order.id::text,
      'Consumo por comanda POS',
      p_operator_profile_id
    );
  end loop;

  if v_skipped_count > 0 then
    insert into public.pos_order_events (order_id, event_type, description, created_by)
    values (
      v_pos_order.id,
      'inventory_deduction_skipped',
      v_skipped_count::text || ' linea(s) omitieron descarga de inventario (modo implementacion).',
      p_operator_profile_id
    );
  end if;

  update public.pos_orders po
  set sent_at = now()
  where po.id = p_order_id;

  insert into public.pos_order_events (order_id, event_type, description, created_by)
  values (
    v_pos_order.id,
    'sent_to_production',
    v_draft_count::text || ' producto(s) enviado(s) a produccion.'
      || case
        when v_deducted_count > 0 and v_skipped_count > 0 then
          ' Inventario descontado en ' || v_deducted_count::text || ' linea(s); omitido en ' || v_skipped_count::text || '.'
        when v_deducted_count > 0 then ' Inventario descontado.'
        else ' Sin descarga de inventario (modo implementacion).'
      end,
    p_operator_profile_id
  );

  return jsonb_build_object(
    'order_id', v_pos_order.id,
    'ticket_ids', to_jsonb(v_ticket_ids),
    'items_sent', v_draft_count,
    'inventory_deducted_count', v_deducted_count,
    'inventory_skipped_count', v_skipped_count,
    'deduction_mode', v_mode,
    'inventory_consumed', v_deducted_count > 0
  );
end;
$$;

