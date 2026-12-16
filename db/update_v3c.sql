create or replace function public.bk_task_vote(p_code text, p_yes boolean default true) returns jsonb
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record; v jsonb; nv int; np int; nd int;
begin
select * into a from bikhon._auth(p_code);
if a.role <> 'owner' then raise exception 'Паёмҳоро танҳо бо розигии ҳамаи соҳибкорон нест кардан мумкин'; end if;
select s.v into v from bikhon.settings s where s.k = 'task_votes';
v := coalesce(v, '[]'::jsonb);
if p_yes then
if not v @> to_jsonb(a.partner_id) then v := v || to_jsonb(a.partner_id); end if;
else
v := coalesce((select jsonb_agg(x) from jsonb_array_elements(v) x where x <> to_jsonb(a.partner_id)), '[]'::jsonb);
end if;
select count(*) into np from bikhon.partners;
nv := (select count(*) from jsonb_array_elements(v) x where (x #>> '{}')::bigint in (select id from bikhon.partners));
if nv >= np then
delete from bikhon.tasks;
get diagnostics nd = row_count;
delete from bikhon.settings where k = 'task_votes';
return jsonb_build_object('cleared', true, 'deleted', nd, 'votes', 0, 'need', np);
end if;
insert into bikhon.settings(k, v) values ('task_votes', v) on conflict (k) do update set v = excluded.v;
return jsonb_build_object('cleared', false, 'votes', nv, 'need', np);
end $$;
revoke all on function public.bk_task_vote(text,boolean) from public;
grant execute on function public.bk_task_vote(text,boolean) to anonymous;
select 'ok' as result;
