alter table bikhon.enrollments add column if not exists discounts jsonb not null default '[]'::jsonb;
