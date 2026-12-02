alter table bikhon.enrollments add column if not exists fee_hist jsonb not null default '[]'::jsonb;
