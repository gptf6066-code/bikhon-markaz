alter table bikhon.notes add column if not exists actor text;
create or replace function public.bk_load(p_code text) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; r jsonb;
begin
  select * into a from bikhon._auth(p_code);
  r := jsonb_build_object(
    'role', a.role, 'partner_id', a.partner_id, 'now', now(),
    'subjects', coalesce((select jsonb_agg(to_jsonb(t) order by t.sort, t.id) from bikhon.subjects t), '[]'),
    'teachers', coalesce((select jsonb_agg(case when a.role = 'owner' then to_jsonb(t) else to_jsonb(t) - 'percent' - 'fixed' - 'opening_balance' end order by t.name) from bikhon.teachers t), '[]'),
    'students', coalesce((select jsonb_agg(to_jsonb(t) order by t.name) from bikhon.students t), '[]'),
    'enrollments', coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from bikhon.enrollments t), '[]'),
    'creditors', coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from bikhon.creditors t), '[]'),
    'settings', coalesce((select jsonb_object_agg(k, v) from bikhon.settings where k not like '%_code'), '{}'));
  if a.role = 'owner' then
    r := r || jsonb_build_object(
      'cash', coalesce((select jsonb_agg(to_jsonb(t) order by t.dt, t.id) from bikhon.cash t), '[]'),
      'partners', coalesce((select jsonb_agg(to_jsonb(t) - 'code_hash' order by t.sort, t.id) from bikhon.partners t), '[]'),
      'notes', coalesce((select jsonb_agg(to_jsonb(t) order by t.at desc) from bikhon.notes t), '[]'),
      'votes', coalesce((select jsonb_agg(partner_id) from bikhon.clear_votes), '[]'));
  else
    r := r || jsonb_build_object(
      'cash', coalesce((select jsonb_agg(to_jsonb(t) order by t.dt, t.id) from bikhon.cash t
                        where t.kind = 'student' or t.dt >= date_trunc('month', now()) - interval '1 month'), '[]'),
      'partners', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.sort, t.id) from bikhon.partners t), '[]'),
      'notes', '[]'::jsonb, 'votes', '[]'::jsonb);
  end if;
  return r;
end $$;
create or replace function public.bk_save(p_code text, p_table text, p_row jsonb) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; cols text[]; clist text; v_id bigint; old jsonb; res jsonb; diff_o jsonb; diff_n jsonb; pname text;
begin
  select * into a from bikhon._auth(p_code);
  if p_table = 'partners' then
    if a.role <> 'owner' then raise exception 'Сармояи шариконро танҳо худи соҳибкорон ворид мекунанд'; end if;
    if nullif(p_row->>'id','')::bigint is distinct from a.partner_id then raise exception 'Ҳар шарик танҳо маълумоти худашро ворид мекунад'; end if;
    select to_jsonb(t) - 'code_hash', t.name into old, pname from bikhon.partners t where id = a.partner_id;
    update bikhon.partners set
      opening_invest = case when p_row ? 'opening_invest' then coalesce((p_row->>'opening_invest')::numeric, 0) else opening_invest end,
      opening_withdrawn = case when p_row ? 'opening_withdrawn' then coalesce((p_row->>'opening_withdrawn')::numeric, 0) else opening_withdrawn end
    where id = a.partner_id returning to_jsonb(partners) - 'code_hash' into res;
    select jsonb_object_agg(o.key, o.value), jsonb_object_agg(o.key, res->o.key) into diff_o, diff_n
      from jsonb_each(old) o where o.key in ('opening_invest','opening_withdrawn') and o.value is distinct from res->o.key and (o.value)::text not in ('0','0.0');
    if diff_o is not null then
      insert into bikhon.notes(page, action, title, old, new, actor)
      values ('Маълумоти ибтидоӣ (шарикон)', 'тағир', pname, diff_o, diff_n, pname);
    end if;
    return res;
  end if;
  if p_table = 'teachers' then
    if a.role <> 'owner' then raise exception 'Омӯзгоронро танҳо соҳибкорон илова ва тағир медиҳанд'; end if;
  elsif a.role <> 'admin' then raise exception 'Соҳибкорон танҳо дида метавонанд, илова ё тағир дода наметавонанд'; end if;
  if p_table not in ('subjects','teachers','students','enrollments','cash','creditors') then raise exception 'Ҷадвали нодуруст'; end if;
  cols := array(select c.column_name::text from information_schema.columns c
    where c.table_schema = 'bikhon' and c.table_name = p_table
      and c.column_name not in ('id','created_at','by_role','code_hash') and p_row ? c.column_name);
  if array_length(cols, 1) is null then raise exception 'Маълумот нест'; end if;
  clist := (select string_agg(quote_ident(x), ',') from unnest(cols) x);
  v_id := nullif(p_row->>'id', '')::bigint;
  if v_id is not null then
    execute format('select to_jsonb(t) from bikhon.%I t where id = $1', p_table) into old using v_id;
  end if;
  if old is not null then
    execute format('update bikhon.%I t set (%s) = (select %s from jsonb_populate_record(null::bikhon.%I, $1)) where id = $2 returning to_jsonb(t)',
                   p_table, clist, clist, p_table) into res using p_row, v_id;
    if a.role = 'admin' then
      select jsonb_object_agg(o.key, o.value), jsonb_object_agg(o.key, res->o.key) into diff_o, diff_n
        from jsonb_each(old) o where o.key = any(cols) and o.value is distinct from res->o.key;
      if diff_o is not null then
        insert into bikhon.notes(page, action, title, old, new, actor)
        values (bikhon._page(p_table), 'тағир', coalesce(old->>'name', old->>'kind', '') || ' (№' || v_id || ')', diff_o, diff_n, 'Админ');
      end if;
    end if;
  else
    execute format('insert into bikhon.%I as t (%s) select %s from jsonb_populate_record(null::bikhon.%I, $1) returning to_jsonb(t)',
                   p_table, clist, clist, p_table) into res using p_row;
    if p_table = 'cash' then update bikhon.cash set by_role = 'admin' where id = (res->>'id')::bigint; end if;
  end if;
  return res - 'code_hash';
end $$;
update bikhon.notes set actor = 'Админ' where actor is null;
create or replace function public.bk_delete(p_code text, p_table text, p_id bigint) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; old jsonb;
begin
  select * into a from bikhon._auth(p_code);
  if p_table = 'teachers' then
    if a.role <> 'owner' then raise exception 'Омӯзгоронро танҳо соҳибкорон нест мекунанд'; end if;
  elsif a.role <> 'admin' then raise exception 'Соҳибкорон нест карда наметавонанд'; end if;
  if p_table not in ('subjects','teachers','students','enrollments','cash','creditors') then raise exception 'Ҷадвали нодуруст'; end if;
  execute format('delete from bikhon.%I t where id = $1 returning to_jsonb(t)', p_table) into old using p_id;
  if old is not null and a.role = 'admin' then
    insert into bikhon.notes(page, action, title, old, new, actor)
    values (bikhon._page(p_table), 'нест кард', coalesce(old->>'name', old->>'kind', '') || ' (№' || p_id || ')', old, null, 'Админ');
  end if;
  return jsonb_build_object('ok', old is not null);
end $$;
select 'ok' as result;
