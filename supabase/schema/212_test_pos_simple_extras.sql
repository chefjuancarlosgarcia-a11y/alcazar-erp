-- Local proof for simple-dish extras. Runs against the bootstrap database and rolls back.
-- Not a production migration. Do not apply it to Stage or production.
--
-- Pending on Stage, unread from this repo: the real Ensalada del Huerto card,
-- its base recipe and yield, the inventory deduction mode, and whether the floor
-- sells it from classic POS or station POS.
--
-- A saved extra keeps its name, price and recipe id. Send checks that saved
-- recipe again. A paused recipe or one that lost its ingredients rejects the
-- whole order before tickets or inventory movements. A still-valid recipe uses
-- the ingredients and yield current at send time and keeps the saved price.

begin;

create or replace function public.test_pos_simple_extras_212()
returns table (scenario text, passed boolean, detail text)
language plpgsql
as $$
declare
  v_area text := 'cocina-212';
  v_lechuga uuid := '21200000-0000-4000-8000-000000000001';
  v_pollo uuid := '21200000-0000-4000-8000-000000000002';
  v_sal uuid := '21200000-0000-4000-8000-000000000003';
  v_mezcla uuid := '21200000-0000-4000-8000-000000000004';
  v_masa uuid := '21200000-0000-4000-8000-000000000005';
  v_salsa uuid := '21200000-0000-4000-8000-000000000006';
  v_recipe_base uuid := '21200000-0000-4000-8000-000000000011';
  v_recipe_chicken uuid := '21200000-0000-4000-8000-000000000012';
  v_recipe_yield uuid := '21200000-0000-4000-8000-000000000013';
  v_recipe_pizza uuid := '21200000-0000-4000-8000-000000000014';
  v_recipe_wings uuid := '21200000-0000-4000-8000-000000000015';
  v_recipe_invalid uuid := '21200000-0000-4000-8000-000000000016';
  v_recipe_other uuid := '21200000-0000-4000-8000-000000000017';
  v_recipe_stale uuid := '21200000-0000-4000-8000-000000000018';
  v_recipe_pause uuid := '21200000-0000-4000-8000-000000000019';
  v_recipe_bare uuid := '21200000-0000-4000-8000-00000000001a';
  v_recipe_yield_live uuid := '21200000-0000-4000-8000-00000000001b';
  v_salad uuid := '21200000-0000-4000-8000-000000000021';
  v_yield_product uuid := '21200000-0000-4000-8000-000000000022';
  v_pizza uuid := '21200000-0000-4000-8000-000000000023';
  v_wings uuid := '21200000-0000-4000-8000-000000000024';
  v_soup uuid := '21200000-0000-4000-8000-000000000025';
  v_variant uuid := '21200000-0000-4000-8000-000000000031';
  v_modifier uuid := '21200000-0000-4000-8000-000000000032';
  v_option_group uuid := '21200000-0000-4000-8000-000000000033';
  v_option_choice uuid := '21200000-0000-4000-8000-000000000034';
  v_group uuid := '21200000-0000-4000-8000-000000000041';
  v_choice_chicken uuid := '21200000-0000-4000-8000-000000000042';
  v_choice_bread uuid := '21200000-0000-4000-8000-000000000043';
  v_choice_invalid uuid := '21200000-0000-4000-8000-000000000044';
  v_choice_stale uuid := '21200000-0000-4000-8000-000000000045';
  v_choice_pause uuid := '21200000-0000-4000-8000-000000000046';
  v_choice_bare uuid := '21200000-0000-4000-8000-000000000047';
  v_choice_yield_live uuid := '21200000-0000-4000-8000-000000000048';
  v_order_classic uuid := '21200000-0000-4000-8000-000000000051';
  v_order_station uuid := '21200000-0000-4000-8000-000000000052';
  v_order_qty2 uuid := '21200000-0000-4000-8000-000000000053';
  v_order_strict uuid := '21200000-0000-4000-8000-000000000054';
  v_order_live uuid := '21200000-0000-4000-8000-000000000055';
  v_order_yield uuid := '21200000-0000-4000-8000-000000000056';
  v_order_pizza uuid := '21200000-0000-4000-8000-000000000057';
  v_order_wings uuid := '21200000-0000-4000-8000-000000000058';
  v_order_pause_classic uuid := '21200000-0000-4000-8000-000000000071';
  v_order_pause_station uuid := '21200000-0000-4000-8000-000000000072';
  v_order_bare_classic uuid := '21200000-0000-4000-8000-000000000073';
  v_order_bare_station uuid := '21200000-0000-4000-8000-000000000074';
  v_order_yield_classic uuid := '21200000-0000-4000-8000-000000000075';
  v_order_yield_station uuid := '21200000-0000-4000-8000-000000000076';
  v_order_role_classic uuid := '21200000-0000-4000-8000-000000000077';
  v_order_role_station uuid := '21200000-0000-4000-8000-000000000078';
  v_operator uuid := '21200000-0000-4000-8000-0000000000aa';
  v_pricing jsonb;
  v_added jsonb;
  v_line_id uuid;
  v_total numeric;
  v_qty numeric;
  v_moves integer;
  v_moves_after integer;
  v_err text;
  v_unit numeric;
  v_recipe uuid;
  v_snapshot_price numeric;
  v_snapshot_recipe uuid;
  v_open text;
  v_drafts integer;
  v_tickets integer;
begin
  insert into public.areas (id, name, type, is_production_area, active)
  values (v_area, 'Cocina prueba', 'produccion', true, true);

  insert into public.inventory_items (id, name, base_unit, active, cost_per_base_unit) values
    (v_lechuga, 'Lechuga prueba', 'porcion', true, 5),
    (v_pollo, 'Pollo prueba', 'g', true, 0.08),
    (v_sal, 'Sal prueba', 'g', true, 0.01),
    (v_mezcla, 'Mezcla prueba', 'g', true, 0.02),
    (v_masa, 'Masa prueba', 'g', true, 0.05),
    (v_salsa, 'Salsa prueba', 'g', true, 0.04);

  insert into public.area_inventory (item_id, area_id, quantity)
  select id, v_area, 100000 from public.inventory_items;

  insert into public.standard_recipes (id, name, recipe_type, production_area_id, yield_quantity, yield_unit, estimated_cost, active) values
    (v_recipe_base, 'Ensalada base prueba', 'final_product', v_area, 1, 'porcion', 20, true),
    (v_recipe_chicken, 'Pollo extra prueba', 'final_product', v_area, 10, 'porcion', 80, true),
    (v_recipe_yield, 'Base rendimiento alto', 'final_product', v_area, 10, 'porcion', 30, true),
    (v_recipe_pizza, 'Pizza mediana prueba', 'final_product', v_area, 4, 'porcion', 40, true),
    (v_recipe_wings, 'Alitas sabor prueba', 'final_product', v_area, 3, 'porcion', 15, true),
    (v_recipe_invalid, 'Extra sin receta', 'final_product', v_area, 1, 'porcion', 1, false),
    (v_recipe_other, 'Otra receta', 'final_product', v_area, 10, 'porcion', 10, true),
    (v_recipe_stale, 'Receta que se apaga', 'final_product', v_area, 1, 'porcion', 5, true),
    (v_recipe_pause, 'Pollo que se pausa', 'final_product', v_area, 10, 'porcion', 80, true),
    (v_recipe_bare, 'Pollo que pierde insumos', 'final_product', v_area, 10, 'porcion', 80, true),
    (v_recipe_yield_live, 'Pollo con rendimiento vivo', 'final_product', v_area, 10, 'porcion', 80, true);

  insert into public.recipe_ingredients (recipe_id, inventory_item_id, ingredient_name, quantity, unit) values
    (v_recipe_base, v_lechuga, 'Lechuga prueba', 1, 'porcion'),
    (v_recipe_base, v_sal, 'Sal prueba', 2, 'g'),
    (v_recipe_chicken, v_pollo, 'Pollo prueba', 1000, 'g'),
    (v_recipe_chicken, v_sal, 'Sal prueba', 50, 'g'),
    (v_recipe_yield, v_mezcla, 'Mezcla prueba', 1000, 'g'),
    (v_recipe_pizza, v_masa, 'Masa prueba', 200, 'g'),
    (v_recipe_wings, v_salsa, 'Salsa prueba', 30, 'g'),
    (v_recipe_invalid, v_lechuga, 'Lechuga prueba', 1, 'porcion'),
    (v_recipe_other, v_mezcla, 'Mezcla prueba', 9999, 'g'),
    (v_recipe_stale, v_lechuga, 'Lechuga prueba', 1, 'porcion'),
    (v_recipe_pause, v_pollo, 'Pollo prueba', 1000, 'g'),
    (v_recipe_bare, v_pollo, 'Pollo prueba', 1000, 'g'),
    (v_recipe_yield_live, v_pollo, 'Pollo prueba', 1000, 'g');

  insert into public.pos_products (
    id, name, price, recipe_id, production_area_id, active, production_ready,
    product_type, is_test_item, inventory_tracking_enabled, recipe_status
  ) values
    (v_salad, 'Ensalada del Huerto prueba', 65, v_recipe_base, v_area, true, true, 'simple', false, true, 'active'),
    (v_yield_product, 'Base rendimiento alto', 40, v_recipe_yield, v_area, true, true, 'simple', false, true, 'active'),
    (v_pizza, 'Pizza prueba', 0, null, v_area, true, true, 'pizza', false, true, 'active'),
    (v_wings, 'Alitas prueba', 10, null, v_area, true, true, 'configurable', false, true, 'active'),
    (v_soup, 'Sopa prueba', 30, v_recipe_base, v_area, true, true, 'simple', false, true, 'active');

  insert into public.pos_product_variants (id, product_id, name, size, price, recipe_id, production_area_id, is_active)
  values (v_variant, v_pizza, 'Mediana', 'mediana', 89, v_recipe_pizza, v_area, true);

  insert into public.pos_product_modifiers (id, product_id, name, modifier_type, price_delta, is_active)
  values (v_modifier, v_pizza, 'Extra queso', 'extra', 12, true);

  insert into public.pos_option_groups (id, product_id, name, required, selection_mode, min_selections, max_selections, is_active)
  values (v_option_group, v_wings, 'Sabor', true, 'single', 1, 1, true);

  insert into public.pos_option_choices (id, group_id, name, price_mode, price, recipe_id, is_active)
  values (v_option_choice, v_option_group, 'BBQ', 'delta', 5, v_recipe_wings, true);

  insert into public.pos_extra_groups (id, name, required, selection_mode, min_selections, max_selections, is_active)
  values (v_group, 'Proteina de prueba', false, 'single', 0, 1, true);

  insert into public.pos_extra_choices (id, group_id, name, price, recipe_id, is_active) values
    (v_choice_chicken, v_group, 'Pollo de prueba', 10, v_recipe_chicken, true),
    (v_choice_bread, v_group, 'Pan de prueba', 4, v_recipe_other, true),
    (v_choice_invalid, v_group, 'Sin receta', 3, v_recipe_invalid, false),
    (v_choice_stale, v_group, 'Se apaga', 6, v_recipe_stale, true),
    (v_choice_pause, v_group, 'Pollo pausado', 10, v_recipe_pause, true),
    (v_choice_bare, v_group, 'Pollo sin insumos', 10, v_recipe_bare, true),
    (v_choice_yield_live, v_group, 'Pollo rendimiento', 10, v_recipe_yield_live, true);

  insert into public.pos_product_extra_groups (product_id, group_id)
  values (v_salad, v_group);

  return query select 'portion_cost_independent'::text,
    public.pos_extra_choice_portion_cost(v_choice_chicken) = 8
      and (select price from public.pos_extra_choices where id = v_choice_chicken) = 10,
    'costo por porcion 80/10=8; precio de venta 10'::text;

  begin
    insert into public.pos_extra_choices (group_id, name, price, recipe_id, is_active)
    values (v_group, 'No se activa', 1, v_recipe_invalid, true);
    return query select 'invalid_recipe_cannot_activate'::text, false, 'debio rechazar la activacion'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'invalid_recipe_cannot_activate'::text, v_err = 'Extra sin receta valida.', v_err;
  end;

  begin
    insert into public.pos_product_extra_groups (product_id, group_id)
    values (v_pizza, v_group);
    return query select 'pizza_cannot_take_extra_group'::text, false, 'debio rechazar la asignacion'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'pizza_cannot_take_extra_group'::text,
      v_err = 'Los extras con receta solo se asignan a platillos simples.', v_err;
  end;

  v_pricing := public.station_pos_compute_line_item_pricing(
    v_salad, null, '[]'::jsonb, '{}'::jsonb,
    jsonb_build_array(jsonb_build_object('choice_id', v_choice_chicken))
  );
  return query select 'station_salad_extra_price'::text,
    (v_pricing ->> 'unit_price')::numeric = 75
      and (v_pricing ->> 'recipe_id')::uuid = v_recipe_base
      and (v_pricing ->> 'product_name') = 'Ensalada del Huerto prueba'
      and (v_pricing -> 'selected_extras' -> 0 ->> 'choice_name') = 'Pollo de prueba'
      and (v_pricing -> 'selected_extras' -> 0 ->> 'price')::numeric = 10
      and (v_pricing -> 'selected_extras' -> 0 ->> 'recipe_id')::uuid = v_recipe_chicken,
    coalesce(v_pricing ->> 'unit_price', 'null') || ' recipe ' || coalesce(v_pricing ->> 'recipe_id', 'null');

  v_pricing := public.station_pos_compute_line_item_pricing(
    v_pizza, v_variant, jsonb_build_array(v_modifier), '{}'::jsonb
  );
  return query select 'pizza_price_unchanged'::text,
    (v_pricing ->> 'unit_price')::numeric = 101
      and (v_pricing ->> 'recipe_id')::uuid = v_recipe_pizza
      and coalesce(v_pricing -> 'selected_extras', '[]'::jsonb) = '[]'::jsonb,
    coalesce(v_pricing ->> 'unit_price', 'null');

  v_pricing := public.station_pos_compute_line_item_pricing(
    v_wings, null, '[]'::jsonb, jsonb_build_object(v_option_group::text, v_option_choice::text)
  );
  return query select 'wings_price_and_recipe_unchanged'::text,
    (v_pricing ->> 'unit_price')::numeric = 15
      and (v_pricing ->> 'recipe_id')::uuid = v_recipe_wings,
    coalesce(v_pricing ->> 'unit_price', 'null') || ' recipe ' || coalesce(v_pricing ->> 'recipe_id', 'null');

  begin
    perform public.station_pos_compute_line_item_pricing(
      v_pizza, v_variant, '[]'::jsonb, '{}'::jsonb,
      jsonb_build_array(jsonb_build_object('choice_id', v_choice_chicken))
    );
    return query select 'pizza_rejects_recipe_extra'::text, false, 'debio rechazar el extra'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'pizza_rejects_recipe_extra'::text,
      v_err = 'Los extras con receta solo aplican a platillos simples.', v_err;
  end;

  begin
    perform public.pos_resolve_simple_extras(
      v_salad,
      jsonb_build_array(
        jsonb_build_object('choice_id', v_choice_chicken),
        jsonb_build_object('choice_id', v_choice_bread)
      )
    );
    return query select 'max_selections'::text, false, 'debio rechazar dos extras'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'max_selections'::text, v_err = 'Seleccion de extras invalida.', v_err;
  end;

  begin
    perform public.pos_resolve_simple_extras(
      v_soup, jsonb_build_array(jsonb_build_object('choice_id', v_choice_chicken))
    );
    return query select 'extra_must_belong_to_product'::text, false, 'debio rechazar el extra'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'extra_must_belong_to_product'::text,
      v_err = 'El extra no pertenece a este platillo.', v_err;
  end;

  insert into public.pos_orders (id, table_name, status) values
    (v_order_classic, 'Mesa clasica', 'open'),
    (v_order_station, 'Mesa estacion', 'open'),
    (v_order_qty2, 'Mesa doble', 'open'),
    (v_order_strict, 'Mesa estricta', 'open'),
    (v_order_live, 'Mesa receta viva', 'open'),
    (v_order_yield, 'Mesa rendimiento', 'open'),
    (v_order_pizza, 'Mesa pizza', 'open'),
    (v_order_wings, 'Mesa alitas', 'open'),
    (v_order_pause_classic, 'Mesa pausa clasica', 'open'),
    (v_order_pause_station, 'Mesa pausa estacion', 'open'),
    (v_order_bare_classic, 'Mesa sin insumos clasica', 'open'),
    (v_order_bare_station, 'Mesa sin insumos estacion', 'open'),
    (v_order_yield_classic, 'Mesa rendimiento clasica', 'open'),
    (v_order_yield_station, 'Mesa rendimiento estacion', 'open'),
    (v_order_role_classic, 'Mesa rol clasico', 'open'),
    (v_order_role_station, 'Mesa rol estacion', 'open');

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, status
  ) values (
    v_order_classic, v_salad, 'Ensalada del Huerto prueba', 1, 65, 65,
    v_recipe_base, v_area, true, 'draft'
  );

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, selected_extras, status
  ) values (
    v_order_classic, v_salad, 'Ensalada del Huerto prueba', 1, 1, 1,
    null, v_area, true,
    jsonb_build_array(jsonb_build_object('choice_id', v_choice_chicken)),
    'draft'
  ) returning id into v_line_id;

  select unit_price, total_price, recipe_id, production_area_id,
    (selected_extras -> 0 ->> 'price')::numeric,
    (selected_extras -> 0 ->> 'recipe_id')::uuid
  into v_unit, v_total, v_recipe, v_area, v_snapshot_price, v_snapshot_recipe
  from public.pos_order_items where id = v_line_id;

  return query select 'classic_line_freezes_catalog'::text,
    v_unit = 75 and v_total = 75 and v_recipe = v_recipe_base
      and v_snapshot_price = 10 and v_snapshot_recipe = v_recipe_chicken,
    'unit ' || v_unit::text || ' total ' || v_total::text;

  select sum(total_price) into v_total
  from public.pos_order_items where order_id = v_order_classic;
  return query select 'classic_two_salads_total'::text, v_total = 140, 'total ' || v_total::text;

  update public.pos_extra_choices set price = 99 where id = v_choice_chicken;
  update public.pos_extra_choices set recipe_id = v_recipe_other where id = v_choice_chicken;

  select unit_price,
    (selected_extras -> 0 ->> 'price')::numeric,
    (selected_extras -> 0 ->> 'recipe_id')::uuid,
    (selected_extras -> 0 ->> 'choice_name')
  into v_unit, v_snapshot_price, v_snapshot_recipe, v_err
  from public.pos_order_items where id = v_line_id;
  return query select 'saved_extra_ignores_catalog_edits'::text,
    v_unit = 75 and v_snapshot_price = 10 and v_snapshot_recipe = v_recipe_chicken
      and v_err = 'Pollo de prueba',
    'unit ' || v_unit::text || ' snapshot ' || v_snapshot_price::text;

  update public.pos_extra_choices
  set price = 10, recipe_id = v_recipe_chicken
  where id = v_choice_chicken;

  begin
    -- 213 allows this change while the line is draft. Mark it sent inside this
    -- subtransaction so a sent line still rejects a catalog rewrite. The
    -- exception rolls the status change back before send.
    update public.pos_order_items
    set status = 'sent_to_production'
    where id = v_line_id;
    update public.pos_order_items
    set selected_extras = '[]'::jsonb
    where id = v_line_id;
    return query select 'saved_extra_cannot_be_rewritten'::text, false, 'debio rechazar el cambio'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'saved_extra_cannot_be_rewritten'::text,
      v_err = 'La seleccion de extras guardada no cambia si el catalogo cambia.', v_err;
  end;

  perform public.send_pos_order_to_production(v_order_classic);

  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_classic::text and item_id = v_lechuga;
  return query select 'classic_base_portions'::text, v_qty = 2, 'lechuga ' || v_qty::text;

  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_classic::text and item_id = v_pollo;
  return query select 'classic_chicken_100g'::text, v_qty = 100, 'pollo ' || v_qty::text || ' g = 1 porcion';

  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_classic::text and item_id = v_sal;
  return query select 'classic_shared_salt_sums'::text, v_qty = 9, 'sal ' || v_qty::text || ' g (2 + 2 + 5)';

  select count(*) into v_moves
  from public.inventory_movements where source_id = v_order_classic::text;
  begin
    perform public.send_pos_order_to_production(v_order_classic);
    v_err := 'no raise';
  exception when others then
    get stacked diagnostics v_err = message_text;
  end;
  select count(*) into v_moves_after
  from public.inventory_movements where source_id = v_order_classic::text;
  return query select 'classic_resend_does_not_duplicate'::text,
    v_err = 'No hay productos nuevos para enviar.' and v_moves = v_moves_after,
    v_err || ' movimientos ' || v_moves::text;

  v_added := public.add_station_pos_order_item(
    'token', v_order_station, v_salad, 1, '', null, '[]'::jsonb, '{}'::jsonb,
    '21200000-0000-4000-8000-000000000061', '[]'::jsonb
  );
  v_added := public.add_station_pos_order_item(
    'token', v_order_station, v_salad, 1, '', null, '[]'::jsonb, '{}'::jsonb,
    '21200000-0000-4000-8000-000000000062',
    jsonb_build_array(jsonb_build_object('choice_id', v_choice_chicken))
  );
  select sum(total_price) into v_total from public.pos_order_items where order_id = v_order_station;
  select recipe_id, production_area_id, product_id
  into v_recipe, v_area, v_line_id
  from public.pos_order_items where id = (v_added ->> 'item_id')::uuid;
  return query select 'station_two_salads_total'::text,
    v_total = 140 and (v_added ->> 'unit_price')::numeric = 75
      and v_recipe = v_recipe_base and v_line_id = v_salad,
    'total ' || v_total::text || ' unit ' || coalesce(v_added ->> 'unit_price', 'null');

  perform public.send_pos_order_to_production_for_operator(v_order_station, v_operator);
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_station::text and item_id = v_lechuga;
  return query select 'station_base_portions'::text, v_qty = 2, 'lechuga ' || v_qty::text;
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_station::text and item_id = v_pollo;
  return query select 'station_chicken_100g'::text, v_qty = 100, 'pollo ' || v_qty::text;
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_station::text and item_id = v_sal;
  return query select 'station_shared_salt_sums'::text, v_qty = 9, 'sal ' || v_qty::text;

  select count(*) into v_moves
  from public.inventory_movements where source_id = v_order_station::text;
  begin
    perform public.send_pos_order_to_production_for_operator(v_order_station, v_operator);
    v_err := 'no raise';
  exception when others then
    get stacked diagnostics v_err = message_text;
  end;
  select count(*) into v_moves_after
  from public.inventory_movements where source_id = v_order_station::text;
  return query select 'station_resend_does_not_duplicate'::text,
    v_err = 'No hay productos nuevos para enviar.' and v_moves = v_moves_after,
    v_err || ' movimientos ' || v_moves::text;

  perform public.add_station_pos_order_item(
    'token', v_order_qty2, v_salad, 2, '', null, '[]'::jsonb, '{}'::jsonb,
    '21200000-0000-4000-8000-000000000063',
    jsonb_build_array(jsonb_build_object('choice_id', v_choice_chicken))
  );
  perform public.send_pos_order_to_production_for_operator(v_order_qty2, v_operator);
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_qty2::text and item_id = v_pollo;
  return query select 'line_qty_2_chicken_200g'::text, v_qty = 200, 'pollo ' || v_qty::text;
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_qty2::text and item_id = v_lechuga;
  return query select 'line_qty_2_base_not_divided'::text, v_qty = 2, 'lechuga ' || v_qty::text;

  update public.app_settings
  set value = jsonb_build_object('mode', 'strict')
  where key = 'inventory_deduction_mode';
  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    production_area_id, production_ready, selected_extras, status
  ) values (
    v_order_strict, v_salad, 'Ensalada del Huerto prueba', 1, 1, 1,
    v_area, true, jsonb_build_array(jsonb_build_object('choice_id', v_choice_chicken)), 'draft'
  );
  perform public.send_pos_order_to_production(v_order_strict);
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_strict::text and item_id = v_pollo;
  return query select 'strict_mode_still_adds_extra'::text, v_qty = 100, 'pollo ' || v_qty::text;
  update public.app_settings
  set value = jsonb_build_object('mode', 'active_recipes_only')
  where key = 'inventory_deduction_mode';

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    production_area_id, production_ready, selected_extras, status
  ) values (
    v_order_live, v_salad, 'Ensalada del Huerto prueba', 1, 1, 1,
    v_area, true, jsonb_build_array(jsonb_build_object('choice_id', v_choice_chicken)), 'draft'
  ) returning id into v_line_id;

  update public.recipe_ingredients
  set quantity = 2000
  where recipe_id = v_recipe_chicken and inventory_item_id = v_pollo;

  return query select 'portion_cost_stays_independent_after_edit'::text,
    public.pos_extra_choice_portion_cost(v_choice_chicken) = 8,
    'el costo sigue en estimated_cost / rendimiento = 8; el precio de venta no entra'::text;

  update public.pos_extra_choices set price = 99, recipe_id = v_recipe_other where id = v_choice_chicken;

  select (selected_extras -> 0 ->> 'recipe_id')::uuid,
    (selected_extras -> 0 ->> 'price')::numeric,
    unit_price
  into v_snapshot_recipe, v_snapshot_price, v_unit
  from public.pos_order_items where id = v_line_id;

  perform public.send_pos_order_to_production(v_order_live);
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_live::text and item_id = v_pollo;
  return query select 'live_recipe_content_changes_next_send'::text,
    v_snapshot_recipe = v_recipe_chicken and v_snapshot_price = 10 and v_unit = 75 and v_qty = 200,
    'snapshot sigue en receta ' || v_snapshot_recipe::text || ' precio ' || v_snapshot_price::text
      || '; el envio lee 2000 g / 10 * 1 = ' || v_qty::text;

  select coalesce(sum(quantity), 0) into v_qty
  from public.inventory_movements where source_id = v_order_live::text and item_id = v_mezcla;
  return query select 'live_send_ignores_reassigned_recipe'::text, v_qty = 0, 'mezcla ' || v_qty::text;

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, status
  ) values (
    v_order_yield, v_yield_product, 'Base rendimiento alto', 2, 40, 80,
    v_recipe_yield, v_area, true, 'draft'
  );
  perform public.send_pos_order_to_production(v_order_yield);
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_yield::text and item_id = v_mezcla;
  return query select 'base_recipe_is_not_divided_by_yield'::text,
    v_qty = 2000, 'mezcla ' || v_qty::text || ' (1000 del lote * 2, sin dividir entre 10)';

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, modifiers,
    product_variant_id, product_variant_name, selected_size, status
  ) values (
    v_order_pizza, v_pizza, 'Pizza prueba - Mediana', 1, 101, 101,
    v_recipe_pizza, v_area, true, jsonb_build_array(jsonb_build_object('name', 'Extra queso', 'price_delta', 12)),
    v_variant, 'Mediana', 'mediana', 'draft'
  );
  perform public.send_pos_order_to_production(v_order_pizza);
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_pizza::text and item_id = v_masa;
  return query select 'pizza_inventory_unchanged'::text,
    v_qty = 200, 'masa ' || v_qty::text || ' (200 del lote * 1, sin dividir entre 4)';

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, selected_options, status
  ) values (
    v_order_wings, v_wings, 'Alitas prueba (BBQ)', 1, 15, 15,
    v_recipe_wings, v_area, true,
    jsonb_build_array(jsonb_build_object('choice_name', 'BBQ', 'price', 5, 'recipe_id', v_recipe_wings)),
    'draft'
  );
  perform public.send_pos_order_to_production(v_order_wings);
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_wings::text and item_id = v_salsa;
  return query select 'wings_inventory_unchanged'::text,
    v_qty = 30, 'salsa ' || v_qty::text || ' (30 del lote * 1, sin dividir entre 3)';

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, status
  ) values (
    v_order_pause_classic, v_salad, 'Ensalada del Huerto prueba', 1, 65, 65,
    v_recipe_base, v_area, true, 'draft'
  );
  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    production_area_id, production_ready, selected_extras, status
  ) values (
    v_order_pause_classic, v_salad, 'Ensalada del Huerto prueba', 1, 1, 1,
    v_area, true, jsonb_build_array(jsonb_build_object('choice_id', v_choice_pause)), 'draft'
  );
  perform public.add_station_pos_order_item(
    'token', v_order_pause_station, v_salad, 1, '', null, '[]'::jsonb, '{}'::jsonb,
    '21200000-0000-4000-8000-000000000081', '[]'::jsonb
  );
  perform public.add_station_pos_order_item(
    'token', v_order_pause_station, v_salad, 1, '', null, '[]'::jsonb, '{}'::jsonb,
    '21200000-0000-4000-8000-000000000082',
    jsonb_build_array(jsonb_build_object('choice_id', v_choice_pause))
  );
  update public.standard_recipes set active = false where id = v_recipe_pause;

  begin
    perform public.send_pos_order_to_production(v_order_pause_classic);
    v_err := 'no raise';
  exception when others then
    get stacked diagnostics v_err = message_text;
  end;
  select po.status, count(poi.id), count(poi.id) filter (where poi.status = 'draft')
  into v_open, v_moves, v_drafts
  from public.pos_orders po
  left join public.pos_order_items poi on poi.order_id = po.id
  where po.id = v_order_pause_classic
  group by po.status;
  select count(*) into v_tickets from public.production_tickets where order_id = v_order_pause_classic::text;
  select count(*) into v_moves_after from public.inventory_movements where source_id = v_order_pause_classic::text;
  return query select 'classic_paused_extra_rejects_whole_order'::text,
    v_err = 'El extra Pollo pausado de Ensalada del Huerto prueba ya no tiene receta valida.'
      and v_open = 'open' and v_moves = 2 and v_drafts = 2 and v_tickets = 0 and v_moves_after = 0,
    v_err || ' estado ' || coalesce(v_open, 'null') || ' borradores ' || coalesce(v_drafts, -1)::text;

  begin
    perform public.send_pos_order_to_production_for_operator(v_order_pause_station, v_operator);
    v_err := 'no raise';
  exception when others then
    get stacked diagnostics v_err = message_text;
  end;
  select po.status, count(poi.id), count(poi.id) filter (where poi.status = 'draft')
  into v_open, v_moves, v_drafts
  from public.pos_orders po
  left join public.pos_order_items poi on poi.order_id = po.id
  where po.id = v_order_pause_station
  group by po.status;
  select count(*) into v_tickets from public.production_tickets where order_id = v_order_pause_station::text;
  select count(*) into v_moves_after from public.inventory_movements where source_id = v_order_pause_station::text;
  return query select 'station_paused_extra_rejects_whole_order'::text,
    v_err = 'El extra Pollo pausado de Ensalada del Huerto prueba ya no tiene receta valida.'
      and v_open = 'open' and v_moves = 2 and v_drafts = 2 and v_tickets = 0 and v_moves_after = 0,
    v_err || ' estado ' || coalesce(v_open, 'null') || ' borradores ' || coalesce(v_drafts, -1)::text;

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, status
  ) values (
    v_order_bare_classic, v_salad, 'Ensalada del Huerto prueba', 1, 65, 65,
    v_recipe_base, v_area, true, 'draft'
  );
  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    production_area_id, production_ready, selected_extras, status
  ) values (
    v_order_bare_classic, v_salad, 'Ensalada del Huerto prueba', 1, 1, 1,
    v_area, true, jsonb_build_array(jsonb_build_object('choice_id', v_choice_bare)), 'draft'
  );
  perform public.add_station_pos_order_item(
    'token', v_order_bare_station, v_salad, 1, '', null, '[]'::jsonb, '{}'::jsonb,
    '21200000-0000-4000-8000-000000000083', '[]'::jsonb
  );
  perform public.add_station_pos_order_item(
    'token', v_order_bare_station, v_salad, 1, '', null, '[]'::jsonb, '{}'::jsonb,
    '21200000-0000-4000-8000-000000000084',
    jsonb_build_array(jsonb_build_object('choice_id', v_choice_bare))
  );
  delete from public.recipe_ingredients where recipe_id = v_recipe_bare;

  begin
    perform public.send_pos_order_to_production(v_order_bare_classic);
    v_err := 'no raise';
  exception when others then
    get stacked diagnostics v_err = message_text;
  end;
  select po.status, count(poi.id), count(poi.id) filter (where poi.status = 'draft')
  into v_open, v_moves, v_drafts
  from public.pos_orders po
  left join public.pos_order_items poi on poi.order_id = po.id
  where po.id = v_order_bare_classic
  group by po.status;
  select count(*) into v_tickets from public.production_tickets where order_id = v_order_bare_classic::text;
  select count(*) into v_moves_after from public.inventory_movements where source_id = v_order_bare_classic::text;
  return query select 'classic_extra_without_ingredients_rejects_order'::text,
    v_err = 'El extra Pollo sin insumos de Ensalada del Huerto prueba ya no tiene receta valida.'
      and v_open = 'open' and v_moves = 2 and v_drafts = 2 and v_tickets = 0 and v_moves_after = 0,
    v_err;

  begin
    perform public.send_pos_order_to_production_for_operator(v_order_bare_station, v_operator);
    v_err := 'no raise';
  exception when others then
    get stacked diagnostics v_err = message_text;
  end;
  select po.status, count(poi.id), count(poi.id) filter (where poi.status = 'draft')
  into v_open, v_moves, v_drafts
  from public.pos_orders po
  left join public.pos_order_items poi on poi.order_id = po.id
  where po.id = v_order_bare_station
  group by po.status;
  select count(*) into v_tickets from public.production_tickets where order_id = v_order_bare_station::text;
  select count(*) into v_moves_after from public.inventory_movements where source_id = v_order_bare_station::text;
  return query select 'station_extra_without_ingredients_rejects_order'::text,
    v_err = 'El extra Pollo sin insumos de Ensalada del Huerto prueba ya no tiene receta valida.'
      and v_open = 'open' and v_moves = 2 and v_drafts = 2 and v_tickets = 0 and v_moves_after = 0,
    v_err;

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    production_area_id, production_ready, selected_extras, status
  ) values (
    v_order_yield_classic, v_salad, 'Ensalada del Huerto prueba', 1, 1, 1,
    v_area, true, jsonb_build_array(jsonb_build_object('choice_id', v_choice_yield_live)), 'draft'
  ) returning id into v_line_id;
  perform public.add_station_pos_order_item(
    'token', v_order_yield_station, v_salad, 1, '', null, '[]'::jsonb, '{}'::jsonb,
    '21200000-0000-4000-8000-000000000085',
    jsonb_build_array(jsonb_build_object('choice_id', v_choice_yield_live))
  );
  update public.standard_recipes set yield_quantity = 5 where id = v_recipe_yield_live;

  select unit_price, (selected_extras -> 0 ->> 'price')::numeric
  into v_unit, v_snapshot_price
  from public.pos_order_items where id = v_line_id;
  perform public.send_pos_order_to_production(v_order_yield_classic);
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_yield_classic::text and item_id = v_pollo;
  return query select 'classic_live_yield_keeps_saved_price'::text,
    v_unit = 75 and v_snapshot_price = 10 and v_qty = 200,
    'precio ' || v_unit::text || ' pollo ' || v_qty::text || ' g (1000 / 5)';

  select unit_price, (selected_extras -> 0 ->> 'price')::numeric
  into v_unit, v_snapshot_price
  from public.pos_order_items
  where order_id = v_order_yield_station;
  perform public.send_pos_order_to_production_for_operator(v_order_yield_station, v_operator);
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_yield_station::text and item_id = v_pollo;
  return query select 'station_live_yield_keeps_saved_price'::text,
    v_unit = 75 and v_snapshot_price = 10 and v_qty = 200,
    'precio ' || v_unit::text || ' pollo ' || v_qty::text || ' g (1000 / 5)';

  begin
    perform public.add_station_pos_order_item(
      'token', v_order_station, v_salad, 1, '', null, '[]'::jsonb, '{}'::jsonb,
      '21200000-0000-4000-8000-000000000064',
      jsonb_build_array(jsonb_build_object('choice_id', v_choice_invalid))
    );
    return query select 'station_blocks_invalid_extra'::text, false, 'debio rechazar el extra'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'station_blocks_invalid_extra'::text, v_err = 'Extra no disponible.', v_err;
  end;

  update public.standard_recipes set active = false where id = v_recipe_stale;
  begin
    insert into public.pos_order_items (
      order_id, product_id, product_name, quantity, unit_price, total_price,
      production_area_id, production_ready, selected_extras, status
    ) values (
      v_order_classic, v_salad, 'Ensalada del Huerto prueba', 1, 1, 1,
      v_area, true, jsonb_build_array(jsonb_build_object('choice_id', v_choice_stale)), 'draft'
    );
    return query select 'sale_blocks_recipe_turned_inactive'::text, false, 'debio rechazar la venta'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'sale_blocks_recipe_turned_inactive'::text, v_err = 'Extra sin receta valida.', v_err;
  end;

  return query select 'assert_not_executable_by_api_roles'::text,
    not has_function_privilege('public', 'public.pos_assert_saved_extras_sellable(uuid)', 'execute')
      and not has_function_privilege('anon', 'public.pos_assert_saved_extras_sellable(uuid)', 'execute')
      and not has_function_privilege('authenticated', 'public.pos_assert_saved_extras_sellable(uuid)', 'execute')
      and not has_function_privilege('service_role', 'public.pos_assert_saved_extras_sellable(uuid)', 'execute'),
    'public ' || has_function_privilege('public', 'public.pos_assert_saved_extras_sellable(uuid)', 'execute')::text
      || ' anon ' || has_function_privilege('anon', 'public.pos_assert_saved_extras_sellable(uuid)', 'execute')::text
      || ' authenticated ' || has_function_privilege('authenticated', 'public.pos_assert_saved_extras_sellable(uuid)', 'execute')::text
      || ' service_role ' || has_function_privilege('service_role', 'public.pos_assert_saved_extras_sellable(uuid)', 'execute')::text;

  begin
    execute 'set local role anon';
    perform public.pos_assert_saved_extras_sellable(v_order_role_classic);
    execute 'reset role';
    return query select 'anon_direct_assert_denied'::text, false, 'anon ejecuto la funcion interna'::text;
  exception when insufficient_privilege then
    execute 'reset role';
    return query select 'anon_direct_assert_denied'::text, true, 'anon sin execute'::text;
  when others then
    execute 'reset role';
    get stacked diagnostics v_err = message_text;
    return query select 'anon_direct_assert_denied'::text, false, v_err;
  end;

  begin
    execute 'set local role authenticated';
    perform public.pos_assert_saved_extras_sellable(v_order_role_classic);
    execute 'reset role';
    return query select 'authenticated_direct_assert_denied'::text, false, 'authenticated ejecuto la funcion interna'::text;
  exception when insufficient_privilege then
    execute 'reset role';
    return query select 'authenticated_direct_assert_denied'::text, true, 'authenticated sin execute'::text;
  when others then
    execute 'reset role';
    get stacked diagnostics v_err = message_text;
    return query select 'authenticated_direct_assert_denied'::text, false, v_err;
  end;

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    production_area_id, production_ready, selected_extras, status
  ) values (
    v_order_role_classic, v_salad, 'Ensalada del Huerto prueba', 1, 1, 1,
    v_area, true, jsonb_build_array(jsonb_build_object('choice_id', v_choice_yield_live)), 'draft'
  );
  begin
    execute 'set local role authenticated';
    perform public.send_pos_order_to_production(v_order_role_classic);
    execute 'reset role';
  exception when others then
    execute 'reset role';
    get stacked diagnostics v_err = message_text;
    return query select 'classic_send_as_authenticated'::text, false, v_err;
  end;
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_role_classic::text and item_id = v_pollo;
  return query select 'classic_send_as_authenticated'::text,
    v_qty = 200,
    'pollo ' || coalesce(v_qty, -1)::text;

  execute $wrapper$
    create or replace function public.test_212_station_send(p_order_id uuid, p_operator_id uuid)
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
    as $fn$
    begin
      return public.send_pos_order_to_production_for_operator(p_order_id, p_operator_id);
    end;
    $fn$;
    revoke all on function public.test_212_station_send(uuid, uuid) from public, anon;
    grant execute on function public.test_212_station_send(uuid, uuid) to authenticated;
  $wrapper$;

  perform public.add_station_pos_order_item(
    'token', v_order_role_station, v_salad, 1, '', null, '[]'::jsonb, '{}'::jsonb,
    '21200000-0000-4000-8000-000000000086',
    jsonb_build_array(jsonb_build_object('choice_id', v_choice_yield_live))
  );
  begin
    execute 'set local role authenticated';
    perform public.test_212_station_send(v_order_role_station, v_operator);
    execute 'reset role';
  exception when others then
    execute 'reset role';
    get stacked diagnostics v_err = message_text;
    return query select 'station_send_as_authenticated'::text, false, v_err;
  end;
  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_role_station::text and item_id = v_pollo;
  return query select 'station_send_as_authenticated'::text,
    v_qty = 200,
    'pollo ' || coalesce(v_qty, -1)::text;
end;
$$;

create temporary table extras_212_results as
select * from public.test_pos_simple_extras_212();

select scenario, passed, detail
from extras_212_results
order by case when not passed then 0 else 1 end, scenario;

select 'consumo'::text as evidence,
  m.source_id,
  i.name,
  m.quantity,
  m.unit
from public.inventory_movements m
join public.inventory_items i on i.id = m.item_id
order by m.source_id, i.name;

do $$
declare
  v_failed text;
begin
  select string_agg(scenario || ': ' || detail, E'\n' order by scenario)
  into v_failed
  from extras_212_results
  where not passed;

  if v_failed is not null then
    raise exception '%', v_failed;
  end if;
end $$;

rollback;
