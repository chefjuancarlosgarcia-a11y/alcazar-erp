-- Apply after 212_pos_simple_extras.sql.
--
-- Draft lines of a simple dish can gain or lose extras. The server re-reads the
-- catalog for that new selection and stores the confirmed price, name and recipe.
-- A line whose selection did not change keeps the snapshot already saved.
-- A line that already left draft stays frozen.
--
-- Kitchen tickets gain one "Extra: {nombre}" label per saved choice. A label
-- already present is not repeated.
--
-- Station draft edits use update_station_pos_order_item(..., p_extra_selections).
-- The previous 5-argument function remains for quantity-only updates.
-- Classic draft edits update pos_order_items.selected_extras. The trigger sets
-- the price. Delivery fees and the food-cost report are out of scope.
--
-- Browser check still pending: mobile viewport, Gerencia and operación, on
-- isolated local Supabase or Stage. Assign the group, edit the draft extra,
-- reopen the order, and read the KDS label on classic POS and station POS.
-- See 213_test_pos_simple_extras_ui.sql. Merge, deploy, and the real salad
-- stay pending.

create or replace function public.pos_order_items_freeze_simple_extras()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolved jsonb;
  v_product public.pos_products;
begin
  if tg_op = 'UPDATE' then
    if old.status <> 'draft' then
      if new.selected_extras is distinct from old.selected_extras
        or (
          coalesce(old.selected_extras, '[]'::jsonb) <> '[]'::jsonb
          and (
            new.unit_price is distinct from old.unit_price
            or new.recipe_id is distinct from old.recipe_id
          )
        ) then
        raise exception 'La seleccion de extras guardada no cambia si el catalogo cambia.';
      end if;
      if coalesce(old.selected_extras, '[]'::jsonb) <> '[]'::jsonb then
        new.total_price := round(new.unit_price * new.quantity, 2);
      end if;
      return new;
    end if;

    if new.selected_extras is distinct from old.selected_extras then
      v_resolved := public.pos_resolve_simple_extras(new.product_id, new.selected_extras);
      if coalesce((v_resolved ->> 'applied')::boolean, false) then
        new.selected_extras := v_resolved -> 'selected_extras';
        new.unit_price := round(
          coalesce((v_resolved ->> 'base_price')::numeric, 0)
          + coalesce((v_resolved ->> 'extras_total')::numeric, 0),
          2
        );
        new.recipe_id := nullif(v_resolved ->> 'base_recipe_id', '')::uuid;
      else
        select * into v_product from public.pos_products where id = new.product_id;
        new.selected_extras := '[]'::jsonb;
        new.unit_price := round(coalesce(v_product.price, 0), 2);
        new.recipe_id := v_product.recipe_id;
      end if;
      new.total_price := round(new.unit_price * new.quantity, 2);
      return new;
    end if;

    if coalesce(old.selected_extras, '[]'::jsonb) <> '[]'::jsonb
      and (
        new.unit_price is distinct from old.unit_price
        or new.recipe_id is distinct from old.recipe_id
      ) then
      raise exception 'La seleccion de extras guardada no cambia si el catalogo cambia.';
    end if;
    if coalesce(old.selected_extras, '[]'::jsonb) <> '[]'::jsonb then
      new.total_price := round(new.unit_price * new.quantity, 2);
    end if;
    return new;
  end if;

  v_resolved := public.pos_resolve_simple_extras(new.product_id, new.selected_extras);
  if coalesce((v_resolved ->> 'applied')::boolean, false) then
    new.selected_extras := v_resolved -> 'selected_extras';
    new.unit_price := round(
      coalesce((v_resolved ->> 'base_price')::numeric, 0)
      + coalesce((v_resolved ->> 'extras_total')::numeric, 0),
      2
    );
    new.total_price := round(new.unit_price * new.quantity, 2);
    new.recipe_id := nullif(v_resolved ->> 'base_recipe_id', '')::uuid;
  end if;
  return new;
end;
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
    v_label := 'Extra: ' || coalesce(nullif(trim(v_extra ->> 'choice_name'), ''), 'sin nombre');
    if not (v_mods @> jsonb_build_array(v_label)) then
      v_mods := v_mods || jsonb_build_array(v_label);
    end if;
  end loop;

  new.modifiers := v_mods;
  return new;
end;
$$;

drop trigger if exists production_ticket_items_append_extra_labels on public.production_ticket_items;
create trigger production_ticket_items_append_extra_labels
  before insert on public.production_ticket_items
  for each row execute function public.production_ticket_items_append_extra_labels();

revoke all on function public.production_ticket_items_append_extra_labels() from public, anon, authenticated, service_role;

create or replace function public.update_station_pos_order_item(
  p_operator_session_token text,
  p_order_id uuid,
  p_item_id uuid,
  p_quantity numeric,
  p_idempotency_key text,
  p_extra_selections jsonb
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
  v_item public.pos_order_items;
  v_qty numeric;
  v_result jsonb;
  v_generic constant text := 'Operacion no permitida.';
begin
  if auth.uid() is null then
    raise exception '%', v_generic;
  end if;

  v_qty := coalesce(p_quantity, 0);
  if v_qty <= 0 then
    raise exception 'Cantidad invalida.';
  end if;

  v_fingerprint := public.station_pos_request_fingerprint(
    'update_order_item',
    jsonb_build_object(
      'order_id', p_order_id,
      'item_id', p_item_id,
      'quantity', v_qty,
      'extra_selections', coalesce(p_extra_selections, '[]'::jsonb)
    )
  );
  v_idem_key := public.station_pos_resolve_idempotency_key(p_idempotency_key, v_fingerprint);

  v_cached := public.station_pos_idempotency_replay_if_completed(
    p_operator_session_token, 'update_order_item', v_idem_key, v_fingerprint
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
    v_device_id, v_station_id, v_op_session_id, v_idem_key, 'update_order_item', v_fingerprint
  );
  if v_cached is not null then
    return v_cached;
  end if;

  perform public.station_pos_extend_operator_idle(v_op_session_id);
  perform public.station_pos_assert_order_open_for_drafts(p_order_id, v_operator_id);

  update public.pos_order_items i
  set quantity = v_qty,
      selected_extras = coalesce(p_extra_selections, '[]'::jsonb),
      total_price = v_qty * i.unit_price
  where i.id = p_item_id
    and i.order_id = p_order_id
    and i.status = 'draft'
  returning * into v_item;

  if v_item.id is null then
    raise exception '%', v_generic;
  end if;

  v_result := jsonb_build_object(
    'item_id', v_item.id,
    'order_id', p_order_id,
    'quantity', v_item.quantity,
    'unit_price', v_item.unit_price,
    'total_price', v_item.total_price,
    'selected_extras', coalesce(v_item.selected_extras, '[]'::jsonb)
  );

  perform public.station_pos_record_audit(
    p_order_id, v_operator_id, v_actor_id, v_station_id, v_device_id, v_op_session_id,
    'update_order_item', v_fingerprint, v_result
  );
  perform public.station_pos_idempotency_complete(v_device_id, v_idem_key, v_result);
  return v_result;
exception
  when others then
    if sqlerrm in (
      'Cantidad invalida.',
      'La orden POS no existe.',
      'Extra no disponible.',
      'Extra sin receta valida.',
      'El extra no pertenece a este platillo.',
      'Seleccion de extras invalida.',
      'Seleccion de extras incompleta.',
      'Los extras con receta solo aplican a platillos simples.',
      'La seleccion de extras guardada no cambia si el catalogo cambia.',
      'Producto no disponible.'
    ) then
      raise;
    end if;
    if sqlerrm like 'Conflicto de idempotencia:%' or sqlerrm = 'Se requiere clave de idempotencia.' then
      raise;
    end if;
    raise exception '%', v_generic;
end;
$$;

revoke all on function public.update_station_pos_order_item(text, uuid, uuid, numeric, text, jsonb) from public;
grant execute on function public.update_station_pos_order_item(text, uuid, uuid, numeric, text, jsonb) to authenticated;
