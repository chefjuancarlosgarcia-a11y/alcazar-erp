-- Floor POS and cash require an enrolled station when the admin switch is on.
-- Apply after 209_igss_payroll_approval_guard.sql.
-- Does not edit 045, 046, 194, or 198. Default stays off, so current access is unchanged
-- until an operational-stations admin turns the switch on.

begin;

insert into public.app_settings (key, value)
values (
  'floor_operations_require_station',
  jsonb_build_object('enabled', false, 'updated_at', now())
)
on conflict (key) do nothing;

create or replace function public.floor_operations_require_station()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    (select nullif(value ->> 'enabled', '')::boolean
     from public.app_settings
     where key = 'floor_operations_require_station'),
    false
  );
$$;

create or replace function public.set_floor_operations_require_station(p_enabled boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_operational_stations_admin() then
    raise exception 'No tienes permiso para cambiar el control de piso.';
  end if;

  insert into public.app_settings (key, value)
  values (
    'floor_operations_require_station',
    jsonb_build_object('enabled', coalesce(p_enabled, false), 'updated_at', now())
  )
  on conflict (key) do update
  set value = jsonb_build_object('enabled', coalesce(p_enabled, false), 'updated_at', now());

  return public.floor_operations_require_station();
end;
$$;

revoke all on function public.floor_operations_require_station() from public, anon, authenticated;
revoke all on function public.set_floor_operations_require_station(boolean) from public, anon, authenticated;
grant execute on function public.floor_operations_require_station() to authenticated;
grant execute on function public.set_floor_operations_require_station(boolean) to authenticated;

-- Human POS. Station POS uses station_pos_can_operate_orders(profile_id) and is unchanged.
create or replace function public.can_operate_pos_orders()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles
    where id = auth.uid()
      and status = 'active'
      and public.normalize_profile_role(role) in (
        'admin', 'gerente_general', 'cajero', 'caja', 'mesero', 'servicio', 'supervisor'
      )
      and (
        not public.floor_operations_require_station()
        or public.normalize_profile_role(role) in ('admin', 'gerente_general', 'supervisor')
      )
  );
$$;

revoke all on function public.can_operate_pos_orders() from public;
grant execute on function public.can_operate_pos_orders() to authenticated;

-- Human cash. Station cash resolves the operator from the PIN session and does not call this.
create or replace function public.is_cash_operator()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles
    where id = auth.uid()
      and status = 'active'
      and public.normalize_profile_role(role) in (
        'admin', 'gerente_general', 'supervisor', 'cajero', 'caja'
      )
      and (
        not public.floor_operations_require_station()
        or public.normalize_profile_role(role) in ('admin', 'gerente_general', 'supervisor')
      )
  );
$$;

revoke all on function public.is_cash_operator() from public;
grant execute on function public.is_cash_operator() to authenticated;

commit;
