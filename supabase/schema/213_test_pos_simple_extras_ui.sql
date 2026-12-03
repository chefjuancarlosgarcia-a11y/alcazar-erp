-- Local proof for the extras UI server path. Rolls back. Not a migration.
-- Do not apply it to Stage or production.
--
-- Covers the gap left by migration 212: a draft line could not change its extras,
-- and the station update only changed quantity. Profiles: Gerencia writes the
-- catalog; operación edits the draft and sends. The real Ensalada del Huerto
-- card stays unconfigured.
--
-- Pending browser check. Run it on isolated local Supabase or on Stage, with a
-- mobile viewport, once as Gerencia and once as operación. Do not point the app
-- at the operations project.
-- 1. Gerencia assigns an extra group to a simple dish. Portion cost and the
--    additional sale price stay in separate fields.
-- 2. Operación, on classic POS and on station POS: two Q65 salads, add the Q10
--    test chicken to one, remove it and add it again while the line is draft.
--    Close and reopen the order. The two salads stay identifiable.
-- 3. The reopened order totals Q140. KDS shows "Extra: Agregar pollo" once, only
--    on that line. Inventory consumes two base portions and one chicken portion.
-- 4. A line already sent to production cannot change the extra.
-- Merge, deploy, and configuration of the real salad stay pending.

begin;

create or replace function public.refresh_pos_order_totals()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  target_order_id uuid;
begin
  if tg_op = 'DELETE' then
    target_order_id := old.order_id;
  else
    target_order_id := new.order_id;
  end if;
  update public.pos_orders
  set subtotal = coalesce((
        select sum(total_price) from public.pos_order_items
        where order_id = target_order_id and status <> 'cancelled'
      ), 0),
      total = coalesce((
        select sum(total_price) from public.pos_order_items
        where order_id = target_order_id and status <> 'cancelled'
      ), 0)
  where id = target_order_id;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

drop trigger if exists refresh_pos_order_totals on public.pos_order_items;
create trigger refresh_pos_order_totals
  after insert or update or delete on public.pos_order_items
  for each row execute function public.refresh_pos_order_totals();

create or replace function public.is_profile_manager()
returns boolean
language sql
stable
as $$
  select coalesce(current_setting('pos.extras_manager', true), 'on') <> 'off';
$$;

create or replace function public.test_pos_simple_extras_213()
returns table (scenario text, passed boolean, detail text)
language plpgsql
as $$
declare
  v_area text := 'cocina-213';
  v_lechuga uuid := '21300000-0000-4000-8000-000000000001';
  v_pollo uuid := '21300000-0000-4000-8000-000000000002';
  v_sal uuid := '21300000-0000-4000-8000-000000000003';
  v_recipe_base uuid := '21300000-0000-4000-8000-000000000011';
  v_recipe_chicken uuid := '21300000-0000-4000-8000-000000000012';
  v_recipe_invalid uuid := '21300000-0000-4000-8000-000000000013';
  v_salad uuid := '21300000-0000-4000-8000-000000000021';
  v_group uuid := '21300000-0000-4000-8000-000000000041';
  v_choice uuid := '21300000-0000-4000-8000-000000000042';
  v_order_classic uuid := '21300000-0000-4000-8000-000000000051';
  v_order_station uuid := '21300000-0000-4000-8000-000000000052';
  v_operator uuid := '21200000-0000-4000-8000-0000000000aa';
  v_plain uuid;
  v_with_chicken uuid;
  v_station_plain uuid;
  v_station_chicken uuid;
  v_total numeric;
  v_unit numeric;
  v_qty numeric;
  v_name text;
  v_other_name text;
  v_notes text;
  v_extra_count integer;
  v_plain_labels integer;
  v_moves integer;
  v_moves_after integer;
  v_state text;
  v_err text;
  v_updated jsonb;
  v_ticket uuid;
begin
  insert into public.areas (id, name, type, is_production_area, active)
  values (v_area, 'Cocina prueba 213', 'produccion', true, true);

  insert into public.inventory_items (id, name, base_unit, active, cost_per_base_unit) values
    (v_lechuga, 'Lechuga prueba 213', 'porcion', true, 5),
    (v_pollo, 'Pollo prueba 213', 'g', true, 0.08),
    (v_sal, 'Sal prueba 213', 'g', true, 0.01);

  insert into public.area_inventory (item_id, area_id, quantity)
  select id, v_area, 100000 from public.inventory_items where id in (v_lechuga, v_pollo, v_sal);

  insert into public.standard_recipes (
    id, name, recipe_type, production_area_id, yield_quantity, yield_unit, estimated_cost, active
  ) values
    (v_recipe_base, 'Ensalada base prueba', 'final_product', v_area, 1, 'porcion', 20, true),
    (v_recipe_chicken, 'Pollo extra prueba', 'final_product', v_area, 10, 'porcion', 80, true),
    (v_recipe_invalid, 'Receta invalida', 'final_product', v_area, 1, 'porcion', 1, false);

  insert into public.recipe_ingredients (recipe_id, inventory_item_id, ingredient_name, quantity, unit) values
    (v_recipe_base, v_lechuga, 'Lechuga prueba 213', 1, 'porcion'),
    (v_recipe_base, v_sal, 'Sal prueba 213', 2, 'g'),
    (v_recipe_chicken, v_pollo, 'Pollo prueba 213', 1000, 'g'),
    (v_recipe_chicken, v_sal, 'Sal prueba 213', 50, 'g'),
    (v_recipe_invalid, v_lechuga, 'Lechuga prueba 213', 1, 'porcion');

  insert into public.pos_products (
    id, name, price, recipe_id, production_area_id, active, production_ready,
    product_type, is_test_item, inventory_tracking_enabled, recipe_status
  ) values (
    v_salad, 'Ensalada del Huerto prueba', 65, v_recipe_base, v_area, true, true,
    'simple', false, true, 'active'
  );

  insert into public.pos_extra_groups (id, name, required, selection_mode, min_selections, max_selections, is_active)
  values (v_group, 'Proteina', false, 'single', 0, 1, true);

  insert into public.pos_extra_choices (id, group_id, name, price, recipe_id, is_active)
  values (v_choice, v_group, 'Agregar pollo', 10, v_recipe_chicken, true);

  insert into public.pos_product_extra_groups (product_id, group_id)
  values (v_salad, v_group);

  return query select 'portion_cost_separate_from_price'::text,
    public.pos_extra_choice_portion_cost(v_choice) = 8
      and (select price from public.pos_extra_choices where id = v_choice) = 10,
    'costo 8; precio adicional 10'::text;

  grant select, insert, update on public.pos_order_items to authenticated;
  grant select, insert, update, delete on public.pos_extra_groups to authenticated;
  grant select, insert, update, delete on public.pos_extra_choices to authenticated;
  grant select, insert, update, delete on public.pos_product_extra_groups to authenticated;

  perform set_config('pos.extras_manager', 'off', true);
  begin
    execute 'set local role authenticated';
    insert into public.pos_extra_choices (group_id, name, price, recipe_id, is_active)
    values (v_group, 'No permitido', 1, v_recipe_chicken, false);
    execute 'reset role';
    return query select 'operator_cannot_write_extra_catalog'::text, false, 'la operacion escribio el catalogo'::text;
  exception when others then
    execute 'reset role';
    get stacked diagnostics v_state = returned_sqlstate, v_err = message_text;
    return query select 'operator_cannot_write_extra_catalog'::text, v_state = '42501', v_state || ' ' || v_err;
  end;

  perform set_config('pos.extras_manager', 'on', true);
  begin
    execute 'set local role authenticated';
    insert into public.pos_extra_choices (group_id, name, price, recipe_id, is_active)
    values (v_group, 'Receta que no activa', 4, v_recipe_invalid, true);
    execute 'reset role';
    return query select 'manager_invalid_recipe_cannot_activate'::text, false, 'debio rechazar la activacion'::text;
  exception when others then
    execute 'reset role';
    get stacked diagnostics v_err = message_text;
    return query select 'manager_invalid_recipe_cannot_activate'::text,
      v_err = 'Extra sin receta valida.', v_err;
  end;

  insert into public.pos_orders (id, table_name, status) values
    (v_order_classic, 'Mesa clasica', 'open'),
    (v_order_station, 'Mesa estacion', 'open');

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, notes, selected_extras, status
  ) values (
    v_order_classic, v_salad, 'Ensalada del Huerto prueba', 1, 65, 65,
    v_recipe_base, v_area, true, '[Para: Ana] sin cebolla', '[]'::jsonb, 'draft'
  ) returning id into v_plain;

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, notes, selected_extras, status
  ) values (
    v_order_classic, v_salad, 'Ensalada del Huerto prueba', 1, 65, 65,
    v_recipe_base, v_area, true, '[Para: Mesa completa]',
    jsonb_build_array(jsonb_build_object('choice_id', v_choice)), 'draft'
  ) returning id into v_with_chicken;

  select unit_price into v_unit from public.pos_order_items where id = v_with_chicken;
  select total into v_total from public.pos_orders where id = v_order_classic;
  select product_name, selected_extras -> 0 ->> 'choice_name'
  into v_name, v_other_name
  from public.pos_order_items where id = v_with_chicken;
  return query select 'classic_open_total_140'::text,
    v_unit = 75 and v_total = 140 and v_name = 'Ensalada del Huerto prueba' and v_other_name = 'Agregar pollo',
    'unit ' || v_unit::text || ' total ' || v_total::text || ' extra ' || coalesce(v_other_name, '');

  update public.pos_extra_choices set price = 99 where id = v_choice;
  update public.pos_order_items set quantity = 1 where id = v_with_chicken;
  select unit_price, (selected_extras -> 0 ->> 'price')::numeric
  into v_unit, v_total
  from public.pos_order_items where id = v_with_chicken;
  return query select 'unchanged_selection_keeps_saved_price'::text,
    v_unit = 75 and v_total = 10, 'unit ' || v_unit::text || ' snapshot ' || v_total::text;

  begin
    update public.pos_order_items set unit_price = 99 where id = v_with_chicken;
    return query select 'draft_price_rewrite_rejected'::text, false, 'debio conservar el precio'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'draft_price_rewrite_rejected'::text,
      v_err = 'La seleccion de extras guardada no cambia si el catalogo cambia.', v_err;
  end;

  update public.pos_extra_choices set price = 10 where id = v_choice;

  execute 'set local role authenticated';
  update public.pos_order_items
  set selected_extras = '[]'::jsonb
  where id = v_with_chicken and status = 'draft';
  execute 'reset role';

  select unit_price into v_unit from public.pos_order_items where id = v_with_chicken;
  select total into v_total from public.pos_orders where id = v_order_classic;
  return query select 'classic_draft_remove_extra'::text,
    v_unit = 65 and v_total = 130 and coalesce(jsonb_array_length((
      select selected_extras from public.pos_order_items where id = v_with_chicken
    )), 0) = 0,
    'unit ' || v_unit::text || ' total ' || v_total::text;

  execute 'set local role authenticated';
  update public.pos_order_items
  set selected_extras = jsonb_build_array(jsonb_build_object('choice_id', v_choice))
  where id = v_with_chicken and status = 'draft';
  execute 'reset role';

  select i.unit_price, i.product_name, i.selected_extras -> 0 ->> 'choice_name', o.total, i.notes
  into v_unit, v_name, v_other_name, v_total, v_notes
  from public.pos_order_items i
  join public.pos_orders o on o.id = i.order_id
  where i.id = v_with_chicken;
  return query select 'classic_draft_readd_extra'::text,
    v_unit = 75 and v_total = 140 and v_name = 'Ensalada del Huerto prueba'
      and v_other_name = 'Agregar pollo' and v_notes = '[Para: Mesa completa]',
    'unit ' || v_unit::text || ' total ' || v_total::text;

  select count(*) into v_extra_count
  from public.pos_order_items
  where order_id = v_order_classic
    and product_name = 'Ensalada del Huerto prueba';
  select count(*) filter (where coalesce(jsonb_array_length(selected_extras), 0) = 0),
         count(*) filter (where selected_extras -> 0 ->> 'choice_name' = 'Agregar pollo')
  into v_plain_labels, v_moves
  from public.pos_order_items
  where order_id = v_order_classic;
  return query select 'two_salads_stay_identifiable'::text,
    v_extra_count = 2 and v_plain_labels = 1 and v_moves = 1,
    'lineas ' || v_extra_count::text;

  perform public.send_pos_order_to_production(v_order_classic);

  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_classic::text and item_id = v_lechuga;
  return query select 'classic_two_base_portions'::text, v_qty = 2, 'lechuga ' || v_qty::text;

  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_classic::text and item_id = v_pollo;
  return query select 'classic_one_chicken_portion'::text, v_qty = 100, 'pollo ' || v_qty::text || ' g = 1 porcion';

  select notes,
    (
      select count(*)
      from jsonb_array_elements(coalesce(pti.modifiers, '[]'::jsonb)) elem
      where elem = to_jsonb('Extra: Agregar pollo'::text)
    )
  into v_notes, v_extra_count
  from public.production_ticket_items pti
  where pti.order_item_id = v_with_chicken::text;

  select coalesce(sum(
    (
      select count(*)
      from jsonb_array_elements(coalesce(pti.modifiers, '[]'::jsonb)) elem
      where elem = to_jsonb('Extra: Agregar pollo'::text)
    )
  ), 0)
  into v_plain_labels
  from public.production_ticket_items pti
  where pti.order_item_id = v_plain::text;

  return query select 'kds_extra_label_once'::text,
    v_notes = '[Para: Mesa completa]' and v_extra_count = 1 and v_plain_labels = 0,
    'notas ' || coalesce(v_notes, '') || ' etiquetas ' || coalesce(v_extra_count, -1)::text
      || ' en la otra ' || coalesce(v_plain_labels, -1)::text;

  insert into public.production_tickets (
    order_id, table_name, area_id, area_name, status
  ) values (
    v_order_classic::text, 'Mesa clasica', v_area, 'Cocina prueba 213', 'pending'
  ) returning id into v_ticket;

  insert into public.production_ticket_items (
    ticket_id, order_item_id, product_id, product_name, quantity, notes, modifiers, status
  ) values (
    v_ticket, v_with_chicken::text, v_salad, 'Ensalada del Huerto prueba', 1,
    '[Para: Mesa completa]', jsonb_build_array('Extra: Agregar pollo'), 'pending'
  );

  select (
    select count(*)
    from jsonb_array_elements(modifiers) elem
    where elem = to_jsonb('Extra: Agregar pollo'::text)
  )
  into v_extra_count
  from public.production_ticket_items
  where ticket_id = v_ticket;
  return query select 'kds_label_not_duplicated'::text, v_extra_count = 1, 'etiquetas ' || v_extra_count::text;

  select count(*) into v_moves
  from public.inventory_movements where source_id = v_order_classic::text;
  begin
    update public.pos_order_items
    set selected_extras = '[]'::jsonb
    where id = v_with_chicken;
    return query select 'sent_line_stays_frozen'::text, false, 'debio rechazar el cambio'::text;
  exception when others then
    get stacked diagnostics v_err = message_text;
    return query select 'sent_line_stays_frozen'::text,
      v_err = 'La seleccion de extras guardada no cambia si el catalogo cambia.', v_err;
  end;
  select count(*) into v_moves_after
  from public.inventory_movements where source_id = v_order_classic::text;
  return query select 'sent_edit_creates_no_movements'::text, v_moves = v_moves_after,
    'movimientos ' || v_moves::text;

  v_updated := public.add_station_pos_order_item(
    'token', v_order_station, v_salad, 1, '[Para: Ana] sin cebolla', null, '[]'::jsonb, '{}'::jsonb,
    '21300000-0000-4000-8000-000000000061', '[]'::jsonb
  );
  v_station_plain := (v_updated ->> 'item_id')::uuid;
  v_updated := public.add_station_pos_order_item(
    'token', v_order_station, v_salad, 1, '[Para: Mesa completa]', null, '[]'::jsonb, '{}'::jsonb,
    '21300000-0000-4000-8000-000000000062',
    jsonb_build_array(jsonb_build_object('choice_id', v_choice))
  );
  v_station_chicken := (v_updated ->> 'item_id')::uuid;
  select total into v_total from public.pos_orders where id = v_order_station;
  return query select 'station_open_total_140'::text,
    (v_updated ->> 'unit_price')::numeric = 75 and v_total = 140,
    'unit ' || coalesce(v_updated ->> 'unit_price', '') || ' total ' || v_total::text;

  execute 'set local role authenticated';
  v_updated := public.update_station_pos_order_item(
    'token', v_order_station, v_station_chicken, 1,
    '21300000-0000-4000-8000-000000000063', '[]'::jsonb
  );
  execute 'reset role';
  select total into v_total from public.pos_orders where id = v_order_station;
  return query select 'station_draft_remove_extra'::text,
    (v_updated ->> 'unit_price')::numeric = 65 and v_total = 130,
    'unit ' || coalesce(v_updated ->> 'unit_price', '') || ' total ' || coalesce(v_total, -1)::text;

  execute 'set local role authenticated';
  v_updated := public.update_station_pos_order_item(
    'token', v_order_station, v_station_chicken, 1,
    '21300000-0000-4000-8000-000000000064',
    jsonb_build_array(jsonb_build_object('choice_id', v_choice))
  );
  execute 'reset role';
  select total into v_total from public.pos_orders where id = v_order_station;
  select selected_extras -> 0 ->> 'choice_name', notes
  into v_other_name, v_notes
  from public.pos_order_items where id = v_station_chicken;
  return query select 'station_draft_readd_uses_server_price'::text,
    (v_updated ->> 'unit_price')::numeric = 75
      and (v_updated ->> 'total_price')::numeric = 75
      and v_total = 140
      and v_other_name = 'Agregar pollo'
      and v_notes = '[Para: Mesa completa]',
    'unit ' || coalesce(v_updated ->> 'unit_price', '') || ' total ' || coalesce(v_total, -1)::text;

  execute $wrapper$
    create or replace function public.test_213_station_send(p_order_id uuid, p_operator_id uuid)
    returns jsonb
    language plpgsql
    security definer
    set search_path = ''
    as $fn$
    begin
      return public.send_pos_order_to_production_for_operator(p_order_id, p_operator_id);
    end;
    $fn$;
    revoke all on function public.test_213_station_send(uuid, uuid) from public, anon;
    grant execute on function public.test_213_station_send(uuid, uuid) to authenticated;
  $wrapper$;

  begin
    execute 'set local role authenticated';
    perform public.test_213_station_send(v_order_station, v_operator);
    execute 'reset role';
  exception when others then
    execute 'reset role';
    get stacked diagnostics v_err = message_text;
    return query select 'station_send_as_operator'::text, false, v_err;
  end;

  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_station::text and item_id = v_lechuga;
  return query select 'station_two_base_portions'::text, v_qty = 2, 'lechuga ' || v_qty::text;

  select coalesce(sum(quantity), -1) into v_qty
  from public.inventory_movements where source_id = v_order_station::text and item_id = v_pollo;
  return query select 'station_one_chicken_portion'::text, v_qty = 100, 'pollo ' || v_qty::text || ' g = 1 porcion';

  select (
    select count(*)
    from jsonb_array_elements(coalesce(pti.modifiers, '[]'::jsonb)) elem
    where elem = to_jsonb('Extra: Agregar pollo'::text)
  )
  into v_extra_count
  from public.production_ticket_items pti
  where pti.order_item_id = v_station_chicken::text;
  select coalesce(sum(
    (
      select count(*)
      from jsonb_array_elements(coalesce(pti.modifiers, '[]'::jsonb)) elem
      where elem = to_jsonb('Extra: Agregar pollo'::text)
    )
  ), 0)
  into v_plain_labels
  from public.production_ticket_items pti
  where pti.order_item_id = v_station_plain::text;
  return query select 'station_kds_extra_label_once'::text,
    v_extra_count = 1 and v_plain_labels = 0,
    'etiquetas ' || coalesce(v_extra_count, -1)::text || ' en la otra ' || coalesce(v_plain_labels, -1)::text;
end;
$$;

create temporary table extras_213_results as
select * from public.test_pos_simple_extras_213();

select scenario, passed, detail
from extras_213_results
order by case when not passed then 0 else 1 end, scenario;

do $$
declare
  v_failed text;
begin
  select string_agg(scenario || ': ' || detail, E'\n' order by scenario)
  into v_failed
  from extras_213_results
  where not passed;

  if v_failed is not null then
    raise exception '%', v_failed;
  end if;
end $$;

rollback;
