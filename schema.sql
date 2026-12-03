-- Pickleball booking scheduler: run this in Supabase > SQL Editor
create extension if not exists btree_gist;

create table courts (
  id serial primary key,
  name text not null,
  hourly_rate numeric(10,2) not null default 300,
  active boolean not null default true
);

create table payment_methods (
  code text primary key,
  label text not null,
  instructions text,                       -- shown to the player (account number, QR note, etc.)
  requires_reference boolean not null default false,
  active boolean not null default true,
  sort int not null default 0
);

create table admins (user_id uuid primary key references auth.users on delete cascade);

create table bookings (
  id uuid primary key default gen_random_uuid(),
  court_id int not null references courts,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  customer_name text not null,
  customer_phone text not null,
  customer_email text,
  payment_method text not null references payment_methods,
  payment_reference text,
  amount numeric(10,2) not null default 0,
  status text not null default 'pending' check (status in ('pending','confirmed','cancelled')),
  payment_status text not null default 'unpaid' check (payment_status in ('unpaid','paid','refunded')),
  created_at timestamptz not null default now(),
  check (ends_at > starts_at),
  -- no two active bookings may overlap on the same court
  constraint no_overlap exclude using gist (
    court_id with =, tstzrange(starts_at, ends_at) with &&
  ) where (status <> 'cancelled')
);

-- Price is computed server-side so it can't be tampered with from the browser
create function set_booking_amount() returns trigger language plpgsql as $$
begin
  new.amount := (select hourly_rate from courts where id = new.court_id)
                * extract(epoch from (new.ends_at - new.starts_at)) / 3600;
  return new;
end $$;
create trigger bookings_set_amount before insert on bookings
  for each row execute function set_booking_amount();

-- Public availability: shows which slots are taken, never who booked them
create view availability as
  select court_id, starts_at, ends_at from bookings where status <> 'cancelled';
grant select on availability to anon, authenticated;

-- Row level security
alter table courts enable row level security;
alter table payment_methods enable row level security;
alter table admins enable row level security;
alter table bookings enable row level security;

create function is_admin() returns boolean language sql security definer stable as $$
  select exists (select 1 from admins where user_id = auth.uid())
$$;

create policy "read active courts" on courts for select using (active or is_admin());
create policy "admin manage courts" on courts for all using (is_admin()) with check (is_admin());
create policy "read active methods" on payment_methods for select using (active or is_admin());
create policy "admin manage methods" on payment_methods for all using (is_admin()) with check (is_admin());
create policy "players create pending bookings" on bookings for insert to anon, authenticated
  with check (status = 'pending' and payment_status = 'unpaid');
create policy "admin manage bookings" on bookings for all using (is_admin()) with check (is_admin());
create policy "admin read admins" on admins for select using (is_admin());

-- Starter data (edit freely)
insert into courts (name, hourly_rate) values
  ('Court 1', 300), ('Court 2', 300), ('Court 3', 350), ('Court 4', 350);

insert into payment_methods (code, label, instructions, requires_reference, sort) values
  ('cash',  'Cash at the venue', 'Pay at the front desk before you play.', false, 1),
  ('gcash', 'GCash',  'Send to 09XX XXX XXXX (Your Name), then enter the reference number.', true, 2),
  ('maya',  'Maya',   'Send to 09XX XXX XXXX (Your Name), then enter the reference number.', true, 3),
  ('bank',  'Bank transfer', 'Bank: ____  Account: ____  Name: ____. Enter the transfer reference.', true, 4),
  ('card',  'Credit / debit card', 'Pay at the venue by card, or ask us for a payment link.', false, 5);

-- After creating your admin user in Authentication > Users, run:
-- insert into admins (user_id) values ('<paste-that-user-uuid>');
