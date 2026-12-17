-- POS order archive: list open and closed comandas and open one dossier.
-- Apply after 215_pos_menu_sections.sql.
--
-- Read-only operational source. It does not change kitchen, payments, or the
-- event log. Payment method rows are included only for cash and management roles.
-- Everyone else still receives the paid total and the balance.

create index if not exists pos_orders_status_updated_idx
  on public.pos_orders (status, updated_at desc);

create or replace function public.pos_archive_can_see_payments(p_profile_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles
    where id = p_profile_id
      and status = 'active'
      and public.normalize_profile_role(role) in (
        'admin',
        'gerente',
        'gerente_general',
        'gerente_operaciones',
        'supervisor',
        'caja'
      )
  );
$$;

create or replace function public.pos_build_order_archive(
  p_from date,
  p_to date,
  p_scope text,
  p_channel text,
  p_search text,
  p_limit integer,
  p_offset integer
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope text := coalesce(nullif(trim(p_scope), ''), 'active');
  v_channel text := nullif(trim(p_channel), '');
  v_search text := nullif(trim(p_search), '');
  v_like text;
  v_from date;
  v_to date;
  v_start timestamptz;
  v_end timestamptz;
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 50);
  v_offset integer := least(greatest(coalesce(p_offset, 0), 0), 10000);
  v_total integer := 0;
  v_rows jsonb := '[]'::jsonb;
begin
  if v_scope not in ('active', 'closed', 'all') then
    raise exception 'Alcance no válido.';
  end if;

  if v_channel is not null and v_channel not in ('dine_in', 'takeout', 'delivery', 'online') then
    raise exception 'Canal no válido.';
  end if;

  v_from := coalesce(p_from, (now() at time zone 'America/Guatemala')::date);
  v_to := coalesce(p_to, v_from);
  if v_to < v_from then
    raise exception 'El rango de fechas no es válido.';
  end if;
  if v_to - v_from > 90 then
    raise exception 'El rango máximo es de 90 días.';
  end if;

  v_start := v_from::timestamp at time zone 'America/Guatemala';
  v_end := (v_to + 1)::timestamp at time zone 'America/Guatemala';

  if v_search is not null then
    v_like := '%' || replace(replace(replace(v_search, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  end if;

  with matched as (
    select o.*
    from public.pos_orders o
    where (
      v_channel is null
      or coalesce(nullif(btrim(o.sales_channel), ''), 'dine_in') = v_channel
    )
    and (
      v_search is null
      or coalesce(o.table_name, '') ilike v_like escape '\'
      or coalesce(o.waiter_name, '') ilike v_like escape '\'
      or (
        v_search ~ '^[0-9a-fA-F-]{2,}$'
        and replace(o.id::text, '-', '') like replace(lower(v_search), '-', '') || '%'
      )
    )
    and (
      (
        v_scope in ('active', 'all')
        and o.status = any (public.pos_table_service_active_statuses())
      )
      or (
        v_scope in ('closed', 'all')
        and o.status in ('paid', 'cancelled')
        and coalesce(o.paid_at, o.updated_at) >= v_start
        and coalesce(o.paid_at, o.updated_at) < v_end
      )
    )
  )
  select count(*)::integer into v_total from matched;

  with matched as (
    select o.*
    from public.pos_orders o
    where (
      v_channel is null
      or coalesce(nullif(btrim(o.sales_channel), ''), 'dine_in') = v_channel
    )
    and (
      v_search is null
      or coalesce(o.table_name, '') ilike v_like escape '\'
      or coalesce(o.waiter_name, '') ilike v_like escape '\'
      or (
        v_search ~ '^[0-9a-fA-F-]{2,}$'
        and replace(o.id::text, '-', '') like replace(lower(v_search), '-', '') || '%'
      )
    )
    and (
      (
        v_scope in ('active', 'all')
        and o.status = any (public.pos_table_service_active_statuses())
      )
      or (
        v_scope in ('closed', 'all')
        and o.status in ('paid', 'cancelled')
        and coalesce(o.paid_at, o.updated_at) >= v_start
        and coalesce(o.paid_at, o.updated_at) < v_end
      )
    )
  )
  select coalesce(jsonb_agg(row_payload order by sort_updated desc, sort_id desc), '[]'::jsonb)
  into v_rows
  from (
    select
      o.updated_at as sort_updated,
      o.id as sort_id,
      jsonb_build_object(
        'id', o.id,
        'comanda_no', upper(left(o.id::text, 8)),
        'table_id', o.table_id,
        'table_name', o.table_name,
        'area_name', o.area_name,
        'waiter_name', o.waiter_name,
        'status', o.status,
        'sales_channel', coalesce(nullif(btrim(o.sales_channel), ''), 'dine_in'),
        'total', o.total,
        'created_at', o.created_at,
        'updated_at', o.updated_at,
        'sent_at', o.sent_at,
        'paid_at', o.paid_at,
        'active', o.status = any (public.pos_table_service_active_statuses())
      ) as row_payload
    from matched o
    order by o.updated_at desc, o.id desc
    limit v_limit
    offset v_offset
  ) page;

  return jsonb_build_object(
    'rows', v_rows,
    'total', v_total,
    'limit', v_limit,
    'offset', v_offset
  );
end;
$$;

create or replace function public.pos_build_order_dossier(
  p_order_id uuid,
  p_reader_id uuid
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_order public.pos_orders;
  v_items jsonb := '[]'::jsonb;
  v_events jsonb := '[]'::jsonb;
  v_event_count integer := 0;
  v_tickets jsonb := '[]'::jsonb;
  v_amount_paid numeric := 0;
  v_payments jsonb := null;
  v_see_payments boolean := false;
begin
  select * into v_order from public.pos_orders where id = p_order_id;
  if v_order.id is null then
    raise exception 'La orden POS no existe.';
  end if;

  select coalesce(jsonb_agg(item_payload order by sort_created, sort_id), '[]'::jsonb)
  into v_items
  from (
    select
      i.created_at as sort_created,
      i.id as sort_id,
      jsonb_build_object(
        'id', i.id,
        'product_name', i.product_name,
        'quantity', i.quantity,
        'unit_price', i.unit_price,
        'total_price', i.total_price,
        'status', i.status,
        'notes', i.notes,
        'modifiers', coalesce(i.modifiers, '[]'::jsonb),
        'selected_options', coalesce(i.selected_options, '[]'::jsonb),
        'product_variant_name', i.product_variant_name,
        'selected_size', i.selected_size,
        'half_and_half', i.half_and_half,
        'created_at', i.created_at
      ) as item_payload
    from public.pos_order_items i
    where i.order_id = p_order_id
  ) items;

  select count(*)::integer into v_event_count
  from public.pos_order_events
  where order_id = p_order_id;

  select coalesce(jsonb_agg(event_payload order by sort_created, sort_id), '[]'::jsonb)
  into v_events
  from (
    select
      e.created_at as sort_created,
      e.id as sort_id,
      jsonb_build_object(
        'id', e.id,
        'event_type', e.event_type,
        'description', e.description,
        'created_at', e.created_at,
        'created_by', e.created_by,
        'actor_name', nullif(trim(coalesce(p.full_name, p.username, '')), '')
      ) as event_payload
    from public.pos_order_events e
    left join public.profiles p on p.id = e.created_by
    where e.order_id = p_order_id
    order by e.created_at desc, e.id desc
    limit 1000
  ) events;

  select coalesce(jsonb_agg(ticket_payload order by sort_created), '[]'::jsonb)
  into v_tickets
  from (
    select
      t.created_at as sort_created,
      jsonb_build_object(
        'id', t.id,
        'area_name', t.area_name,
        'status', t.status,
        'created_at', t.created_at,
        'started_at', t.started_at,
        'ready_at', t.ready_at,
        'served_at', t.served_at,
        'items', coalesce((
          select jsonb_agg(jsonb_build_object(
            'product_name', ti.product_name,
            'quantity', ti.quantity,
            'status', ti.status
          ) order by ti.created_at)
          from public.production_ticket_items ti
          where ti.ticket_id = t.id
        ), '[]'::jsonb)
      ) as ticket_payload
    from public.production_tickets t
    where t.order_id = p_order_id::text
  ) tickets;

  select coalesce(sum(p.amount), 0) into v_amount_paid
  from public.pos_order_payments p
  where p.order_id = p_order_id
    and p.status = 'paid';

  v_see_payments := public.pos_archive_can_see_payments(p_reader_id);
  if v_see_payments then
    select coalesce(jsonb_agg(payment_payload order by sort_created), '[]'::jsonb)
    into v_payments
    from (
      select
        p.created_at as sort_created,
        jsonb_build_object(
          'id', p.id,
          'payment_number', p.payment_number,
          'payment_method', p.payment_method,
          'amount', p.amount,
          'status', p.status,
          'paid_by_label', p.paid_by_label,
          'created_at', p.created_at,
          'actor_name', nullif(trim(coalesce(actor.full_name, actor.username, '')), '')
        ) as payment_payload
      from public.pos_order_payments p
      left join public.profiles actor on actor.id = p.created_by
      where p.order_id = p_order_id
    ) payments;
  end if;

  return jsonb_build_object(
    'order', jsonb_build_object(
      'id', v_order.id,
      'comanda_no', upper(left(v_order.id::text, 8)),
      'table_id', v_order.table_id,
      'table_name', v_order.table_name,
      'area_id', v_order.area_id,
      'area_name', v_order.area_name,
      'waiter_name', v_order.waiter_name,
      'status', v_order.status,
      'sales_channel', coalesce(nullif(btrim(v_order.sales_channel), ''), 'dine_in'),
      'subtotal', v_order.subtotal,
      'total', v_order.total,
      'notes', v_order.notes,
      'created_at', v_order.created_at,
      'updated_at', v_order.updated_at,
      'sent_at', v_order.sent_at,
      'paid_at', v_order.paid_at,
      'active', v_order.status = any (public.pos_table_service_active_statuses())
    ),
    'items', v_items,
    'events', v_events,
    'events_truncated', v_event_count > 1000,
    'tickets', v_tickets,
    'payment', jsonb_build_object(
      'amount_paid', v_amount_paid,
      'balance_due', greatest(0, coalesce(v_order.total, 0) - v_amount_paid),
      'payments', v_payments
    )
  );
end;
$$;

create or replace function public.list_pos_order_archive(
  p_from date default null,
  p_to date default null,
  p_scope text default 'active',
  p_channel text default null,
  p_search text default null,
  p_limit integer default 50,
  p_offset integer default 0
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Operacion no permitida.';
  end if;

  if not exists (
    select 1 from public.profiles
    where id = auth.uid() and status = 'active'
  ) then
    raise exception 'Operacion no permitida.';
  end if;

  return public.pos_build_order_archive(
    p_from, p_to, p_scope, p_channel, p_search, p_limit, p_offset
  );
end;
$$;

create or replace function public.get_pos_order_dossier(p_order_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Operacion no permitida.';
  end if;

  if not exists (
    select 1 from public.profiles
    where id = auth.uid() and status = 'active'
  ) then
    raise exception 'Operacion no permitida.';
  end if;

  if p_order_id is null then
    raise exception 'La orden POS no existe.';
  end if;

  return public.pos_build_order_dossier(p_order_id, auth.uid());
end;
$$;

create or replace function public.list_station_pos_order_archive(
  p_operator_session_token text,
  p_from date default null,
  p_to date default null,
  p_scope text default 'active',
  p_channel text default null,
  p_search text default null,
  p_limit integer default 50,
  p_offset integer default 0
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'Operacion no permitida.';
  end if;

  perform public.resolve_station_pos_operator_context(p_operator_session_token);

  return public.pos_build_order_archive(
    p_from, p_to, p_scope, p_channel, p_search, p_limit, p_offset
  );
end;
$$;

create or replace function public.get_station_pos_order_dossier(
  p_operator_session_token text,
  p_order_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ctx jsonb;
begin
  if auth.uid() is null then
    raise exception 'Operacion no permitida.';
  end if;

  if p_order_id is null then
    raise exception 'La orden POS no existe.';
  end if;

  v_ctx := public.resolve_station_pos_operator_context(p_operator_session_token);

  return public.pos_build_order_dossier(
    p_order_id,
    (v_ctx ->> 'operator_profile_id')::uuid
  );
end;
$$;

revoke all on function public.pos_archive_can_see_payments(uuid) from public, anon, authenticated;
revoke all on function public.pos_build_order_archive(date, date, text, text, text, integer, integer) from public, anon, authenticated;
revoke all on function public.pos_build_order_dossier(uuid, uuid) from public, anon, authenticated;

revoke all on function public.list_pos_order_archive(date, date, text, text, text, integer, integer) from public, anon;
revoke all on function public.get_pos_order_dossier(uuid) from public, anon;
revoke all on function public.list_station_pos_order_archive(text, date, date, text, text, text, integer, integer) from public, anon;
revoke all on function public.get_station_pos_order_dossier(text, uuid) from public, anon;

grant execute on function public.list_pos_order_archive(date, date, text, text, text, integer, integer) to authenticated;
grant execute on function public.get_pos_order_dossier(uuid) to authenticated;
grant execute on function public.list_station_pos_order_archive(text, date, date, text, text, text, integer, integer) to authenticated;
grant execute on function public.get_station_pos_order_dossier(text, uuid) to authenticated;

comment on function public.list_pos_order_archive(date, date, text, text, text, integer, integer) is
  'Lists POS comandas for the operational archive. Active scope ignores the date range. Closed scope uses America/Guatemala dates on paid_at, or updated_at when unpaid.';

comment on function public.get_pos_order_dossier(uuid) is
  'Returns one POS comanda with items, kitchen tickets, the full event timeline and payment totals. Payment method rows only for cash and management roles.';
