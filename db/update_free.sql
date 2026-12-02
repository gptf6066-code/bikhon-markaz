alter table bikhon.enrollments add column if not exists free boolean not null default false;
create or replace function public.bk_save(p_code text, p_table text, p_row jsonb) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; cols text[]; clist text; v_id bigint; old jsonb; res jsonb; diff_o jsonb; diff_n jsonb; pname text; bid bigint;
begin
  select * into a from bikhon._auth(p_code); bid := a.branch_id;
  if p_table = 'partners' then
    if a.role <> 'owner' then raise exception 'Сармояи шариконро танҳо худи соҳибкорон ворид мекунанд'; end if;
    if nullif(p_row->>'id','')::bigint is distinct from a.partner_id then raise exception 'Ҳар шарик танҳо маълумоти худашро ворид мекунад'; end if;
    select to_jsonb(t) - 'code_hash', t.name into old, pname from bikhon.partners t where t.id = a.partner_id;
    update bikhon.partners set
      opening_invest = case when p_row ? 'opening_invest' then coalesce((p_row->>'opening_invest')::numeric, 0) else opening_invest end,
      opening_withdrawn = case when p_row ? 'opening_withdrawn' then coalesce((p_row->>'opening_withdrawn')::numeric, 0) else opening_withdrawn end
    where id = a.partner_id returning to_jsonb(partners) - 'code_hash' into res;
    select jsonb_object_agg(o.key, o.value), jsonb_object_agg(o.key, res->o.key) into diff_o, diff_n
      from jsonb_each(old) o where o.key in ('opening_invest','opening_withdrawn') and o.value is distinct from res->o.key and (o.value)::text not in ('0','0.0');
    if diff_o is not null then
      insert into bikhon.notes(page, action, title, old, new, actor) values ('Маълумоти ибтидоӣ (шарикон)', 'тағир', pname, diff_o, diff_n, pname);
    end if;
    return res;
  end if;
  if p_table = 'teachers' then
    if a.role <> 'owner' then raise exception 'Омӯзгоронро танҳо соҳибкорон илова ва тағир медиҳанд'; end if;
  elsif a.role <> 'admin' then raise exception 'Соҳибкорон танҳо дида метавонанд, илова ё тағир дода наметавонанд'; end if;
  if p_table not in ('subjects','teachers','students','enrollments','cash','creditors') then raise exception 'Ҷадвали нодуруст'; end if;

  v_id := nullif(p_row->>'id', '')::bigint;
  if v_id is not null then
    execute format('select to_jsonb(t) from bikhon.%I t where id = $1', p_table) into old using v_id;
  end if;
  -- админ танҳо дар филиали худ кор мекунад
  if a.role = 'admin' then
    if p_table in ('enrollments','cash','creditors') then
      if old is not null and (old->>'branch_id')::bigint is distinct from bid then raise exception 'Ин сабт ба филиали дигар тааллуқ дорад'; end if;
      p_row := p_row || jsonb_build_object('branch_id', bid);
    elsif p_table = 'students' then
      if old is null then p_row := p_row || jsonb_build_object('branch_id', bid); else p_row := p_row - 'branch_id'; end if;
      if old is not null and (old->>'branch_id')::bigint is distinct from bid then p_row := p_row - 'opening_debt'; end if;
    elsif p_table = 'subjects' then
      if p_row ? 'price' then
        if old is not null then
          p_row := (p_row - 'price') || jsonb_build_object('prices', coalesce(old->'prices', '{}'::jsonb) || jsonb_build_object(bid::text, p_row->'price'));
        else
          p_row := p_row || jsonb_build_object('prices', jsonb_build_object(bid::text, p_row->'price'));
        end if;
      end if;
      p_row := p_row - 'branch_id';
    end if;
  end if;

  cols := array(select c.column_name::text from information_schema.columns c
    where c.table_schema = 'bikhon' and c.table_name = p_table
      and c.column_name not in ('id','created_at','by_role','code_hash') and p_row ? c.column_name);
  if array_length(cols, 1) is null then raise exception 'Маълумот нест'; end if;
  clist := (select string_agg(quote_ident(x), ',') from unnest(cols) x);
  if old is not null then
    execute format('update bikhon.%I t set (%s) = (select %s from jsonb_populate_record(null::bikhon.%I, $1)) where id = $2 returning to_jsonb(t)',
                   p_table, clist, clist, p_table) into res using p_row, v_id;
    if a.role = 'admin' then
      select jsonb_object_agg(o.key, o.value), jsonb_object_agg(o.key, res->o.key) into diff_o, diff_n
        from jsonb_each(old) o where o.key = any(cols) and o.value is distinct from res->o.key;
      if diff_o is not null then
        insert into bikhon.notes(page, action, title, old, new, actor, branch_id)
        values (bikhon._page(p_table), 'тағир', coalesce(old->>'name', old->>'kind', '') || ' (№' || v_id || ')', diff_o, diff_n,
                'Админ — ' || (select b.name from bikhon.branches b where b.id = bid), bid);
      end if;
    end if;
  else
    execute format('insert into bikhon.%I as t (%s) select %s from jsonb_populate_record(null::bikhon.%I, $1) returning to_jsonb(t)',
                   p_table, clist, clist, p_table) into res using p_row;
    if p_table = 'cash' then update bikhon.cash set by_role = 'admin' where id = (res->>'id')::bigint; end if;
    if p_table = 'enrollments' and coalesce((res->>'free')::boolean, false) and a.role = 'admin' then
      insert into bikhon.notes(page, action, title, old, new, actor, branch_id)
      values ('Курсҳои хонанда', 'хонандаи ройгон',
              coalesce((select st.name from bikhon.students st where st.id = (res->>'student_id')::bigint), '') || ' — ' ||
              coalesce((select sb.name from bikhon.subjects sb where sb.id = (res->>'subject_id')::bigint), '') || ' (№' || (res->>'id') || ')',
              null, jsonb_build_object('free', true, 'fee', res->'fee'),
              'Админ — ' || (select b.name from bikhon.branches b where b.id = bid), bid);
    end if;
  end if;
  return res - 'code_hash';
end $$;

select 'ok' as result;
