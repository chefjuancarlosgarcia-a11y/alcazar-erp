-- Extras reutilizables para platillos simples, con precio de venta propio
-- y receta estandarizada. No cambia pizzas ni productos configurables (alitas).
-- Apply after 210_floor_operations_require_station.sql.
-- Ultima migracion numerada de esta rama. La 211 no esta en el arbol.
--
-- Cantidad de la receta base
-- save_standard_recipe guarda en recipe_ingredients.quantity la cantidad de
-- inventario del lote (inventory_quantity), no la porción. El envío vigente
-- descuenta quantity * unidades de la línea y no divide entre yield_quantity.
-- Esta migración conserva esa fórmula para la receta base y para todo producto
-- que no sea un extra de platillo simple.
--
-- Cantidad del extra
-- Se descuenta (recipe_ingredients.quantity / standard_recipes.yield_quantity)
-- * unidades de la línea. El precio de venta vive en pos_extra_choices.price y
-- no interviene en el costo. El costo por porción sigue siendo
-- estimated_cost / yield_quantity.
--
-- Selección ya guardada
-- pos_order_items.selected_extras congela nombre, precio aplicado y recipe_id
-- en el insert. Un cambio posterior del precio o de la receta asignada al extra
-- no reescribe la línea. El envío vuelve a exigir que esa receta guardada siga
-- siendo vendible: final_product activa, rendimiento positivo e insumos válidos.
-- Si dejó de serlo, el envío rechaza la orden e identifica el platillo y el extra.
-- No crea tickets ni movimientos, y las líneas siguen en borrador.
-- Si sigue siendo vendible, el envío usa los insumos y el rendimiento vigentes
-- de esa receta y conserva el precio ya guardado. Una línea ya enviada no se
-- vuelve a descontar.
--
-- Fuera de este cambio: ficha de Gerencia, selector móvil, cargo de domicilio
-- y reporte de food cost.
--
-- Validación pendiente en Stage, sin acceso de lectura desde este repo:
-- ficha real de la Ensalada del Huerto, receta base y rendimiento, modo de
-- inventario vigente y si el equipo vende ese platillo en el POS clásico o
-- en el POS de estación. No se consultó ni modificó producción.

-- ---------------------------------------------------------------------------
-- Catalog
-- ---------------------------------------------------------------------------

create table if not exists public.pos_extra_groups (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  sort_order integer not null default 0,
  required boolean not null default false,
  selection_mode text not null default 'single'
    check (selection_mode in ('single', 'multiple')),
  min_selections integer not null default 0 check (min_selections >= 0),
  max_selections integer check (max_selections is null or max_selections >= 0),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.pos_extra_choices (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null references public.pos_extra_groups(id) on delete cascade,
  name text not null,
  sort_order integer not null default 0,
  price numeric(10, 2) not null default 0 check (price >= 0),
  recipe_id uuid references public.standard_recipes(id),
  is_active boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.pos_product_extra_groups (
  product_id uuid not null references public.pos_products(id) on delete cascade,
  group_id uuid not null references public.pos_extra_groups(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (product_id, group_id)
);

alter table public.pos_order_items
  add column if not exists selected_extras jsonb not null default '[]'::jsonb;

create index if not exists pos_extra_choices_group_active_idx
  on public.pos_extra_choices (group_id, is_active, sort_order);

create index if not exists pos_product_extra_groups_group_idx
  on public.pos_product_extra_groups (group_id);

alter table public.pos_extra_groups enable row level security;
alter table public.pos_extra_choices enable row level security;
alter table public.pos_product_extra_groups enable row level security;

grant select, insert, update, delete on public.pos_extra_groups, public.pos_extra_choices, public.pos_product_extra_groups to authenticated;
grant all on public.pos_extra_groups, public.pos_extra_choices, public.pos_product_extra_groups to service_role;

drop policy if exists "pos_extra_groups_authenticated_read" on public.pos_extra_groups;
create policy "pos_extra_groups_authenticated_read"
  on public.pos_extra_groups for select to authenticated
  using (public.is_current_profile_active());

drop policy if exists "pos_extra_groups_managers_write" on public.pos_extra_groups;
create policy "pos_extra_groups_managers_write"
  on public.pos_extra_groups for all to authenticated
  using (public.is_profile_manager())
  with check (public.is_profile_manager());

drop policy if exists "pos_extra_choices_authenticated_read" on public.pos_extra_choices;
create policy "pos_extra_choices_authenticated_read"
  on public.pos_extra_choices for select to authenticated
  using (public.is_current_profile_active());

drop policy if exists "pos_extra_choices_managers_write" on public.pos_extra_choices;
create policy "pos_extra_choices_managers_write"
  on public.pos_extra_choices for all to authenticated
  using (public.is_profile_manager())
  with check (public.is_profile_manager());

drop policy if exists "pos_product_extra_groups_authenticated_read" on public.pos_product_extra_groups;
create policy "pos_product_extra_groups_authenticated_read"
  on public.pos_product_extra_groups for select to authenticated
  using (public.is_current_profile_active());

drop policy if exists "pos_product_extra_groups_managers_write" on public.pos_product_extra_groups;
create policy "pos_product_extra_groups_managers_write"
  on public.pos_product_extra_groups for all to authenticated
  using (public.is_profile_manager())
  with check (public.is_profile_manager());

-- ---------------------------------------------------------------------------
-- Recipe gate. Sale price is not an input.
-- ---------------------------------------------------------------------------

create or replace function public.pos_extra_recipe_is_sellable(p_recipe_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.standard_recipes recipe
    where recipe.id = p_recipe_id
      and recipe.active = true
      and recipe.recipe_type = 'final_product'
      and recipe.yield_quantity > 0
      and exists (
        select 1
        from public.recipe_ingredients ingredient
        join public.inventory_items item on item.id = ingredient.inventory_item_id
        where ingredient.recipe_id = recipe.id
          and ingredient.quantity > 0
          and item.active = true
      )
  );
$$;

-- Internal to the security-definer send functions. Not executable by API roles.
create or replace function public.pos_assert_saved_extras_sellable(p_order_id uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_line record;
begin
  for v_line in
    select
      poi.product_name,
      coalesce(nullif(trim(extra.value ->> 'choice_name'), ''), 'sin nombre') as choice_name,
      nullif(extra.value ->> 'recipe_id', '')::uuid as recipe_id
    from public.pos_order_items poi
    join public.pos_products pop on pop.id = poi.product_id
    cross join lateral jsonb_array_elements(coalesce(poi.selected_extras, '[]'::jsonb)) as extra(value)
    where poi.order_id = p_order_id
      and poi.status = 'draft'
      and pop.product_type = 'simple'
  loop
    if not public.pos_extra_recipe_is_sellable(v_line.recipe_id) then
      raise exception 'El extra % de % ya no tiene receta valida.',
        v_line.choice_name, v_line.product_name;
    end if;
  end loop;
end;
$$;

create or replace function public.pos_extra_choice_portion_cost(p_choice_id uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select round(recipe.estimated_cost / recipe.yield_quantity, 4)
  from public.pos_extra_choices choice
  join public.standard_recipes recipe on recipe.id = choice.recipe_id
  where choice.id = p_choice_id
    and recipe.yield_quantity > 0;
$$;

create or replace function public.pos_extra_choices_activation_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.is_active and not public.pos_extra_recipe_is_sellable(new.recipe_id) then
    raise exception 'Extra sin receta valida.';
  end if;
  return new;
end;
$$;

drop trigger if exists pos_extra_choices_activation_guard on public.pos_extra_choices;
create trigger pos_extra_choices_activation_guard
  before insert or update of is_active, recipe_id on public.pos_extra_choices
  for each row execute function public.pos_extra_choices_activation_guard();

create or replace function public.pos_product_extra_groups_simple_only()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_type text;
begin
  select product_type into v_type
  from public.pos_products
  where id = new.product_id;

  if v_type is distinct from 'simple' then
    raise exception 'Los extras con receta solo se asignan a platillos simples.';
  end if;
  return new;
end;
$$;

drop trigger if exists pos_product_extra_groups_simple_only on public.pos_product_extra_groups;
create trigger pos_product_extra_groups_simple_only
  before insert or update of product_id on public.pos_product_extra_groups
  for each row execute function public.pos_product_extra_groups_simple_only();

-- ---------------------------------------------------------------------------
-- Resolve a sale from the catalog. The returned snapshot is what the line stores.
-- ---------------------------------------------------------------------------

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
  v_seen uuid[] := '{}';
  v_choice_id uuid;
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
      if jsonb_typeof(v_elem) = 'object' then
        v_choice_id := nullif(v_elem ->> 'choice_id', '')::uuid;
      elsif jsonb_typeof(v_elem) = 'string' then
        v_choice_id := nullif(v_elem #>> '{}', '')::uuid;
      else
        raise exception 'Seleccion de extras invalida.';
      end if;
      if v_choice_id is not null then
        v_choice_ids := array_append(v_choice_ids, v_choice_id);
      end if;
    end loop;
  elsif jsonb_typeof(v_raw) = 'object' then
    for v_key, v_value in select key, value from jsonb_each(v_raw) loop
      if jsonb_typeof(v_value) = 'array' then
        for v_elem in select value from jsonb_array_elements(v_value) loop
          v_choice_id := nullif(v_elem #>> '{}', '')::uuid;
          if v_choice_id is not null then
            v_choice_ids := array_append(v_choice_ids, v_choice_id);
          end if;
        end loop;
      elsif jsonb_typeof(v_value) = 'string' then
        v_choice_id := nullif(v_value #>> '{}', '')::uuid;
        if v_choice_id is not null then
          v_choice_ids := array_append(v_choice_ids, v_choice_id);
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

  foreach v_choice_id in array v_choice_ids loop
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

    v_total := v_total + coalesce(v_choice.price, 0);
    v_selected := v_selected || jsonb_build_array(jsonb_build_object(
      'group_id', v_group.id,
      'group_name', v_group.name,
      'choice_id', v_choice.id,
      'choice_name', v_choice.name,
      'price', coalesce(v_choice.price, 0),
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

create or replace function public.pos_order_items_freeze_simple_extras()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_resolved jsonb;
begin
  if tg_op = 'UPDATE' then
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

drop trigger if exists pos_order_items_freeze_simple_extras on public.pos_order_items;
create trigger pos_order_items_freeze_simple_extras
  before insert or update on public.pos_order_items
  for each row execute function public.pos_order_items_freeze_simple_extras();

-- ---------------------------------------------------------------------------
-- Consumption for send. Base rows keep quantity * units. Extra rows use
-- batch quantity / yield * units. Shared ingredients are summed by the caller.
-- ---------------------------------------------------------------------------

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
      ((ri.quantity / sr.yield_quantity) * poi.quantity) as quantity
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

revoke all on function public.pos_extra_recipe_is_sellable(uuid) from public;
revoke all on function public.pos_assert_saved_extras_sellable(uuid) from public, anon, authenticated, service_role;
revoke all on function public.pos_extra_choice_portion_cost(uuid) from public;
revoke all on function public.pos_resolve_simple_extras(uuid, jsonb) from public;
revoke all on function public.pos_send_consumption(uuid, uuid[]) from public;
grant execute on function public.pos_extra_recipe_is_sellable(uuid) to authenticated;
grant execute on function public.pos_extra_choice_portion_cost(uuid) to authenticated;
grant execute on function public.pos_resolve_simple_extras(uuid, jsonb) to authenticated;
grant execute on function public.pos_send_consumption(uuid, uuid[]) to authenticated;


-- ---------------------------------------------------------------------------
-- Send and station pricing. Base consumption stays quantity * units.
-- Extra consumption is batch quantity / yield * units, only for simple dishes.
-- ---------------------------------------------------------------------------

create or replace function public.send_pos_order_to_production(p_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_pos_order public.pos_orders;
  v_item public.pos_order_items;
  v_product public.pos_products;
  v_recipe public.standard_recipes;
  v_variant public.pos_product_variants;
  v_required record;
  v_area_row record;
  v_ticket public.production_tickets;
  v_stock_before numeric;
  v_ticket_ids uuid[] := '{}'::uuid[];
  v_draft_count integer;
  v_mode text := public.get_inventory_deduction_mode();
  v_strict boolean := v_mode = 'strict';
  v_eval jsonb;
  v_skip_reason text;
  v_skipped_count integer := 0;
  v_deducted_count integer := 0;
begin
  if not public.can_operate_pos_orders() then
    raise exception 'No tienes permiso para enviar ordenes POS.';
  end if;

  select po.*
  into v_pos_order
  from public.pos_orders po
  where po.id = p_order_id
  for update;

  if v_pos_order.id is null then
    raise exception 'La orden POS no existe.';
  end if;

  if v_pos_order.status <> 'open' then
    raise exception 'Solo una orden abierta puede enviarse a produccion.';
  end if;

  select count(*)
  into v_draft_count
  from public.pos_order_items poi
  where poi.order_id = p_order_id
    and poi.status = 'draft';

  if v_draft_count = 0 then
    raise exception 'No hay productos nuevos para enviar.';
  end if;

  for v_item in
    select poi.*
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and poi.status = 'draft'
  loop
    if v_strict then
      select pop.*
      into v_product
      from public.pos_products pop
      where pop.id = v_item.product_id
        and pop.active = true
        and pop.production_ready = true;

      if v_product.id is null then
        raise exception 'Producto % no esta listo para produccion.', v_item.product_name;
      end if;

      if v_product.is_test_item then
        continue;
      end if;

      if v_item.recipe_id is null
        or v_item.production_area_id is null
        or not v_item.production_ready then
        raise exception 'Producto % no esta listo para produccion.', v_item.product_name;
      end if;

      if v_item.product_variant_id is not null then
        select ppv.*
        into v_variant
        from public.pos_product_variants ppv
        where ppv.id = v_item.product_variant_id
          and ppv.product_id = v_item.product_id
          and ppv.is_active = true;

        if v_variant.id is null then
          raise exception 'La variante seleccionada para % no esta activa.', v_item.product_name;
        end if;

        select sr.*
        into v_recipe
        from public.standard_recipes sr
        where sr.id = v_variant.recipe_id
          and sr.active = true
          and sr.recipe_type = 'final_product';

        if v_recipe.id is null
          or v_variant.recipe_id is distinct from v_item.recipe_id
          or v_variant.production_area_id is distinct from v_item.production_area_id
          or v_recipe.production_area_id is distinct from v_item.production_area_id then
          raise exception 'Producto % tiene variante, receta o area de produccion invalida.', v_item.product_name;
        end if;
      else
        select sr.*
        into v_recipe
        from public.standard_recipes sr
        where sr.id = v_item.recipe_id
          and sr.active = true
          and sr.recipe_type = 'final_product';

        if v_recipe.id is null
          or v_product.recipe_id is distinct from v_item.recipe_id
          or v_product.production_area_id is distinct from v_item.production_area_id
          or v_recipe.production_area_id is distinct from v_item.production_area_id then
          raise exception 'Producto % tiene receta o area de produccion invalida.', v_item.product_name;
        end if;
      end if;
    else
      select pop.*
      into v_product
      from public.pos_products pop
      where pop.id = v_item.product_id
        and pop.active = true;

      if v_product.id is null then
        raise exception 'Producto % no esta activo.', v_item.product_name;
      end if;

      if v_item.production_area_id is null then
        raise exception 'Producto % no tiene area KDS configurada.', v_item.product_name;
      end if;

      if not exists (
        select 1
        from public.areas ar
        where ar.id = v_item.production_area_id
          and ar.active = true
          and ar.is_production_area = true
      ) then
        raise exception 'El area KDS de % no esta activa.', v_item.product_name;
      end if;
    end if;
  end loop;

  perform public.pos_assert_saved_extras_sellable(p_order_id);

  for v_required in
    select *
    from public.pos_send_consumption(p_order_id, null)
  loop
    select ai.quantity
    into v_stock_before
    from public.area_inventory ai
    where ai.item_id = v_required.item_id
      and ai.area_id = v_required.area_id
    for update;

    v_stock_before := coalesce(v_stock_before, 0);

    if v_stock_before < v_required.quantity then
      raise exception 'No hay suficiente % en %. Disponible %, requerido %.',
        v_required.ingredient_name, v_required.area_name, v_stock_before, v_required.quantity;
    end if;
  end loop;

  for v_area_row in
    select distinct poi.production_area_id as area_id
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and poi.status = 'draft'
  loop
    insert into public.production_tickets (
      order_id, table_id, table_name, area_id, area_name, waiter_id, waiter_name, status, priority, notes
    )
    select
      v_pos_order.id::text,
      v_pos_order.table_id,
      coalesce(v_pos_order.table_name, 'Orden POS'),
      ar.id,
      ar.name,
      v_pos_order.waiter_id,
      v_pos_order.waiter_name,
      'pending',
      'normal',
      v_pos_order.notes
    from public.areas ar
    where ar.id = v_area_row.area_id
      and ar.active = true
      and ar.is_production_area = true
    returning * into v_ticket;

    if v_ticket.id is null then
      raise exception 'El area de produccion % no esta activa.', v_area_row.area_id;
    end if;

    v_ticket_ids := array_append(v_ticket_ids, v_ticket.id);

    insert into public.production_ticket_items (
      ticket_id, order_item_id, product_id, product_name, quantity, notes, modifiers, status
    )
    select
      v_ticket.id,
      poi.id::text,
      poi.product_id,
      poi.product_name,
      poi.quantity,
      poi.notes,
      poi.modifiers,
      'pending'
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and poi.status = 'draft'
      and poi.production_area_id = v_area_row.area_id;

    for v_item in
      select poi.*
      from public.pos_order_items poi
      where poi.order_id = p_order_id
        and poi.status = 'draft'
        and poi.production_area_id = v_area_row.area_id
    loop
      select pop.*
      into v_product
      from public.pos_products pop
      where pop.id = v_item.product_id;

      v_eval := public.evaluate_pos_inventory_deduction(v_product, v_item);
      v_skip_reason := nullif(v_eval ->> 'reason', '');

      update public.pos_order_items poi
      set status = 'sent_to_production',
          inventory_consumed = coalesce((v_eval ->> 'deduct')::boolean, false),
          production_ticket_id = v_ticket.id
      where poi.id = v_item.id;

      if coalesce((v_eval ->> 'deduct')::boolean, false) then
        v_deducted_count := v_deducted_count + 1;
      else
        v_skipped_count := v_skipped_count + 1;
        if v_skip_reason is not null and v_skip_reason <> 'test_item' then
          perform public.log_pos_inventory_deduction_skip(
            v_pos_order.id,
            v_item.id,
            v_item.product_id,
            v_item.product_name,
            v_skip_reason
          );
        end if;
      end if;
    end loop;

    insert into public.pos_order_events (order_id, event_type, description, created_by)
    values (
      v_pos_order.id,
      'ticket_created',
      'Ticket creado en KDS para ' || v_ticket.area_name || '.',
      auth.uid()
    );
  end loop;

  for v_required in
    select *
    from public.pos_send_consumption(p_order_id, v_ticket_ids)
  loop
    select ai.quantity
    into v_stock_before
    from public.area_inventory ai
    where ai.item_id = v_required.item_id
      and ai.area_id = v_required.area_id
    for update;

    update public.area_inventory ai
    set quantity = v_stock_before - v_required.quantity
    where ai.item_id = v_required.item_id
      and ai.area_id = v_required.area_id;

    insert into public.inventory_movements (
      item_id, movement_type, from_area_id, quantity, unit, previous_quantity,
      new_quantity, source_type, source_id, notes, performed_by
    ) values (
      v_required.item_id,
      'consumption',
      v_required.area_id,
      v_required.quantity,
      v_required.unit,
      v_stock_before,
      v_stock_before - v_required.quantity,
      'pos_order',
      v_pos_order.id::text,
      'Consumo por comanda POS',
      auth.uid()
    );
  end loop;

  if v_skipped_count > 0 then
    insert into public.pos_order_events (order_id, event_type, description, created_by)
    values (
      v_pos_order.id,
      'inventory_deduction_skipped',
      v_skipped_count::text || ' linea(s) omitieron descarga de inventario (modo implementacion).',
      auth.uid()
    );
  end if;

  update public.pos_orders po
  set sent_at = now()
  where po.id = p_order_id;

  insert into public.pos_order_events (order_id, event_type, description, created_by)
  values (
    v_pos_order.id,
    'sent_to_production',
    v_draft_count::text || ' producto(s) enviado(s) a produccion.'
      || case
        when v_deducted_count > 0 and v_skipped_count > 0 then
          ' Inventario descontado en ' || v_deducted_count::text || ' linea(s); omitido en ' || v_skipped_count::text || '.'
        when v_deducted_count > 0 then ' Inventario descontado.'
        else ' Sin descarga de inventario (modo implementacion).'
      end,
    auth.uid()
  );

  return jsonb_build_object(
    'order_id', v_pos_order.id,
    'ticket_ids', to_jsonb(v_ticket_ids),
    'items_sent', v_draft_count,
    'inventory_deducted_count', v_deducted_count,
    'inventory_skipped_count', v_skipped_count,
    'deduction_mode', v_mode,
    'inventory_consumed', v_deducted_count > 0
  );
end;
$$;

revoke all on function public.send_pos_order_to_production(uuid) from public;
grant execute on function public.send_pos_order_to_production(uuid) to authenticated;

create or replace function public.send_pos_order_to_production_for_operator(p_order_id uuid, p_operator_profile_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$declare
  v_pos_order public.pos_orders;
  v_item public.pos_order_items;
  v_product public.pos_products;
  v_recipe public.standard_recipes;
  v_variant public.pos_product_variants;
  v_required record;
  v_area_row record;
  v_ticket public.production_tickets;
  v_stock_before numeric;
  v_ticket_ids uuid[] := '{}'::uuid[];
  v_draft_count integer;
  v_mode text := public.get_inventory_deduction_mode();
  v_strict boolean := v_mode = 'strict';
  v_eval jsonb;
  v_skip_reason text;
  v_skipped_count integer := 0;
  v_deducted_count integer := 0;
begin
  if not public.station_pos_can_operate_orders(p_operator_profile_id) then
    raise exception 'No tienes permiso para enviar ordenes POS.';
  end if;

  select po.*
  into v_pos_order
  from public.pos_orders po
  where po.id = p_order_id
  for update;

  if v_pos_order.id is null then
    raise exception 'La orden POS no existe.';
  end if;

  if v_pos_order.status <> 'open' then
    raise exception 'Solo una orden abierta puede enviarse a produccion.';
  end if;

  select count(*)
  into v_draft_count
  from public.pos_order_items poi
  where poi.order_id = p_order_id
    and poi.status = 'draft';

  if v_draft_count = 0 then
    raise exception 'No hay productos nuevos para enviar.';
  end if;

  for v_item in
    select poi.*
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and poi.status = 'draft'
  loop
    if v_strict then
      select pop.*
      into v_product
      from public.pos_products pop
      where pop.id = v_item.product_id
        and pop.active = true
        and pop.production_ready = true;

      if v_product.id is null then
        raise exception 'Producto % no esta listo para produccion.', v_item.product_name;
      end if;

      if v_product.is_test_item then
        continue;
      end if;

      if v_item.recipe_id is null
        or v_item.production_area_id is null
        or not v_item.production_ready then
        raise exception 'Producto % no esta listo para produccion.', v_item.product_name;
      end if;

      if v_item.product_variant_id is not null then
        select ppv.*
        into v_variant
        from public.pos_product_variants ppv
        where ppv.id = v_item.product_variant_id
          and ppv.product_id = v_item.product_id
          and ppv.is_active = true;

        if v_variant.id is null then
          raise exception 'La variante seleccionada para % no esta activa.', v_item.product_name;
        end if;

        select sr.*
        into v_recipe
        from public.standard_recipes sr
        where sr.id = v_variant.recipe_id
          and sr.active = true
          and sr.recipe_type = 'final_product';

        if v_recipe.id is null
          or v_variant.recipe_id is distinct from v_item.recipe_id
          or v_variant.production_area_id is distinct from v_item.production_area_id
          or v_recipe.production_area_id is distinct from v_item.production_area_id then
          raise exception 'Producto % tiene variante, receta o area de produccion invalida.', v_item.product_name;
        end if;
      else
        select sr.*
        into v_recipe
        from public.standard_recipes sr
        where sr.id = v_item.recipe_id
          and sr.active = true
          and sr.recipe_type = 'final_product';

        if v_recipe.id is null
          or v_product.recipe_id is distinct from v_item.recipe_id
          or v_product.production_area_id is distinct from v_item.production_area_id
          or v_recipe.production_area_id is distinct from v_item.production_area_id then
          raise exception 'Producto % tiene receta o area de produccion invalida.', v_item.product_name;
        end if;
      end if;
    else
      select pop.*
      into v_product
      from public.pos_products pop
      where pop.id = v_item.product_id
        and pop.active = true;

      if v_product.id is null then
        raise exception 'Producto % no esta activo.', v_item.product_name;
      end if;

      if v_item.production_area_id is null then
        raise exception 'Producto % no tiene area KDS configurada.', v_item.product_name;
      end if;

      if not exists (
        select 1
        from public.areas ar
        where ar.id = v_item.production_area_id
          and ar.active = true
          and ar.is_production_area = true
      ) then
        raise exception 'El area KDS de % no esta activa.', v_item.product_name;
      end if;
    end if;
  end loop;

  perform public.pos_assert_saved_extras_sellable(p_order_id);

  for v_required in
    select *
    from public.pos_send_consumption(p_order_id, null)
  loop
    select ai.quantity
    into v_stock_before
    from public.area_inventory ai
    where ai.item_id = v_required.item_id
      and ai.area_id = v_required.area_id
    for update;

    v_stock_before := coalesce(v_stock_before, 0);

    if v_stock_before < v_required.quantity then
      raise exception 'No hay suficiente % en %. Disponible %, requerido %.',
        v_required.ingredient_name, v_required.area_name, v_stock_before, v_required.quantity;
    end if;
  end loop;

  for v_area_row in
    select distinct poi.production_area_id as area_id
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and poi.status = 'draft'
  loop
    insert into public.production_tickets (
      order_id, table_id, table_name, area_id, area_name, waiter_id, waiter_name, status, priority, notes
    )
    select
      v_pos_order.id::text,
      v_pos_order.table_id,
      coalesce(v_pos_order.table_name, 'Orden POS'),
      ar.id,
      ar.name,
      v_pos_order.waiter_id,
      v_pos_order.waiter_name,
      'pending',
      'normal',
      v_pos_order.notes
    from public.areas ar
    where ar.id = v_area_row.area_id
      and ar.active = true
      and ar.is_production_area = true
    returning * into v_ticket;

    if v_ticket.id is null then
      raise exception 'El area de produccion % no esta activa.', v_area_row.area_id;
    end if;

    v_ticket_ids := array_append(v_ticket_ids, v_ticket.id);

    insert into public.production_ticket_items (
      ticket_id, order_item_id, product_id, product_name, quantity, notes, modifiers, status
    )
    select
      v_ticket.id,
      poi.id::text,
      poi.product_id,
      poi.product_name,
      poi.quantity,
      poi.notes,
      poi.modifiers,
      'pending'
    from public.pos_order_items poi
    where poi.order_id = p_order_id
      and poi.status = 'draft'
      and poi.production_area_id = v_area_row.area_id;

    for v_item in
      select poi.*
      from public.pos_order_items poi
      where poi.order_id = p_order_id
        and poi.status = 'draft'
        and poi.production_area_id = v_area_row.area_id
    loop
      select pop.*
      into v_product
      from public.pos_products pop
      where pop.id = v_item.product_id;

      v_eval := public.evaluate_pos_inventory_deduction(v_product, v_item);
      v_skip_reason := nullif(v_eval ->> 'reason', '');

      update public.pos_order_items poi
      set status = 'sent_to_production',
          inventory_consumed = coalesce((v_eval ->> 'deduct')::boolean, false),
          production_ticket_id = v_ticket.id
      where poi.id = v_item.id;

      if coalesce((v_eval ->> 'deduct')::boolean, false) then
        v_deducted_count := v_deducted_count + 1;
      else
        v_skipped_count := v_skipped_count + 1;
        if v_skip_reason is not null and v_skip_reason <> 'test_item' then
          perform public.log_pos_inventory_deduction_skip(
            v_pos_order.id,
            v_item.id,
            v_item.product_id,
            v_item.product_name,
            v_skip_reason
          );
        end if;
      end if;
    end loop;

    insert into public.pos_order_events (order_id, event_type, description, created_by)
    values (
      v_pos_order.id,
      'ticket_created',
      'Ticket creado en KDS para ' || v_ticket.area_name || '.',
      p_operator_profile_id
    );
  end loop;

  for v_required in
    select *
    from public.pos_send_consumption(p_order_id, v_ticket_ids)
  loop
    select ai.quantity
    into v_stock_before
    from public.area_inventory ai
    where ai.item_id = v_required.item_id
      and ai.area_id = v_required.area_id
    for update;

    update public.area_inventory ai
    set quantity = v_stock_before - v_required.quantity
    where ai.item_id = v_required.item_id
      and ai.area_id = v_required.area_id;

    insert into public.inventory_movements (
      item_id, movement_type, from_area_id, quantity, unit, previous_quantity,
      new_quantity, source_type, source_id, notes, performed_by
    ) values (
      v_required.item_id,
      'consumption',
      v_required.area_id,
      v_required.quantity,
      v_required.unit,
      v_stock_before,
      v_stock_before - v_required.quantity,
      'pos_order',
      v_pos_order.id::text,
      'Consumo por comanda POS',
      p_operator_profile_id
    );
  end loop;

  if v_skipped_count > 0 then
    insert into public.pos_order_events (order_id, event_type, description, created_by)
    values (
      v_pos_order.id,
      'inventory_deduction_skipped',
      v_skipped_count::text || ' linea(s) omitieron descarga de inventario (modo implementacion).',
      p_operator_profile_id
    );
  end if;

  update public.pos_orders po
  set sent_at = now()
  where po.id = p_order_id;

  insert into public.pos_order_events (order_id, event_type, description, created_by)
  values (
    v_pos_order.id,
    'sent_to_production',
    v_draft_count::text || ' producto(s) enviado(s) a produccion.'
      || case
        when v_deducted_count > 0 and v_skipped_count > 0 then
          ' Inventario descontado en ' || v_deducted_count::text || ' linea(s); omitido en ' || v_skipped_count::text || '.'
        when v_deducted_count > 0 then ' Inventario descontado.'
        else ' Sin descarga de inventario (modo implementacion).'
      end,
    p_operator_profile_id
  );

  return jsonb_build_object(
    'order_id', v_pos_order.id,
    'ticket_ids', to_jsonb(v_ticket_ids),
    'items_sent', v_draft_count,
    'inventory_deducted_count', v_deducted_count,
    'inventory_skipped_count', v_skipped_count,
    'deduction_mode', v_mode,
    'inventory_consumed', v_deducted_count > 0
  );
end;
$$;

revoke all on function public.send_pos_order_to_production_for_operator(uuid, uuid) from public, anon, authenticated, service_role;

drop function if exists public.station_pos_compute_line_item_pricing(uuid, uuid, jsonb, jsonb);

create or replace function public.station_pos_compute_line_item_pricing(
  p_product_id uuid,
  p_variant_id uuid,
  p_modifier_ids jsonb,
  p_option_selections jsonb,
  p_extra_selections jsonb default '[]'::jsonb
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_product public.pos_products;
  v_variant public.pos_product_variants;
  v_mod_ids jsonb := coalesce(p_modifier_ids, '[]'::jsonb);
  v_opt_sel jsonb := coalesce(p_option_selections, '{}'::jsonb);
  v_group record;
  v_choice record;
  v_mod record;
  v_mod_id uuid;
  v_group_key text;
  v_raw jsonb;
  v_selected_ids text[];
  v_sel_id text;
  v_selected_count integer;
  v_min_sel integer;
  v_max_sel integer;
  v_absolute_total numeric := 0;
  v_delta_total numeric := 0;
  v_has_absolute boolean := false;
  v_base_price numeric := 0;
  v_unit_price numeric := 0;
  v_modifiers jsonb := '[]'::jsonb;
  v_selected_options jsonb := '[]'::jsonb;
  v_choice_labels text[] := '{}';
  v_recipe_ids uuid[] := '{}';
  v_recipe_id uuid;
  v_production_area_id text;
  v_product_name text;
  v_extra_resolved jsonb;
  v_extra_snapshot jsonb := '[]'::jsonb;
begin
  select * into v_product
  from public.pos_products
  where id = p_product_id
    and active = true;

  if v_product.id is null then
    raise exception 'Producto no disponible.';
  end if;

  if p_variant_id is not null then
    select * into v_variant
    from public.pos_product_variants
    where id = p_variant_id
      and product_id = p_product_id
      and is_active = true;

    if v_variant.id is null then
      raise exception 'Variante no disponible.';
    end if;

    v_base_price := coalesce(v_variant.price, 0);
    v_recipe_id := v_variant.recipe_id;
    v_production_area_id := v_variant.production_area_id;
  else
    v_base_price := coalesce(v_product.price, 0);
    v_recipe_id := v_product.recipe_id;
    v_production_area_id := v_product.production_area_id;
  end if;

  if v_product.product_type = 'pizza' and p_variant_id is null then
    raise exception 'STATION_POS_PRICING_GAP';
  end if;

  if jsonb_typeof(v_mod_ids) <> 'array' then
    raise exception 'Modificadores invalidos.';
  end if;

  for v_mod_id in
    select (jsonb_array_elements_text(v_mod_ids))::uuid
  loop
    select * into v_mod
    from public.pos_product_modifiers m
    where m.id = v_mod_id
      and m.product_id = p_product_id
      and m.is_active = true;

    if v_mod.id is null then
      raise exception 'Modificador invalido.';
    end if;

    v_delta_total := v_delta_total + coalesce(v_mod.price_delta, 0);
    v_modifiers := v_modifiers || jsonb_build_array(
      jsonb_build_object(
        'id', v_mod.id,
        'name', v_mod.name,
        'modifier_type', v_mod.modifier_type,
        'price_delta', v_mod.price_delta
      )
    );
  end loop;

  for v_group in
    select *
    from public.pos_option_groups g
    where g.product_id = p_product_id
      and g.is_active = true
    order by g.sort_order, g.name
  loop
    v_group_key := coalesce(nullif(trim(v_group.id::text), ''), nullif(trim(v_group.name), ''));
    v_raw := coalesce(
      v_opt_sel -> v_group_key,
      v_opt_sel -> v_group.name,
      v_opt_sel -> v_group.id::text
    );

    v_selected_ids := '{}';
    if v_raw is null or v_raw = 'null'::jsonb then
      v_selected_count := 0;
    elsif jsonb_typeof(v_raw) = 'array' then
      select coalesce(array_agg(distinct trim(both from elem)), '{}')
        into v_selected_ids
      from jsonb_array_elements_text(v_raw) elem
      where nullif(trim(elem), '') is not null;
      v_selected_count := coalesce(array_length(v_selected_ids, 1), 0);
    else
      v_selected_ids := array[trim(both from v_raw #>> '{}')];
      v_selected_count := case when v_selected_ids[1] is null or v_selected_ids[1] = '' then 0 else 1 end;
    end if;

    v_min_sel := coalesce(
      v_group.min_selections,
      case when v_group.required and v_group.selection_mode = 'single' then 1 else 0 end
    );
    v_max_sel := coalesce(
      v_group.max_selections,
      case when v_group.selection_mode = 'single' then 1 end
    );

    if v_group.required and v_selected_count = 0 then
      raise exception 'Seleccion de opciones incompleta.';
    end if;

    if v_selected_count > 0 and v_selected_count < v_min_sel then
      raise exception 'Seleccion de opciones incompleta.';
    end if;

    if v_max_sel is not null and v_selected_count > v_max_sel then
      raise exception 'Seleccion de opciones invalida.';
    end if;

    foreach v_sel_id in array v_selected_ids
    loop
      select c.* into v_choice
      from public.pos_option_choices c
      where c.group_id = v_group.id
        and c.is_active = true
        and trim(c.name) <> ''
        and (c.id::text = v_sel_id or c.name = v_sel_id)
      order by c.sort_order, c.name
      limit 1;

      if v_choice.id is null then
        raise exception 'Opcion invalida.';
      end if;

      if v_choice.price_mode = 'absolute' and coalesce(v_choice.price, 0) > 0 then
        v_absolute_total := v_absolute_total + v_choice.price;
        v_has_absolute := true;
      elsif v_choice.price_mode = 'delta' then
        v_delta_total := v_delta_total + coalesce(v_choice.price, 0);
      end if;

      if v_choice.recipe_id is not null then
        v_recipe_ids := array_append(v_recipe_ids, v_choice.recipe_id);
      end if;

      v_choice_labels := array_append(v_choice_labels, v_choice.name);
      v_selected_options := v_selected_options || jsonb_build_array(
        jsonb_build_object(
          'group_id', v_group.id,
          'group_name', v_group.name,
          'choice_id', v_choice.id,
          'choice_name', v_choice.name,
          'price_mode', v_choice.price_mode,
          'price', coalesce(v_choice.price, 0),
          'recipe_id', v_choice.recipe_id
        )
      );
    end loop;
  end loop;

  if coalesce(array_length(v_recipe_ids, 1), 0) > 0 then
    -- Mitades / configurables: misma regla que FE (primera receta de opción seleccionada).
    v_recipe_id := v_recipe_ids[1];
  end if;

  v_extra_snapshot := '[]'::jsonb;
  if v_product.product_type = 'simple' then
    v_extra_resolved := public.pos_resolve_simple_extras(
      p_product_id,
      coalesce(p_extra_selections, '[]'::jsonb)
    );
    v_delta_total := v_delta_total + coalesce((v_extra_resolved ->> 'extras_total')::numeric, 0);
    v_extra_snapshot := coalesce(v_extra_resolved -> 'selected_extras', '[]'::jsonb);
  elsif p_extra_selections is not null
    and jsonb_typeof(p_extra_selections) <> 'null'
    and p_extra_selections not in ('[]'::jsonb, '{}'::jsonb) then
    perform public.pos_resolve_simple_extras(p_product_id, p_extra_selections);
  end if;

  if v_has_absolute then
    v_unit_price := v_absolute_total + v_delta_total;
  else
    v_unit_price := v_base_price + v_delta_total;
  end if;

  v_product_name := v_product.name;
  if v_variant.id is not null then
    v_product_name := v_product.name || ' - ' || coalesce(nullif(trim(v_variant.name), ''), nullif(trim(v_variant.size), ''), 'Tamaño');
  end if;
  if coalesce(array_length(v_choice_labels, 1), 0) > 0 then
    v_product_name := v_product_name || ' (' || array_to_string(v_choice_labels, ', ') || ')';
  end if;

  return jsonb_build_object(
    'unit_price', v_unit_price,
    'total', v_unit_price,
    'product_name', v_product_name,
    'recipe_id', v_recipe_id,
    'production_area_id', v_production_area_id,
    'production_ready', coalesce(v_product.production_ready, false),
    'selected_options', v_selected_options,
    'selected_extras', v_extra_snapshot,
    'modifiers', v_modifiers,
    'product_variant_name', coalesce(v_variant.name, null),
    'selected_size', coalesce(v_variant.size, null),
    'is_test_item', coalesce(v_product.is_test_item, false)
  );
end;
$$;

revoke all on function public.station_pos_compute_line_item_pricing(uuid, uuid, jsonb, jsonb, jsonb)
  from public, anon, authenticated, service_role;

drop function if exists public.add_station_pos_order_item(text, uuid, uuid, numeric, text, uuid, jsonb, jsonb, text);

create or replace function public.add_station_pos_order_item(
  p_operator_session_token text,
  p_order_id uuid,
  p_product_id uuid,
  p_quantity numeric,
  p_notes text,
  p_variant_id uuid,
  p_modifier_ids jsonb,
  p_option_selections jsonb,
  p_idempotency_key text,
  p_extra_selections jsonb default '[]'::jsonb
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
  v_order public.pos_orders;
  v_qty numeric;
  v_pricing jsonb;
  v_item public.pos_order_items;
  v_result jsonb;
  v_generic constant text := 'Operacion no permitida.';
begin
  if auth.uid() is null then
    raise exception '%', v_generic;
  end if;

  v_qty := coalesce(p_quantity, 1);
  if v_qty <= 0 then
    raise exception 'Cantidad invalida.';
  end if;

  v_fingerprint := public.station_pos_request_fingerprint(
    'add_order_item',
    jsonb_build_object(
      'order_id', p_order_id,
      'product_id', p_product_id,
      'quantity', v_qty,
      'notes', coalesce(p_notes, ''),
      'variant_id', p_variant_id,
      'modifier_ids', coalesce(p_modifier_ids, '[]'::jsonb),
      'option_selections', coalesce(p_option_selections, '{}'::jsonb),
      'extra_selections', coalesce(p_extra_selections, '[]'::jsonb)
    )
  );
  v_idem_key := public.station_pos_resolve_idempotency_key(p_idempotency_key, v_fingerprint);

  v_cached := public.station_pos_idempotency_replay_if_completed(
    p_operator_session_token, 'add_order_item', v_idem_key, v_fingerprint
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
    v_device_id, v_station_id, v_op_session_id, v_idem_key, 'add_order_item', v_fingerprint
  );
  if v_cached is not null then
    return v_cached;
  end if;

  perform public.station_pos_extend_operator_idle(v_op_session_id);
  v_order := public.station_pos_assert_order_open_for_drafts(p_order_id, v_operator_id);

  v_pricing := public.station_pos_compute_line_item_pricing(
    p_product_id, p_variant_id, p_modifier_ids, p_option_selections, p_extra_selections
  );

  insert into public.pos_order_items (
    order_id, product_id, product_name, quantity, unit_price, total_price,
    recipe_id, production_area_id, production_ready, is_test_item,
    notes, modifiers, selected_options, selected_extras,
    product_variant_id, product_variant_name, selected_size, status
  ) values (
    p_order_id,
    p_product_id,
    v_pricing ->> 'product_name',
    v_qty,
    (v_pricing ->> 'unit_price')::numeric,
    (v_pricing ->> 'unit_price')::numeric * v_qty,
    nullif(v_pricing ->> 'recipe_id', '')::uuid,
    nullif(v_pricing ->> 'production_area_id', ''),
    coalesce((v_pricing ->> 'production_ready')::boolean, false),
    coalesce((v_pricing ->> 'is_test_item')::boolean, false),
    nullif(trim(coalesce(p_notes, '')), ''),
    coalesce(v_pricing -> 'modifiers', '[]'::jsonb),
    coalesce(v_pricing -> 'selected_options', '[]'::jsonb),
    coalesce(v_pricing -> 'selected_extras', '[]'::jsonb),
    p_variant_id,
    v_pricing ->> 'product_variant_name',
    v_pricing ->> 'selected_size',
    'draft'
  )
  returning * into v_item;

  v_result := jsonb_build_object(
    'item_id', v_item.id,
    'order_id', p_order_id,
    'quantity', v_item.quantity,
    'unit_price', v_item.unit_price,
    'total_price', v_item.total_price
  );

  perform public.station_pos_record_audit(
    p_order_id, v_operator_id, v_actor_id, v_station_id, v_device_id, v_op_session_id,
    'add_order_item', v_fingerprint, v_result
  );
  perform public.station_pos_idempotency_complete(v_device_id, v_idem_key, v_result);
  return v_result;
exception
  when others then
    if sqlerrm in ('STATION_POS_PRICING_GAP', 'Producto no disponible.', 'Variante no disponible.',
      'Modificador invalido.', 'Opcion invalida.', 'Seleccion de opciones incompleta.',
      'Seleccion de opciones invalida.', 'Modificadores invalidos.', 'Cantidad invalida.',
      'La orden POS no existe.', 'Extra no disponible.', 'Extra sin receta valida.',
      'El extra no pertenece a este platillo.', 'Seleccion de extras invalida.',
      'Seleccion de extras incompleta.', 'Los extras con receta solo aplican a platillos simples.') then
      raise;
    end if;
    if sqlerrm like 'Conflicto de idempotencia:%' or sqlerrm = 'Se requiere clave de idempotencia.' then
      raise;
    end if;
    raise exception '%', v_generic;
end;
$$;

revoke all on function public.add_station_pos_order_item(text, uuid, uuid, numeric, text, uuid, jsonb, jsonb, text, jsonb) from public, anon;
grant execute on function public.add_station_pos_order_item(text, uuid, uuid, numeric, text, uuid, jsonb, jsonb, text, jsonb) to authenticated;
