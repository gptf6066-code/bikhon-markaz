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
if p_kind not in ('task','msg','problem') then raise exception 'Нодуруст'; end if;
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
if a.role = 'admin' and t.branch_id is not null and t.branch_id <> a.branch_id then raise exception 'Ин ба филиали дигар тааллуқ дорад'; end if;
if t.kind = 'problem' then
if a.role = 'admin' and t.author_role = 'admin' then raise exception 'Мушкилии админро соҳибкорон ҳал мекунанд'; end if;
elsif a.role = 'admin' then
if t.author_role = 'admin' then raise exception 'Паёми админро соҳибкорон қайд мекунанд'; end if;
else
if t.author_role = 'owner' then raise exception 'Вазифа ва паёми соҳибкоронро админ қайд мекунад'; end if;
end if;
update bikhon.tasks set done_at = now(), done_by = bikhon._who(a.role, a.branch_id, a.partner_id), done_partner = a.partner_id where id = p_id;
return jsonb_build_object('ok', true);
end $$;
select 'ok' as result;
