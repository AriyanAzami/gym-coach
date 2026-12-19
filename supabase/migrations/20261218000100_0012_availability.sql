-- Dated windows when training is limited or impossible: exams, travel, illness,
-- a busy work stretch. The coach reads every window that overlaps the weeks it
-- plans for. sessions_per_week null means no training at all in the window.
create table availability (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade default auth.uid(),
  starts_on date not null,
  ends_on date not null,
  sessions_per_week numeric check (sessions_per_week is null or (sessions_per_week >= 0 and sessions_per_week <= 14)),
  max_session_min int check (max_session_min is null or (max_session_min > 0 and max_session_min <= 300)),
  reason text not null default '',
  created_at timestamptz not null default now(),
  constraint availability_dates_ordered check (starts_on <= ends_on)
);

create index availability_user_dates on availability (user_id, ends_on);

alter table availability enable row level security;
create policy "availability_select" on availability for select using (user_id = auth.uid());
create policy "availability_insert" on availability for insert with check (user_id = auth.uid());
create policy "availability_update" on availability for update using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "availability_delete" on availability for delete using (user_id = auth.uid());
