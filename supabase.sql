-- 注音交換禮物 · Supabase setup
-- Paste all of this into Supabase → SQL Editor → New query → Run.
-- Then change the room code and organizer code in the last line.

create extension if not exists pgcrypto;

create table if not exists rooms (
  code        text primary key,
  admin_code  text not null,
  size        int  not null default 4,
  pairs       jsonb,
  drawn_at    timestamptz
);

create table if not exists entries (
  id          uuid primary key default gen_random_uuid(),
  room        text not null references rooms(code) on delete cascade,
  token       text not null,
  name        text not null check (char_length(name) between 1 and 20),
  hint        text not null check (char_length(hint) between 1 and 30),
  cat         text check (cat is null or char_length(cat) <= 40),
  viewed_by   text,
  created_at  timestamptz not null default now(),
  unique (room, token)
);

-- Lock the tables. With RLS on and no policies, the public key can't read or
-- write them directly: everything goes through the functions below, so hints
-- stay secret until the draw, and only the person who wrote one can change it.
alter table entries add column if not exists viewed_by text;  -- browser that revealed this person's result by name

alter table rooms   enable row level security;
alter table entries enable row level security;
revoke all on rooms, entries from anon, authenticated;

-- Everything the page needs in one call: who has submitted (names only),
-- your own entry, and after the draw, the hint you drew.
create or replace function room_state(p_room text, p_token text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r rooms; mine entries; seen entries; who uuid; gift jsonb := null;
begin
  select * into r from rooms where code = p_room;
  if not found then return null; end if;
  select * into mine from entries where room = p_room and token = p_token;
  if mine.id is null then
    select * into seen from entries where room = p_room and viewed_by = p_token;
  end if;
  who := coalesce(mine.id, seen.id);
  if r.pairs is not null and who is not null then
    select jsonb_build_object('name', e.name, 'hint', e.hint, 'cat', e.cat) into gift
    from entries e where e.id = (r.pairs ->> who::text)::uuid;
  end if;
  return jsonb_build_object(
    'size',   r.size,
    'drawn',  r.pairs is not null,
    'people', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'name', name) order by created_at)
                        from entries where room = p_room), '[]'::jsonb),
    'me',     case when mine.id is null then null
              else jsonb_build_object('id', mine.id, 'name', mine.name, 'hint', mine.hint, 'cat', mine.cat) end,
    'as',     case when mine.id is null then seen.name end,
    'gift',   gift);
end $$;

-- Add or edit your own entry (before the draw).
create or replace function save_entry(p_room text, p_token text, p_name text, p_hint text, p_cat text)
returns void language plpgsql security definer set search_path = public as $$
declare r rooms; n int;
begin
  if char_length(coalesce(p_token, '')) < 16 then raise exception 'bad_token'; end if;
  select * into r from rooms where code = p_room for update;
  if not found then raise exception 'no_room'; end if;
  if r.pairs is not null then raise exception 'locked'; end if;
  update entries set name = trim(p_name), hint = trim(p_hint), cat = nullif(trim(p_cat), '')
   where room = p_room and token = p_token;
  if found then return; end if;
  select count(*) into n from entries where room = p_room;
  if n >= r.size then raise exception 'full'; end if;
  insert into entries(room, token, name, hint, cat)
  values (p_room, p_token, trim(p_name), trim(p_hint), nullif(trim(p_cat), ''));
end $$;

-- Delete your own entry (before the draw).
create or replace function delete_entry(p_room text, p_token text)
returns void language plpgsql security definer set search_path = public as $$
declare r rooms;
begin
  select * into r from rooms where code = p_room for update;
  if not found then raise exception 'no_room'; end if;
  if r.pairs is not null then raise exception 'locked'; end if;
  delete from entries where room = p_room and token = p_token;
end $$;

-- Draw once everyone is in. Random, and nobody gets their own hint.
create or replace function do_draw(p_room text)
returns void language plpgsql security definer set search_path = public as $$
declare r rooms; ids uuid[]; perm uuid[]; n int; ok boolean;
begin
  select * into r from rooms where code = p_room for update;
  if not found then raise exception 'no_room'; end if;
  if r.pairs is not null then return; end if;
  ids := array(select id from entries where room = p_room order by created_at);
  n := coalesce(array_length(ids, 1), 0);
  if n < r.size or n < 2 then raise exception 'not_ready'; end if;
  loop
    perm := array(select x from unnest(ids) x order by random());
    ok := true;
    for i in 1..n loop
      if perm[i] = ids[i] then ok := false; exit; end if;
    end loop;
    exit when ok;
  end loop;
  update entries set viewed_by = null where room = p_room;
  update rooms set drawn_at = now(),
         pairs = (select jsonb_object_agg(ids[i]::text, perm[i]::text) from generate_series(1, n) i)
   where code = p_room;
end $$;

-- Organizer tools, protected by the organizer code.
create or replace function admin_view(p_room text, p_admin text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r rooms;
begin
  select * into r from rooms where code = p_room and admin_code = p_admin;
  if not found then raise exception 'bad_admin'; end if;
  return jsonb_build_object(
    'pairs', r.pairs,
    'people', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'name', name, 'hint', hint, 'token', token, 'viewed', viewed_by is not null) order by created_at)
                        from entries where room = p_room), '[]'::jsonb));
end $$;

create or replace function admin_reset(p_room text, p_admin text)
returns void language plpgsql security definer set search_path = public as $$
begin
  update rooms set pairs = null, drawn_at = null where code = p_room and admin_code = p_admin;
  if not found then raise exception 'bad_admin'; end if;
  update entries set viewed_by = null where room = p_room;
end $$;

-- Let someone look up their name again (e.g. their name was revealed on another device).
create or replace function admin_unlock(p_room text, p_admin text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform 1 from rooms where code = p_room and admin_code = p_admin;
  if not found then raise exception 'bad_admin'; end if;
  update entries set viewed_by = null where room = p_room and id = p_id;
end $$;

create or replace function admin_remove(p_room text, p_admin text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r rooms;
begin
  select * into r from rooms where code = p_room and admin_code = p_admin for update;
  if not found then raise exception 'bad_admin'; end if;
  if r.pairs is not null then raise exception 'locked'; end if;
  delete from entries where room = p_room and id = p_id;
end $$;

-- After the draw: type the name you submitted with to see your result.
-- Works in private browsing or on a new phone, but each name can be revealed
-- on one browser only, and each browser can reveal one name only.
drop function if exists draw_by_name(text, text);
create or replace function draw_by_name(p_room text, p_name text, p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r rooms; mine entries; n int; gift jsonb;
begin
  if char_length(coalesce(p_token, '')) < 16 then raise exception 'bad_token'; end if;
  select * into r from rooms where code = p_room;
  if not found then raise exception 'no_room'; end if;
  if r.pairs is null then raise exception 'not_drawn'; end if;
  select count(*) into n from entries where room = p_room and lower(trim(name)) = lower(trim(p_name));
  if n = 0 then raise exception 'no_name'; end if;
  if n > 1 then raise exception 'dup_name'; end if;
  select * into mine from entries where room = p_room and lower(trim(name)) = lower(trim(p_name)) for update;
  -- One browser, one person: refuse if this browser already belongs to someone else.
  if exists (select 1 from entries where room = p_room and id <> mine.id and (token = p_token or viewed_by = p_token)) then
    raise exception 'one_only';
  end if;
  -- One person, one device: the first browser to reveal a name keeps it.
  if mine.token <> p_token then
    if mine.viewed_by is null then
      update entries set viewed_by = p_token where id = mine.id;
    elsif mine.viewed_by <> p_token then
      raise exception 'taken';
    end if;
  end if;
  select jsonb_build_object('me', mine.name, 'name', e.name, 'hint', e.hint, 'cat', e.cat) into gift
    from entries e where e.id = (r.pairs ->> mine.id::text)::uuid;
  return gift;
end $$;

grant execute on function room_state, save_entry, delete_entry, do_draw, draw_by_name, admin_view, admin_reset, admin_unlock, admin_remove to anon, authenticated;

-- Create your room. Pick a hard-to-guess room code (it goes in the link you share)
-- and your own organizer code (keep this one to yourself).
insert into rooms (code, admin_code, size) values ('xmas2026-4peoplegift', 'change-this-organizer-code', 4)
on conflict (code) do nothing;
