-- Local-only bootstrap for 212_test_pos_simple_extras.sql.
-- Not a production migration. Do not apply it to Stage or production.
-- Creates the tables and gates that migration 212 and the two send functions call.
-- Inventory mode defaults to active_recipes_only, the repo default in 157.

create extension if not exists pgcrypto;

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    create role service_role;
  end if;
end $$;

create schema if not exists auth;

create or replace function auth.uid()
returns uuid
language sql
stable
as $$
  select '21200000-0000-4000-8000-0000000000aa'::uuid;
$$;

create table if not exists public.app_settings (
  key text primary key,
  value jsonb not null
);

insert into public.app_settings (key, value)
values ('inventory_deduction_mode', jsonb_build_object('mode', 'active_recipes_only'))
on conflict (key) do nothing;

create or replace function public.get_inventory_deduction_mode()
returns text
language sql
volatile
security definer
set search_path = ''
as $$
  select coalesce(
    nullif((select value ->> 'mode' from public.app_settings where key = 'inventory_deduction_mode'), ''),
    'active_recipes_only'
  );
$$;

create or replace function public.is_inventory_migration_mode_active()
returns boolean
language sql
stable
as $$
  select false;
$$;

create or replace function public.is_current_profile_active()
returns boolean
language sql
stable
as $$
  select true;
$$;

create or replace function public.is_profile_manager()
returns boolean
language sql
stable
as $$
  select true;
$$;

create or replace function public.can_operate_pos_orders()
returns boolean
language sql
stable
as $$
  select true;
$$;

create or replace function public.station_pos_can_operate_orders(p_profile_id uuid)
returns boolean
language sql
stable
as $$
  select true;
$$;

create table if not exists public.areas (
  id text primary key,
  name text not null,
  type text not null default 'produccion',
  is_production_area boolean not null default false,
  active boolean not null default true
);

create table if not exists public.inventory_items (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  base_unit text not null,
  active boolean not null default true,
  cost_per_base_unit numeric not null default 0
);

create table if not exists public.area_inventory (
  id uuid primary key default gen_random_uuid(),
  item_id uuid not null references public.inventory_items(id),
  area_id text not null references public.areas(id),
  quantity numeric not null default 0 check (quantity >= 0),
  unique (item_id, area_id)
);

create table if not exists public.inventory_movements (
  id uuid primary key default gen_random_uuid(),
  item_id uuid not null references public.inventory_items(id),
  movement_type text not null,
  from_area_id text,
  quantity numeric not null check (quantity >= 0),
  unit text not null,
  previous_quantity numeric,
  new_quantity numeric,
  source_type text,
  source_id text,
  notes text,
  performed_by uuid,
  created_at timestamptz not null default now()
);

create table if not exists public.standard_recipes (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  recipe_type text not null default 'final_product',
  production_area_id text references public.areas(id),
  yield_quantity numeric not null default 1 check (yield_quantity > 0),
  yield_unit text,
  estimated_cost numeric not null default 0,
  active boolean not null default true
);

create table if not exists public.recipe_ingredients (
  id uuid primary key default gen_random_uuid(),
  recipe_id uuid not null references public.standard_recipes(id) on delete cascade,
  inventory_item_id uuid not null references public.inventory_items(id),
  ingredient_name text not null,
  quantity numeric not null check (quantity > 0),
  unit text not null
);

create table if not exists public.pos_products (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  price numeric not null default 0,
  recipe_id uuid references public.standard_recipes(id),
  production_area_id text references public.areas(id),
  active boolean not null default true,
  production_ready boolean not null default false,
  product_type text not null default 'simple'
    check (product_type in ('pizza', 'simple', 'beverage', 'dessert', 'manual_test', 'configurable')),
  is_test_item boolean not null default false,
  inventory_tracking_enabled boolean not null default false,
  recipe_status text not null default 'missing'
);

create table if not exists public.pos_product_variants (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.pos_products(id) on delete cascade,
  name text not null,
  size text not null,
  price numeric not null default 0,
  recipe_id uuid references public.standard_recipes(id),
  production_area_id text references public.areas(id),
  is_active boolean not null default true,
  sort_order integer not null default 0
);

create table if not exists public.pos_product_modifiers (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.pos_products(id) on delete cascade,
  name text not null,
  modifier_type text not null,
  price_delta numeric not null default 0,
  is_active boolean not null default true,
  sort_order integer not null default 0
);

create table if not exists public.pos_option_groups (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.pos_products(id) on delete cascade,
  name text not null,
  sort_order integer not null default 0,
  required boolean not null default false,
  selection_mode text not null default 'single',
  min_selections integer not null default 0,
  max_selections integer,
  is_active boolean not null default true
);

create table if not exists public.pos_option_choices (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.pos_option_groups(id) on delete cascade,
  name text not null,
  sort_order integer not null default 0,
  price_mode text not null default 'none',
  price numeric(10, 2) not null default 0,
  recipe_id uuid references public.standard_recipes(id),
  is_active boolean not null default true
);

create table if not exists public.pos_orders (
  id uuid primary key default gen_random_uuid(),
  table_id text,
  table_name text,
  waiter_id uuid,
  waiter_name text,
  status text not null default 'open',
  subtotal numeric not null default 0,
  total numeric not null default 0,
  notes text,
  sent_at timestamptz
);

create table if not exists public.production_tickets (
  id uuid primary key default gen_random_uuid(),
  order_id text not null,
  table_id text,
  table_name text not null,
  area_id text not null references public.areas(id),
  area_name text not null,
  waiter_id uuid,
  waiter_name text,
  status text not null default 'pending',
  priority text not null default 'normal',
  notes text
);

create table if not exists public.pos_order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.pos_orders(id) on delete cascade,
  product_id uuid not null references public.pos_products(id),
  product_name text not null,
  quantity numeric not null default 1 check (quantity > 0),
  unit_price numeric not null default 0,
  total_price numeric not null default 0,
  recipe_id uuid references public.standard_recipes(id),
  production_area_id text references public.areas(id),
  production_ready boolean not null default false,
  status text not null default 'draft',
  inventory_consumed boolean not null default false,
  production_ticket_id uuid references public.production_tickets(id),
  notes text,
  modifiers jsonb not null default '[]'::jsonb,
  selected_options jsonb not null default '[]'::jsonb,
  is_test_item boolean not null default false,
  product_variant_id uuid references public.pos_product_variants(id),
  product_variant_name text,
  selected_size text
);

create table if not exists public.production_ticket_items (
  id uuid primary key default gen_random_uuid(),
  ticket_id uuid not null references public.production_tickets(id) on delete cascade,
  order_item_id text not null,
  product_id uuid not null references public.pos_products(id),
  product_name text not null,
  quantity numeric not null default 1,
  notes text,
  modifiers jsonb not null default '[]'::jsonb,
  status text not null default 'pending'
);

create table if not exists public.pos_order_events (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.pos_orders(id) on delete cascade,
  event_type text not null,
  description text not null,
  created_by uuid,
  created_at timestamptz not null default now()
);

create or replace function public.evaluate_pos_inventory_deduction(
  p_product public.pos_products,
  p_order_item public.pos_order_items
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_mode text := public.get_inventory_deduction_mode();
  v_recipe public.standard_recipes;
  v_ingredient_count integer := 0;
begin
  if coalesce(p_order_item.is_test_item, false) then
    return jsonb_build_object('deduct', false, 'reason', 'test_item');
  end if;

  if public.is_inventory_migration_mode_active() and v_mode = 'active_recipes_only' then
    v_mode := 'disabled';
  end if;

  if v_mode = 'disabled' then
    return jsonb_build_object('deduct', false, 'reason', 'inventory_disabled');
  end if;

  if v_mode = 'strict' then
    if p_order_item.recipe_id is null then
      return jsonb_build_object('deduct', false, 'reason', 'missing_recipe');
    end if;
    return jsonb_build_object('deduct', true, 'reason', null);
  end if;

  if not coalesce(p_product.inventory_tracking_enabled, false) then
    return jsonb_build_object('deduct', false, 'reason', 'tracking_disabled');
  end if;

  if coalesce(p_product.recipe_status, 'missing') <> 'active' then
    return jsonb_build_object(
      'deduct', false,
      'reason', case coalesce(p_product.recipe_status, 'missing')
        when 'missing' then 'missing_recipe'
        else 'recipe_not_active'
      end
    );
  end if;

  if p_order_item.recipe_id is null then
    return jsonb_build_object('deduct', false, 'reason', 'missing_recipe');
  end if;

  select * into v_recipe
  from public.standard_recipes
  where id = p_order_item.recipe_id
    and active = true
    and recipe_type = 'final_product';

  if v_recipe.id is null then
    return jsonb_build_object('deduct', false, 'reason', 'recipe_not_active');
  end if;

  select count(*) into v_ingredient_count
  from public.recipe_ingredients
  where recipe_id = v_recipe.id;

  if v_ingredient_count = 0 then
    return jsonb_build_object('deduct', false, 'reason', 'recipe_incomplete');
  end if;

  return jsonb_build_object('deduct', true, 'reason', null);
end;
$$;

create or replace function public.log_pos_inventory_deduction_skip(
  p_order_id uuid,
  p_order_item_id uuid,
  p_product_id uuid,
  p_product_name text,
  p_reason text
)
returns void
language plpgsql
as $$
begin
  return;
end;
$$;

create or replace function public.station_pos_request_fingerprint(p_operation text, p_payload jsonb)
returns text
language sql
as $$
  select md5(coalesce(p_operation, '') || coalesce(p_payload, '{}'::jsonb)::text);
$$;

create or replace function public.station_pos_resolve_idempotency_key(p_key text, p_fingerprint text)
returns text
language plpgsql
as $$
begin
  if nullif(trim(coalesce(p_key, '')), '') is null then
    raise exception 'Se requiere clave de idempotencia.';
  end if;
  return p_key;
end;
$$;

create or replace function public.station_pos_idempotency_replay_if_completed(
  p_operator_session_token text,
  p_operation text,
  p_key text,
  p_fingerprint text
)
returns jsonb
language sql
as $$
  select null::jsonb;
$$;

create or replace function public.resolve_station_pos_operator_context(
  p_operator_session_token text,
  p_extend_idle boolean default true
)
returns jsonb
language sql
as $$
  select jsonb_build_object(
    'device_id', '21200000-0000-4000-8000-0000000000d1',
    'station_id', '21200000-0000-4000-8000-0000000000d2',
    'operator_profile_id', '21200000-0000-4000-8000-0000000000aa',
    'operator_session_id', '21200000-0000-4000-8000-0000000000d3'
  );
$$;

create or replace function public.station_pos_idempotency_begin(
  p_device_id uuid,
  p_station_id uuid,
  p_operator_session_id uuid,
  p_key text,
  p_operation text,
  p_fingerprint text
)
returns jsonb
language sql
as $$
  select null::jsonb;
$$;

create or replace function public.station_pos_extend_operator_idle(p_operator_session_id uuid)
returns void
language plpgsql
as $$
begin
  return;
end;
$$;

create or replace function public.station_pos_assert_order_open_for_drafts(
  p_order_id uuid,
  p_operator_id uuid
)
returns public.pos_orders
language plpgsql
as $$
declare
  v_order public.pos_orders;
begin
  select * into v_order from public.pos_orders where id = p_order_id;
  if v_order.id is null then
    raise exception 'La orden POS no existe.';
  end if;
  if v_order.status <> 'open' then
    raise exception 'Operacion no permitida.';
  end if;
  return v_order;
end;
$$;

create or replace function public.station_pos_record_audit(
  p_order_id uuid,
  p_operator_profile_id uuid,
  p_actor_profile_id uuid,
  p_operational_station_id uuid,
  p_operational_station_device_id uuid,
  p_operator_session_id uuid,
  p_action text,
  p_payload_fingerprint text,
  p_metadata jsonb default '{}'::jsonb
)
returns void
language plpgsql
as $$
begin
  return;
end;
$$;

create or replace function public.station_pos_idempotency_complete(
  p_device_id uuid,
  p_key text,
  p_result jsonb
)
returns void
language plpgsql
as $$
begin
  return;
end;
$$;
