-- Local proof for extra portions. Rolls back. Not a migration.
-- Do not apply it to Stage or production.
--
-- Two Q65 salads. One has two portions of chicken at Q9.96. The other has none.
-- Expected total Q149.92. KDS shows "+2 porciones de pollo" on one salad.
-- Base lettuce is 100 g per plate and is not divided by yield: two plates = 200 g.
-- Chicken recipe is 1000 g with yield 10: one portion is 100 g, two portions = 200 g.
-- A line with two plates multiplies that consumption by the line units.

begin;

create or replace function public.test_pos_extra_portions_226()
returns table (scenario text, passed boolean, detail text)
language plpgsql
as $$
declare
  v_area text := 'cocina-222';
  v_lechuga uuid := '22200000-0000-4000-8000-000000000001';
  v_pollo uuid := '22200000-0000-4000-8000-000000000002';
  v_recipe_base uuid := '22200000-0000-4000-8000-000000000011';
  v_recipe_chicken uuid := '22200000-0000-4000-8000-000000000012';
  v_recipe_other uuid := '22200000-0000-4000-8000-000000000013';
  v_salad uuid := '22200000-0000-4000-8000-000000000021';
  v_group uuid := '22200000-0000-4000-8000-000000000041';
  v_choice uuid := '22200000-0000-4000-8000-000000000042';
  v_choice_other uuid := '22200000-0000-4000-8000-000000000043';
  v_order_classic uuid := '22200000-0000-4000-8000-000000000051';
  v_order_station uuid := '22200000-0000-4000-8000-000000000052';
  v_order_units uuid := '22200000-0000-4000-8000-000000000053';
  v_order_history uuid := '22200000-0000-4000-8000-000000000054';
  v_operator uuid := '21200000-0000-4000-8000-0000000000aa';
  v_line_chicken uuid;
  v_line_plain uuid;
  v_line_units uuid;
  v_line_history uuid;
  v_added jsonb;
  v_unit numeric;
  v_total numeric;
  v_qty numeric;
  v_portions integer;
  v_labels integer;
  v_other_labels integer;
  v_err text;
  v_payload jsonb;
  v_max integer;
begin
  insert into public.areas (id, name, type, is_production_area, active)
  values (v_area, 'Cocina porciones', 'produccion', true, true);

  insert into public.inventory_items (id, name, base_unit, active, cost_per_base_unit) values
    (v_lechuga, 'Lechuga porciones', 'g', true, 0.02),
    (v_pollo, 'Pollo porciones', 'g', true, 0.08);

  insert into public.area_inventory (item_id, area_id, quantity)
  select id, v_area, 100000 from public.inventory_items
  where id in (v_lechuga, v_pollo);

  insert into public.standard_recipes (
    id, name, recipe_type, production_area_id, yield_quantity, yield_unit, estimated_cost, active
  ) values
    (v_recipe_base, 'Ensalada base 100 g', 'final_product', v_area, 1, 'porcion', 20, true),
    (v_recipe_chicken, 'Pollo extra 1000 g', 'final_product', v_area, 10, 'porcion', 80, true),
    (v_recipe_other, 'Pan extra', 'final_product', v_area, 1, 'porcion', 4, true);

  insert into public.recipe_ingredients (recipe_id, inventory_item_id, ingredient_name, quantity, unit) values
    (v_recipe_base, v_lechuga, 'Lechuga porciones', 100, 'g'),
    (v_recipe_chicken, v_pollo, 'Pollo porciones', 1000, 'g'),
    (v_recipe_other, v_lechuga, 'Lechuga porciones', 10, 'g');

  insert into public.pos_products (
    id, name, price, recipe_id, production_area_id, active, production_ready,
    product_type, is_test_item, inventory_tracking_enabled, recipe_status
  ) values (
    v_salad, 'Ensalada del Huerto prueba', 65, v_recipe_base, v_area, true, true,
    'simple', false, true, 'active'
  );

  insert into public.pos_extra_groups (
    id, name, required, selection_mode, min_selections, max_selections, is_active
  ) values (
    v_group, 'Proteina', false, 'multiple', 0, 1, true
  );

  insert into public.pos_extra_choices (id, group_id, name, price, recipe_id, is_active) values
    (v_choice, v_group, 'Pollo', 9.96, v_recipe_chicken, true),
    (v_choice_other, v_group, 'Pan', 4, v_recipe_other, true);

  insert into public.pos_product_extra_groups (product_id, group_id)
  values (v_salad, v_group);

  select max_portions into v_max from public.pos_extra_choices where id = v_choice;
  return query select 'existing_extra_keeps_one_portion'::text, v_max = 1, 'max ' || coalesce(v_max, -1)::text;

  insert into public.pos_orders (id, table_name, status) values
    (v_order_classic, 'Mesa clasica', 'open'),
    (v_order_station, 'Mesa estacion', 'open'),
    (v_order_units, 'Mesa unidades', 'open'),
    (v_order_history, 'Mesa historica', 'open');

  begin
    insert into public.pos_order_items (
      order_id, product_id, product_name, quantity, unit_price, total_price,
      recipe_id, production_area_id, production_ready, selected_extras, status
    ) values (
      v_order_classic, v_salad, 'Ensalada del Huerto prueba', 1, 1, 1,
      null, v_area, true,
      jsonb_build_array(jsonb_build_object('choice_id', v_choice, 'quantity', 2)),
      'draft'
    );
    return query select 'quantity_above_max_rejected'::text, false, 'debio rechazar 2 porciones'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'quantity_above_max_rejected'::text,
      v_err = 'Seleccion de extras invalida.', v_err;
  end;

  begin
    insert into public.pos_order_items (
      order_id, product_id, product_name, quantity, unit_price, total_price,
      recipe_id, production_area_id, production_ready, selected_extras, status
    ) values (
      v_order_classic, v_salad, 'Ensalada del Huerto prueba', 1, 1, 1,
      null, v_area, true,
      jsonb_build_array(jsonb_build_object('choice_id', v_choice, 'quantity', 1.5)),
      'draft'
    );
    return query select 'fractional_quantity_rejected'::text, false, 'debio rechazar 1.5'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'fractional_quantity_rejected'::text,
      v_err = 'Seleccion de extras invalida.', v_err;
  end;

  update public.pos_extra_choices set max_portions = 4 where id = v_choice;

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, selected_extras, status
  ) values (
    v_order_classic, v_salad, 'Ensalada del Huerto prueba', 1, 1, 1,
    null, v_area, true,
    jsonb_build_array(jsonb_build_object('choice_id', v_choice, 'quantity', 2)),
    'draft'
  ) returning id into v_line_chicken;

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, status
  ) values (
    v_order_classic, v_salad, 'Ensalada del Huerto prueba', 1, 65, 65,
    v_recipe_base, v_area, true, 'draft'
  ) returning id into v_line_plain;

  select unit_price, (selected_extras -> 0 ->> 'quantity')::integer,
    (selected_extras -> 0 ->> 'price')::numeric
  into v_unit, v_portions, v_qty
  from public.pos_order_items where id = v_line_chicken;
  return query select 'classic_double_chicken_price'::text,
    v_unit = 84.92 and v_portions = 2 and v_qty = 9.96,
    'unit ' || v_unit::text || ' porciones ' || coalesce(v_portions, -1)::text;

  select sum(total_price) into v_total
  from public.pos_order_items where order_id = v_order_classic;
  return query select 'classic_two_salads_total'::text, v_total = 149.92, 'total ' || v_total::text;

  update public.pos_order_items
  set selected_extras = '[]'::jsonb
  where id = v_line_chicken and status = 'draft';
  select unit_price, coalesce(jsonb_array_length(selected_extras), 0)
  into v_unit, v_portions
  from public.pos_order_items where id = v_line_chicken;
  return query select 'classic_remove_extra'::text,
    v_unit = 65 and v_portions = 0,
    'unit ' || v_unit::text || ' extras ' || coalesce(v_portions, -1)::text;

  update public.pos_order_items
  set selected_extras = jsonb_build_array(jsonb_build_object('choice_id', v_choice, 'quantity', 2))
  where id = v_line_chicken and status = 'draft';

  select unit_price, (selected_extras -> 0 ->> 'quantity')::integer,
    (selected_extras -> 0 ->> 'choice_name')
  into v_unit, v_portions, v_err
  from public.pos_order_items where id = v_line_chicken;
  return query select 'classic_reopen_draft_keeps_quantity'::text,
    v_unit = 84.92 and v_portions = 2 and v_err = 'Pollo',
    'unit ' || v_unit::text || ' porciones ' || coalesce(v_portions, -1)::text || ' ' || coalesce(v_err, '');

  begin
    update public.pos_order_items
    set selected_extras = jsonb_build_array(
      jsonb_build_object('choice_id', v_choice, 'quantity', 2),
      jsonb_build_object('choice_id', v_choice_other, 'quantity', 1)
    )
    where id = v_line_chicken and status = 'draft';
    return query select 'group_choice_limit_stays_separate'::text, false, 'debio rechazar la segunda opcion'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'group_choice_limit_stays_separate'::text,
      v_err = 'Seleccion de extras invalida.', v_err;
  end;

  select (selected_extras -> 0 ->> 'quantity')::integer into v_portions
  from public.pos_order_items where id = v_line_chicken;
  return query select 'failed_second_choice_keeps_double_chicken'::text,
    v_portions = 2, 'porciones ' || coalesce(v_portions, -1)::text;

  perform public.send_pos_order_to_production(v_order_classic);

  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements
  where source_id = v_order_classic::text and item_id = v_lechuga;
  return query select 'classic_lettuce_200g'::text, v_qty = 200, 'lechuga ' || v_qty::text;

  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements
  where source_id = v_order_classic::text and item_id = v_pollo;
  return query select 'classic_chicken_200g'::text, v_qty = 200, 'pollo ' || v_qty::text;

  select count(*) into v_labels
  from public.production_ticket_items pti
  cross join lateral jsonb_array_elements(coalesce(pti.modifiers, '[]'::jsonb)) elem
  where pti.order_item_id = v_line_chicken::text
    and elem = to_jsonb('+2 porciones de pollo'::text);
  select count(*) into v_other_labels
  from public.production_ticket_items pti
  cross join lateral jsonb_array_elements(coalesce(pti.modifiers, '[]'::jsonb)) elem
  where pti.order_item_id = v_line_plain::text
    and elem = to_jsonb('+2 porciones de pollo'::text);
  return query select 'classic_kds_label_on_one_salad'::text,
    v_labels = 1 and v_other_labels = 0,
    'etiqueta ' || coalesce(v_labels, -1)::text || ' en la otra ' || coalesce(v_other_labels, -1)::text;

  begin
    update public.pos_order_items
    set selected_extras = jsonb_build_array(jsonb_build_object('choice_id', v_choice, 'quantity', 1))
    where id = v_line_chicken;
    return query select 'sent_line_stays_frozen'::text, false, 'debio congelar la linea enviada'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'sent_line_stays_frozen'::text,
      v_err = 'La seleccion de extras guardada no cambia si el catalogo cambia.', v_err;
  end;

  v_added := public.add_station_pos_order_item(
    'token', v_order_station, v_salad, 1, '', null, '[]'::jsonb, '{}'::jsonb,
    '22200000-0000-4000-8000-000000000061',
    jsonb_build_array(jsonb_build_object('choice_id', v_choice, 'quantity', 2))
  );
  v_line_chicken := (v_added ->> 'item_id')::uuid;
  v_added := public.add_station_pos_order_item(
    'token', v_order_station, v_salad, 1, '', null, '[]'::jsonb, '{}'::jsonb,
    '22200000-0000-4000-8000-000000000062', '[]'::jsonb
  );
  v_line_plain := (v_added ->> 'item_id')::uuid;

  select sum(total_price) into v_total from public.pos_order_items where order_id = v_order_station;
  select unit_price, (selected_extras -> 0 ->> 'quantity')::integer
  into v_unit, v_portions
  from public.pos_order_items where id = v_line_chicken;
  return query select 'station_two_salads_total'::text,
    v_total = 149.92 and v_unit = 84.92 and v_portions = 2,
    'total ' || v_total::text || ' unit ' || v_unit::text;

  perform public.send_pos_order_to_production_for_operator(v_order_station, v_operator);

  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements
  where source_id = v_order_station::text and item_id = v_lechuga;
  return query select 'station_lettuce_200g'::text, v_qty = 200, 'lechuga ' || v_qty::text;
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements
  where source_id = v_order_station::text and item_id = v_pollo;
  return query select 'station_chicken_200g'::text, v_qty = 200, 'pollo ' || v_qty::text;

  select count(*) into v_labels
  from public.production_ticket_items pti
  cross join lateral jsonb_array_elements(coalesce(pti.modifiers, '[]'::jsonb)) elem
  where pti.order_item_id = v_line_chicken::text
    and elem = to_jsonb('+2 porciones de pollo'::text);
  select count(*) into v_other_labels
  from public.production_ticket_items pti
  cross join lateral jsonb_array_elements(coalesce(pti.modifiers, '[]'::jsonb)) elem
  where pti.order_item_id = v_line_plain::text
    and elem = to_jsonb('+2 porciones de pollo'::text);
  return query select 'station_kds_label_on_one_salad'::text,
    v_labels = 1 and v_other_labels = 0,
    'etiqueta ' || coalesce(v_labels, -1)::text || ' en la otra ' || coalesce(v_other_labels, -1)::text;

  v_added := public.add_station_pos_order_item(
    'token', v_order_units, v_salad, 2, '', null, '[]'::jsonb, '{}'::jsonb,
    '22200000-0000-4000-8000-000000000063',
    jsonb_build_array(jsonb_build_object('choice_id', v_choice, 'quantity', 2))
  );
  v_line_units := (v_added ->> 'item_id')::uuid;
  perform public.send_pos_order_to_production_for_operator(v_order_units, v_operator);
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements
  where source_id = v_order_units::text and item_id = v_lechuga;
  return query select 'line_units_multiply_lettuce'::text, v_qty = 200, 'lechuga ' || v_qty::text;
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements
  where source_id = v_order_units::text and item_id = v_pollo;
  return query select 'line_units_multiply_chicken'::text, v_qty = 400, 'pollo ' || v_qty::text;

  alter table public.pos_order_items disable trigger pos_order_items_freeze_simple_extras;
  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, selected_extras, status
  ) values (
    v_order_history, v_salad, 'Ensalada del Huerto prueba', 1, 74.96, 74.96,
    v_recipe_base, v_area, true,
    jsonb_build_array(jsonb_build_object(
      'choice_id', v_choice, 'choice_name', 'Pollo', 'price', 9.96, 'recipe_id', v_recipe_chicken
    )),
    'draft'
  ) returning id into v_line_history;
  alter table public.pos_order_items enable trigger pos_order_items_freeze_simple_extras;

  select coalesce(sum(quantity), -1) into v_qty
  from public.pos_send_consumption(v_order_history, null)
  where item_id = v_pollo;
  return query select 'historical_line_without_quantity_is_one_portion'::text,
    v_qty = 100, 'pollo ' || v_qty::text;

  select public.list_station_pos_extra_groups('token', array[v_salad]) into v_payload;
  select (choice ->> 'max_portions')::integer into v_max
  from jsonb_array_elements(v_payload) row_data
  cross join lateral jsonb_array_elements(row_data -> 'group' -> 'choices') choice
  where choice ->> 'name' = 'Pollo';
  return query select 'station_catalog_returns_max_portions'::text,
    v_max = 4, 'max ' || coalesce(v_max, -1)::text;
end;
$$;

create temporary table extras_226_results as
select * from public.test_pos_extra_portions_226();

select scenario, passed, detail
from extras_226_results
order by case when not passed then 0 else 1 end, scenario;

do $$
declare
  v_failed text;
begin
  select string_agg(scenario || ': ' || detail, E'\n' order by scenario)
  into v_failed
  from extras_226_results
  where not passed;

  if v_failed is not null then
    raise exception '%', v_failed;
  end if;
end $$;

rollback;
