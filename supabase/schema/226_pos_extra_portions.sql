-- Apply after 214_station_pos_extra_groups_read.sql.
--
-- origin/main uses 215 through 221 for Finance. 222_bakery_finished_goods_demand.sql
-- belongs to this ERP on feat/bakery-finished-goods-demand and is already on Stage.
-- 223 and 224 are the later bakery files on that branch. 225_management_paid_orders_board.sql
-- is also on Stage. 222_cash_session_open_guard.sql is on fix/shared-cash-session.
-- 226 is the next free number. 214 stays exactly as applied on Stage.
-- This migration adds the portion cap and replaces the station read so the catalog returns it.
--
-- max_portions belongs to the reusable extra and is shared by every dish that
-- uses it. Existing rows keep 1. Group max_selections still counts distinct
-- choices: two portions of one choice are one selection.
--
-- The server stores one integer quantity on the snapshot. Price, ticket, KDS
-- and inventory all read that quantity. A line with several dishes multiplies
-- consumption by the line units. A saved line without quantity is one portion.
-- A line that already left draft stays frozen.

alter table public.pos_extra_choices
  add column if not exists max_portions integer not null default 1;

alter table public.pos_extra_choices
  drop constraint if exists pos_extra_choices_max_portions_check;

alter table public.pos_extra_choices
  add constraint pos_extra_choices_max_portions_check
  check (max_portions >= 1);

create or replace function public.pos_resolve_simple_extras(
  p_product_id uuid,
  p_selections jsonb
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_product public.pos_products;
  v_raw jsonb := coalesce(p_selections, '[]'::jsonb);
  v_choice_ids uuid[] := '{}';
  v_quantities integer[] := '{}';
  v_seen uuid[] := '{}';
  v_choice_id uuid;
  v_qty integer;
  v_index integer;
  v_elem jsonb;
  v_value jsonb;
  v_key text;
  v_choice public.pos_extra_choices;
  v_group public.pos_extra_groups;
  v_count integer;
  v_selected jsonb := '[]'::jsonb;
  v_total numeric := 0;
begin
  select * into v_product from public.pos_products where id = p_product_id;
  if v_product.id is null then
    raise exception 'Producto no disponible.';
  end if;

  if v_raw = 'null'::jsonb then
    v_raw := '[]'::jsonb;
  end if;

  if jsonb_typeof(v_raw) = 'array' then
    for v_elem in select value from jsonb_array_elements(v_raw) loop
      v_qty := 1;
      if jsonb_typeof(v_elem) = 'object' then
        if v_elem ? 'quantity' then
          if jsonb_typeof(v_elem -> 'quantity') <> 'number'
            or (v_elem ->> 'quantity')::numeric <> trunc((v_elem ->> 'quantity')::numeric)
            or (v_elem ->> 'quantity')::numeric < 1
            or (v_elem ->> 'quantity')::numeric > 1000000
          then
            raise exception 'Seleccion de extras invalida.';
          end if;
          v_qty := (v_elem ->> 'quantity')::integer;
        end if;
        v_choice_id := nullif(v_elem ->> 'choice_id', '')::uuid;
      elsif jsonb_typeof(v_elem) = 'string' then
        v_choice_id := nullif(v_elem #>> '{}', '')::uuid;
      else
        raise exception 'Seleccion de extras invalida.';
      end if;
      if v_choice_id is not null then
        v_choice_ids := array_append(v_choice_ids, v_choice_id);
        v_quantities := array_append(v_quantities, v_qty);
      end if;
    end loop;
  elsif jsonb_typeof(v_raw) = 'object' then
    for v_key, v_value in select key, value from jsonb_each(v_raw) loop
      if jsonb_typeof(v_value) = 'array' then
        for v_elem in select value from jsonb_array_elements(v_value) loop
          v_choice_id := nullif(v_elem #>> '{}', '')::uuid;
          if v_choice_id is not null then
            v_choice_ids := array_append(v_choice_ids, v_choice_id);
            v_quantities := array_append(v_quantities, 1);
          end if;
        end loop;
      elsif jsonb_typeof(v_value) = 'string' then
        v_choice_id := nullif(v_value #>> '{}', '')::uuid;
        if v_choice_id is not null then
          v_choice_ids := array_append(v_choice_ids, v_choice_id);
          v_quantities := array_append(v_quantities, 1);
        end if;
      elsif v_value = 'null'::jsonb then
        null;
      else
        raise exception 'Seleccion de extras invalida.';
      end if;
    end loop;
  else
    raise exception 'Seleccion de extras invalida.';
  end if;

  if coalesce(array_length(v_choice_ids, 1), 0) = 0 then
    if v_product.product_type = 'simple' and exists (
      select 1
      from public.pos_product_extra_groups link
      join public.pos_extra_groups grp on grp.id = link.group_id
      where link.product_id = p_product_id
        and grp.is_active = true
        and grp.required = true
    ) then
      raise exception 'Seleccion de extras incompleta.';
    end if;

    return jsonb_build_object(
      'selected_extras', '[]'::jsonb,
      'extras_total', 0,
      'base_price', coalesce(v_product.price, 0),
      'base_recipe_id', v_product.recipe_id,
      'applied', false
    );
  end if;

  if v_product.product_type <> 'simple' then
    raise exception 'Los extras con receta solo aplican a platillos simples.';
  end if;

  for v_index in 1 .. coalesce(array_length(v_choice_ids, 1), 0) loop
    v_choice_id := v_choice_ids[v_index];
    v_qty := v_quantities[v_index];
    if v_choice_id = any (v_seen) then
      raise exception 'Seleccion de extras invalida.';
    end if;
    v_seen := array_append(v_seen, v_choice_id);

    select * into v_choice from public.pos_extra_choices where id = v_choice_id;
    if v_choice.id is null or v_choice.is_active is not true then
      raise exception 'Extra no disponible.';
    end if;

    select grp.* into v_group
    from public.pos_extra_groups grp
    join public.pos_product_extra_groups link on link.group_id = grp.id
    where grp.id = v_choice.group_id
      and link.product_id = p_product_id
      and grp.is_active = true;

    if v_group.id is null then
      raise exception 'El extra no pertenece a este platillo.';
    end if;

    if not public.pos_extra_recipe_is_sellable(v_choice.recipe_id) then
      raise exception 'Extra sin receta valida.';
    end if;

    if v_qty > coalesce(v_choice.max_portions, 1) then
      raise exception 'Seleccion de extras invalida.';
    end if;

    v_total := v_total + round(coalesce(v_choice.price, 0) * v_qty, 2);
    v_selected := v_selected || jsonb_build_array(jsonb_build_object(
      'group_id', v_group.id,
      'group_name', v_group.name,
      'choice_id', v_choice.id,
      'choice_name', v_choice.name,
      'price', coalesce(v_choice.price, 0),
      'quantity', v_qty,
      'recipe_id', v_choice.recipe_id
    ));
  end loop;

  for v_group in
    select grp.*
    from public.pos_extra_groups grp
    join public.pos_product_extra_groups link on link.group_id = grp.id
    where link.product_id = p_product_id
      and grp.is_active = true
  loop
    select count(*) into v_count
    from jsonb_array_elements(v_selected) elem
    where (elem ->> 'group_id')::uuid = v_group.id;

    if v_group.required and v_count = 0 then
      raise exception 'Seleccion de extras incompleta.';
    end if;
    if v_count > 0 and v_count < v_group.min_selections then
      raise exception 'Seleccion de extras incompleta.';
    end if;
    if v_group.selection_mode = 'single' and v_count > 1 then
      raise exception 'Seleccion de extras invalida.';
    end if;
    if v_group.max_selections is not null and v_count > v_group.max_selections then
      raise exception 'Seleccion de extras invalida.';
    end if;
  end loop;

  return jsonb_build_object(
    'selected_extras', v_selected,
    'extras_total', v_total,
    'base_price', coalesce(v_product.price, 0),
    'base_recipe_id', v_product.recipe_id,
    'applied', true
  );
end;
$$;

create or replace function public.pos_send_consumption(
  p_order_id uuid,
  p_ticket_ids uuid[] default null
)
returns table (
  item_id uuid,
  ingredient_name text,
  unit text,
  area_id text,
  area_name text,
  quantity numeric
)
language sql
stable
security definer
set search_path = ''
as $$
  select
    parts.item_id,
    max(parts.ingredient_name) as ingredient_name,
    max(parts.unit) as unit,
    parts.area_id,
    max(parts.area_name) as area_name,
    sum(parts.quantity) as quantity
  from (
    select
      ri.inventory_item_id as item_id,
      ri.ingredient_name,
      ri.unit,
      poi.production_area_id as area_id,
      ar.name as area_name,
      (ri.quantity * poi.quantity) as quantity
    from public.pos_order_items poi
    join public.pos_products pop on pop.id = poi.product_id
    join public.standard_recipes sr on sr.id = poi.recipe_id
    join public.recipe_ingredients ri on ri.recipe_id = sr.id
    join public.areas ar on ar.id = poi.production_area_id
    where poi.order_id = p_order_id
      and not poi.is_test_item
      and poi.recipe_id is not null
      and (public.evaluate_pos_inventory_deduction(pop, poi) ->> 'deduct')::boolean = true
      and (
        (p_ticket_ids is null and poi.status = 'draft')
        or (p_ticket_ids is not null and poi.production_ticket_id = any (p_ticket_ids))
      )

    union all

    select
      ri.inventory_item_id,
      ri.ingredient_name,
      ri.unit,
      poi.production_area_id,
      ar.name,
      (
        (ri.quantity / sr.yield_quantity)
        * poi.quantity
        * case
            when coalesce(extra.value ->> 'quantity', '') ~ '^[0-9]+$'
              then (extra.value ->> 'quantity')::numeric
            else 1
          end
      ) as quantity
    from public.pos_order_items poi
    join public.pos_products pop on pop.id = poi.product_id
    join public.areas ar on ar.id = poi.production_area_id
    cross join lateral jsonb_array_elements(coalesce(poi.selected_extras, '[]'::jsonb)) as extra(value)
    join public.standard_recipes sr on sr.id = nullif(extra.value ->> 'recipe_id', '')::uuid
    join public.recipe_ingredients ri on ri.recipe_id = sr.id
    where poi.order_id = p_order_id
      and pop.product_type = 'simple'
      and not poi.is_test_item
      and sr.yield_quantity > 0
      and (public.evaluate_pos_inventory_deduction(pop, poi) ->> 'deduct')::boolean = true
      and (
        (p_ticket_ids is null and poi.status = 'draft')
        or (p_ticket_ids is not null and poi.production_ticket_id = any (p_ticket_ids))
      )
  ) parts
  group by parts.item_id, parts.area_id;
$$;

create or replace function public.production_ticket_items_append_extra_labels()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_extras jsonb;
  v_extra jsonb;
  v_label text;
  v_mods jsonb;
  v_qty integer;
  v_name text;
begin
  select coalesce(poi.selected_extras, '[]'::jsonb)
  into v_extras
  from public.pos_order_items poi
  join public.pos_products pop on pop.id = poi.product_id
  where poi.id::text = new.order_item_id
    and pop.product_type = 'simple';

  if v_extras is null or jsonb_typeof(v_extras) <> 'array' or jsonb_array_length(v_extras) = 0 then
    return new;
  end if;

  v_mods := coalesce(new.modifiers, '[]'::jsonb);
  if jsonb_typeof(v_mods) <> 'array' then
    v_mods := '[]'::jsonb;
  end if;

  for v_extra in select value from jsonb_array_elements(v_extras) loop
    v_name := coalesce(nullif(trim(v_extra ->> 'choice_name'), ''), 'sin nombre');
    v_qty := case
      when coalesce(v_extra ->> 'quantity', '') ~ '^[0-9]+$' then (v_extra ->> 'quantity')::integer
      else 1
    end;
    if v_qty > 1 then
      v_label := '+' || v_qty::text || ' porciones de ' || lower(v_name);
    else
      v_label := 'Extra: ' || v_name;
    end if;
    if not (v_mods @> jsonb_build_array(v_label)) then
      v_mods := v_mods || jsonb_build_array(v_label);
    end if;
  end loop;

  new.modifiers := v_mods;
  return new;
end;
$$;

create or replace function public.list_station_pos_extra_groups(
  p_operator_session_token text,
  p_product_ids uuid[]
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if p_product_ids is null or cardinality(p_product_ids) = 0 then
    return '[]'::jsonb;
  end if;

  perform public.resolve_station_pos_operator_context(p_operator_session_token, false);

  return coalesce((
    select jsonb_agg(row_data order by row_data ->> 'product_id', row_data -> 'group' ->> 'sort_order', row_data -> 'group' ->> 'name')
    from (
      select jsonb_build_object(
        'product_id', link.product_id,
        'group', jsonb_build_object(
          'id', grp.id,
          'name', grp.name,
          'sort_order', grp.sort_order,
          'required', grp.required,
          'selection_mode', grp.selection_mode,
          'min_selections', grp.min_selections,
          'max_selections', grp.max_selections,
          'is_active', grp.is_active,
          'choices', coalesce((
            select jsonb_agg(
              jsonb_build_object(
                'id', choice.id,
                'group_id', choice.group_id,
                'name', choice.name,
                'sort_order', choice.sort_order,
                'price', choice.price,
                'recipe_id', choice.recipe_id,
                'is_active', choice.is_active,
                'max_portions', choice.max_portions
              )
              order by choice.sort_order, choice.name
            )
            from public.pos_extra_choices choice
            where choice.group_id = grp.id
              and choice.is_active = true
          ), '[]'::jsonb)
        )
      ) as row_data
      from public.pos_product_extra_groups link
      join public.pos_extra_groups grp on grp.id = link.group_id
      where link.product_id = any (p_product_ids)
        and grp.is_active = true
    ) built
  ), '[]'::jsonb);
end;
$$;

revoke all on function public.pos_resolve_simple_extras(uuid, jsonb) from public;
revoke all on function public.pos_send_consumption(uuid, uuid[]) from public;
grant execute on function public.pos_resolve_simple_extras(uuid, jsonb) to authenticated;
grant execute on function public.pos_send_consumption(uuid, uuid[]) to authenticated;

revoke all on function public.list_station_pos_extra_groups(text, uuid[])
  from public, anon, authenticated, service_role;
grant execute on function public.list_station_pos_extra_groups(text, uuid[]) to authenticated;
