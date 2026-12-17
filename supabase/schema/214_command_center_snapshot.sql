-- Command center and catalog pages.
-- Apply after 213_pos_counter_order_cashier_release.sql.
--
-- Admin and gerente general were downloading a year of pos_orders with every
-- line item, plus full inventory and recipe catalogs, just to paint KPIs.
-- These functions return aggregates and one page of rows.
--
-- Year control (must match snapshot.current.year):
-- select coalesce(sum(o.total), 0), count(*)
-- from public.pos_orders o
-- where o.status <> 'cancelled'
--   and o.created_at >= date_trunc('year', now() at time zone 'America/Guatemala') at time zone 'America/Guatemala'
--   and o.created_at <= now();

create index if not exists pos_orders_open_created_idx
  on public.pos_orders (created_at desc)
  where status <> 'cancelled';

create index if not exists production_tickets_open_created_idx
  on public.production_tickets (created_at desc)
  where status not in ('served', 'cancelled');

create or replace function public.command_center_sales_window(p_start timestamptz, p_end timestamptz)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'total', coalesce(sum(o.total), 0),
    'orders', count(*)::integer,
    'averageTicket', case
      when count(*) = 0 then 0
      else coalesce(sum(o.total), 0) / count(*)
    end
  )
  from public.pos_orders o
  where o.status <> 'cancelled'
    and o.created_at >= p_start
    and o.created_at <= p_end;
$$;

revoke all on function public.command_center_sales_window(timestamptz, timestamptz) from public, anon, authenticated;

create or replace function public.get_command_center_snapshot()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text;
  v_now timestamptz := now();
  v_local timestamp := v_now at time zone 'America/Guatemala';
  v_day_start timestamptz;
  v_week_start timestamptz;
  v_month_start timestamptz;
  v_year_start timestamptz;
  v_today date;
  v_week_date date;
  v_day jsonb;
  v_week jsonb;
  v_month jsonb;
  v_year jsonb;
  v_prev_day jsonb;
  v_prev_week jsonb;
  v_prev_month jsonb;
  v_prev_year jsonb;
  v_active_tables integer := 0;
  v_active_tickets integer := 0;
  v_pending integer := 0;
  v_in_production integer := 0;
  v_ready integer := 0;
  v_late integer := 0;
  v_avg_minutes integer := 0;
  v_low_stock integer := 0;
  v_out_stock integer := 0;
  v_low_only integer := 0;
  v_req_pending integer := 0;
  v_req_partial integer := 0;
  v_late_people integer := 0;
  v_absences integer := 0;
  v_inside integer := 0;
  v_zero_cost integer := 0;
  v_avg_food numeric := 0;
  v_yield_impact numeric := 0;
  v_yield_below integer := 0;
  v_grace integer := 0;
  v_alerts jsonb := '[]'::jsonb;
begin
  select public.normalize_profile_role(role) into v_role
  from public.profiles
  where id = auth.uid()
    and status = 'active';

  if v_role is null or v_role not in ('admin', 'ceo', 'gerente_general') then
    raise exception 'No tienes permiso para el centro de comando.';
  end if;

  v_day_start := date_trunc('day', v_local) at time zone 'America/Guatemala';
  v_week_start := date_trunc('week', v_local) at time zone 'America/Guatemala';
  v_month_start := date_trunc('month', v_local) at time zone 'America/Guatemala';
  v_year_start := date_trunc('year', v_local) at time zone 'America/Guatemala';
  v_today := v_local::date;
  v_week_date := (v_week_start at time zone 'America/Guatemala')::date;

  v_day := public.command_center_sales_window(v_day_start, v_now);
  v_week := public.command_center_sales_window(v_week_start, v_now);
  v_month := public.command_center_sales_window(v_month_start, v_now);
  v_year := public.command_center_sales_window(v_year_start, v_now);
  v_prev_day := public.command_center_sales_window(v_day_start - (v_now - v_day_start) - interval '1 millisecond', v_day_start - interval '1 millisecond');
  v_prev_week := public.command_center_sales_window(v_week_start - (v_now - v_week_start) - interval '1 millisecond', v_week_start - interval '1 millisecond');
  v_prev_month := public.command_center_sales_window(v_month_start - (v_now - v_month_start) - interval '1 millisecond', v_month_start - interval '1 millisecond');
  v_prev_year := public.command_center_sales_window(v_year_start - (v_now - v_year_start) - interval '1 millisecond', v_year_start - interval '1 millisecond');

  select count(*)::integer into v_active_tables
  from public.pos_orders o
  where o.status in ('open', 'awaiting_bill', 'sent_to_cashier')
    and o.created_at >= v_day_start
    and o.created_at <= v_now;

  select count(*)::integer into v_active_tickets
  from public.production_tickets t
  where t.status not in ('served', 'cancelled');

  select
    count(*) filter (where t.status = 'pending')::integer,
    count(*) filter (where t.status = 'in_production')::integer,
    count(*) filter (where t.status = 'ready')::integer,
    count(*) filter (
      where t.status not in ('served', 'cancelled')
        and extract(epoch from (v_now - t.created_at)) / 60 > 15
    )::integer
  into v_pending, v_in_production, v_ready, v_late
  from public.production_tickets t
  where t.created_at >= v_day_start
    and t.created_at <= v_now
    and t.status not in ('served', 'cancelled');

  select coalesce(round(avg(area_avg)), 0)::integer into v_avg_minutes
  from (
    select case
      when count(*) filter (where t.ready_at is not null) = 0 then 0
      else round(avg(extract(epoch from (t.ready_at - t.created_at)) / 60) filter (where t.ready_at is not null))
    end as area_avg
    from public.production_tickets t
    where t.created_at >= v_day_start
      and t.created_at <= v_now
    group by coalesce(t.area_name, t.area_id)
  ) areas;

  select
    count(*) filter (where s.quantity <= s.minimum_quantity)::integer,
    count(*) filter (where s.quantity <= 0)::integer,
    count(*) filter (where s.quantity > 0 and s.quantity <= s.minimum_quantity)::integer
  into v_low_stock, v_out_stock, v_low_only
  from public.area_inventory s;

  select
    count(*) filter (where r.status in ('draft', 'pending', 'approved'))::integer,
    count(*) filter (where r.status in ('partially_fulfilled', 'pending_fulfillment'))::integer
  into v_req_pending, v_req_partial
  from public.requisitions r
  where r.is_test = false
    and r.status in ('draft', 'pending', 'approved', 'partially_fulfilled', 'pending_fulfillment');

  v_grace := coalesce(public.get_attendance_late_grace_minutes(), 0);

  select count(*)::integer into v_late_people
  from (
    select s.employee_id
    from public.employee_schedules s
    join public.profiles p on p.id = s.employee_id
    left join public.shift_types st on st.id = s.shift_type_id
    where s.shift_date = v_today
      and s.status in ('published', 'draft')
      and s.is_work_day
      and s.start_time is not null
      and coalesce(st.is_rest_day, false) = false
      and coalesce(st.is_holiday, false) = false
      and coalesce(s.shift_type, '') not in ('rest', 'asueto')
      and exists (
        select 1
        from public.attendance_marks m
        where m.employee_id = s.employee_id
          and m.mark_type = 'entrada'
          and (m.marked_at at time zone 'America/Guatemala')::date = v_today
          and extract(epoch from (
            m.marked_at at time zone 'America/Guatemala' - (s.shift_date + s.start_time)
          )) / 60 > v_grace
      )
  ) late_rows;

  select count(*)::integer into v_absences
  from public.profiles p
  where p.status = 'active'
    and not exists (
      select 1
      from public.attendance_marks m
      where m.employee_id = p.id
        and m.mark_type = 'entrada'
        and (m.marked_at at time zone 'America/Guatemala')::date = v_today
    );

  select count(*)::integer into v_inside
  from (
    select distinct on (m.employee_id) m.mark_type
    from public.attendance_marks m
    where m.mark_type in ('entrada', 'salida', 'salida_final')
      and (m.marked_at at time zone 'America/Guatemala')::date = v_today
    order by m.employee_id, m.marked_at desc
  ) last_mark
  where last_mark.mark_type = 'entrada';

  select count(*)::integer into v_zero_cost
  from public.standard_recipes r
  where r.active = true
    and coalesce(r.estimated_cost, 0) = 0;

  select coalesce(avg(
    case
      when coalesce(p.price, 0) = 0 then 0
      else (coalesce(r.estimated_cost, 0) / p.price) * 100
    end
  ), 0) into v_avg_food
  from public.pos_products p
  left join public.standard_recipes r on r.id = p.recipe_id
  where p.active = true
    and p.recipe_id is not null;

  select coalesce(sum(
    coalesce(a.waste_weight, 0) * coalesce(nullif(i.usable_cost, 0), i.weighted_average_cost, 0)
  ), 0) into v_yield_impact
  from public.yield_audits a
  join public.inventory_items i on i.id = a.inventory_item_id
  where a.audit_date >= v_week_date
    and a.audit_date <= v_today;

  select count(*)::integer into v_yield_below
  from public.yield_audits a
  join public.inventory_yield_profiles yp
    on yp.inventory_item_id = a.inventory_item_id
   and yp.active = true
  where a.audit_date >= v_week_date
    and a.audit_date <= v_today
    and a.yield_percent < yp.minimum_acceptable_yield_percent;

  select coalesce(jsonb_agg(jsonb_build_object(
    'priority', alert.priority,
    'type', alert.type,
    'area', alert.area,
    'detail', alert.detail,
    'action', alert.action
  )), '[]'::jsonb)
  into v_alerts
  from (
    select priority, type, area, detail, action
    from (
      select
        0 as sort_rank,
        'critical'::text as priority,
        'Stock agotado'::text as type,
        coalesce(ar.name, s.area_id::text, 'Inventario') as area,
        coalesce(ii.name, 'Producto') as detail,
        'Generar requisición'::text as action
      from public.area_inventory s
      left join public.inventory_items ii on ii.id = s.item_id
      left join public.areas ar on ar.id::text = s.area_id::text
      where s.quantity <= 0

      union all

      select
        1,
        'high',
        'Stock bajo',
        coalesce(ar.name, s.area_id::text, 'Inventario'),
        coalesce(ii.name, 'Producto'),
        'Revisar abastecimiento'
      from public.area_inventory s
      left join public.inventory_items ii on ii.id = s.item_id
      left join public.areas ar on ar.id::text = s.area_id::text
      where s.quantity > 0
        and s.quantity <= s.minimum_quantity

      union all

      select
        1,
        'high',
        'KDS atrasado',
        'Producción',
        v_late::text || ' ticket(s) con más de 15 min',
        'Revisar estación'
      where v_late > 0

      union all

      select
        1,
        'high',
        'Producto POS incompleto',
        'POS',
        p.name,
        'Conectar receta y área'
      from public.pos_products p
      where p.active = true
        and (p.production_ready is not true or p.recipe_id is null or p.production_area_id is null)

      union all

      select
        2,
        'medium',
        'Requisiciones',
        'Inventario',
        (v_req_pending + v_req_partial)::text || ' pendiente(s) operativa(s)'
          || case
            when v_req_partial > 0 then ' (' || v_req_partial::text || ' parcialmente surtida' || case when v_req_partial = 1 then '' else 's' end || ')'
            else ''
          end,
        'Aprobar, completar o surtir faltantes'
      where v_req_pending + v_req_partial > 0

      union all

      select
        2,
        'medium',
        'Receta sin costo',
        'Recetas',
        r.name,
        'Actualizar ingredientes/costos'
      from public.standard_recipes r
      where r.active = true
        and coalesce(r.estimated_cost, 0) = 0

      union all

      select
        1,
        'high',
        'Rendimiento bajo mínimo',
        'Rendimientos',
        coalesce(ii.name, 'Producto') || ' presenta rendimiento ' || trim(to_char(a.yield_percent, 'FM990.00')) || '% inferior al mínimo.',
        'Revisar rendimiento'
      from public.yield_audits a
      join public.inventory_yield_profiles yp
        on yp.inventory_item_id = a.inventory_item_id
       and yp.active = true
      left join public.inventory_items ii on ii.id = a.inventory_item_id
      where a.audit_date >= v_week_date
        and a.audit_date <= v_today
        and a.yield_percent < yp.minimum_acceptable_yield_percent
    ) ranked
    order by ranked.sort_rank, ranked.detail
    limit 20
  ) alert;

  return jsonb_build_object(
    'generatedAt', v_now,
    'ranges', jsonb_build_object(
      'day', jsonb_build_object('start', v_day_start, 'end', v_now),
      'week', jsonb_build_object('start', v_week_start, 'end', v_now),
      'month', jsonb_build_object('start', v_month_start, 'end', v_now),
      'year', jsonb_build_object('start', v_year_start, 'end', v_now)
    ),
    'current', jsonb_build_object('day', v_day, 'week', v_week, 'month', v_month, 'year', v_year),
    'previous', jsonb_build_object('day', v_prev_day, 'week', v_prev_week, 'month', v_prev_month, 'year', v_prev_year),
    'activeTables', v_active_tables,
    'kpis', jsonb_build_object(
      'salesToday', coalesce((v_day ->> 'total')::numeric, 0),
      'salesMonth', coalesce((v_month ->> 'total')::numeric, 0),
      'ordersToday', coalesce((v_day ->> 'orders')::integer, 0),
      'averageTicket', coalesce((v_day ->> 'averageTicket')::numeric, 0),
      'activeTables', v_active_tables,
      'activeTickets', v_active_tickets,
      'lowStock', v_low_stock,
      'pendingRequisitions', v_req_pending + v_req_partial,
      'workflowPendingRequisitions', v_req_pending,
      'partialRequisitions', v_req_partial
    ),
    'production', jsonb_build_object(
      'summary', jsonb_build_object(
        'pending', v_pending,
        'inProduction', v_in_production,
        'ready', v_ready,
        'late', v_late
      ),
      'averageMinutes', v_avg_minutes
    ),
    'inventory', jsonb_build_object(
      'out', v_out_stock,
      'low', v_low_only
    ),
    'hr', jsonb_build_object(
      'late', v_late_people,
      'absences', v_absences,
      'active', v_inside
    ),
    'costs', jsonb_build_object(
      'financialImpact', v_yield_impact,
      'zeroCostRecipes', v_zero_cost,
      'yieldBelowMinimum', v_yield_below,
      'avgFoodCost', v_avg_food
    ),
    'alerts', v_alerts
  );
end;
$$;

revoke all on function public.get_command_center_snapshot() from public, anon;
grant execute on function public.get_command_center_snapshot() to authenticated;

comment on function public.get_command_center_snapshot() is
  'Executive KPIs as aggregates. Year sales match sum(pos_orders.total) for the Guatemala calendar year, without the REST 1000-row cap.';

create or replace function public.get_command_center_activity()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_role text;
  v_tickets jsonb;
  v_movements jsonb;
begin
  select public.normalize_profile_role(role) into v_role
  from public.profiles
  where id = auth.uid()
    and status = 'active';

  if v_role is null or v_role not in ('admin', 'ceo', 'gerente_general') then
    raise exception 'No tienes permiso para el centro de comando.';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', row_data.id,
    'status', row_data.status,
    'updated_at', row_data.updated_at,
    'created_at', row_data.created_at,
    'table_name', row_data.table_name,
    'area_name', row_data.area_name
  )), '[]'::jsonb)
  into v_tickets
  from (
    select t.id, t.status, t.updated_at, t.created_at, t.table_name, t.area_name
    from public.production_tickets t
    order by coalesce(t.updated_at, t.created_at) desc
    limit 6
  ) row_data;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', row_data.id,
    'created_at', row_data.created_at,
    'movement_type', row_data.movement_type,
    'item', jsonb_build_object('name', row_data.item_name),
    'from_area', jsonb_build_object('name', row_data.from_name),
    'to_area', jsonb_build_object('name', row_data.to_name)
  )), '[]'::jsonb)
  into v_movements
  from (
    select
      m.id,
      m.created_at,
      m.movement_type,
      ii.name as item_name,
      fa.name as from_name,
      ta.name as to_name
    from public.inventory_movements m
    left join public.inventory_items ii on ii.id = m.item_id
    left join public.areas fa on fa.id = m.from_area_id
    left join public.areas ta on ta.id = m.to_area_id
    where m.is_test = false
    order by m.created_at desc
    limit 6
  ) row_data;

  return jsonb_build_object(
    'tickets', v_tickets,
    'movements', v_movements
  );
end;
$$;

revoke all on function public.get_command_center_activity() from public, anon;
grant execute on function public.get_command_center_activity() to authenticated;

create or replace function public.list_inventory_catalog_page(
  p_limit integer default 24,
  p_offset integer default 0,
  p_search text default null,
  p_area_id text default null,
  p_active boolean default null,
  p_status text default null,
  p_hide_zero boolean default false
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_limit integer := greatest(1, least(coalesce(p_limit, 24), 100));
  v_offset integer := greatest(0, coalesce(p_offset, 0));
  v_search text := nullif(btrim(coalesce(p_search, '')), '');
  v_area text := nullif(btrim(coalesce(p_area_id, '')), '');
  v_status text := nullif(btrim(coalesce(p_status, '')), '');
  v_active boolean := p_active;
  v_hide_zero boolean := coalesce(p_hide_zero, false);
  v_total integer := 0;
  v_investment numeric := 0;
  v_stocked integer := 0;
  v_low integer := 0;
  v_empty integer := 0;
  v_items jsonb := '[]'::jsonb;
begin
  if auth.uid() is null or not exists (
    select 1 from public.profiles
    where id = auth.uid() and status = 'active'
  ) then
    raise exception 'No autorizado';
  end if;

  if not public.is_inventory_manager() then
    v_active := true;
  end if;

  if v_status = 'todos' then
    v_status := null;
  end if;

  select count(*)::integer into v_total
  from public.inventory_items i
  where (v_search is null
      or i.name ilike '%' || v_search || '%'
      or coalesce(i.sku, '') ilike '%' || v_search || '%'
      or coalesce(i.barcode, '') ilike '%' || v_search || '%'
      or coalesce(i.category, '') ilike '%' || v_search || '%')
    and (v_active is null or i.active = v_active)
    and (
      v_area is null
      or (
        (not v_hide_zero or coalesce((
          select s.quantity from public.area_inventory s
          where s.item_id = i.id and s.area_id = v_area
          limit 1
        ), 0) > 0)
        and (
          v_status is null
          or (v_status = 'bajo' and coalesce((
            select s.minimum_quantity from public.area_inventory s
            where s.item_id = i.id and s.area_id = v_area
            limit 1
          ), 0) > 0 and coalesce((
            select s.quantity from public.area_inventory s
            where s.item_id = i.id and s.area_id = v_area
            limit 1
          ), 0) <= coalesce((
            select s.minimum_quantity from public.area_inventory s
            where s.item_id = i.id and s.area_id = v_area
            limit 1
          ), 0))
          or (v_status = 'agotados' and coalesce((
            select s.quantity from public.area_inventory s
            where s.item_id = i.id and s.area_id = v_area
            limit 1
          ), 0) <= 0)
        )
      )
    );

  select coalesce(sum(coalesce(stock.total_qty, 0) * coalesce(i.cost_per_base_unit, 0)), 0)
  into v_investment
  from public.inventory_items i
  left join lateral (
    select sum(s.quantity) as total_qty
    from public.area_inventory s
    where s.item_id = i.id
  ) stock on true
  where (v_search is null
      or i.name ilike '%' || v_search || '%'
      or coalesce(i.sku, '') ilike '%' || v_search || '%'
      or coalesce(i.barcode, '') ilike '%' || v_search || '%'
      or coalesce(i.category, '') ilike '%' || v_search || '%')
    and (v_active is null or i.active = v_active)
    and v_area is null;

  if v_area is not null then
    select
      count(*) filter (where qty > 0)::integer,
      count(*) filter (where qty > 0 and minimum > 0 and qty <= minimum)::integer,
      count(*) filter (where qty <= 0)::integer
    into v_stocked, v_low, v_empty
    from (
      select
        coalesce(s.quantity, 0) as qty,
        coalesce(s.minimum_quantity, 0) as minimum
      from public.inventory_items i
      left join public.area_inventory s
        on s.item_id = i.id
       and s.area_id = v_area
      where i.active = true
    ) metrics;
  end if;

  select coalesce(jsonb_agg(
    to_jsonb(page_item) || jsonb_build_object(
      'area_inventory', coalesce((
        select jsonb_agg(jsonb_build_object(
          'item_id', s.item_id,
          'area_id', s.area_id,
          'quantity', s.quantity,
          'minimum_quantity', s.minimum_quantity
        ))
        from public.area_inventory s
        where s.item_id = page_item.id
      ), '[]'::jsonb)
    )
    order by page_item.name
  ), '[]'::jsonb)
  into v_items
  from (
    select i.*
    from public.inventory_items i
    where (v_search is null
        or i.name ilike '%' || v_search || '%'
        or coalesce(i.sku, '') ilike '%' || v_search || '%'
        or coalesce(i.barcode, '') ilike '%' || v_search || '%'
        or coalesce(i.category, '') ilike '%' || v_search || '%')
      and (v_active is null or i.active = v_active)
      and (
        v_area is null
        or (
          (not v_hide_zero or coalesce((
            select s.quantity from public.area_inventory s
            where s.item_id = i.id and s.area_id = v_area
            limit 1
          ), 0) > 0)
          and (
            v_status is null
            or (v_status = 'bajo' and coalesce((
              select s.minimum_quantity from public.area_inventory s
              where s.item_id = i.id and s.area_id = v_area
              limit 1
            ), 0) > 0 and coalesce((
              select s.quantity from public.area_inventory s
              where s.item_id = i.id and s.area_id = v_area
              limit 1
            ), 0) <= coalesce((
              select s.minimum_quantity from public.area_inventory s
              where s.item_id = i.id and s.area_id = v_area
              limit 1
            ), 0))
            or (v_status = 'agotados' and coalesce((
              select s.quantity from public.area_inventory s
              where s.item_id = i.id and s.area_id = v_area
              limit 1
            ), 0) <= 0)
          )
        )
      )
    order by i.name asc
    limit v_limit offset v_offset
  ) page_item;

  return jsonb_build_object(
    'total', v_total,
    'limit', v_limit,
    'offset', v_offset,
    'investment', v_investment,
    'metrics', jsonb_build_object('stocked', v_stocked, 'low', v_low, 'empty', v_empty),
    'items', v_items
  );
end;
$$;

revoke all on function public.list_inventory_catalog_page(integer, integer, text, text, boolean, text, boolean) from public, anon;
grant execute on function public.list_inventory_catalog_page(integer, integer, text, text, boolean, text, boolean) to authenticated;

create or replace function public.list_profile_pin_flags(p_ids uuid[])
returns table (id uuid, pin_configured boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1
    from public.profiles
    where profiles.id = auth.uid()
      and profiles.status = 'active'
      and public.normalize_profile_role(profiles.role) in ('admin', 'gerente_general', 'recursos_humanos')
  ) then
    raise exception 'No autorizado';
  end if;

  return query
  select p.id, (c.employee_id is not null) as pin_configured
  from public.profiles p
  left join public.attendance_credentials c on c.employee_id = p.id
  where p.id = any(coalesce(p_ids, '{}'::uuid[]));
end;
$$;

revoke all on function public.list_profile_pin_flags(uuid[]) from public, anon;
grant execute on function public.list_profile_pin_flags(uuid[]) to authenticated;
