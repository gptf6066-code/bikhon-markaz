-- ФИЛИАЛҲО: Марказӣ ва Ругунд
create table if not exists bikhon.branches(
  id bigserial primary key, name text not null, sort int not null default 0,
  active boolean not null default true, code_hash text, created_at timestamptz not null default now());
revoke all on bikhon.branches from public;
insert into bikhon.branches(name, sort, code_hash)
  select 'Марказӣ', 1, (select v->>'hash' from bikhon.settings where k = 'admin_code')
  where not exists (select 1 from bikhon.branches);
insert into bikhon.branches(name, sort, code_hash)
  select 'Ругунд', 2, extensions.crypt('******', extensions.gen_salt('bf'))
  where (select count(*) from bikhon.branches) = 1;

alter table bikhon.students    add column if not exists branch_id bigint references bikhon.branches(id);
alter table bikhon.enrollments add column if not exists branch_id bigint references bikhon.branches(id);
alter table bikhon.cash        add column if not exists branch_id bigint references bikhon.branches(id);
alter table bikhon.creditors   add column if not exists branch_id bigint references bikhon.branches(id);
alter table bikhon.notes       add column if not exists branch_id bigint;
alter table bikhon.subjects    add column if not exists prices jsonb not null default '{}'::jsonb;
alter table bikhon.teachers    add column if not exists fixed_by jsonb not null default '{}'::jsonb;

update bikhon.students    set branch_id = (select min(id) from bikhon.branches) where branch_id is null;
update bikhon.enrollments set branch_id = (select min(id) from bikhon.branches) where branch_id is null;
update bikhon.cash        set branch_id = (select min(id) from bikhon.branches) where branch_id is null;
update bikhon.creditors   set branch_id = (select min(id) from bikhon.branches) where branch_id is null;
update bikhon.teachers set fixed_by = jsonb_build_object((select min(id) from bikhon.branches)::text, fixed)
  where fixed <> 0 and fixed_by = '{}'::jsonb;
insert into bikhon.settings(k, v) select 'opening_cash:' || (select min(id) from bikhon.branches), v from bikhon.settings where k = 'opening_cash'
  on conflict (k) do nothing;
insert into bikhon.settings(k, v) select 'opening_date:' || (select min(id) from bikhon.branches), v from bikhon.settings where k = 'opening_date'
  on conflict (k) do nothing;
delete from bikhon.settings where k in ('admin_code', 'opening_cash', 'opening_date');

-- ---------- даромад ----------
drop function if exists bikhon._auth(text);
create function bikhon._auth(p_code text, out role text, out partner_id bigint, out branch_id bigint)
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare n int;
begin
  select count(*) into n from bikhon.fails f where f.at > now() - interval '10 minutes';
  if n >= 40 then raise exception 'Кӯшишҳои зиёд. Баъд аз 10 дақиқа боз кӯшиш кунед'; end if;
  if p_code is null or length(p_code) < 4 then insert into bikhon.fails default values; raise exception 'Код нодуруст'; end if;
  select b.id into branch_id from bikhon.branches b where b.active and b.code_hash is not null and b.code_hash = crypt(p_code, b.code_hash) limit 1;
  if branch_id is not null then role := 'admin'; return; end if;
  select p.id into partner_id from bikhon.partners p where p.code_hash is not null and p.code_hash = crypt(p_code, p.code_hash) limit 1;
  if partner_id is not null then role := 'owner'; return; end if;
  insert into bikhon.fails default values;
  delete from bikhon.fails f where f.at < now() - interval '1 day';
  raise exception 'Код нодуруст';
end $$;

create or replace function public.bk_login(p_code text) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record;
begin
  select * into a from bikhon._auth(p_code);
  return jsonb_build_object('role', a.role, 'partner_id', a.partner_id, 'branch_id', a.branch_id,
    'name', case when a.role = 'admin' then 'Админ — ' || (select b.name from bikhon.branches b where b.id = a.branch_id)
                 else (select p.name from bikhon.partners p where p.id = a.partner_id) end);
end $$;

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
                        where t.branch_id = bid and (t.kind = 'student' or t.dt >= date_trunc('month', now()) - interval '1 month')), '[]'),
      'partners', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.sort, t.id) from bikhon.partners t), '[]'),
      'notes', '[]'::jsonb, 'votes', '[]'::jsonb);
  end if;
  return r;
end $$;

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
  end if;
  return res - 'code_hash';
end $$;

create or replace function public.bk_delete(p_code text, p_table text, p_id bigint) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; old jsonb; bid bigint;
begin
  select * into a from bikhon._auth(p_code); bid := a.branch_id;
  if p_table = 'teachers' then
    if a.role <> 'owner' then raise exception 'Омӯзгоронро танҳо соҳибкорон нест мекунанд'; end if;
  elsif a.role <> 'admin' then raise exception 'Соҳибкорон нест карда наметавонанд'; end if;
  if p_table not in ('subjects','teachers','students','enrollments','cash','creditors') then raise exception 'Ҷадвали нодуруст'; end if;
  if a.role = 'admin' then
    if p_table in ('enrollments','cash','creditors') then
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
  if old is not null and a.role = 'admin' then
    insert into bikhon.notes(page, action, title, old, new, actor, branch_id)
    values (bikhon._page(p_table), 'нест кард', coalesce(old->>'name', old->>'kind', '') || ' (№' || p_id || ')', old, null,
            'Админ — ' || (select b.name from bikhon.branches b where b.id = bid), bid);
  end if;
  return jsonb_build_object('ok', old is not null);
end $$;

create or replace function public.bk_set(p_code text, p_key text, p_val jsonb) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; old jsonb; kk text;
begin
  select * into a from bikhon._auth(p_code);
  if a.role <> 'admin' then raise exception 'Соҳибкорон тағир дода наметавонанд'; end if;
  if p_key not in ('opening_cash','opening_date') then raise exception 'Калиди нодуруст'; end if;
  kk := p_key || ':' || a.branch_id;
  select s.v into old from bikhon.settings s where s.k = kk;
  insert into bikhon.settings(k, v) values (kk, p_val) on conflict (k) do update set v = excluded.v;
  if old is not null and old is distinct from p_val then
    insert into bikhon.notes(page, action, title, old, new, actor, branch_id)
    values ('Маълумоти ибтидоӣ', 'тағир', p_key, jsonb_build_object(p_key, old), jsonb_build_object(p_key, p_val),
            'Админ — ' || (select b.name from bikhon.branches b where b.id = a.branch_id), a.branch_id);
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.bk_code(p_code text, p_target text, p_new text) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; tb bigint;
begin
  select * into a from bikhon._auth(p_code);
  if a.role <> 'owner' then raise exception 'Кодҳоро танҳо соҳибкорон иваз мекунанд'; end if;
  if p_new is null or length(p_new) < 6 then raise exception 'Код бояд на камтар аз 6 аломат бошад'; end if;
  if exists(select 1 from bikhon.partners p where p.code_hash = crypt(p_new, p.code_hash))
     or exists(select 1 from bikhon.branches b where b.code_hash is not null and b.code_hash = crypt(p_new, b.code_hash)) then
    raise exception 'Ин код аллакай истифода мешавад'; end if;
  if p_target = 'me' then
    update bikhon.partners set code_hash = crypt(p_new, gen_salt('bf')) where id = a.partner_id;
  elsif p_target like 'admin:%' or p_target = 'admin' then
    tb := coalesce(nullif(split_part(p_target, ':', 2), '')::bigint, (select min(id) from bikhon.branches));
    update bikhon.branches set code_hash = crypt(p_new, gen_salt('bf')) where id = tb;
    if not found then raise exception 'Филиал ёфт нашуд'; end if;
  else raise exception 'Нодуруст'; end if;
  return jsonb_build_object('ok', true);
end $$;

-- филиали нав ё тағири ном/ҳолат (танҳо соҳибкорон)
create or replace function public.bk_branch(p_code text, p_id bigint, p_name text, p_admin_code text, p_active boolean default true) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; res jsonb;
begin
  select * into a from bikhon._auth(p_code);
  if a.role <> 'owner' then raise exception 'Филиалҳоро танҳо соҳибкорон идора мекунанд'; end if;
  if p_name is null or length(trim(p_name)) = 0 then raise exception 'Номи филиалро нависед'; end if;
  if p_id is null then
    if p_admin_code is null or length(p_admin_code) < 6 then raise exception 'Коди админи филиал бояд камаш 6 аломат бошад'; end if;
    if exists(select 1 from bikhon.partners p where p.code_hash = crypt(p_admin_code, p.code_hash))
       or exists(select 1 from bikhon.branches b where b.code_hash is not null and b.code_hash = crypt(p_admin_code, b.code_hash)) then
      raise exception 'Ин код аллакай истифода мешавад'; end if;
    insert into bikhon.branches(name, sort, code_hash, active)
      values (trim(p_name), (select coalesce(max(sort), 0) + 1 from bikhon.branches), crypt(p_admin_code, gen_salt('bf')), true)
      returning jsonb_build_object('id', id, 'name', name) into res;
  else
    update bikhon.branches set name = trim(p_name), active = coalesce(p_active, active) where id = p_id
      returning jsonb_build_object('id', id, 'name', name) into res;
  end if;
  return res;
end $$;

revoke all on all functions in schema bikhon from public;
revoke all on function public.bk_branch(text,bigint,text,text,boolean) from public;
grant execute on function public.bk_branch(text,bigint,text,text,boolean) to anonymous;
select (select count(*) from bikhon.branches) as branches, (select count(*) from bikhon.cash where branch_id is null) as cash_without_branch;
