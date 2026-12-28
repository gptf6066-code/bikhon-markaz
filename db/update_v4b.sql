create or replace function public.bk_ver(p_code text) returns text
language plpgsql security definer set search_path = bikhon, extensions, public as $$
declare a record;
begin
select * into a from bikhon._auth(p_code);
return (select coalesce(sum(s.n_tup_ins + s.n_tup_upd + s.n_tup_del), 0)::text from pg_stat_user_tables s where s.schemaname = 'bikhon' and s.relname <> 'fails')
|| '-' || extract(epoch from pg_postmaster_start_time())::bigint;
end $$;
revoke all on function public.bk_ver(text) from public;
grant execute on function public.bk_ver(text) to anonymous;
notify pgrst, 'reload schema';
select 'ok' as result;
