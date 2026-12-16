-- Бихон ҳисобот v3: хароҷоти доимӣ, вазифаҳо, шартнома, ғайрифаъол, синфхона, курси 1/2/3
alter table bikhon.students    add column if not exists contract boolean not null default false;
alter table bikhon.students    add column if not exists inactive_at date;
alter table bikhon.enrollments add column if not exists room text;
alter table bikhon.enrollments add column if not exists level text;
alter table bikhon.subjects    add column if not exists levels jsonb not null default '[]'::jsonb;
alter table bikhon.cash        add column if not exists recurring_id bigint;
alter table bikhon.cash        add column if not exists for_ym text;

create table if not exists bikhon.recurring(
  id bigserial primary key,
  name text not null,
  amount numeric not null default 0 check (amount >= 0),
  branch_id bigint not null references bikhon.branches(id),
  start_ym text not null,
  end_ym text,
  active boolean not null default true,
  note text,
  created_at timestamptz not null default now());

create table if not exists bikhon.tasks(
  id bigserial primary key,
  kind text not null check (kind in ('task','problem','msg')),
  text text not null,
  branch_id bigint references bikhon.branches(id),
  author_role text not null,
  author_partner bigint,
  author_name text,
  created_at timestamptz not null default now(),
  done_at timestamptz,
  done_by text,
  done_partner bigint);

revoke all on bikhon.recurring, bikhon.tasks from public;
revoke all on all sequences in schema bikhon from public;

create or replace function bikhon._who(p_role text, p_branch bigint, p_partner bigint) returns text language sql stable security definer set search_path = bikhon, public as $$
  select case when p_role = 'admin' then 'Админ — ' || (select b.name from bikhon.branches b where b.id = p_branch)
              else (select p.name from bikhon.partners p where p.id = p_partner) end $$;

create or replace function bikhon._page(t text) returns text language sql immutable as $$
  select case t when 'students' then 'Хонандагон' when 'enrollments' then 'Курсҳои хонанда' when 'cash' then 'Касса'
    when 'teachers' then 'Омӯзгорон' when 'subjects' then 'Фанҳо' when 'creditors' then 'Қарзҳои марказ'
    when 'recurring' then 'Хароҷоти доимӣ' else t end $$;

-- ---------- боргирӣ ----------
create or replace function public.bk_load(p_code text) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; r jsonb; own boolean; bid bigint;
begin
  select * into a from bikhon._auth(p_code);
  own := a.role = 'owner'; bid := a.branch_id;
  r := jsonb_build_object(
    'role', a.role, 'partner_id', a.partner_id, 'branch_id', bid, 'now', now(),
    'branches', coalesce((select jsonb_agg(jsonb_build_object('id', b.id, 'name', b.name, 'active', b.active, 'sort', b.sort) order by b.sort, b.id) from bikhon.branches b), '[]'),
    'subjects', coalesce((select jsonb_agg(to_jsonb(t) order by t.sort, t.id) from bikhon.subjects t), '[]'),
    'teachers', coalesce((select jsonb_agg(case when own then to_jsonb(t) else to_jsonb(t) - 'percent' - 'fixed' - 'opening_balance' - 'fixed_by' end order by t.name) from bikhon.teachers t), '[]'),
    'students', coalesce((select jsonb_agg(to_jsonb(t) order by t.name) from bikhon.students t), '[]'),
    'enrollments', coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from bikhon.enrollments t where own or t.branch_id = bid), '[]'),
    'creditors', coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from bikhon.creditors t where own or t.branch_id = bid), '[]'),
    'recurring', coalesce((select jsonb_agg(to_jsonb(t) order by t.id) from bikhon.recurring t where own or t.branch_id = bid), '[]'),
    'tasks', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at desc) from bikhon.tasks t where own or t.branch_id = bid or t.branch_id is null), '[]'),
    'settings', coalesce((select jsonb_object_agg(s.k, s.v) from bikhon.settings s where s.k not like '%_code' and (own or s.k like '%:' || bid)), '{}'));
  if own then
    r := r || jsonb_build_object(
      'cash', coalesce((select jsonb_agg(to_jsonb(t) order by t.dt, t.id) from bikhon.cash t), '[]'),
      'partners', coalesce((select jsonb_agg(to_jsonb(t) - 'code_hash' order by t.sort, t.id) from bikhon.partners t), '[]'),
      'notes', coalesce((select jsonb_agg(to_jsonb(t) order by t.at desc) from bikhon.notes t), '[]'),
      'votes', coalesce((select jsonb_agg(v.partner_id) from bikhon.clear_votes v), '[]'));
  else
    r := r || jsonb_build_object(
      'cash', coalesce((select jsonb_agg(to_jsonb(t) order by t.dt, t.id) from bikhon.cash t
                        where t.branch_id = bid and (t.kind = 'student' or t.recurring_id is not null or t.dt >= date_trunc('month', now()) - interval '1 month')), '[]'),
      'partners', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.sort, t.id) from bikhon.partners t), '[]'),
      'notes', '[]'::jsonb, 'votes', '[]'::jsonb);
  end if;
  return r;
end $$;

-- ---------- сабт ----------
create or replace function public.bk_save(p_code text, p_table text, p_row jsonb) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; cols text[]; clist text; v_id bigint; old jsonb; res jsonb; diff_o jsonb; diff_n jsonb; pname text; bid bigint; lp jsonb; k text;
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
  -- кӣ чиро сабт мекунад
  if p_table in ('teachers','creditors','recurring') then
    if a.role <> 'owner' then raise exception 'Инро танҳо соҳибкорон ворид ва тағир медиҳанд'; end if;
  elsif p_table in ('subjects','students','enrollments','cash') then
    if a.role <> 'admin' then raise exception 'Соҳибкорон танҳо дида метавонанд, илова ё тағир дода наметавонанд'; end if;
  else raise exception 'Ҷадвали нодуруст'; end if;
  v_id := nullif(p_row->>'id', '')::bigint;
  if v_id is not null then
    execute format('select to_jsonb(t) from bikhon.%I t where id = $1', p_table) into old using v_id;
  end if;
  if a.role = 'owner' and p_table in ('creditors','recurring') then
    if old is null and not exists(select 1 from bikhon.branches b where b.id = nullif(p_row->>'branch_id','')::bigint) then
      raise exception 'Филиалро интихоб кунед'; end if;
    if old is not null then p_row := p_row - 'branch_id'; end if;
  end if;
  -- админ танҳо дар филиали худ кор мекунад
  if a.role = 'admin' then
    if p_table in ('enrollments','cash') then
      if old is not null and (old->>'branch_id')::bigint is distinct from bid then raise exception 'Ин сабт ба филиали дигар тааллуқ дорад'; end if;
      p_row := p_row || jsonb_build_object('branch_id', bid);
      if p_table = 'cash' and nullif(p_row->>'recurring_id','') is not null and not exists(
         select 1 from bikhon.recurring r where r.id = (p_row->>'recurring_id')::bigint and r.branch_id = bid) then
        raise exception 'Хароҷоти доимӣ ёфт нашуд'; end if;
    elsif p_table = 'students' then
      if old is null then p_row := p_row || jsonb_build_object('branch_id', bid); else p_row := p_row - 'branch_id'; end if;
      if old is not null and (old->>'branch_id')::bigint is distinct from bid then p_row := p_row - 'opening_debt'; end if;
    elsif p_table = 'subjects' then
      if p_row ? 'price' then
        p_row := (p_row - 'price') || jsonb_build_object('prices', coalesce(old->'prices', '{}'::jsonb) || jsonb_build_object(bid::text, p_row->'price'));
      end if;
      -- нархи курсҳо (Курси 1, 2, 3 …) барои филиали худ: калид «филиал:курс»
      if p_row ? 'level_prices' then
        lp := coalesce(p_row->'prices', old->'prices', '{}'::jsonb);
        for k in select jsonb_object_keys(p_row->'level_prices') loop
          lp := lp || jsonb_build_object(bid::text || ':' || k, p_row->'level_prices'->k);
        end loop;
        p_row := (p_row - 'level_prices') || jsonb_build_object('prices', lp);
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
    if a.role = 'admin' or p_table in ('creditors','recurring') then
      select jsonb_object_agg(o.key, o.value), jsonb_object_agg(o.key, res->o.key) into diff_o, diff_n
        from jsonb_each(old) o where o.key = any(cols) and o.value is distinct from res->o.key;
      if diff_o is not null then
        insert into bikhon.notes(page, action, title, old, new, actor, branch_id)
        values (bikhon._page(p_table), 'тағир', coalesce(old->>'name', old->>'kind', '') || ' (№' || v_id || ')', diff_o, diff_n,
                bikhon._who(a.role, a.branch_id, a.partner_id), coalesce(bid, (old->>'branch_id')::bigint));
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
              null, jsonb_build_object('free', true, 'fee', res->'fee'), bikhon._who(a.role, a.branch_id, a.partner_id), bid);
    end if;
  end if;
  return res - 'code_hash';
end $$;

-- ---------- нест кардан ----------
create or replace function public.bk_delete(p_code text, p_table text, p_id bigint) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; old jsonb; bid bigint;
begin
  select * into a from bikhon._auth(p_code); bid := a.branch_id;
  if p_table in ('teachers','creditors','recurring') then
    if a.role <> 'owner' then raise exception 'Инро танҳо соҳибкорон нест мекунанд'; end if;
  elsif p_table in ('subjects','students','enrollments','cash') then
    if a.role <> 'admin' then raise exception 'Соҳибкорон нест карда наметавонанд'; end if;
  else raise exception 'Ҷадвали нодуруст'; end if;
  if p_table = 'creditors' and exists(select 1 from bikhon.cash c where c.creditor_id = p_id) then
    raise exception 'Барои ин қарз пардохт дар касса ҳаст — нест кардан мумкин нест'; end if;
  if p_table = 'recurring' and exists(select 1 from bikhon.cash c where c.recurring_id = p_id) then
    raise exception 'Барои ин хароҷот пардохт дар касса ҳаст. Онро «қатъ» кунед (моҳи охир).'; end if;
  if a.role = 'admin' then
    if p_table in ('enrollments','cash') then
      execute format('select to_jsonb(t) from bikhon.%I t where id = $1', p_table) into old using p_id;
      if old is not null and (old->>'branch_id')::bigint is distinct from bid then raise exception 'Ин сабт ба филиали дигар тааллуқ дорад'; end if;
    elsif p_table = 'students' then
      if exists (select 1 from bikhon.enrollments e where e.student_id = p_id and e.branch_id is distinct from bid) then
        raise exception 'Ин хонанда дар филиали дигар ҳам мехонад. Курси худро «тамом» кунед.'; end if;
    elsif p_table = 'subjects' then
      if exists (select 1 from bikhon.enrollments e where e.subject_id = p_id) then raise exception 'Дар ин фан хонанда ҳаст'; end if;
    end if;
  end if;
  execute format('delete from bikhon.%I t where id = $1 returning to_jsonb(t)', p_table) into old using p_id;
  if old is not null and (a.role = 'admin' or p_table in ('creditors','recurring')) then
    insert into bikhon.notes(page, action, title, old, new, actor, branch_id)
    values (bikhon._page(p_table), 'нест кард', coalesce(old->>'name', old->>'kind', '') || ' (№' || p_id || ')', old, null,
            bikhon._who(a.role, a.branch_id, a.partner_id), coalesce(bid, (old->>'branch_id')::bigint));
  end if;
  return jsonb_build_object('ok', old is not null);
end $$;

-- ---------- танзимот: пули ибтидоии касса ва сана (соҳибкор), синфхонаҳо ----------
create or replace function public.bk_set(p_code text, p_key text, p_val jsonb) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; old jsonb; kk text; base text; tb bigint;
begin
  select * into a from bikhon._auth(p_code);
  base := split_part(p_key, ':', 1);
  if base not in ('opening_cash','opening_date','rooms') then raise exception 'Калиди нодуруст'; end if;
  if a.role = 'admin' then
    if base <> 'rooms' then raise exception 'Маълумоти ибтидоиро (ба ҷуз қарзи хонандагон) танҳо соҳибкорон ворид мекунанд'; end if;
    tb := a.branch_id;
  else
    tb := nullif(split_part(p_key, ':', 2), '')::bigint;
    if tb is null or not exists(select 1 from bikhon.branches b where b.id = tb) then raise exception 'Филиалро интихоб кунед'; end if;
  end if;
  kk := base || ':' || tb;
  select s.v into old from bikhon.settings s where s.k = kk;
  insert into bikhon.settings(k, v) values (kk, p_val) on conflict (k) do update set v = excluded.v;
  if old is not null and old is distinct from p_val and old::text not in ('0','null','""') then
    insert into bikhon.notes(page, action, title, old, new, actor, branch_id)
    values (case when base = 'rooms' then 'Ҷадвали дарсӣ' else 'Маълумоти ибтидоӣ' end, 'тағир', base,
            jsonb_build_object(base, old), jsonb_build_object(base, p_val), bikhon._who(a.role, a.branch_id, a.partner_id), tb);
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- ---------- вазифаҳо, мушкилиҳо ва паёмҳо ----------
create or replace function public.bk_task_add(p_code text, p_kind text, p_text text, p_branch bigint) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; res jsonb; tb bigint;
begin
  select * into a from bikhon._auth(p_code);
  if p_text is null or length(trim(p_text)) = 0 then raise exception 'Матнро нависед'; end if;
  if length(p_text) > 2000 then raise exception 'Матн хеле дароз аст'; end if;
  if a.role = 'admin' then
    if p_kind not in ('problem','msg') then raise exception 'Вазифаро танҳо соҳибкорон медиҳанд'; end if;
    tb := a.branch_id;
  else
    if p_kind not in ('task','msg') then raise exception 'Нодуруст'; end if;
    tb := p_branch;
    if tb is not null and not exists(select 1 from bikhon.branches b where b.id = tb) then raise exception 'Филиал ёфт нашуд'; end if;
  end if;
  insert into bikhon.tasks(kind, text, branch_id, author_role, author_partner, author_name)
    values (p_kind, trim(p_text), tb, a.role, a.partner_id, bikhon._who(a.role, a.branch_id, a.partner_id)) returning to_jsonb(tasks) into res;
  return res;
end $$;

create or replace function public.bk_task_done(p_code text, p_id bigint) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; t record;
begin
  select * into a from bikhon._auth(p_code);
  select * into t from bikhon.tasks where id = p_id;
  if not found then raise exception 'Ёфт нашуд'; end if;
  if t.done_at is not null then raise exception 'Аллакай қайд шудааст'; end if;
  if a.role = 'admin' then
    if t.branch_id is not null and t.branch_id <> a.branch_id then raise exception 'Ин ба филиали дигар тааллуқ дорад'; end if;
    if t.author_role = 'admin' then raise exception 'Мушкилӣ ва паёми админро соҳибкорон қайд мекунанд'; end if;
  else
    if t.author_role = 'owner' then raise exception 'Вазифа ва паёми соҳибкоронро админ қайд мекунад'; end if;
  end if;
  update bikhon.tasks set done_at = now(), done_by = bikhon._who(a.role, a.branch_id, a.partner_id), done_partner = a.partner_id where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.bk_task_del(p_code text, p_id bigint) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; t record;
begin
  select * into a from bikhon._auth(p_code);
  select * into t from bikhon.tasks where id = p_id;
  if not found then raise exception 'Ёфт нашуд'; end if;
  if t.done_at is not null then raise exception 'Иҷрошударо нест кардан мумкин нест'; end if;
  if t.author_role <> a.role or (a.role = 'owner' and t.author_partner is distinct from a.partner_id)
     or (a.role = 'admin' and t.branch_id is distinct from a.branch_id) then
    raise exception 'Танҳо нависанда нест карда метавонад'; end if;
  delete from bikhon.tasks where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

revoke all on all functions in schema bikhon from public;
revoke all on function public.bk_task_add(text,text,text,bigint), public.bk_task_done(text,bigint), public.bk_task_del(text,bigint) from public;
grant execute on function public.bk_task_add(text,text,text,bigint), public.bk_task_done(text,bigint), public.bk_task_del(text,bigint) to anonymous;
select 'ok' as result;
