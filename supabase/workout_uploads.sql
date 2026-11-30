begin;

create table public.drepy_workouts (
    id uuid primary key,
    owner_id uuid not null references auth.users(id) on delete cascade,
    reps integer not null check (reps >= 0),
    duration_sec double precision not null check (duration_sec >= 0),
    photo_path text check (photo_path is null or photo_path = owner_id::text || '/' || id::text || '.jpg'),
    created_at timestamptz not null default now()
);
alter table public.drepy_workouts enable row level security;
revoke all on public.drepy_workouts from public, anon, authenticated;
grant select, insert, update, delete on public.drepy_workouts to authenticated;
create policy "Manage own Drepy workouts" on public.drepy_workouts
for all to authenticated
using ((select auth.uid()) = owner_id)
with check ((select auth.uid()) = owner_id);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('drepy-private-workouts', 'drepy-private-workouts', false, 2097152, array['image/jpeg']);

-- The restrictive policy keeps older broad storage policies from opening this bucket.
create policy "Drepy photos require their account" on storage.objects
as restrictive for all to public
using (
    bucket_id <> 'drepy-private-workouts'
    or (select auth.uid())::text = (storage.foldername(name))[1]
)
with check (
    bucket_id <> 'drepy-private-workouts'
    or (select auth.uid())::text = (storage.foldername(name))[1]
);
create policy "Manage own Drepy photos" on storage.objects
for all to authenticated
using (bucket_id = 'drepy-private-workouts' and (select auth.uid())::text = (storage.foldername(name))[1])
with check (bucket_id = 'drepy-private-workouts' and (select auth.uid())::text = (storage.foldername(name))[1]);

commit;
