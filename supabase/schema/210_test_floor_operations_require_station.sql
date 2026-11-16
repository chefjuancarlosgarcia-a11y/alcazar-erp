-- Floor station switch — SQL verification (NOT a migration).
-- Do NOT apply in Stage/Production deploy pipelines.
-- Run manually in the Supabase SQL Editor AFTER 210_floor_operations_require_station.sql.
-- Uses BEGIN … ROLLBACK; restores the switch even if a later statement fails.

begin;

create or replace function public.test_floor_operations_require_station()
returns table (
  scenario text,
  passed boolean,
  detail text
)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_admin uuid := '21000000-0000-4000-8000-000000000001';
  v_gerente uuid := '21000000-0000-4000-8000-000000000002';
  v_supervisor uuid := '21000000-0000-4000-8000-000000000003';
  v_mesero uuid := '21000000-0000-4000-8000-000000000004';
  v_servicio uuid := '21000000-0000-4000-8000-000000000005';
  v_caja uuid := '21000000-0000-4000-8000-000000000006';
  v_cajero uuid := '21000000-0000-4000-8000-000000000007';
  v_inactive uuid := '21000000-0000-4000-8000-000000000008';
  v_pos boolean;
  v_cash boolean;
  v_station_src text;
  v_pos_src text;
  v_cash_src text;
begin
  set local session_replication_role = replica;
  insert into public.profiles (id, full_name, username, role, status) values
    (v_admin, 'Floor gate admin', 'floor210_admin', 'admin', 'active'),
    (v_gerente, 'Floor gate gerente', 'floor210_gerente', 'gerente_general', 'active'),
    (v_supervisor, 'Floor gate supervisor', 'floor210_supervisor', 'supervisor', 'active'),
    (v_mesero, 'Floor gate mesero', 'floor210_mesero', 'mesero', 'active'),
    (v_servicio, 'Floor gate servicio', 'floor210_servicio', 'servicio', 'active'),
    (v_caja, 'Floor gate caja', 'floor210_caja', 'caja', 'active'),
    (v_cajero, 'Floor gate cajero', 'floor210_cajero', 'cajero', 'active'),
    (v_inactive, 'Floor gate inactive', 'floor210_inactive', 'mesero', 'inactive')
  on conflict (id) do update
  set role = excluded.role, status = excluded.status, username = excluded.username;
  set local session_replication_role = default;

  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  perform public.set_floor_operations_require_station(false);

  perform set_config('request.jwt.claim.sub', v_mesero::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'off_mesero'::text, v_pos and not v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_servicio::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'off_servicio'::text, v_pos and not v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_caja::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'off_caja'::text, v_pos and v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_cajero::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'off_cajero'::text, v_pos and v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'off_admin'::text, v_pos and v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_gerente::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'off_gerente'::text, v_pos and v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_supervisor::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'off_supervisor'::text, v_pos and v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_inactive::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'off_inactive_mesero'::text, not v_pos and not v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_mesero::text, true);
  begin
    perform public.set_floor_operations_require_station(true);
    return query select 'mesero_cannot_enable'::text, false, 'setter should fail'::text;
  exception when others then
    return query select 'mesero_cannot_enable'::text, sqlerrm like '%permiso%', sqlerrm;
  end;
  return query select 'mesero_set_does_not_flip'::text,
    not public.floor_operations_require_station(),
    format('enabled=%s', public.floor_operations_require_station());

  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  perform public.set_floor_operations_require_station(true);
  return query select 'admin_can_enable'::text,
    public.floor_operations_require_station(),
    format('enabled=%s', public.floor_operations_require_station());

  perform set_config('request.jwt.claim.sub', v_mesero::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'on_mesero'::text, not v_pos and not v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_servicio::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'on_servicio'::text, not v_pos and not v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_caja::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'on_caja'::text, not v_pos and not v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_cajero::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'on_cajero'::text, not v_pos and not v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'on_admin'::text, v_pos and v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_gerente::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'on_gerente'::text, v_pos and v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  perform set_config('request.jwt.claim.sub', v_supervisor::text, true);
  v_pos := public.can_operate_pos_orders();
  v_cash := public.is_cash_operator();
  return query select 'on_supervisor'::text, v_pos and v_cash, format('pos=%s cash=%s', v_pos, v_cash);

  select p.prosrc into v_station_src
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and p.proname = 'station_pos_can_operate_orders';

  select p.prosrc into v_pos_src
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and p.proname = 'can_operate_pos_orders';

  select p.prosrc into v_cash_src
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and p.proname = 'is_cash_operator';

  return query select 'station_pos_unchanged'::text,
    v_station_src is not null
      and position('floor_operations_require_station' in v_station_src) = 0
      and position('mesero' in v_station_src) > 0,
    coalesce(left(v_station_src, 180), 'missing station_pos_can_operate_orders');

  return query select 'human_pos_uses_switch'::text,
    position('floor_operations_require_station' in coalesce(v_pos_src, '')) > 0,
    'can_operate_pos_orders reads the switch';

  return query select 'human_cash_uses_switch'::text,
    position('floor_operations_require_station' in coalesce(v_cash_src, '')) > 0,
    'is_cash_operator reads the switch';

  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  perform public.set_floor_operations_require_station(false);
  perform set_config('request.jwt.claim.sub', v_mesero::text, true);
  v_pos := public.can_operate_pos_orders();
  return query select 'off_again_mesero'::text, v_pos, format('pos=%s', v_pos);
end;
$$;

select * from public.test_floor_operations_require_station();

rollback;
