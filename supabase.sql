-- =====================================================================
--  INVENTARIO 110km · Base de datos (Supabase)
--  Pega TODO este archivo en Supabase > SQL Editor > New query > Run
--  ANTES de ejecutar: cambia TU_CORREO@gmail.com por tu correo real.
-- =====================================================================

-- 1) QUIÉN PUEDE ENTRAR ------------------------------------------------
create table if not exists allowed_domains (domain text primary key);
create table if not exists allowed_emails  (email  text primary key);

-- Dominio de la empresa (confírmalo con tu jefe) y tu correo como excepción
insert into allowed_domains (domain) values ('110km.cl') on conflict do nothing;
insert into allowed_emails  (email)  values ('xhaaza@gmail.com') on conflict do nothing;

-- Estas tablas no se pueden leer desde la página (RLS activo y sin políticas)
alter table allowed_domains enable row level security;
alter table allowed_emails  enable row level security;

create or replace function is_allowed()
returns boolean
language sql stable security definer
set search_path = public
as $$
  select exists (select 1 from allowed_emails
                 where lower(email) = lower(coalesce(auth.jwt() ->> 'email', '')))
      or exists (select 1 from allowed_domains
                 where lower(domain) = lower(split_part(coalesce(auth.jwt() ->> 'email', ''), '@', 2)));
$$;

-- 2) TABLAS DEL INVENTARIO ---------------------------------------------
create table if not exists locations (
  id   uuid primary key default gen_random_uuid(),
  name text not null unique
);

create table if not exists products (
  id         uuid primary key default gen_random_uuid(),
  name       text not null,
  sku        text,
  unit       text not null default 'unid.',
  min_stock  numeric not null default 0,
  active     boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists movements (
  id           uuid primary key default gen_random_uuid(),
  product_id   uuid not null references products(id),
  location_id  uuid not null references locations(id),
  kind         text not null check (kind in ('in', 'out')),
  quantity     numeric not null check (quantity > 0),
  supplier     text,
  document_ref text,
  destination  text,
  note         text,
  user_email   text,
  created_at   timestamptz not null default now()
);

-- 3) STOCK CALCULADO A PARTIR DE LOS MOVIMIENTOS ------------------------
create or replace view stock_by_location
with (security_invoker = true) as
select product_id,
       location_id,
       sum(case when kind = 'in' then quantity else -quantity end) as qty
from movements
group by product_id, location_id;

-- 4) REGLAS ANTES DE GUARDAR UN MOVIMIENTO -------------------------------
--    - guarda el correo real de quien lo registra (no se puede falsear)
--    - impide sacar más de lo que hay en esa bodega
create or replace function before_movement()
returns trigger
language plpgsql
as $$
declare v_stock numeric;
begin
  new.user_email := auth.jwt() ->> 'email';
  if new.kind = 'out' then
    select coalesce(sum(case when kind = 'in' then quantity else -quantity end), 0)
      into v_stock
      from movements
     where product_id = new.product_id and location_id = new.location_id;
    if v_stock < new.quantity then
      raise exception 'Stock insuficiente en esta bodega (hay %)', v_stock;
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_before_movement on movements;
create trigger trg_before_movement
  before insert on movements
  for each row execute function before_movement();

-- 5) SEGURIDAD: solo usuarios permitidos ---------------------------------
alter table locations enable row level security;
alter table products  enable row level security;
alter table movements enable row level security;

drop policy if exists locations_all on locations;
create policy locations_all on locations for all
  using (is_allowed()) with check (is_allowed());

drop policy if exists products_all on products;
create policy products_all on products for all
  using (is_allowed()) with check (is_allowed());

-- Movimientos: se pueden ver y crear, pero NO editar ni borrar (queda historial)
drop policy if exists movements_select on movements;
create policy movements_select on movements for select using (is_allowed());
drop policy if exists movements_insert on movements;
create policy movements_insert on movements for insert with check (is_allowed());

-- 6) TIEMPO REAL ----------------------------------------------------------
alter publication supabase_realtime add table public.movements;

-- 7) DATOS INICIALES ------------------------------------------------------
insert into locations (name) values ('Bodega principal') on conflict do nothing;
-- Cuando tengas las bodegas reales, agrégalas aquí o desde Table Editor.
