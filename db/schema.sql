-- БИХОН: сохтори база (Neon Postgres). Кодҳои даромад дар ин ҷо нестанд.

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create schema if not exists bikhon;
revoke all on schema bikhon from public;

create table if not exists bikhon.subjects(
  id bigserial primary key, name text not null, price numeric not null default 0,
  active boolean not null default true, sort int not null default 0);

create table if not exists bikhon.teachers(
  id bigserial primary key, name text not null, phone text, subjects text,
  percent numeric not null default 0,          -- фоиз аз пули хонандагон
  fixed numeric not null default 0,            -- маоши собит дар як моҳ (агар бошад)
  opening_balance numeric not null default 0,  -- ибтидо: + марказ ба омӯзгор қарздор, − омӯзгор ба марказ
  start_date date not null default current_date,
  active boolean not null default true, note text, created_at timestamptz not null default now());

create table if not exists bikhon.students(
  id bigserial primary key, name text not null, phone text, parent_name text, parent_phone text,
  address text, birth_date date, school text,
  opening_debt numeric not null default 0,     -- қарзи ибтидоӣ (то оғози кор бо барнома)
  active boolean not null default true, note text, created_at timestamptz not null default now());

create table if not exists bikhon.enrollments(
  id bigserial primary key,
  student_id bigint not null references bikhon.students(id) on delete cascade,
  subject_id bigint references bikhon.subjects(id) on delete set null,
  teacher_id bigint references bikhon.teachers(id) on delete set null,
  days text not null default '',               -- "1,3,5" (1=Душанбе … 7=Якшанбе)
  time_from text, time_to text,
  fee numeric not null default 0,              -- пули як моҳ
  start_date date not null default current_date,
  end_date date,                               -- агар хонанда курсро тарк кунад
  note text, created_at timestamptz not null default now());

create table if not exists bikhon.partners(
  id bigserial primary key, name text not null, share numeric not null default 33.3333,
  opening_invest numeric not null default 0, opening_withdrawn numeric not null default 0,
  code_hash text, sort int not null default 0);

create table if not exists bikhon.creditors(
  id bigserial primary key, name text not null,
  kind text not null default 'payable',        -- payable: марказ қарздор; receivable: ба марказ қарздоранд
  amount numeric not null default 0, note text, created_at timestamptz not null default now());

create table if not exists bikhon.cash(
  id bigserial primary key,
  dt timestamptz not null default now(),
  kind text not null,  -- student | income | expense | teacher | partner_out | partner_in | creditor
  amount numeric not null check (amount >= 0),
  student_id bigint references bikhon.students(id) on delete set null,
  enrollment_id bigint references bikhon.enrollments(id) on delete set null,
  teacher_id bigint references bikhon.teachers(id) on delete set null,
  partner_id bigint references bikhon.partners(id) on delete set null,
  creditor_id bigint references bikhon.creditors(id) on delete set null,
  sub text,            -- teacher: advance | salary ;  creditor: pay | take
  category text, note text, by_role text, created_at timestamptz not null default now());
create index if not exists cash_dt on bikhon.cash(dt);

create table if not exists bikhon.settings(k text primary key, v jsonb);
create table if not exists bikhon.notes(
  id bigserial primary key, at timestamptz not null default now(),
  page text, action text, title text, old jsonb, new jsonb);
create table if not exists bikhon.clear_votes(partner_id bigint primary key references bikhon.partners(id) on delete cascade, at timestamptz not null default now());
create table if not exists bikhon.fails(at timestamptz not null default now());

create or replace function bikhon._auth(p_code text, out role text, out partner_id bigint)
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare h text; n int;
begin
  select count(*) into n from bikhon.fails where at > now() - interval '10 minutes';
  if n >= 40 then raise exception 'Кӯшишҳои зиёд. Баъд аз 10 дақиқа боз кӯшиш кунед'; end if;
  if p_code is null or length(p_code) < 4 then insert into bikhon.fails default values; raise exception 'Код нодуруст'; end if;
  select v->>'hash' into h from bikhon.settings where k = 'admin_code';
  if h is not null and h = crypt(p_code, h) then role := 'admin'; return; end if;
  select p.id into partner_id from bikhon.partners p where p.code_hash is not null and p.code_hash = crypt(p_code, p.code_hash) limit 1;
  if partner_id is not null then role := 'owner'; return; end if;
  insert into bikhon.fails default values;
  delete from bikhon.fails where at < now() - interval '1 day';
  raise exception 'Код нодуруст';
end $$;

create or replace function bikhon._page(t text) returns text language sql immutable as $$
  select case t when 'subjects' then 'Фанҳо' when 'teachers' then 'Омӯзгорон' when 'students' then 'Хонандагон'
    when 'enrollments' then 'Курсҳои хонанда' when 'cash' then 'Касса' when 'creditors' then 'Маълумоти ибтидоӣ (қарзҳо)'
    when 'partners' then 'Маълумоти ибтидоӣ (шарикон)' when 'settings' then 'Маълумоти ибтидоӣ' else t end $$;

create or replace function public.bk_login(p_code text) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record;
begin
  select * into a from bikhon._auth(p_code);
  return jsonb_build_object('role', a.role, 'partner_id', a.partner_id,
    'name', case when a.role = 'admin' then 'Админ' else (select name from bikhon.partners where id = a.partner_id) end);
end $$;

create or replace function public.bk_load(p_code text) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; r jsonb;
begin
  select * into a from bikhon._auth(p_code);
  r := jsonb_build_object(
    'role', a.role, 'partner_id', a.partner_id, 'now', now(),
    'subjects', coalesce((select jsonb_agg(to_jsonb(t) order by t.sort, t.id) from bikhon.subjects t), '[]'),
    'teachers', coalesce((select jsonb_agg(to_jsonb(t) order by t.name) from bikhon.teachers t), '[]'),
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
                        where t.kind in ('student','teacher') or t.dt >= date_trunc('month', now()) - interval '1 month'), '[]'),
      'partners', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'name', t.name) order by t.sort, t.id) from bikhon.partners t), '[]'),
      'notes', '[]'::jsonb, 'votes', '[]'::jsonb);
  end if;
  return r;
end $$;

create or replace function public.bk_save(p_code text, p_table text, p_row jsonb) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; cols text[]; clist text; v_id bigint; old jsonb; res jsonb; diff_o jsonb; diff_n jsonb;
begin
  select * into a from bikhon._auth(p_code);
  if a.role <> 'admin' then raise exception 'Соҳибкорон танҳо дида метавонанд, илова ё тағир дода наметавонанд'; end if;
  if p_table not in ('subjects','teachers','students','enrollments','cash','creditors','partners') then raise exception 'Ҷадвали нодуруст'; end if;
  if p_table = 'partners' then
    cols := array(select k from jsonb_object_keys(p_row) k where k in ('opening_invest','opening_withdrawn'));
  else
    cols := array(select c.column_name::text from information_schema.columns c
      where c.table_schema = 'bikhon' and c.table_name = p_table
        and c.column_name not in ('id','created_at','by_role','code_hash') and p_row ? c.column_name);
  end if;
  if array_length(cols, 1) is null then raise exception 'Маълумот нест'; end if;
  clist := (select string_agg(quote_ident(x), ',') from unnest(cols) x);
  v_id := nullif(p_row->>'id', '')::bigint;

  if v_id is not null then
    execute format('select to_jsonb(t) from bikhon.%I t where id = $1', p_table) into old using v_id;
  end if;

  if old is not null then
    execute format('update bikhon.%I t set (%s) = (select %s from jsonb_populate_record(null::bikhon.%I, $1)) where id = $2 returning to_jsonb(t)',
                   p_table, clist, clist, p_table) into res using p_row, v_id;
    select jsonb_object_agg(o.key, o.value), jsonb_object_agg(o.key, res->o.key) into diff_o, diff_n
      from jsonb_each(old) o where o.key = any(cols) and o.value is distinct from res->o.key;
    if diff_o is not null then
      insert into bikhon.notes(page, action, title, old, new)
      values (bikhon._page(p_table), 'тағир', coalesce(old->>'name', old->>'kind', '') || ' (№' || v_id || ')', diff_o, diff_n);
    end if;
  else
    if p_table = 'partners' then raise exception 'Шарики нав илова карда намешавад'; end if;
    execute format('insert into bikhon.%I as t (%s) select %s from jsonb_populate_record(null::bikhon.%I, $1) returning to_jsonb(t)',
                   p_table, clist, clist, p_table) into res using p_row;
    if p_table = 'cash' then update bikhon.cash set by_role = 'admin' where id = (res->>'id')::bigint; end if;
  end if;
  return res - 'code_hash';
end $$;

create or replace function public.bk_delete(p_code text, p_table text, p_id bigint) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; old jsonb;
begin
  select * into a from bikhon._auth(p_code);
  if a.role <> 'admin' then raise exception 'Соҳибкорон нест карда наметавонанд'; end if;
  if p_table not in ('subjects','teachers','students','enrollments','cash','creditors') then raise exception 'Ҷадвали нодуруст'; end if;
  execute format('delete from bikhon.%I t where id = $1 returning to_jsonb(t)', p_table) into old using p_id;
  if old is not null then
    insert into bikhon.notes(page, action, title, old, new)
    values (bikhon._page(p_table), 'нест кард', coalesce(old->>'name', old->>'kind', '') || ' (№' || p_id || ')', old, null);
  end if;
  return jsonb_build_object('ok', old is not null);
end $$;

create or replace function public.bk_set(p_code text, p_key text, p_val jsonb) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; old jsonb;
begin
  select * into a from bikhon._auth(p_code);
  if a.role <> 'admin' then raise exception 'Соҳибкорон тағир дода наметавонанд'; end if;
  if p_key not in ('opening_cash','opening_date') then raise exception 'Калиди нодуруст'; end if;
  select v into old from bikhon.settings where k = p_key;
  insert into bikhon.settings(k, v) values (p_key, p_val) on conflict (k) do update set v = excluded.v;
  if old is not null and old is distinct from p_val then
    insert into bikhon.notes(page, action, title, old, new)
    values ('Маълумоти ибтидоӣ', 'тағир', p_key, jsonb_build_object(p_key, old), jsonb_build_object(p_key, p_val));
  end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.bk_code(p_code text, p_target text, p_new text) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record;
begin
  select * into a from bikhon._auth(p_code);
  if a.role <> 'owner' then raise exception 'Кодҳоро танҳо соҳибкорон иваз мекунанд'; end if;
  if p_new is null or length(p_new) < 6 then raise exception 'Код бояд на камтар аз 6 аломат бошад'; end if;
  if exists(select 1 from bikhon.partners where code_hash = crypt(p_new, code_hash))
     or exists(select 1 from bikhon.settings where k = 'admin_code' and v->>'hash' = crypt(p_new, v->>'hash')) then
    raise exception 'Ин код аллакай истифода мешавад'; end if;
  if p_target = 'admin' then
    insert into bikhon.settings(k, v) values ('admin_code', jsonb_build_object('hash', crypt(p_new, gen_salt('bf'))))
      on conflict (k) do update set v = excluded.v;
  elsif p_target = 'me' then
    update bikhon.partners set code_hash = crypt(p_new, gen_salt('bf')) where id = a.partner_id;
  else raise exception 'Нодуруст'; end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.bk_vote_clear(p_code text, p_yes boolean default true) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; nv int; np int;
begin
  select * into a from bikhon._auth(p_code);
  if a.role <> 'owner' then raise exception 'Танҳо соҳибкорон'; end if;
  if p_yes then
    insert into bikhon.clear_votes(partner_id) values (a.partner_id) on conflict do nothing;
  else
    delete from bikhon.clear_votes where partner_id = a.partner_id;
  end if;
  select count(*) into nv from bikhon.clear_votes;
  select count(*) into np from bikhon.partners;
  if nv >= np then
    delete from bikhon.notes;
    delete from bikhon.clear_votes;
    return jsonb_build_object('cleared', true, 'votes', 0, 'need', np);
  end if;
  return jsonb_build_object('cleared', false, 'votes', nv, 'need', np);
end $$;

revoke all on all tables in schema bikhon from public;
revoke all on all functions in schema bikhon from public;
revoke all on function public.bk_login(text), public.bk_load(text), public.bk_save(text,text,jsonb),
  public.bk_delete(text,text,bigint), public.bk_set(text,text,jsonb), public.bk_code(text,text,text),
  public.bk_vote_clear(text,boolean) from public;
do $g$ begin if not exists (select 1 from pg_roles where rolname='anonymous') then create role anonymous nologin; end if; end $g$;
grant execute on function public.bk_login(text), public.bk_load(text), public.bk_save(text,text,jsonb),
  public.bk_delete(text,text,bigint), public.bk_set(text,text,jsonb), public.bk_code(text,text,text),
  public.bk_vote_clear(text,boolean) to anonymous;


