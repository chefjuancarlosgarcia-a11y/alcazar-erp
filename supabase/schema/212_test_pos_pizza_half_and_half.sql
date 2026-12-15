-- Pruebas de pizza mitad y mitad. BEGIN … ROLLBACK.
-- Apply after 212_pos_pizza_half_and_half.sql.

begin;

create or replace function public.test_pos_pizza_half_and_half_212()
returns table (scenario text, passed boolean, detail text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_def text;
  v_area text;
  v_pizza_a uuid := 'a2110000-0000-4000-8000-000000000001';
  v_pizza_b uuid := 'a2110000-0000-4000-8000-000000000002';
  v_var_grande uuid := 'b2110000-0000-4000-8000-000000000001';
  v_var_personal uuid := 'b2110000-0000-4000-8000-000000000002';
  v_var_b uuid := 'b2110000-0000-4000-8000-000000000003';
  v_recipe_a uuid := 'c2110000-0000-4000-8000-000000000001';
  v_recipe_b uuid := 'c2110000-0000-4000-8000-000000000002';
  v_mod uuid := 'd2110000-0000-4000-8000-000000000001';
  v_order uuid;
  v_item public.pos_order_items;
  v_resolved jsonb;
  v_pricing jsonb;
  v_err text;
  v_factors numeric[];
  v_recipes uuid[];
begin
  return query select 'column_allow_half'::text,
    exists (
      select 1 from information_schema.columns
      where table_schema = 'public' and table_name = 'pos_products' and column_name = 'allow_half_and_half'
    ),
    'pos_products.allow_half_and_half'::text;

  return query select 'column_half_product'::text,
    exists (
      select 1 from information_schema.columns
      where table_schema = 'public' and table_name = 'pos_order_items' and column_name = 'half_product_id'
    ),
    'pos_order_items.half_product_id'::text;

  v_def := pg_get_functiondef('public.pos_order_item_recipe_portions(public.pos_order_items)'::regprocedure);
  return query select 'portion_factors'::text,
    position('factor := 0.5' in v_def) > 0 and position('factor := 1' in v_def) > 0,
    '0.5 y 1'::text;

  v_def := pg_get_functiondef('public.pos_draft_consumption_requirements(uuid,uuid[])'::regprocedure);
  return query select 'consumption_uses_factor'::text,
    position('portion.factor' in v_def) > 0,
    'portion.factor'::text;

  v_def := pg_get_functiondef('public.send_pos_order_to_production(uuid)'::regprocedure);
  return query select 'send_uses_portions'::text,
    position('pos_draft_consumption_requirements' in v_def) > 0
      and position('sum(ri.quantity * poi.quantity)' in v_def) = 0,
    'send clasico'::text;

  v_def := pg_get_functiondef('public.send_pos_order_to_production_for_operator(uuid,uuid)'::regprocedure);
  return query select 'send_operator_uses_portions'::text,
    position('pos_draft_consumption_requirements' in v_def) > 0
      and position('sum(ri.quantity * poi.quantity)' in v_def) = 0,
    'send estacion'::text;

  v_def := pg_get_functiondef('public.get_station_pos_catalog(text)'::regprocedure);
  return query select 'catalog_exposes_flag'::text,
    position('allow_half_and_half' in v_def) > 0,
    'catalogo estacion'::text;

  return query select 'pricing_overload'::text,
    to_regprocedure('public.station_pos_compute_line_item_pricing(uuid,uuid,jsonb,jsonb)') is not null
      and to_regprocedure('public.station_pos_compute_line_item_pricing(uuid,uuid,jsonb,jsonb,uuid)') is not null,
    '4 y 5 argumentos'::text;

  select a.id into v_area from public.areas a where a.active is true limit 1;
  if v_area is null then
    select a.id into v_area from public.areas a limit 1;
  end if;
  if v_area is null then
    return query select 'runtime_area'::text, false, 'no hay areas'::text;
    return;
  end if;

  insert into public.standard_recipes (
    id, name, recipe_type, production_area_id, active, estimated_cost, recipe_current_cost
  ) values
    (v_recipe_a, 'Receta Caprichosa test', 'final_product', v_area, true, 40, 40),
    (v_recipe_b, 'Receta Hawaiana test', 'final_product', v_area, true, 20, 20)
  on conflict (id) do update
    set estimated_cost = excluded.estimated_cost,
        recipe_current_cost = excluded.recipe_current_cost,
        production_area_id = excluded.production_area_id,
        active = true,
        recipe_type = 'final_product';

  insert into public.pos_products (
    id, name, price, active, product_type, production_ready, production_area_id, is_test_item, allow_half_and_half
  ) values
    (v_pizza_a, 'Caprichosa', 0, true, 'pizza', true, v_area, true, true),
    (v_pizza_b, 'Hawaiana', 0, true, 'pizza', true, v_area, true, false)
  on conflict (id) do update
    set name = excluded.name,
        active = true,
        product_type = 'pizza',
        production_area_id = excluded.production_area_id,
        is_test_item = true,
        allow_half_and_half = excluded.allow_half_and_half;

  insert into public.pos_product_variants (
    id, product_id, name, size, price, recipe_id, is_active, sort_order, production_area_id
  ) values
    (v_var_grande, v_pizza_a, 'Caprichosa', 'grande', 160, v_recipe_a, true, 2, v_area),
    (v_var_personal, v_pizza_a, 'Caprichosa', 'personal', 65, v_recipe_a, true, 0, v_area),
    (v_var_b, v_pizza_b, 'Hawaiana', 'grande', 180, v_recipe_b, true, 2, v_area)
  on conflict (id) do update
    set price = excluded.price,
        recipe_id = excluded.recipe_id,
        is_active = true,
        size = excluded.size;

  insert into public.pos_product_modifiers (
    id, product_id, name, modifier_type, price_delta, is_active, sort_order
  ) values (
    v_mod, v_pizza_a, 'Extra queso test', 'extra', 15, true, 0
  ) on conflict (id) do update set price_delta = 15, is_active = true;

  v_resolved := public.resolve_pos_pizza_half(v_pizza_a, v_var_grande, v_pizza_b);
  return query select 'price_is_max'::text,
    (v_resolved ->> 'base_price')::numeric = 180
      and v_resolved ->> 'product_name' = 'Caprichosa / Hawaiana - Grande'
      and (v_resolved #>> '{half_and_half,food_cost}')::numeric = 30,
    coalesce(v_resolved ->> 'product_name', '') || ' base ' || coalesce(v_resolved ->> 'base_price', '');

  begin
    perform public.resolve_pos_pizza_half(v_pizza_a, v_var_grande, v_pizza_a);
    return query select 'reject_same_pizza'::text, false, 'debio fallar'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'reject_same_pizza'::text,
      v_err = 'La segunda mitad debe ser otra pizza.',
      v_err;
  end;

  begin
    perform public.resolve_pos_pizza_half(v_pizza_a, v_var_personal, v_pizza_b);
    return query select 'reject_missing_size'::text, false, 'debio fallar'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'reject_missing_size'::text,
      v_err = 'La otra pizza no tiene ese tamaño activo.',
      v_err;
  end;

  begin
    update public.pos_products set allow_half_and_half = false where id = v_pizza_a;
    perform public.resolve_pos_pizza_half(v_pizza_a, v_var_grande, v_pizza_b);
    return query select 'reject_flag_off'::text, false, 'debio fallar'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'reject_flag_off'::text,
      v_err = 'Esta pizza no permite mitad y mitad.',
      v_err;
  end;

  begin
    update public.pos_product_variants set recipe_id = null where id = v_var_b;
    update public.pos_products
    set inventory_tracking_enabled = true, recipe_required_for_sale = true
    where id = v_pizza_b;
    perform public.resolve_pos_pizza_half(v_pizza_a, v_var_grande, v_pizza_b);
    return query select 'reject_missing_recipe'::text, false, 'debio fallar'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'reject_missing_recipe'::text,
      v_err = 'La mitad seleccionada no tiene receta para ese tamaño.',
      v_err;
  end;

  v_pricing := public.station_pos_compute_line_item_pricing(
    v_pizza_a, v_var_grande, jsonb_build_array(v_mod), '{}'::jsonb, v_pizza_b
  );
  return query select 'station_price_max_plus_extra'::text,
    (v_pricing ->> 'unit_price')::numeric = 195
      and v_pricing ->> 'product_name' = 'Caprichosa / Hawaiana - Grande',
    coalesce(v_pricing ->> 'unit_price', '') || ' ' || coalesce(v_pricing ->> 'product_name', '');

  v_pricing := public.station_pos_compute_line_item_pricing(
    v_pizza_a, v_var_grande, jsonb_build_array(v_mod), '{}'::jsonb
  );
  return query select 'station_whole_pizza_unchanged'::text,
    (v_pricing ->> 'unit_price')::numeric = 175,
    coalesce(v_pricing ->> 'unit_price', '');

  insert into public.pos_orders (table_id, table_name, status)
  values ('half-test-211', 'Mesa half', 'open')
  returning id into v_order;

  begin
    insert into public.pos_order_items (
      order_id, product_id, product_name, quantity, unit_price, total_price,
      product_variant_id, selected_size, half_product_id, production_area_id, is_test_item, status
    ) values (
      v_order, v_pizza_a, 'tmp', 1, 160, 160,
      v_var_grande, 'grande', v_pizza_b, v_area, true, 'draft'
    );
    return query select 'reject_price_below_max'::text, false, 'debio fallar'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'reject_price_below_max'::text,
      v_err = 'El precio debe ser el de la pizza más cara.',
      v_err;
  end;

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    product_variant_id, selected_size, half_product_id, production_area_id, is_test_item, status
  ) values (
    v_order, v_pizza_a, 'tmp', 1, 195, 195,
    v_var_grande, 'grande', v_pizza_b, v_area, true, 'draft'
  )
  returning * into v_item;

  select coalesce(array_agg(portion.factor order by portion.factor), '{}'),
         coalesce(array_agg(portion.recipe_id order by portion.recipe_id), '{}')
  into v_factors, v_recipes
  from public.pos_order_item_recipe_portions(v_item) portion;

  return query select 'line_name_and_portions'::text,
    v_item.product_name = 'Caprichosa / Hawaiana - Grande'
      and v_item.half_product_id = v_pizza_b
      and (v_item.half_and_half ->> 'price_rule') = 'max'
      and v_factors = array[0.5, 0.5]::numeric[]
      and v_recipes @> array[v_recipe_a, v_recipe_b]::uuid[],
    coalesce(v_item.product_name, '') || ' factors ' || coalesce(v_factors::text, '');

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, product_variant_id, selected_size, production_area_id, is_test_item, status
  ) values (
    v_order, v_pizza_a, 'Caprichosa - Grande', 1, 160, 160,
    v_recipe_a, v_var_grande, 'grande', v_area, true, 'draft'
  )
  returning * into v_item;

  select coalesce(array_agg(portion.factor), '{}')
  into v_factors
  from public.pos_order_item_recipe_portions(v_item) portion;

  return query select 'whole_pizza_factor_one'::text,
    v_factors = array[1]::numeric[] and v_item.half_and_half is null,
    coalesce(v_factors::text, '');
exception
  when others then
    get stacked diagnostics v_err = message_text;
    return query select 'runtime_exception'::text, false, v_err;
end;
$$;

revoke all on function public.test_pos_pizza_half_and_half_212() from public, anon, authenticated;
grant execute on function public.test_pos_pizza_half_and_half_212() to service_role;

select scenario, passed, detail
from public.test_pos_pizza_half_and_half_212()
order by case when not passed then 0 else 1 end, scenario;

select count(*) as total,
  count(*) filter (where passed) as passed_total,
  count(*) filter (where not passed) as failed_total
from public.test_pos_pizza_half_and_half_212();

drop function if exists public.test_pos_pizza_half_and_half_212();
rollback;
