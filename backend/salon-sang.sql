-- ============================================================================================
--  Salon Sang — appointments backend (Supabase / Postgres)
--  Paste this whole file into Supabase → SQL Editor → Run. Safe to run again (idempotent).
--
--  What it does
--   • Sang's portal is the source of truth: services, open times, appointments, message settings.
--   • The website can only (1) read services, (2) see free start times inside the openings Sang
--     added, and (3) book one of those times. It can never read anyone's appointment.
--   • Texts to clients are queued in public.messages. Sang's iPhone (an Apple Shortcuts
--     automation that runs every hour) asks for whatever is due, sends it from her own number,
--     and marks it sent. Reminders go out ~4 hours before the appointment, never before 8 AM.
--   • New online bookings ping Sang instantly through the free ntfy app (ntfy.sh).
--
--  After running: put Sang's login email in the line marked  >>> OWNER EMAIL <<<  (bottom),
--  or run:  update private.config set owner_emails = array['sang@example.com'];
-- ============================================================================================

create extension if not exists pgcrypto;
do $$ begin create extension if not exists pg_net;  exception when others then raise notice 'pg_net not available'; end $$;
do $$ begin create extension if not exists pg_cron; exception when others then raise notice 'pg_cron not available'; end $$;

create schema if not exists private;          -- not exposed through the API
revoke all on schema private from public;

-- ---------------------------------------------------------------- private config (secrets)
create table if not exists private.config (
  id            int primary key default 1 check (id = 1),
  owner_emails  text[] not null default '{}',
  phone_token   text not null default encode(gen_random_bytes(18), 'hex'),   -- for Sang's iPhone Shortcut
  ntfy_topic    text not null default 'salonsang-' || encode(gen_random_bytes(9), 'hex'),
  last_summary  date
);
insert into private.config (id) values (1) on conflict do nothing;
alter table private.config add column if not exists phone_seen_at timestamptz;   -- last time her iPhone asked for texts

-- ---------------------------------------------------------------- public tables
create table if not exists public.settings (
  id                   int primary key default 1 check (id = 1),
  booking_open         boolean not null default true,
  tz                   text not null default 'America/Los_Angeles',
  slot_step_min        int  not null default 15  check (slot_step_min between 5 and 120),
  buffer_min           int  not null default 0   check (buffer_min between 0 and 120),
  min_notice_min       int  not null default 120 check (min_notice_min between 0 and 10080),
  max_days_ahead       int  not null default 60  check (max_days_ahead between 1 and 365),
  remind_hours_before  numeric not null default 4 check (remind_hours_before between 0.5 and 48),
  remind_earliest      time not null default '08:00',
  confirm_template     text not null default
    'Hi {first}! 💅 You''re all booked at Salon Sang: {service}, {when}. Sola Salon Studios, Suite 12 (440 W 6th Ave). Can''t wait to see you! ✨ Need to change it? Just reply or call 530-648-4977 💖',
  reminder_template    text not null default
    'Good morning, {first}! ✨ Today''s the big day: your {service} with Sang is at {time}. Salon Sang · Sola Salon Studios, Suite 12. Can''t wait to pamper you! Need to change it? Reply or call 530-648-4977 💖',
  reminder_template_pm text not null default
    'Hi {first}! ✨ Just a sweet reminder: your {service} with Sang is today at {time}. Salon Sang · Sola Salon Studios, Suite 12. See you soon! 💅 Need to change it? Reply or call 530-648-4977 💖',
  updated_at           timestamptz not null default now()
);
insert into public.settings (id) values (1) on conflict do nothing;
-- her normal week, set once: day of week (0 = Sunday … 6 = Saturday) → ["first start", "last start"]; a missing day = closed.
-- The second time is the LAST time a visit can START (she works past it), not closing time.
-- Online booking follows these every week automatically (minus time off); 'openings' are only extra hours.
alter table public.settings add column if not exists week_hours jsonb not null
  default '{"1":["09:30","17:00"],"2":["09:30","17:00"],"3":["09:30","17:00"],"4":["09:30","17:00"],"5":["09:30","17:00"],"6":["10:00","17:00"]}';
-- holidays she takes off: her normal hours don't open on these days (extra hours she opens on purpose still do)
alter table public.settings add column if not exists holidays text[] not null
  default '{new_year,memorial,july4,labor,thanksgiving,christmas}';

-- which of her holidays (if any) a date is: returns its name, or null
create or replace function private.holiday(p_d date, p_keys text[]) returns text
language plpgsql immutable set search_path = '' as $$
declare
  y int := extract(year from p_d); m int := extract(month from p_d); dd int := extract(day from p_d);
  dow int := extract(dow from p_d);                       -- 0 = Sunday
  nth int := (dd - 1) / 7 + 1;                            -- 1st, 2nd … of that weekday in the month
  last_of boolean := (p_d + 7) > (date_trunc('month', p_d) + interval '1 month' - interval '1 day')::date;
  thx date := make_date(y, 11, 1) + ((4 - extract(dow from make_date(y, 11, 1))::int + 7) % 7) + 21;   -- 4th Thursday
begin
  if p_keys is null then return null; end if;
  if 'new_year'     = any(p_keys) and m = 1  and dd = 1 then return 'New Year''s Day'; end if;
  if 'memorial'     = any(p_keys) and m = 5  and dow = 1 and last_of then return 'Memorial Day'; end if;
  if 'july4'        = any(p_keys) and m = 7  and dd = 4 then return 'Fourth of July'; end if;
  if 'labor'        = any(p_keys) and m = 9  and dow = 1 and nth = 1 then return 'Labor Day'; end if;
  if 'thanksgiving' = any(p_keys) and p_d = thx then return 'Thanksgiving'; end if;
  if 'black_friday' = any(p_keys) and p_d = thx + 1 then return 'Day after Thanksgiving'; end if;
  if 'christmas_eve'= any(p_keys) and m = 12 and dd = 24 then return 'Christmas Eve'; end if;
  if 'christmas'    = any(p_keys) and m = 12 and dd = 25 then return 'Christmas Day'; end if;
  if 'nye'          = any(p_keys) and m = 12 and dd = 31 then return 'New Year''s Eve'; end if;
  return null;
end $$;

create table if not exists public.services (
  id        serial primary key,
  category  text not null,                 -- Manicure, Pedicure, Full set, Fill, Overlay, Extras, Add-on
  name      text not null,
  price     text not null,                 -- shown as written: "$45", "$65+", "+$5"
  minutes   int  not null check (minutes between 5 and 480),
  is_addon  boolean not null default false,
  online    boolean not null default true, -- bookable on the website
  active    boolean not null default true,
  sort      int not null default 0
);

create table if not exists public.openings (
  id         bigserial primary key,
  starts_at  timestamptz not null,
  ends_at    timestamptz not null,
  note       text,
  created_at timestamptz not null default now(),
  check (ends_at > starts_at)
);
create index if not exists openings_range on public.openings (starts_at, ends_at);

create table if not exists public.appointments (
  id                bigserial primary key,
  service_id        int references public.services(id) on delete set null,
  service_name      text not null,          -- snapshot, so history stays readable if the menu changes
  addons            text[] not null default '{}',
  starts_at         timestamptz not null,
  ends_at           timestamptz not null,
  client_name       text not null check (length(client_name) between 1 and 80),
  client_phone      text,                   -- +1XXXXXXXXXX
  note              text check (length(note) <= 500),
  source            text not null default 'portal' check (source in ('web','portal')),
  status            text not null default 'booked' check (status in ('booked','cancelled','done','no_show')),
  texts_ok          boolean not null default true,   -- client agreed to appointment texts
  send_confirmation boolean not null default true,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  check (ends_at > starts_at)
);
create index if not exists appt_start on public.appointments (starts_at);
create index if not exists appt_phone on public.appointments (client_phone);

create table if not exists public.messages (
  id             bigserial primary key,
  appointment_id bigint references public.appointments(id) on delete cascade,
  kind           text not null check (kind in ('confirm','reminder','custom')),
  to_phone       text not null,
  body           text,                     -- only for 'custom'; others are written fresh when sent
  send_after     timestamptz not null default now(),
  status         text not null default 'pending' check (status in ('pending','sent','skipped')),
  sent_at        timestamptz,
  created_at     timestamptz not null default now()
);
create index if not exists msg_due on public.messages (status, send_after);

-- ---------------------------------------------------------------- time off (days off, doctor, the kids' games, lessons…)
create table if not exists public.time_off (
  id         bigserial primary key,
  starts_at  timestamptz not null,
  ends_at    timestamptz not null,
  note       text check (length(note) <= 200),
  grp        text,                         -- same value for a set made together (several days / weekly repeats)
  created_at timestamptz not null default now(),
  check (ends_at > starts_at)
);
create index if not exists time_off_range on public.time_off (starts_at, ends_at);

-- ---------------------------------------------------------------- clients (Sang's notes, birthdays, nail photos)
-- key = the client's phone (+1XXXXXXXXXX), or 'name:<lowercase name>' when there's no number
create table if not exists public.clients (
  key        text primary key,
  name       text not null check (length(name) between 1 and 80),
  phone      text,
  notes      text check (length(notes) <= 4000),
  birthday   date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.client_photos (
  id         bigserial primary key,
  client_key text not null,
  photo_path text not null,                -- in the private storage bucket (folder clients/)
  note       text check (length(note) <= 500),
  taken_on   date not null default current_date,
  created_at timestamptz not null default now()
);
create index if not exists client_photos_key on public.client_photos (client_key, taken_on desc);

-- ---------------------------------------------------------------- taxes + supplies (Sang's bookkeeping)
-- what a client actually paid (optional; the tax summary falls back to the menu price)
alter table public.appointments add column if not exists paid numeric(10,2) check (paid is null or paid >= 0);
-- each appointment's private "change or cancel" link (salonsang.com/my/?t=…), and who cancelled it
alter table public.appointments add column if not exists manage_token text default encode(gen_random_bytes(12), 'hex');
create unique index if not exists appt_manage_token on public.appointments (manage_token);
alter table public.appointments add column if not exists cancelled_by text check (cancelled_by in ('client','sang'));

-- receipts (with a photo) and notes, for the tax guy
create table if not exists public.receipts (
  id         bigserial primary key,
  kind       text not null default 'receipt' check (kind in ('receipt','note')),
  day        date not null default current_date,
  amount     numeric(10,2) check (amount is null or amount >= 0),
  note       text check (length(note) <= 4000),
  photo_path text,                          -- in the private storage bucket 'receipts'
  created_at timestamptz not null default now()
);
create index if not exists receipts_day on public.receipts (day);

-- supplies: polish, gel, dip powder, lotion, tools…
create table if not exists public.supplies (
  id         bigserial primary key,
  name       text not null check (length(name) between 1 and 80),
  kind       text not null default 'Other',
  on_hand    int  not null default 0 check (on_hand >= 0),
  low_at     int  not null default 1 check (low_at >= 0),
  unit_price numeric(10,2) check (unit_price is null or unit_price >= 0),   -- last price paid for one
  note       text check (length(note) <= 500),
  active     boolean not null default true,
  created_at timestamptz not null default now()
);
-- every "bought more" and "used one up", so the portal can tell how fast things go
create table if not exists public.supply_log (
  id        bigserial primary key,
  supply_id bigint not null references public.supplies(id) on delete cascade,
  kind      text not null check (kind in ('bought','used')),
  qty       int  not null default 1 check (qty between 1 and 999),
  cost      numeric(10,2) check (cost is null or cost >= 0),               -- total paid (bought only)
  at        timestamptz not null default now()
);
create index if not exists supply_log_at on public.supply_log (at);
create index if not exists supply_log_item on public.supply_log (supply_id, at);

-- ---------------------------------------------------------------- helpers
create or replace function private.is_owner() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((auth.jwt() ->> 'email') = any (c.owner_emails), false) from private.config c where c.id = 1
$$;
create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path = '' as $$ select private.is_owner() $$;

-- digits → +1XXXXXXXXXX (US numbers), or null when it isn't a valid 10-digit number
create or replace function private.norm_phone(p text) returns text
language plpgsql immutable as $$
declare d text := regexp_replace(coalesce(p,''), '\D', '', 'g');
begin
  if length(d) = 11 and left(d,1) = '1' then d := substr(d,2); end if;
  if length(d) <> 10 or left(d,1) in ('0','1') then return null; end if;
  return '+1' || d;
end $$;

create or replace function private.cfg() returns public.settings
language sql stable security definer set search_path = '' as $$ select * from public.settings where id = 1 $$;

-- fill a message template for an appointment ({first} {name} {service} {time} {day} {when} {date})
create or replace function private.render(tpl text, a public.appointments) returns text
language plpgsql stable security definer set search_path = '' as $$
declare
  s   public.settings := private.cfg();
  st  timestamp := a.starts_at at time zone s.tz;
  today date := (now() at time zone s.tz)::date;
  tm  text := ltrim(to_char(st, 'FMHH12:MI AM'), '0');
  dy  text;
  svc text := a.service_name || case when cardinality(a.addons) > 0 then ' + ' || array_to_string(a.addons, ' + ') else '' end;
begin
  tm := replace(tm, ':00 ', ' ');
  dy := case when st::date = today then 'today'
             when st::date = today + 1 then 'tomorrow'
             else to_char(st, 'FMDay, FMMon FMDD') end;
  return (replace(replace(replace(replace(replace(replace(replace(replace(tpl,
    '{link}', coalesce('https://salonsang.com/my/?t=' || a.manage_token, 'salonsang.com')),
    '{first}', split_part(btrim(a.client_name), ' ', 1)),
    '{name}', btrim(a.client_name)),
    '{service}', svc),
    '{time}', tm),
    '{day}', dy),
    '{date}', to_char(st, 'FMDay, FMMon FMDD')),
    '{when}', dy || ' at ' || tm)
    || case when a.manage_token is null or position('{link}' in tpl) > 0 then ''
            else E'\nChange or cancel anytime: https://salonsang.com/my/?t=' || a.manage_token end);
end $$;

-- ping Sang's phone through ntfy (free, open source). Never lets a failure block a booking.
create or replace function private.alert(p_title text, p_message text) returns void
language plpgsql security definer set search_path = '' as $$
declare c private.config := (select x from private.config x where id = 1);
begin
  perform net.http_post(
    url     := 'https://ntfy.sh/',
    body    := jsonb_build_object('topic', c.ntfy_topic, 'title', p_title, 'message', p_message,
                                  'tags', jsonb_build_array('nail_care'), 'click', 'https://salonsang.com/portal/'),
    headers := jsonb_build_object('Content-Type', 'application/json'));
exception when others then
  raise notice 'alert not sent: %', sqlerrm;
end $$;

-- free start times for a service of p_minutes between p_from and p_to (web booking rules)
drop function if exists private.free_starts(int, timestamptz, timestamptz);
create or replace function private.free_starts(p_minutes int, p_from timestamptz, p_to timestamptz, p_ignore bigint default null)
returns setof timestamptz language sql stable security definer set search_path = '' as $$
  with s as (select * from public.settings where id = 1),
  days as (
    select g::date as d from s, generate_series((p_from at time zone s.tz)::date - 1, (p_to at time zone s.tz)::date + 1, interval '1 day') g
  ),
  -- her normal weekly hours for each day, plus any extra hours she opened
  allwin as (
    select ((days.d + (s.week_hours -> extract(dow from days.d)::int::text ->> 0)::time) at time zone s.tz) as starts_at,
           ((days.d + (s.week_hours -> extract(dow from days.d)::int::text ->> 1)::time) at time zone s.tz) as ends_at
      from days, s
     where jsonb_typeof(s.week_hours -> extract(dow from days.d)::int::text) = 'array'
       and private.holiday(days.d, s.holidays) is null          -- closed on her holidays
    union all
    select starts_at, ends_at from public.openings
  ),
  -- each window runs from her first start to her LAST start (a visit may run past it)
  win as (
    select greatest(w.starts_at, p_from) as a, least(w.ends_at, p_to) as b, w.starts_at as o_start
    from allwin w
    where w.ends_at >= w.starts_at and w.ends_at >= p_from and w.starts_at <= p_to
  ),
  cand as (
    -- starts aligned to the step, counted from the window's own start (so 9:30 opens give 9:30, 10:00 …)
    select distinct g as t
    from win, s,
         generate_series(win.o_start, win.b, make_interval(mins => s.slot_step_min)) g
    where g >= win.a
  )
  select c.t from cand c, s
  where c.t >= now() + make_interval(mins => s.min_notice_min)
    and c.t <  now() + make_interval(days => s.max_days_ahead)
    and c.t <= p_to
    -- the visit must START within her hours (first start … last start)
    and exists (select 1 from allwin o where o.starts_at <= c.t and o.ends_at >= c.t)
    -- and must not touch an existing appointment (plus a little clean-up buffer)
    and not exists (select 1 from public.appointments ap
                    where ap.status = 'booked' and ap.id is distinct from p_ignore
                      and ap.starts_at < c.t + make_interval(mins => p_minutes + s.buffer_min)
                      and ap.ends_at   > c.t - make_interval(mins => s.buffer_min))
    -- and must be finished (with the clean-up buffer) before any time off starts
    and not exists (select 1 from public.time_off x
                    where x.starts_at < c.t + make_interval(mins => p_minutes + s.buffer_min)
                      and x.ends_at   > c.t)
  order by 1
$$;

-- (re)queue the texts for one appointment
create or replace function private.queue_messages(a public.appointments, p_confirm boolean) returns void
language plpgsql security definer set search_path = '' as $$
declare
  s public.settings := private.cfg();
  local_start timestamp := a.starts_at at time zone s.tz;
  earliest timestamptz := ((local_start::date + s.remind_earliest) at time zone s.tz);
  remind_at timestamptz;
begin
  delete from public.messages where appointment_id = a.id and status = 'pending' and kind in ('confirm','reminder');
  if a.status <> 'booked' or a.client_phone is null or not a.texts_ok or a.starts_at <= now() then return; end if;

  if p_confirm then
    insert into public.messages (appointment_id, kind, to_phone, send_after) values (a.id, 'confirm', a.client_phone, now());
  end if;

  -- reminder: ~N hours before, but not before the morning cut-off (8 AM). For appointments that
  -- start before 8 AM, 30 minutes before.
  remind_at := greatest(a.starts_at - make_interval(secs => (s.remind_hours_before * 3600)::int), earliest);
  if remind_at >= a.starts_at then remind_at := a.starts_at - interval '30 minutes'; end if;
  -- skip when the confirmation would arrive about the same time anyway (booked last-minute)
  if remind_at < now() + interval '45 minutes' and (p_confirm or a.starts_at < now() + interval '90 minutes') then return; end if;
  insert into public.messages (appointment_id, kind, to_phone, send_after)
  values (a.id, 'reminder', a.client_phone, greatest(remind_at, now()));
end $$;

create or replace function private.appt_changed() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;

create or replace function private.appt_after() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    perform private.queue_messages(new, new.send_confirmation);
  elsif new.status is distinct from old.status
     or new.starts_at is distinct from old.starts_at
     or new.client_phone is distinct from old.client_phone
     or new.texts_ok is distinct from old.texts_ok then
    -- moved or changed: send a fresh confirmation only if the time actually moved
    perform private.queue_messages(new, new.starts_at is distinct from old.starts_at and new.send_confirmation);
  end if;
  return null;
end $$;

drop trigger if exists appt_touch on public.appointments;
create trigger appt_touch before insert or update on public.appointments for each row execute function private.appt_changed();
-- Sang can only do one client at a time: two booked appointments may never overlap (touching is fine).
-- Checked on every new booking and whenever a time, length or status changes (portal and website alike).
create or replace function private.appt_no_overlap() returns trigger
language plpgsql security definer set search_path = '' as $$
declare c public.appointments; s public.settings := private.cfg();
begin
  if new.status <> 'booked' then return new; end if;
  if tg_op = 'UPDATE' and new.starts_at = old.starts_at and new.ends_at = old.ends_at and new.status = old.status then return new; end if;
  select * into c from public.appointments x
   where x.status = 'booked' and x.id <> new.id and x.starts_at < new.ends_at and x.ends_at > new.starts_at
   order by x.starts_at limit 1;
  if found then
    raise exception 'Already booked: % (% – %). Please pick another time.', c.client_name,
      ltrim(to_char(c.starts_at at time zone s.tz, 'HH12:MI AM'), '0'), ltrim(to_char(c.ends_at at time zone s.tz, 'HH12:MI AM'), '0')
      using errcode = 'P0001';
  end if;
  return new;
end $$;
drop trigger if exists appt_overlap on public.appointments;
create trigger appt_overlap before insert or update on public.appointments for each row execute function private.appt_no_overlap();

drop trigger if exists appt_msgs on public.appointments;
create trigger appt_msgs after insert or update on public.appointments for each row execute function private.appt_after();

-- supply counts follow the log (bought adds, used takes away, never below zero); remember the last price
create or replace function private.supply_logged() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    update public.supplies set
      on_hand = greatest(0, on_hand + case when new.kind = 'bought' then new.qty else -new.qty end),
      unit_price = case when new.kind = 'bought' and new.cost is not null then round(new.cost / new.qty, 2) else unit_price end
     where id = new.supply_id;
  elsif tg_op = 'DELETE' then                     -- undo
    update public.supplies set
      on_hand = greatest(0, on_hand - case when old.kind = 'bought' then old.qty else -old.qty end)
     where id = old.supply_id;
  end if;
  return null;
end $$;
drop trigger if exists supply_count on public.supply_log;
create trigger supply_count after insert or delete on public.supply_log for each row execute function private.supply_logged();

-- ---------------------------------------------------------------- PUBLIC API (website)
create or replace function public.booking_info() returns json
language sql stable security definer set search_path = '' as $$
  select json_build_object(
    'open', s.booking_open, 'tz', s.tz, 'step', s.slot_step_min, 'max_days', s.max_days_ahead,
    'services', coalesce((select json_agg(json_build_object('id', v.id, 'category', v.category, 'name', v.name,
                  'price', v.price, 'minutes', v.minutes, 'addon', v.is_addon) order by v.sort, v.id)
                from public.services v where v.active and v.online), '[]'::json))
  from public.settings s where s.id = 1
$$;

-- free start times for a service (+ add-ons) over the next p_days days starting at local date p_from
create or replace function public.open_slots(p_service int, p_addons int[] default '{}', p_from date default null, p_days int default 14)
returns setof timestamptz language plpgsql stable security definer set search_path = '' as $$
declare
  s public.settings := private.cfg();
  mins int;
  d0 date := coalesce(p_from, (now() at time zone s.tz)::date);
begin
  if not s.booking_open then return; end if;
  select sum(v.minutes) into mins from public.services v
   where v.active and v.online and (v.id = p_service or v.id = any (coalesce(p_addons,'{}')));   -- extra services (e.g. mani + pedi) and add-ons
  if mins is null or not exists (select 1 from public.services where id = p_service and active and online and not is_addon) then return; end if;
  return query select * from private.free_starts(mins, (d0::timestamp at time zone s.tz),
                      ((d0 + least(greatest(p_days,1), 62))::timestamp at time zone s.tz));
end $$;

-- book an open time from the website
create or replace function public.book(p_service int, p_start timestamptz, p_name text, p_phone text,
                                       p_note text default null, p_texts_ok boolean default true, p_addons int[] default '{}')
returns json language plpgsql volatile security definer set search_path = '' as $$
declare
  s public.settings := private.cfg();
  svc public.services;
  addon_names text[];
  mins int;
  phone text := private.norm_phone(p_phone);
  nm text := btrim(regexp_replace(coalesce(p_name,''), '\s+', ' ', 'g'));
  a public.appointments;
  local_start timestamp;
begin
  perform pg_advisory_xact_lock(7104977);                      -- one booking at a time: no double-booking races
  if not s.booking_open then raise exception 'Online booking is paused right now. Please call or text 530-648-4977.' using errcode = 'P0001'; end if;
  if length(nm) < 2 or length(nm) > 80 then raise exception 'Please enter your name.' using errcode = 'P0001'; end if;
  if phone is null then raise exception 'Please enter a valid 10-digit phone number.' using errcode = 'P0001'; end if;
  if length(coalesce(p_note,'')) > 300 then raise exception 'That note is a little long (300 characters max).' using errcode = 'P0001'; end if;

  select * into svc from public.services where id = p_service and active and online and not is_addon;
  if not found then raise exception 'Please pick a service.' using errcode = 'P0001'; end if;
  -- everything else in the visit: more services (a pedicure with the manicure) and add-ons, back to back
  if cardinality(coalesce(p_addons,'{}')) > 8 then raise exception 'That is a lot for one visit 💖 Please text 530-648-4977.' using errcode = 'P0001'; end if;
  select array_agg(name order by is_addon, sort, id), coalesce(sum(minutes),0) into addon_names, mins
    from public.services where id = any (coalesce(p_addons,'{}')) and id <> svc.id and active and online;
  mins := svc.minutes + coalesce(mins,0);

  -- gentle abuse limits
  if (select count(*) from public.appointments where client_phone = phone and status = 'booked' and starts_at > now() and source = 'web') >= 3 then
    raise exception 'You already have a few upcoming bookings. Please text 530-648-4977 to book more.' using errcode = 'P0001';
  end if;
  if (select count(*) from public.appointments where source = 'web' and created_at > now() - interval '1 hour') >= 15 then
    raise exception 'Booking is very busy right now. Please call or text 530-648-4977.' using errcode = 'P0001';
  end if;

  if not exists (select 1 from private.free_starts(mins, p_start - interval '1 minute', p_start + interval '1 minute') t where t = p_start) then
    raise exception 'So sorry, that time was just taken. Please pick another time 💖' using errcode = 'P0001';
  end if;

  insert into public.appointments (service_id, service_name, addons, starts_at, ends_at, client_name, client_phone, note, source, texts_ok, send_confirmation)
  values (svc.id, svc.name, coalesce(addon_names,'{}'), p_start, p_start + make_interval(mins => mins), nm, phone,
          nullif(btrim(coalesce(p_note,'')),''), 'web', coalesce(p_texts_ok, true), true)
  returning * into a;

  local_start := a.starts_at at time zone s.tz;
  perform private.alert('New booking 💅',
    a.client_name || ' · ' || a.service_name ||
    case when cardinality(a.addons) > 0 then ' + ' || array_to_string(a.addons, ' + ') else '' end ||
    E'\n' || to_char(local_start, 'FMDay, FMMon FMDD') || ' at ' || ltrim(to_char(local_start, 'FMHH12:MI AM'), '0') ||
    E'\n' || a.client_phone || coalesce(E'\n“' || a.note || '”', ''));

  return json_build_object('id', a.id, 'service', a.service_name, 'addons', a.addons,
                           'starts_at', a.starts_at, 'ends_at', a.ends_at, 'name', a.client_name);
end $$;

-- ---------------------------------------------------------------- CLIENTS: change or cancel (private link)
create or replace function private.appt_by_token(p_token text) returns public.appointments
language sql stable security definer set search_path = '' as $$
  select * from public.appointments where manage_token = p_token and length(coalesce(p_token,'')) >= 16
$$;

create or replace function public.my_appt(p_token text) returns json
language plpgsql stable security definer set search_path = '' as $$
declare a public.appointments := private.appt_by_token(p_token);
begin
  if a.id is null then return null; end if;
  return json_build_object('first', split_part(btrim(a.client_name), ' ', 1), 'service', a.service_name, 'addons', a.addons,
    'starts_at', a.starts_at, 'ends_at', a.ends_at, 'status', a.status,
    'can_change', a.status = 'booked' and a.starts_at > now());
end $$;

-- open times for the same length of visit, not counting the visit itself
create or replace function public.my_slots(p_token text, p_from date default null, p_days int default 42)
returns setof timestamptz language plpgsql stable security definer set search_path = '' as $$
declare a public.appointments := private.appt_by_token(p_token); s public.settings := private.cfg();
        d0 date := coalesce(p_from, (now() at time zone s.tz)::date);
begin
  if a.id is null or a.status <> 'booked' or not s.booking_open then return; end if;
  return query select * from private.free_starts((extract(epoch from a.ends_at - a.starts_at) / 60)::int,
    (d0::timestamp at time zone s.tz), ((d0 + least(greatest(p_days,1), 62))::timestamp at time zone s.tz), a.id);
end $$;

create or replace function public.my_move(p_token text, p_start timestamptz) returns json
language plpgsql volatile security definer set search_path = '' as $$
declare a public.appointments := private.appt_by_token(p_token); s public.settings := private.cfg();
        mins int; old_local timestamp; new_local timestamp;
begin
  perform pg_advisory_xact_lock(7104977);
  if a.id is null then raise exception 'We couldn''t find that appointment. Please text 530-648-4977.' using errcode = 'P0001'; end if;
  if a.status <> 'booked' or a.starts_at <= now() then raise exception 'This appointment can''t be changed online anymore. Please text 530-648-4977.' using errcode = 'P0001'; end if;
  if not s.booking_open then raise exception 'Online changes are paused right now. Please text 530-648-4977.' using errcode = 'P0001'; end if;
  mins := (extract(epoch from a.ends_at - a.starts_at) / 60)::int;
  if not exists (select 1 from private.free_starts(mins, p_start - interval '1 minute', p_start + interval '1 minute', a.id) t where t = p_start) then
    raise exception 'So sorry, that time was just taken. Please pick another time 💖' using errcode = 'P0001';
  end if;
  old_local := a.starts_at at time zone s.tz;
  update public.appointments set starts_at = p_start, ends_at = p_start + make_interval(mins => mins), send_confirmation = true
   where id = a.id returning * into a;                          -- a fresh confirmation text goes out with the new time
  new_local := a.starts_at at time zone s.tz;
  perform private.alert('Moved 🔁',
    a.client_name || ' · ' || a.service_name || E'\nfrom ' || to_char(old_local, 'FMDy FMMon FMDD') || ' ' || ltrim(to_char(old_local, 'FMHH12:MI AM'), '0') ||
    E'\nto ' || to_char(new_local, 'FMDy FMMon FMDD') || ' ' || ltrim(to_char(new_local, 'FMHH12:MI AM'), '0'));
  return public.my_appt(p_token);
end $$;

create or replace function public.my_cancel(p_token text) returns json
language plpgsql volatile security definer set search_path = '' as $$
declare a public.appointments := private.appt_by_token(p_token); s public.settings := private.cfg(); st timestamp;
begin
  if a.id is null then raise exception 'We couldn''t find that appointment. Please text 530-648-4977.' using errcode = 'P0001'; end if;
  if a.status = 'cancelled' then return public.my_appt(p_token); end if;
  if a.status <> 'booked' or a.ends_at <= now() then raise exception 'This appointment can''t be cancelled online anymore. Please text 530-648-4977.' using errcode = 'P0001'; end if;
  update public.appointments set status = 'cancelled', cancelled_by = 'client' where id = a.id returning * into a;
  st := a.starts_at at time zone s.tz;
  perform private.alert('Cancelled ❌',
    a.client_name || ' · ' || a.service_name || E'\n' || to_char(st, 'FMDay, FMMon FMDD') || ' at ' || ltrim(to_char(st, 'FMHH12:MI AM'), '0') ||
    case when a.starts_at < now() + interval '24 hours' then E'\n(short notice)' else '' end);
  if a.client_phone is not null and a.texts_ok then
    a.manage_token := null;                                       -- no change/cancel link on the goodbye text
    insert into public.messages (appointment_id, kind, to_phone, body)
    values (a.id, 'custom', a.client_phone, private.render(
      'Hi {first}! Your {service} on {date} at {time} is cancelled, no worries at all 💖 Whenever you''re ready, book again at salonsang.com or reply here. — Sang', a));
  end if;
  return public.my_appt(p_token);
end $$;

-- ---------------------------------------------------------------- SANG'S iPHONE (Shortcuts)
-- The Shortcut calls phone_outbox every hour with the secret token, texts each item, then calls phone_sent.
create or replace function public.phone_outbox(p_token text) returns json
language plpgsql volatile security definer set search_path = '' as $$
declare out json;
begin
  if p_token is null or p_token <> (select phone_token from private.config where id = 1) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  update private.config set phone_seen_at = now() where id = 1;
  -- reminders for appointments that were cancelled, finished or already started are skipped
  update public.messages m set status = 'skipped'
   from public.appointments a
   where m.appointment_id = a.id and m.status = 'pending' and m.kind in ('confirm','reminder')
     and (a.status <> 'booked' or a.starts_at <= now() or not a.texts_ok);
  select coalesce(json_agg(json_build_object('id', m.id, 'phone', m.to_phone,
           'text', case when m.kind = 'custom' then m.body
                        when m.kind = 'confirm' then private.render(s.confirm_template, a)
                        when (a.starts_at at time zone s.tz)::time < time '12:00' then private.render(s.reminder_template, a)
                        else private.render(s.reminder_template_pm, a) end)
           order by m.send_after, m.id), '[]'::json)
    into out
    from public.messages m
    left join public.appointments a on a.id = m.appointment_id
    cross join public.settings s
   where s.id = 1 and m.status = 'pending' and m.send_after <= now() + interval '10 minutes';
  return out;
end $$;

create or replace function public.phone_sent(p_token text, p_id bigint) returns boolean
language plpgsql volatile security definer set search_path = '' as $$
begin
  if p_token is null or p_token <> (select phone_token from private.config where id = 1) then
    raise exception 'not allowed' using errcode = '42501';
  end if;
  update public.messages set status = 'sent', sent_at = now() where id = p_id and status = 'pending';
  return found;
end $$;

-- the simple version for the Shortcut: hands over the texts that are due AND marks them sent,
-- so the Shortcut only needs "get texts → send each one" (no second call back)
create or replace function public.phone_texts(p_token text) returns json
language plpgsql volatile security definer set search_path = '' as $$
declare out json;
begin
  out := public.phone_outbox(p_token);
  update public.messages set status = 'sent', sent_at = now()
   where status = 'pending' and id in (select (e ->> 'id')::bigint from json_array_elements(out) e);
  return out;
end $$;

-- "Send me a test alert" button in the portal
create or replace function public.owner_test_alert() returns boolean
language plpgsql volatile security definer set search_path = '' as $$
begin
  if not private.is_owner() then raise exception 'not allowed' using errcode = '42501'; end if;
  perform private.alert('Test alert 🔔', 'Your booking alerts are working 💖');
  return true;
end $$;

-- ---------------------------------------------------------------- PORTAL helpers (owner only)
-- every client: from her appointments plus anyone she added by hand, with visits, last and next visit
create or replace function public.owner_client_list()
returns table(key text, name text, phone text, visits bigint, last_visit timestamptz, next_visit timestamptz, notes text, birthday date)
language sql stable security definer set search_path = '' as $$
  with a as (
    select coalesce(client_phone, 'name:' || lower(btrim(client_name))) k, client_name, client_phone, starts_at, ends_at, status
      from public.appointments where private.is_owner()
  ), g as (
    select k, (array_agg(client_name order by starts_at desc))[1] nm, max(client_phone) ph,
           count(*) filter (where status = 'done' or (status = 'booked' and ends_at < now())) v,
           max(starts_at) filter (where status = 'done' or (status = 'booked' and ends_at < now())) lastv,
           min(starts_at) filter (where status = 'booked' and starts_at > now()) nextv
      from a group by k
  )
  select coalesce(g.k, c.key), coalesce(c.name, g.nm), coalesce(g.ph, c.phone), coalesce(g.v, 0), g.lastv, g.nextv, c.notes, c.birthday
    from g full join (select * from public.clients where private.is_owner()) c on c.key = g.k
   order by lower(coalesce(c.name, g.nm))
$$;

create or replace function public.owner_setup() returns json
language plpgsql stable security definer set search_path = '' as $$
declare c private.config := (select x from private.config x where id = 1);
begin
  if not private.is_owner() then raise exception 'not allowed' using errcode = '42501'; end if;
  return json_build_object('phone_token', c.phone_token, 'ntfy_topic', c.ntfy_topic, 'phone_seen_at', c.phone_seen_at,
    'texts_waiting', (select count(*) from public.messages where status = 'pending' and send_after <= now()));
end $$;

-- the text a message will say if sent right now (for the portal's one-tap "send from my phone")
create or replace function public.message_preview(p_id bigint) returns text
language plpgsql stable security definer set search_path = '' as $$
declare m public.messages; a public.appointments; s public.settings := private.cfg();
begin
  if not private.is_owner() then raise exception 'not allowed' using errcode = '42501'; end if;
  select * into m from public.messages where id = p_id;
  if m.kind = 'custom' then return m.body; end if;
  select * into a from public.appointments where id = m.appointment_id;
  return case when m.kind = 'confirm' then private.render(s.confirm_template, a)
              when (a.starts_at at time zone s.tz)::time < time '12:00' then private.render(s.reminder_template, a)
              else private.render(s.reminder_template_pm, a) end;
end $$;

-- fill in a template with sample data (portal settings preview)
create or replace function public.template_preview(p_tpl text, p_start timestamptz default null) returns text
language plpgsql stable security definer set search_path = '' as $$
declare a public.appointments;
begin
  if not private.is_owner() then raise exception 'not allowed' using errcode = '42501'; end if;
  a.client_name := 'Jessica Rivera'; a.service_name := 'Gel Manicure'; a.addons := '{}'; a.manage_token := 'a1b2c3d4e5f6';
  a.starts_at := coalesce(p_start, date_trunc('hour', now()) + interval '5 hours');
  return private.render(p_tpl, a);
end $$;

-- returning clients for quick entry (name + phone), most recent first
create or replace function public.owner_clients(p_q text default '') returns table(name text, phone text, last_visit timestamptz, visits bigint)
language sql stable security definer set search_path = '' as $$
  select (array_agg(client_name order by starts_at desc))[1], client_phone, max(starts_at), count(*)
    from public.appointments
   where private.is_owner() and client_phone is not null
     and (p_q = '' or client_name ilike '%' || p_q || '%'
          or (regexp_replace(p_q, '\D', '', 'g') <> '' and client_phone like '%' || regexp_replace(p_q, '\D', '', 'g') || '%'))
   group by client_phone
   order by max(starts_at) desc
   limit 12
$$;

-- ---------------------------------------------------------------- daily summary + housekeeping
create or replace function private.tick() returns void
language plpgsql security definer set search_path = '' as $$
declare
  s public.settings := private.cfg();
  c private.config := (select x from private.config x where id = 1);
  today date := (now() at time zone s.tz)::date;
  n int; first_t text;
begin
  -- mark past appointments done
  update public.appointments set status = 'done' where status = 'booked' and ends_at < now() - interval '6 hours';
  -- morning summary to Sang (once a day, a little before the reminder cut-off)
  if (now() at time zone s.tz)::time >= s.remind_earliest - interval '30 minutes' and (c.last_summary is null or c.last_summary < today) then
    select count(*), min(ltrim(to_char(starts_at at time zone s.tz, 'FMHH12:MI AM'), '0')) into n, first_t
      from public.appointments where status = 'booked' and (starts_at at time zone s.tz)::date = today;
    update private.config set last_summary = today where id = 1;
    if n > 0 then
      perform private.alert('Good morning, Sang ☀️', n || case when n = 1 then ' appointment' else ' appointments' end || ' today. First one at ' || first_t || '. You''ve got this 💖');
    end if;
  end if;
end $$;

do $$ begin
  perform cron.unschedule('salon-sang-tick');
exception when others then null; end $$;
do $$ begin
  perform cron.schedule('salon-sang-tick', '*/15 * * * *', 'select private.tick()');
exception when others then raise notice 'pg_cron not scheduled: %', sqlerrm; end $$;

-- ---------------------------------------------------------------- security: row level security
alter table public.settings     enable row level security;
alter table public.services     enable row level security;
alter table public.openings     enable row level security;
alter table public.appointments enable row level security;
alter table public.messages     enable row level security;
alter table public.receipts     enable row level security;
alter table public.supplies     enable row level security;
alter table public.supply_log   enable row level security;
alter table public.clients      enable row level security;
alter table public.time_off     enable row level security;
alter table public.client_photos enable row level security;

do $$ declare t text; begin
  foreach t in array array['settings','services','openings','appointments','messages','receipts','supplies','supply_log','clients','client_photos','time_off'] loop
    execute format('drop policy if exists owner_all on public.%I', t);
    execute format('create policy owner_all on public.%I for all to authenticated using (private.is_owner()) with check (private.is_owner())', t);
  end loop;
end $$;
-- (the website reads services and slots only through booking_info() / open_slots(), never the tables)

-- receipt photos: a private storage bucket only the owner can read or write (Supabase Storage)
do $$ begin
  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('receipts', 'receipts', false, 10485760, array['image/jpeg','image/png','image/webp','image/heic','application/pdf'])
    on conflict (id) do nothing;
  drop policy if exists receipts_owner on storage.objects;
  create policy receipts_owner on storage.objects for all to authenticated
    using (bucket_id = 'receipts' and private.is_owner()) with check (bucket_id = 'receipts' and private.is_owner());
exception when undefined_table or invalid_schema_name then raise notice 'storage not available here: %', sqlerrm; end $$;

grant usage on schema private to authenticated;   -- needed so policies can call private.is_owner()
revoke all on all tables in schema private from anon, authenticated;
revoke execute on all functions in schema private from public, anon;
grant execute on function private.is_owner() to authenticated;

revoke execute on function public.owner_test_alert(), public.owner_setup(), public.message_preview(bigint), public.template_preview(text, timestamptz), public.owner_clients(text), public.owner_client_list() from public, anon;
grant  execute on function public.owner_test_alert(), public.owner_setup(), public.message_preview(bigint), public.template_preview(text, timestamptz), public.owner_clients(text), public.owner_client_list() to authenticated;
grant  execute on function public.booking_info(), public.open_slots(int, int[], date, int),
                           public.book(int, timestamptz, text, text, text, boolean, int[]),
                           public.phone_outbox(text), public.phone_texts(text), public.phone_sent(text, bigint), public.is_owner(),
                           public.my_appt(text), public.my_slots(text, date, int), public.my_move(text, timestamptz), public.my_cancel(text) to anon, authenticated;

-- ---------------------------------------------------------------- the menu (minutes are first guesses; Sang can edit them in the portal)
insert into public.services (id, category, name, price, minutes, is_addon, online, sort) values
  (1,  'Manicure', 'Spa Manicure',          '$35', 45, false, true, 10),
  (2,  'Manicure', 'Gel Manicure',          '$45', 60, false, true, 11),
  (3,  'Manicure', 'Deluxe Manicure',       '$45', 60, false, true, 12),
  (4,  'Manicure', 'Premier Manicure',      '$50', 75, false, true, 13),
  (5,  'Manicure', 'Deluxe Gel Manicure',   '$55', 75, false, true, 14),
  (6,  'Manicure', 'Premier Gel Manicure',  '$60', 90, false, true, 15),
  (7,  'Pedicure', 'Spa Pedicure',          '$45', 60, false, true, 20),
  (8,  'Pedicure', 'Gel Pedicure',          '$55', 75, false, true, 21),
  (9,  'Pedicure', 'Deluxe Pedicure',       '$65', 75, false, true, 22),
  (10, 'Pedicure', 'Premier Pedicure',      '$70', 90, false, true, 23),
  (11, 'Pedicure', 'Deluxe Gel Pedicure',   '$75', 90, false, true, 24),
  (12, 'Pedicure', 'Premier Gel Pedicure',  '$80', 105, false, true, 25),
  (13, 'Full set', 'Dipping full set',      '$65+', 90, false, true, 30),
  (14, 'Full set', 'Hard Gel full set',     '$65+', 105, false, true, 31),
  (15, 'Full set', 'Builder Gel full set',  '$65+', 105, false, true, 32),
  (16, 'Full set', 'Gel-X full set',        '$65+', 90, false, true, 33),
  (17, 'Fill',     'Dip Powder fill',       '$55', 75, false, true, 40),
  (18, 'Fill',     'Hard Gel fill',         '$50+', 75, false, true, 41),
  (19, 'Fill',     'Builder Gel fill',      '$50+', 75, false, true, 42),
  (20, 'Overlay',  'Dip Powder overlay',    '$55', 75, false, true, 50),
  (21, 'Overlay',  'Hard Gel overlay',      '$55', 75, false, true, 51),
  (22, 'Overlay',  'Builder Gel overlay',   '$55', 75, false, true, 52),
  (23, 'Extras',   'Polish Change',         '$20', 20, false, true, 60),
  (24, 'Extras',   'Gel Polish Change',     '$30', 30, false, true, 61),
  (25, 'Extras',   'Nail Trim',             '$15', 15, false, true, 62),
  (26, 'Extras',   'Toenail Trim',          '$20', 20, false, true, 63),
  (27, 'Add-on',   'French Tip',            '+$5', 10, true, true, 70),
  (28, 'Add-on',   'French Tip Gel',        '+$10', 15, true, true, 71),
  (29, 'Add-on',   'Callus Removal',        '+$10', 10, true, true, 72),
  (30, 'Add-on',   'Take Off Gel',          '$10', 10, true, true, 73),
  (31, 'Add-on',   'Take Off Dip, Hard Gel or Builder', '$15', 20, true, true, 74),
  (32, 'Add-on',   'Nail Repair',           '$5 each', 5, true, true, 75),
  (33, 'Add-on',   'Specialty nail art design', 'priced by design', 30, true, true, 76),
  (34, 'Repair',   'Repair / fix · 1–2 nails', 'priced by repair', 30, false, true, 55),
  (35, 'Repair',   'Repair / fix · 3–5 nails', 'priced by repair', 60, false, true, 56)
on conflict (id) do nothing;
select setval(pg_get_serial_sequence('public.services','id'), greatest((select max(id) from public.services), 1));

-- >>> OWNER EMAIL <<<  (Sang's portal login; add more emails to the array if needed)
-- update private.config set owner_emails = array['sang@example.com'];

-- tell the website's API about any new functions right away
notify pgrst, 'reload schema';
