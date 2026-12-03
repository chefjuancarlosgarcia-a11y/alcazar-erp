-- Apply after 212_pos_simple_extras.sql and 198 station POS operator context.
--
-- A station device has no active profile: enrollment removes the technical
-- profile, and the extra-group read policies require is_current_profile_active().
-- Classic POS still reads those tables with the signed-in profile.
-- This function is the station catalog read. It first resolves the operator
-- session, then returns only active groups and choices for the requested dishes.
-- It does not change floor_operations_require_station or the table policies.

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
                'is_active', choice.is_active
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

revoke all on function public.list_station_pos_extra_groups(text, uuid[])
  from public, anon, authenticated, service_role;
grant execute on function public.list_station_pos_extra_groups(text, uuid[]) to authenticated;
