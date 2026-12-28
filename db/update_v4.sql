alter table bikhon.recurring add column if not exists kind text not null default 'fixed';
alter table bikhon.recurring add column if not exists workdays int not null default 26;
alter table bikhon.recurring add column if not exists absent jsonb not null default '[]'::jsonb;
alter table bikhon.partners add column if not exists ads_approver boolean not null default false;
update bikhon.partners set ads_approver = (name like 'Саййидҳамзахонзода%');
create table if not exists bikhon.ads(
id bigserial primary key,
teacher_id bigint not null references bikhon.teachers(id) on delete cascade,
dt date not null, link text, note text,
status text not null default 'new' check (status in ('new','ok','no')),
author text, author_role text not null, author_partner bigint, author_branch bigint,
created_at timestamptz not null default now(), marked_at timestamptz, marked_by text);
create table if not exists bikhon.awards(
id bigserial primary key,
teacher_id bigint not null references bikhon.teachers(id) on delete cascade,
period text not null, prize numeric not null check (prize >= 0),
branch_id bigint references bikhon.branches(id), info jsonb,
created_at timestamptz not null default now(), created_by text, unique (teacher_id, period));
revoke all on bikhon.ads, bikhon.awards from public;
revoke all on all sequences in schema bikhon from public;
create or replace function public.bk_extra(p_code text) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; own boolean;
begin
select * into a from bikhon._auth(p_code); own := a.role = 'owner';
return jsonb_build_object(
'bonus', (select s.v from bikhon.settings s where s.k = 'bonus'),
'ads', coalesce((select jsonb_agg(to_jsonb(t) order by t.dt desc, t.id desc) from bikhon.ads t where own or t.author_branch = a.branch_id), '[]'),
'awards', coalesce((select jsonb_agg(case when own then to_jsonb(t) else to_jsonb(t) - 'prize' - 'info' end order by t.id) from bikhon.awards t), '[]'));
end $$;
create or replace function public.bk_bonus_set(p_code text, p_val jsonb) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; old jsonb;
begin
select * into a from bikhon._auth(p_code);
if a.role <> 'owner' then raise exception 'Шартҳои бонусро танҳо соҳибкорон иваз мекунанд'; end if;
if (p_val->>'start') !~ '^\d{4}-(0[1-9]|1[0-2])$' then raise exception 'Моҳи оғоз нодуруст'; end if;
if (p_val->>'len')::int not between 1 and 12 or (p_val->>'prize')::numeric < 0 or (p_val->>'minNew')::int < 0 or (p_val->>'minAds')::int < 0 or (p_val->>'keep')::int < 0 or (p_val->>'mode') not in ('leave','size') then raise exception 'Шартҳо нодуруст'; end if;
select s.v into old from bikhon.settings s where s.k = 'bonus';
insert into bikhon.settings(k, v) values ('bonus', p_val) on conflict (k) do update set v = excluded.v;
if old is distinct from p_val then
insert into bikhon.notes(page, action, title, old, new, actor) values ('Фаъолияти омӯзгорон', 'тағир', 'Шартҳои бонус', old, p_val, bikhon._who(a.role, a.branch_id, a.partner_id));
end if;
return jsonb_build_object('ok', true);
end $$;
create or replace function public.bk_ad_add(p_code text, p_teacher bigint, p_date date, p_link text, p_note text) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; ap boolean; res jsonb;
begin
select * into a from bikhon._auth(p_code);
if not exists(select 1 from bikhon.teachers t where t.id = p_teacher) then raise exception 'Омӯзгорро интихоб кунед'; end if;
if p_date is null then raise exception 'Санаро нависед'; end if;
if length(coalesce(p_link,'')) > 500 or length(coalesce(p_note,'')) > 500 then raise exception 'Матн хеле дароз аст'; end if;
if coalesce(trim(p_link),'') = '' and coalesce(trim(p_note),'') = '' then raise exception 'Суроға (линк) ё номи рекламаро нависед'; end if;
if coalesce(trim(p_link),'') <> '' and exists(select 1 from bikhon.ads x where x.link = trim(p_link) and x.status <> 'no') then raise exception 'Ин реклама аллакай илова шудааст'; end if;
ap := a.role = 'owner' and coalesce((select p.ads_approver from bikhon.partners p where p.id = a.partner_id), false);
insert into bikhon.ads(teacher_id, dt, link, note, status, author, author_role, author_partner, author_branch, marked_at, marked_by)
values (p_teacher, p_date, nullif(trim(p_link),''), nullif(trim(p_note),''), case when ap then 'ok' else 'new' end,
bikhon._who(a.role, a.branch_id, a.partner_id), a.role, a.partner_id, a.branch_id,
case when ap then now() end, case when ap then bikhon._who(a.role, a.branch_id, a.partner_id) end) returning to_jsonb(ads) into res;
return res;
end $$;
create or replace function public.bk_ad_mark(p_code text, p_id bigint, p_status text) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record;
begin
select * into a from bikhon._auth(p_code);
if a.role <> 'owner' or not coalesce((select p.ads_approver from bikhon.partners p where p.id = a.partner_id), false) then
raise exception 'Рекламаро танҳо % тасдиқ мекунад', (select p.name from bikhon.partners p where p.ads_approver limit 1); end if;
if p_status not in ('new','ok','no') then raise exception 'Нодуруст'; end if;
update bikhon.ads set status = p_status, marked_at = now(), marked_by = bikhon._who(a.role, a.branch_id, a.partner_id) where id = p_id;
if not found then raise exception 'Ёфт нашуд'; end if;
return jsonb_build_object('ok', true);
end $$;
create or replace function public.bk_ad_del(p_code text, p_id bigint) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; t record;
begin
select * into a from bikhon._auth(p_code);
select * into t from bikhon.ads where id = p_id;
if not found then raise exception 'Ёфт нашуд'; end if;
if not (a.role = 'owner' and coalesce((select p.ads_approver from bikhon.partners p where p.id = a.partner_id), false)) then
if t.status = 'ok' then raise exception 'Рекламаи тасдиқшударо нест кардан мумкин нест'; end if;
if t.author_role <> a.role or t.author_partner is distinct from a.partner_id or t.author_branch is distinct from a.branch_id then raise exception 'Танҳо нависанда нест карда метавонад'; end if;
end if;
delete from bikhon.ads where id = p_id;
return jsonb_build_object('ok', true);
end $$;
create or replace function public.bk_award(p_code text, p_teacher bigint, p_period text, p_prize numeric, p_branch bigint, p_info jsonb) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; res jsonb; w text;
begin
select * into a from bikhon._auth(p_code);
if a.role <> 'owner' then raise exception 'Бонусро танҳо соҳибкорон медиҳанд'; end if;
if p_period !~ '^\d{4}-(0[1-9]|1[0-2])$' then raise exception 'Давра нодуруст'; end if;
if exists(select 1 from bikhon.awards x where x.teacher_id = p_teacher and x.period = p_period) then raise exception 'Барои ин давра бонус аллакай дода шудааст'; end if;
w := bikhon._who(a.role, a.branch_id, a.partner_id);
insert into bikhon.awards(teacher_id, period, prize, branch_id, info, created_by) values (p_teacher, p_period, p_prize, p_branch, p_info, w) returning to_jsonb(awards) into res;
insert into bikhon.notes(page, action, title, old, new, actor) values ('Фаъолияти омӯзгорон', 'бонус дод', (select t.name from bikhon.teachers t where t.id = p_teacher), null, jsonb_build_object('prize', p_prize, 'period', p_period), w);
return res;
end $$;
create or replace function public.bk_award_del(p_code text, p_id bigint) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; t record;
begin
select * into a from bikhon._auth(p_code);
if a.role <> 'owner' then raise exception 'Танҳо соҳибкорон'; end if;
delete from bikhon.awards where id = p_id returning * into t;
if not found then raise exception 'Ёфт нашуд'; end if;
insert into bikhon.notes(page, action, title, old, new, actor) values ('Фаъолияти омӯзгорон', 'бонусро бекор кард', (select x.name from bikhon.teachers x where x.id = t.teacher_id), jsonb_build_object('prize', t.prize, 'period', t.period), null, bikhon._who(a.role, a.branch_id, a.partner_id));
return jsonb_build_object('ok', true);
end $$;
revoke all on function public.bk_extra(text), public.bk_bonus_set(text,jsonb), public.bk_ad_add(text,bigint,date,text,text), public.bk_ad_mark(text,bigint,text), public.bk_ad_del(text,bigint), public.bk_award(text,bigint,text,numeric,bigint,jsonb), public.bk_award_del(text,bigint) from public;
grant execute on function public.bk_extra(text), public.bk_bonus_set(text,jsonb), public.bk_ad_add(text,bigint,date,text,text), public.bk_ad_mark(text,bigint,text), public.bk_ad_del(text,bigint), public.bk_award(text,bigint,text,numeric,bigint,jsonb), public.bk_award_del(text,bigint) to anonymous;
notify pgrst, 'reload schema';
select 'ok' as result;
