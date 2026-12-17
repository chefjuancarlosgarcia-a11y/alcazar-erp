-- Delivery and takeout orders move to the cashier queue when the kitchen
-- marks the last item served. Dine-in still requires an explicit bill request.
-- Apply after 212_pos_pizza_half_and_half.sql.

create or replace function public.release_counter_order_to_cashier(p_order_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.pos_orders;
  v_open integer;
  v_served integer;
  v_updated uuid;
  v_actor uuid;
begin
  if p_order_id is null then
    return;
  end if;

  select * into v_order
  from public.pos_orders
  where id = p_order_id
  for update;

  if v_order.id is null then
    return;
  end if;

  if v_order.sales_channel not in ('delivery', 'takeout') then
    return;
  end if;

  if v_order.status not in ('open', 'sent', 'awaiting_bill') then
    return;
  end if;

  select
    count(*) filter (where status not in ('served', 'cancelled')),
    count(*) filter (where status = 'served')
  into v_open, v_served
  from public.pos_order_items
  where order_id = p_order_id;

  if coalesce(v_open, 0) > 0 or coalesce(v_served, 0) = 0 then
    return;
  end if;

  update public.pos_orders
  set status = 'sent_to_cashier'
  where id = p_order_id
    and status in ('open', 'sent', 'awaiting_bill')
  returning id into v_updated;

  if v_updated is null then
    return;
  end if;

  select p.id into v_actor
  from public.profiles p
  where p.id = auth.uid();

  insert into public.pos_order_events (order_id, event_type, description, created_by)
  values (
    p_order_id,
    'sent_to_cashier',
    case v_order.sales_channel
      when 'delivery' then 'Pedido delivery listo en cocina. Enviado a caja.'
      else 'Pedido para llevar listo en cocina. Enviado a caja.'
    end,
    v_actor
  );
end;
$$;

revoke all on function public.release_counter_order_to_cashier(uuid) from public, anon, authenticated;

comment on function public.release_counter_order_to_cashier(uuid) is
  'Moves a delivery or takeout order to sent_to_cashier once every item is served or cancelled. Called from the KDS item sync trigger.';

create or replace function public.sync_pos_item_from_ticket_item()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  order_item public.pos_order_items;
  next_status text;
begin
  if new.status is not distinct from old.status then
    return new;
  end if;
  next_status := case new.status
    when 'in_production' then 'in_production'
    when 'ready' then 'ready'
    when 'served' then 'served'
    when 'cancelled' then 'cancelled'
    when 'problem' then 'error'
    else null
  end;
  if next_status is null then
    return new;
  end if;
  update public.pos_order_items
  set status = next_status
  where id::text = new.order_item_id and production_ticket_id = new.ticket_id
  returning * into order_item;
  if order_item.id is not null then
    insert into public.pos_order_events (order_id, event_type, description, created_by)
    values (
      order_item.order_id,
      'production_' || next_status,
      order_item.product_name || ': estado de produccion actualizado a ' || next_status || '.',
      auth.uid()
    );
    if next_status = 'served' then
      perform public.release_counter_order_to_cashier(order_item.order_id);
    end if;
  end if;
  return new;
end;
$$;
