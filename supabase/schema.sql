-- NyS: catálogo y pedidos. Ejecutar en Supabase SQL Editor antes de publicar.
-- El bloque final incluye el cálculo de utilidad exacta (lotes FIFO); en bases
-- ya instaladas alcanza con ejecutar supabase/add-cost-tracking.sql una vez.
-- No poner claves secret/service_role en el navegador ni en variables VITE_*.

create extension if not exists pgcrypto;

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  name text not null check (char_length(name) between 2 and 100),
  description text not null default '' check (char_length(description) <= 500),
  category text not null,
  color text not null default '' check (char_length(color) <= 40),
  image_url text not null default '' check (char_length(image_url) <= 500),
  price numeric(12,2) not null check (price > 0),
  stock integer not null default 0 check (stock between 0 and 9999),
  sizes text[] not null default array['Único']::text[],
  featured boolean not null default false,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

-- Fecha del stock más antiguo que sigue disponible. Alimenta la alerta de +6 meses.
alter table public.products add column if not exists purchased_at timestamptz;
update public.products set purchased_at = created_at where purchased_at is null;

-- Publico del articulo. Sin etiqueta queda en unisex (aparece en Hombre y Mujer,
-- nunca en Ninos/Ninas/Bebes, que requieren etiqueta explicita).
alter table public.products add column if not exists audience text not null default 'unisex';
update public.products set audience = 'unisex' where audience is null or audience = '';
alter table public.products drop constraint if exists products_audience_check;
alter table public.products
  add constraint products_audience_check
  check (audience in ('unisex', 'hombre', 'mujer', 'nino', 'nina', 'bebe'));

-- Guia de talles: clave generica por categoria + override editable (jsonb).
alter table public.products add column if not exists size_guide_key text;
alter table public.products add column if not exists size_measurements jsonb;
update public.products
set size_guide_key = case
  when lower(category) = 'calzado' then 'calzado'
  when lower(category) = 'pantalones' then 'inferior'
  when lower(category) = 'ropa interior' then 'interior'
  when lower(category) in ('remeras', 'camisas', 'abrigos') then 'superior'
  when lower(category) = 'accesorios' then 'unico'
  else ''
end
where size_guide_key is null;

create table if not exists public.profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null default 'customer' check (role in ('admin', 'customer')),
  created_at timestamptz not null default now()
);

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  customer_name text not null check (char_length(customer_name) between 2 and 100),
  customer_dni text check (customer_dni is null or customer_dni ~ '^[0-9]{7,8}$'),
  customer_phone text not null check (char_length(customer_phone) between 8 and 30 and customer_phone ~ '^[+0-9 ().-]+$' and char_length(regexp_replace(customer_phone, '[^0-9]', '', 'g')) between 8 and 15),
  delivery_notes text not null default '' check (char_length(delivery_notes) <= 300),
  status text not null default 'pendiente' check (status in ('pendiente', 'confirmado', 'preparando', 'listo', 'entregado', 'cancelado')),
  total numeric(12,2) not null check (total >= 0),
  created_at timestamptz not null default now()
);

create table if not exists public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  product_id uuid references public.products(id) on delete set null,
  product_name text not null,
  size text not null default 'Único',
  quantity integer not null check (quantity between 1 and 10),
  unit_price numeric(12,2) not null check (unit_price > 0)
);

-- Lotes de compra: historial de ingresos de mercadería con costo y proveedor.
create table if not exists public.purchases (
  id uuid primary key default gen_random_uuid(),
  product_id uuid references public.products(id) on delete set null,
  product_name text not null default '',
  quantity integer not null check (quantity between 1 and 9999),
  unit_cost numeric(12,2) check (unit_cost is null or unit_cost >= 0),
  supplier text not null default '' check (char_length(supplier) <= 80),
  purchased_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create index if not exists orders_created_at_idx on public.orders (created_at desc);
create index if not exists order_items_order_id_idx on public.order_items (order_id);
create index if not exists products_active_created_idx on public.products (is_active, created_at desc);
create index if not exists purchases_purchased_at_idx on public.purchases (purchased_at desc);

-- Migración de categorías: de la taxonomía vieja ("Indumentaria") a una más
-- útil para una tienda urbana. Es idempotente y conserva los productos existentes.
alter table public.products drop constraint if exists products_category_check;

update public.products
set category = case
  when lower(name) like '%remera%' then 'Remeras'
  when lower(name) like '%camisa%' then 'Camisas'
  when lower(name) like '%pantal%' then 'Pantalones'
  when lower(name) like '%buzo%' or lower(name) like '%campera%' or lower(name) like '%chaleco%' then 'Abrigos'
  when lower(name) like '%zapatilla%' or lower(name) like '%sandalia%' or lower(name) like '%botita%' then 'Calzado'
  else 'Accesorios'
end
where category = 'Indumentaria';

alter table public.products
  add constraint products_category_check
  check (category in ('Remeras', 'Camisas', 'Pantalones', 'Abrigos', 'Calzado', 'Accesorios', 'Ropa interior'));

alter table public.products enable row level security;
alter table public.profiles enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.purchases enable row level security;

create or replace function public.is_store_admin()
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, public
as $$
  select exists (
    select 1 from public.profiles p
    where p.user_id = auth.uid() and p.role = 'admin'
  );
$$;
revoke all on function public.is_store_admin() from public, anon;
grant execute on function public.is_store_admin() to authenticated;

drop policy if exists "public can read active products" on public.products;
create policy "public can read active products" on public.products
  for select to anon, authenticated using (is_active = true);
drop policy if exists "admins manage products" on public.products;
create policy "admins manage products" on public.products
  for all to authenticated using (public.is_store_admin()) with check (public.is_store_admin());

drop policy if exists "users can read own profile" on public.profiles;
create policy "users can read own profile" on public.profiles
  for select to authenticated using (user_id = auth.uid());
drop policy if exists "admins read orders" on public.orders;
create policy "admins read orders" on public.orders
  for select to authenticated using (public.is_store_admin());
drop policy if exists "admins update orders" on public.orders;
create policy "admins update orders" on public.orders
  for update to authenticated using (public.is_store_admin()) with check (public.is_store_admin());
drop policy if exists "admins read order items" on public.order_items;
create policy "admins read order items" on public.order_items
  for select to authenticated using (public.is_store_admin());
drop policy if exists "admins read purchases" on public.purchases;
create policy "admins read purchases" on public.purchases
  for select to authenticated using (public.is_store_admin());

revoke all on public.profiles, public.orders, public.order_items, public.purchases from anon, authenticated;
grant select on public.profiles to authenticated;
grant select on public.products to anon, authenticated;
grant insert, update, delete on public.products to authenticated;
grant select, update on public.orders to authenticated;
grant select on public.order_items to authenticated;
grant select on public.purchases to authenticated;

-- Único canal público para crear pedidos: valida los campos, vuelve a consultar precios
-- y bloquea filas de stock para evitar sobreventa. Nunca confía en el precio del navegador.
create or replace function public.place_order(
  p_customer_name text,
  p_customer_phone text,
  p_delivery_notes text,
  p_items jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_order_id uuid;
  v_item jsonb;
  v_product_id uuid;
  v_quantity integer;
  v_size text;
  v_name text;
  v_price numeric(12,2);
  v_stock integer;
  v_sizes text[];
  v_total numeric(12,2) := 0;
begin
  if p_customer_name is null or char_length(btrim(p_customer_name)) < 2 or char_length(btrim(p_customer_name)) > 100 or p_customer_name ~ '[<>[:cntrl:]]' then
    raise exception 'INVALID_CUSTOMER_NAME';
  end if;
  if p_customer_phone is null or char_length(btrim(p_customer_phone)) < 8 or char_length(btrim(p_customer_phone)) > 30
     or btrim(p_customer_phone) !~ '^[+0-9 ().-]+$'
     or char_length(regexp_replace(btrim(p_customer_phone), '[^0-9]', '', 'g')) not between 8 and 15 then
    raise exception 'INVALID_PHONE';
  end if;
  if p_delivery_notes is not null and char_length(p_delivery_notes) > 300 then
    raise exception 'INVALID_NOTES';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) < 1 or jsonb_array_length(p_items) > 20 then
    raise exception 'INVALID_ITEMS';
  end if;

  insert into public.orders (customer_name, customer_phone, delivery_notes, status, total)
  values (btrim(p_customer_name), btrim(p_customer_phone), coalesce(btrim(p_delivery_notes), ''), 'pendiente', 0)
  returning id into v_order_id;

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    begin
      v_product_id := (v_item->>'product_id')::uuid;
      v_quantity := (v_item->>'quantity')::integer;
    exception when others then
      raise exception 'INVALID_ITEM';
    end;
    v_size := coalesce(nullif(btrim(v_item->>'size'), ''), 'Único');
    if v_quantity is null or v_quantity < 1 or v_quantity > 10 or char_length(v_size) > 20 then
      raise exception 'INVALID_ITEM';
    end if;

    select p.name, p.price, p.stock, p.sizes into v_name, v_price, v_stock, v_sizes
      from public.products p where p.id = v_product_id and p.is_active = true for update;
    if not found then raise exception 'ITEM_UNAVAILABLE'; end if;
    if coalesce(array_length(v_sizes, 1), 0) = 0 then
      if v_size <> 'Único' then raise exception 'INVALID_SIZE'; end if;
    elsif not (v_size = any(v_sizes)) then
      raise exception 'INVALID_SIZE';
    end if;
    if v_stock < v_quantity then raise exception 'STOCK_CHANGED'; end if;

    update public.products set stock = stock - v_quantity where id = v_product_id;
    insert into public.order_items (order_id, product_id, product_name, size, quantity, unit_price)
      values (v_order_id, v_product_id, v_name, v_size, v_quantity, v_price);
    v_total := v_total + (v_price * v_quantity);
  end loop;

  update public.orders set total = v_total where id = v_order_id;
  return jsonb_build_object('order_id', v_order_id, 'total', v_total);
end;
$$;
revoke all on function public.place_order(text, text, text, jsonb) from public, authenticated;
grant execute on function public.place_order(text, text, text, jsonb) to anon, authenticated;

-- Cambiar el estado desde el panel con control de permisos y devolución de stock al cancelar.
create or replace function public.admin_update_order_status(p_order_id uuid, p_status text)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_current_status text;
begin
  if not public.is_store_admin() then raise exception 'NOT_ADMIN'; end if;
  if p_status not in ('pendiente', 'confirmado', 'preparando', 'listo', 'entregado', 'cancelado') then
    raise exception 'INVALID_STATUS';
  end if;
  select status into v_current_status from public.orders where id = p_order_id for update;
  if not found then raise exception 'ORDER_NOT_FOUND'; end if;
  if v_current_status in ('entregado', 'cancelado') then raise exception 'ORDER_FINALIZED'; end if;

  if p_status = 'cancelado' then
    update public.products p
      set stock = least(9999, p.stock + reserved.quantity)
      from (
        select oi.product_id, sum(oi.quantity)::integer as quantity
        from public.order_items oi
        where oi.order_id = p_order_id and oi.product_id is not null
        group by oi.product_id
      ) reserved
      where reserved.product_id = p.id;
  end if;
  update public.orders set status = p_status where id = p_order_id;
end;
$$;
revoke all on function public.admin_update_order_status(uuid, text) from public, anon;
grant execute on function public.admin_update_order_status(uuid, text) to authenticated;

-- Catálogo de ejemplo. Cambiá o eliminá estos artículos desde el panel de administración.
insert into public.products (name, description, category, audience, price, stock, image_url, sizes, color, featured, purchased_at)
select seed.* from (values
('Campera Siena', 'Abrigo liviano con interior suave y calce relajado. Ideal para media estación.', 'Abrigos', 'unisex', 68900, 7, 'https://images.pexels.com/photos/14330778/pexels-photo-14330778.jpeg?auto=compress&cs=tinysrgb&w=1000', array['S','M','L'], 'Arena', true, now()),
('Remera Esencial', 'Algodón pesado de tacto suave, corte recto y pensada para todos los días.', 'Remeras', 'unisex', 24900, 12, 'https://images.pexels.com/photos/6786614/pexels-photo-6786614.jpeg?auto=compress&cs=tinysrgb&w=1000', array['S','M','L','XL'], 'Blanco', true, now()),
('Mochila Urbana', 'Espacio para lo esencial, diseño simple y resistente para el día a día.', 'Accesorios', 'unisex', 54900, 5, 'https://images.pexels.com/photos/12477384/pexels-photo-12477384.jpeg?auto=compress&cs=tinysrgb&w=1000', array['Único'], 'Oliva', true, now()),
('Zapatillas Alba', 'Una silueta clásica y cómoda para acompañarte de la mañana a la noche.', 'Calzado', 'unisex', 79900, 4, 'https://images.pexels.com/photos/33353887/pexels-photo-33353887.jpeg?auto=compress&cs=tinysrgb&w=1000', array['36','37','38','39','40'], 'Coral', false, now()),
('Pantalón Nube', 'Tiro alto y caída fluida. Un básico que combina con todo.', 'Pantalones', 'mujer', 45900, 2, 'https://images.pexels.com/photos/14200504/pexels-photo-14200504.jpeg?auto=compress&cs=tinysrgb&w=1000', array['S','M','L'], 'Negro', false, now()),
('Buzo Monte', 'Frisa suave para los días frescos y las tardes largas.', 'Abrigos', 'hombre', 58900, 6, 'https://images.pexels.com/photos/5789010/pexels-photo-5789010.jpeg?auto=compress&cs=tinysrgb&w=1000', array['S','M','L','XL'], 'Tostado', true, now()),
('Gorra Brisa', 'Visera curva, hebilla regulable y onda relajada.', 'Accesorios', 'unisex', 18900, 9, 'https://images.pexels.com/photos/7562957/pexels-photo-7562957.jpeg?auto=compress&cs=tinysrgb&w=1000', array['Único'], 'Crudo', false, now()),
('Sandalias Costa', 'Livianas y versátiles para acompañar el verano.', 'Calzado', 'mujer', 32900, 0, 'https://images.pexels.com/photos/23692992/pexels-photo-23692992.jpeg?auto=compress&cs=tinysrgb&w=1000', array['37','38','39','40'], 'Suela', false, now()),
('Camisa Oliva', 'Textura natural, botones de madera y calce amplio. Para usar abierta o cerrada.', 'Camisas', 'hombre', 41900, 5, 'https://images.pexels.com/photos/17476810/pexels-photo-17476810.jpeg?auto=compress&cs=tinysrgb&w=1000', array['S','M','L'], 'Oliva', false, now() - interval '212 days'),
('Tote Mercado', 'Bolso amplio de lona para llevar un poco de todo.', 'Accesorios', 'unisex', 15900, 10, 'https://images.pexels.com/photos/17836626/pexels-photo-17836626.jpeg?auto=compress&cs=tinysrgb&w=1000', array['Único'], 'Natural', false, now()),
('Botitas Sur', 'Clásicas, cómodas y listas para caminar la ciudad.', 'Calzado', 'mujer', 89900, 1, 'https://images.pexels.com/photos/19750710/pexels-photo-19750710.jpeg?auto=compress&cs=tinysrgb&w=1000', array['36','37','38','39'], 'Marrón', false, now() - interval '248 days'),
('Chaleco Clara', 'Una capa liviana para sumar abrigo sin perder comodidad.', 'Abrigos', 'unisex', 52900, 2, 'https://images.pexels.com/photos/9904108/pexels-photo-9904108.jpeg?auto=compress&cs=tinysrgb&w=1000', array['S','M','L'], 'Crema', false, now()),
('Boxer Tierra', 'Boxer de algodón con elastano, cintura cómoda y calce libre.', 'Ropa interior', 'hombre', 14900, 8, 'https://images.pexels.com/photos/17459893/pexels-photo-17459893.jpeg?auto=compress&cs=tinysrgb&w=1000', array['S','M','L','XL'], 'Arena', false, now()),
('Bombachón Arena', 'Bombachón de algodón suave, tiro alto y terminaciones textiles.', 'Ropa interior', 'mujer', 18900, 6, 'https://images.pexels.com/photos/11010391/pexels-photo-11010391.jpeg?auto=compress&cs=tinysrgb&w=1000', array['S','M','L'], 'Tostado', false, now()),
('Pack Básico x3', 'Set de tres piezas lisas, cómodas y para usar todos los días.', 'Ropa interior', 'unisex', 29900, 4, 'https://images.pexels.com/photos/11010388/pexels-photo-11010388.jpeg?auto=compress&cs=tinysrgb&w=1000', array['S','M','L'], 'Crudo', false, now())
) as seed(name, description, category, audience, price, stock, image_url, sizes, color, featured, purchased_at)
where not exists (
  select 1 from public.products existing
  where existing.name = seed.name and existing.color = seed.color
);

update public.products
set size_guide_key = case
  when lower(category) = 'calzado' then 'calzado'
  when lower(category) = 'pantalones' then 'inferior'
  when lower(category) = 'ropa interior' then 'interior'
  when lower(category) in ('remeras', 'camisas', 'abrigos') then 'superior'
  when lower(category) = 'accesorios' then 'unico'
  else ''
end
where size_guide_key is null and category is not null;

-- Imágenes de productos: bucket público de lectura y escritura solo para admin.
-- El panel sube los archivos acá y guarda la URL pública en products.image_url.
insert into storage.buckets (id, name, public)
values ('product-images', 'product-images', true)
on conflict (id) do update set public = true;

drop policy if exists "product images public read" on storage.objects;
create policy "product images public read" on storage.objects
  for select to anon, authenticated using (bucket_id = 'product-images');

drop policy if exists "product images admin insert" on storage.objects;
create policy "product images admin insert" on storage.objects
  for insert to authenticated with check (bucket_id = 'product-images' and public.is_store_admin());

drop policy if exists "product images admin update" on storage.objects;
create policy "product images admin update" on storage.objects
  for update to authenticated using (bucket_id = 'product-images' and public.is_store_admin())
  with check (bucket_id = 'product-images' and public.is_store_admin());

drop policy if exists "product images admin delete" on storage.objects;
create policy "product images admin delete" on storage.objects
  for delete to authenticated using (bucket_id = 'product-images' and public.is_store_admin());

-- Registrar una compra: guarda el lote, suma stock y conserva la fecha del
-- stock más antiguo para que la alerta de +6 meses no se reinicie al reponer.
create or replace function public.register_purchase(
  p_product_id uuid,
  p_quantity integer,
  p_unit_cost numeric,
  p_supplier text,
  p_purchased_at timestamptz
)
returns public.products
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_product public.products;
  v_when timestamptz := coalesce(p_purchased_at, now());
begin
  if not public.is_store_admin() then raise exception 'NOT_ADMIN'; end if;
  if p_quantity is null or p_quantity < 1 or p_quantity > 9999 then
    raise exception 'INVALID_QUANTITY';
  end if;
  if p_unit_cost is not null and (p_unit_cost < 0 or p_unit_cost > 99999999) then
    raise exception 'INVALID_COST';
  end if;
  if p_supplier is not null and char_length(btrim(p_supplier)) > 80 then
    raise exception 'INVALID_SUPPLIER';
  end if;
  if v_when > now() + interval '1 day' or v_when < timestamptz '2000-01-01' then
    raise exception 'INVALID_DATE';
  end if;

  select * into v_product from public.products where id = p_product_id for update;
  if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;

  insert into public.purchases (product_id, product_name, quantity, unit_cost, supplier, purchased_at)
  values (p_product_id, v_product.name, p_quantity, p_unit_cost, coalesce(btrim(p_supplier), ''), v_when);

  update public.products
    set stock = least(9999, stock + p_quantity),
        purchased_at = case
          when stock > 0 and purchased_at is not null then least(purchased_at, v_when)
          else v_when
        end
    where id = p_product_id
    returning * into v_product;

  return v_product;
end;
$$;
revoke all on function public.register_purchase(uuid, integer, numeric, text, timestamptz) from public, anon;
grant execute on function public.register_purchase(uuid, integer, numeric, text, timestamptz) to authenticated;

-- Login alternativo con nombre de usuario (alias del correo del administrador).
alter table public.profiles add column if not exists username text;

create unique index if not exists profiles_username_lower_key
  on public.profiles (lower(username))
  where username is not null;

create or replace function public.resolve_admin_username(p_username text)
returns text
language sql
stable
security definer
set search_path = pg_catalog, public, auth
as $$
  select lower(u.email)
  from public.profiles p
  join auth.users u on u.id = p.user_id
  where p.role = 'admin'
    and p.username is not null
    and lower(btrim(p.username)) = lower(btrim(p_username))
  limit 1;
$$;

revoke all on function public.resolve_admin_username(text) from public;
grant execute on function public.resolve_admin_username(text) to anon, authenticated;
-- ---------------------------------------------------------------------------
-- Seguimiento de costos (lotes FIFO) incluido para instalaciones nuevas.
-- En bases existentes se aplica en dos pasos: add-cost-tracking-step1.sql y step2.sql.
-- ---------------------------------------------------------------------------
-- NyS: utilidad exacta con costo FIFO por lote. ASCII-only e idempotente.
-- Copia completa para supabase/schema.sql. En bases existentes se aplica
-- en dos pasos con los archivos add-cost-tracking-step1.sql y
-- add-cost-tracking-step2.sql.
create extension if not exists pgcrypto;

create table if not exists public.order_item_lots (
  id uuid primary key default gen_random_uuid(),
  order_item_id uuid not null references public.order_items(id) on delete cascade,
  purchase_id uuid references public.purchases(id) on delete set null,
  quantity integer not null check (quantity between 1 and 9999),
  unit_cost numeric(12,2) check (unit_cost is null or unit_cost >= 0),
  is_opening boolean not null default false,
  created_at timestamptz not null default now()
);

create index if not exists order_item_lots_order_item_idx on public.order_item_lots (order_item_id);

create index if not exists order_item_lots_purchase_idx on public.order_item_lots (purchase_id);

alter table public.order_item_lots enable row level security;

drop policy if exists "admins read order item lots" on public.order_item_lots;

create policy "admins read order item lots" on public.order_item_lots
  for select to authenticated using (public.is_store_admin());

revoke all on public.order_item_lots from anon, authenticated;

grant select on public.order_item_lots to authenticated;

alter table public.purchases add column if not exists remaining_quantity integer not null default 0;

alter table public.purchases add column if not exists is_opening boolean not null default false;

alter table public.purchases add column if not exists is_legacy boolean not null default true;

alter table public.products enable row level security;

update public.purchases set remaining_quantity = 0 where remaining_quantity is null;

alter table public.purchases alter column remaining_quantity set not null;

update public.purchases set remaining_quantity = 0 where is_legacy and remaining_quantity <> 0;

alter table public.purchases drop constraint if exists purchases_remaining_check;

alter table public.purchases add constraint purchases_remaining_check
  check (remaining_quantity between 0 and quantity);

insert into public.purchases
  (product_id, product_name, quantity, remaining_quantity, unit_cost, supplier, purchased_at, is_opening, is_legacy)
select p.id, p.name, p.stock, p.stock, null, 'Apertura',
       coalesce(p.purchased_at, p.created_at, now()), true, false
from public.products p
where p.stock > 0
  and not exists (
    select 1 from public.purchases o
    where o.is_opening and o.product_id = p.id
  );

create or replace function public.register_purchase(
  p_product_id uuid,
  p_quantity integer,
  p_unit_cost numeric,
  p_supplier text,
  p_purchased_at timestamptz
)
returns public.products
language plpgsql
security definer
set search_path = pg_catalog, public
as E'declare
  v_name text := null\073
  v_when timestamptz := coalesce(p_purchased_at, now())\073
begin
  if not public.is_store_admin() then raise exception \047NOT_ADMIN\047\073 end if\073
  if p_quantity is null or p_quantity < 1 or p_quantity > 9999 then
    raise exception \047INVALID_QUANTITY\047\073
  end if\073
  if p_unit_cost is not null and (p_unit_cost < 0 or p_unit_cost > 99999999) then
    raise exception \047INVALID_COST\047\073
  end if\073
  if p_supplier is not null and char_length(btrim(p_supplier)) > 80 then
    raise exception \047INVALID_SUPPLIER\047\073
  end if\073
  if v_when > now() + interval \0471 day\047 or v_when < timestamptz \0472000-01-01\047 then
    raise exception \047INVALID_DATE\047\073
  end if\073

  select name into v_name from public.products where id = p_product_id for update\073
  if not found then raise exception \047PRODUCT_NOT_FOUND\047\073 end if\073

  insert into public.purchases
    (product_id, product_name, quantity, remaining_quantity, unit_cost, supplier, purchased_at, is_opening, is_legacy)
  values
    (p_product_id, v_name, p_quantity, p_quantity, p_unit_cost,
     coalesce(btrim(p_supplier), \047\047), v_when, false, false)\073

  update public.products set stock = least(9999, stock + p_quantity), purchased_at = case when stock > 0 and purchased_at is not null then least(purchased_at, v_when) else v_when end where id = p_product_id\073

  return (select p from public.products p where p.id = p_product_id)\073
end\073';

revoke all on function public.register_purchase(uuid, integer, numeric, text, timestamptz) from public, anon;

grant execute on function public.register_purchase(uuid, integer, numeric, text, timestamptz) to authenticated;

create or replace function public.place_order(
  p_customer_name text,
  p_customer_phone text,
  p_delivery_notes text,
  p_items jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as E'declare
  v_order_id uuid := null\073
  v_order_item_id uuid := null\073
  v_item jsonb := null\073
  v_lot_id uuid := null\073
  v_lot_remaining integer := null\073
  v_lot_cost numeric(12,2) := null\073
  v_lot_opening boolean := null\073
  v_product_id uuid := null\073
  v_quantity integer := null\073
  v_left integer := null\073
  v_take integer := null\073
  v_size text := null\073
  v_name text := null\073
  v_price numeric(12,2) := null\073
  v_stock integer := null\073
  v_sizes text[] := null\073
  v_total numeric(12,2) := 0\073
begin
  if p_customer_name is null or char_length(btrim(p_customer_name)) < 2 or char_length(btrim(p_customer_name)) > 100 or p_customer_name ~ \047[<>[:cntrl:]]\047 then
    raise exception \047INVALID_CUSTOMER_NAME\047\073
  end if\073
  if p_customer_phone is null or char_length(btrim(p_customer_phone)) < 8 or char_length(btrim(p_customer_phone)) > 30
     or btrim(p_customer_phone) !~ \047^[+0-9 ().-]+$\047
     or char_length(regexp_replace(btrim(p_customer_phone), \047[^0-9]\047, \047\047, \047g\047)) not between 8 and 15 then
    raise exception \047INVALID_PHONE\047\073
  end if\073
  if p_delivery_notes is not null and char_length(p_delivery_notes) > 300 then
    raise exception \047INVALID_NOTES\047\073
  end if\073
  if p_items is null or jsonb_typeof(p_items) <> \047array\047 or jsonb_array_length(p_items) < 1 or jsonb_array_length(p_items) > 20 then
    raise exception \047INVALID_ITEMS\047\073
  end if\073

  insert into public.orders (customer_name, customer_phone, delivery_notes, status, total)
  values (btrim(p_customer_name), btrim(p_customer_phone), coalesce(btrim(p_delivery_notes), \047\047), \047pendiente\047, 0)
  returning id into v_order_id\073

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    begin
      v_product_id := (v_item->>\047product_id\047)::uuid\073
      v_quantity := (v_item->>\047quantity\047)::integer\073
    exception when others then
      raise exception \047INVALID_ITEM\047\073
    end\073
    v_size := coalesce(nullif(btrim(v_item->>\047size\047), \047\047), (chr(217) || \047nico\047))\073
    if v_quantity is null or v_quantity < 1 or v_quantity > 10 or char_length(v_size) > 20 then
      raise exception \047INVALID_ITEM\047\073
    end if\073

    select p.name, p.price, p.stock, p.sizes into v_name, v_price, v_stock, v_sizes
      from public.products p where p.id = v_product_id and p.is_active = true for update\073
    if not found then raise exception \047ITEM_UNAVAILABLE\047\073 end if\073
    if coalesce(array_length(v_sizes, 1), 0) = 0 then
      if v_size <> (chr(217) || \047nico\047) then raise exception \047INVALID_SIZE\047\073 end if\073
    elsif not (v_size = any(v_sizes)) then
      raise exception \047INVALID_SIZE\047\073
    end if\073
    if v_stock < v_quantity then raise exception \047STOCK_CHANGED\047\073 end if\073

    insert into public.order_items (order_id, product_id, product_name, size, quantity, unit_price)
      values (v_order_id, v_product_id, v_name, v_size, v_quantity, v_price)
      returning id into v_order_item_id\073

    v_left := v_quantity\073
    for v_lot_id, v_lot_remaining, v_lot_cost, v_lot_opening in
      select id, remaining_quantity, unit_cost, is_opening
      from public.purchases
      where product_id = v_product_id and remaining_quantity > 0
      order by is_opening desc, purchased_at asc, created_at asc, id asc
      for update
    loop
      exit when v_left < 1\073
      v_take := least(v_left, v_lot_remaining)\073
      insert into public.order_item_lots (order_item_id, purchase_id, quantity, unit_cost, is_opening)
        values (v_order_item_id, v_lot_id, v_take, v_lot_cost, v_lot_opening)\073
      update public.purchases set remaining_quantity = remaining_quantity - v_take where id = v_lot_id\073
      v_left := v_left - v_take\073
    end loop\073

    if v_left > 0 then
      insert into public.order_item_lots (order_item_id, purchase_id, quantity, unit_cost, is_opening)
        values (v_order_item_id, null, v_left, null, true)\073
    end if\073

    update public.products set stock = stock - v_quantity where id = v_product_id\073
    v_total := v_total + (v_price * v_quantity)\073
  end loop\073

  update public.orders set total = v_total where id = v_order_id\073
  return jsonb_build_object(\047order_id\047, v_order_id, \047total\047, v_total)\073
end\073';

revoke all on function public.place_order(text, text, text, jsonb) from public, authenticated;

grant execute on function public.place_order(text, text, text, jsonb) to anon, authenticated;

create or replace function public.admin_update_order_status(p_order_id uuid, p_status text)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as E'declare
  v_current_status text := null\073
  v_lot_purchase_id uuid := null\073
  v_lot_quantity integer := null\073
begin
  if not public.is_store_admin() then raise exception \047NOT_ADMIN\047\073 end if\073
  if p_status not in (\047pendiente\047, \047confirmado\047, \047preparando\047, \047listo\047, \047entregado\047, \047cancelado\047) then
    raise exception \047INVALID_STATUS\047\073
  end if\073
  select status into v_current_status from public.orders where id = p_order_id for update\073
  if not found then raise exception \047ORDER_NOT_FOUND\047\073 end if\073
  if v_current_status in (\047entregado\047, \047cancelado\047) then raise exception \047ORDER_FINALIZED\047\073 end if\073

  if p_status = \047cancelado\047 then
    update public.products p set stock = least(9999, p.stock + reserved.quantity) from (select oi.product_id, sum(oi.quantity)::integer as quantity from public.order_items oi where oi.order_id = p_order_id and oi.product_id is not null group by oi.product_id) reserved where reserved.product_id = p.id\073

    for v_lot_purchase_id, v_lot_quantity in
      select oil.purchase_id, oil.quantity
      from public.order_item_lots oil
      join public.order_items oi on oi.id = oil.order_item_id
      where oi.order_id = p_order_id and oil.purchase_id is not null
      for update
    loop
      update public.purchases set remaining_quantity = least(quantity, remaining_quantity + v_lot_quantity) where id = v_lot_purchase_id\073
    end loop\073
  end if\073
  update public.orders set status = p_status where id = p_order_id\073
end\073';

revoke all on function public.admin_update_order_status(uuid, text) from public, anon;

grant execute on function public.admin_update_order_status(uuid, text) to authenticated;

-- ---------------------------------------------------------------------------
-- Stock por talle, costo por talle y publicacion con costo (instalaciones nuevas).
-- Copia sincronizada de supabase/add-size-cost-gate.sql.
-- ---------------------------------------------------------------------------
-- NyS: stock por talle, costo por talle y publicacion con costo.
-- ASCII-only e idempotente. Ejecutar con "Run without RLS".
-- Los cuerpos usan as E'...' con punto y coma codificado como \073 para que el
-- splitter del SQL Editor no corte las funciones.

create extension if not exists pgcrypto;

-- Un borrador puede tener precio 0; al publicar se exige precio > 0.
alter table public.products drop constraint if exists products_price_check;
alter table public.products add constraint products_price_check check (price >= 0);
alter table public.products alter column is_active set default false;

create table if not exists public.product_sizes (
  product_id uuid not null references public.products(id) on delete cascade,
  size text not null check (char_length(btrim(size)) between 1 and 20),
  stock integer not null default 0 check (stock between 0 and 9999),
  purchased_at timestamptz,
  primary key (product_id, size)
);

create index if not exists product_sizes_product_idx on public.product_sizes (product_id);

alter table public.product_sizes enable row level security;

drop policy if exists "public can read available product sizes" on public.product_sizes;
create policy "public can read available product sizes" on public.product_sizes
  for select to anon, authenticated
  using (
    exists (
      select 1 from public.products p
      where p.id = product_id and p.is_active = true
    )
  );

drop policy if exists "admins manage product sizes" on public.product_sizes;
create policy "admins manage product sizes" on public.product_sizes
  for all to authenticated using (public.is_store_admin()) with check (public.is_store_admin());

revoke all on public.product_sizes from anon, authenticated;
grant select on public.product_sizes to anon, authenticated;
grant insert, update, delete on public.product_sizes to authenticated;

alter table public.purchases add column if not exists size text not null default (chr(217) || 'nico');
alter table public.purchases drop constraint if exists purchases_size_check;
alter table public.purchases add constraint purchases_size_check
  check (char_length(btrim(size)) between 1 and 20);

-- Backfill: cada producto conserva su stock total en el primer talle conocido
-- y el resto de los talles arrancan en 0. Carga las compras reales para
-- distribuir el stock por talle.
insert into public.product_sizes (product_id, size, stock, purchased_at)
select p.id, coalesce(p.sizes[1], chr(217) || 'nico'), p.stock,
       coalesce(p.purchased_at, p.created_at, now())
from public.products p
where not exists (
  select 1 from public.product_sizes ps where ps.product_id = p.id
);

insert into public.product_sizes (product_id, size, stock, purchased_at)
select p.id, s.size, 0, coalesce(p.purchased_at, p.created_at, now())
from public.products p
cross join unnest(p.sizes) as s(size)
where not exists (
  select 1 from public.product_sizes ps
  where ps.product_id = p.id and ps.size = s.size
);

-- Compras historicas de un solo talle: se etiquetan con ese talle.
update public.purchases pu
set size = coalesce((
  select ps.size from public.product_sizes ps
  where ps.product_id = pu.product_id and ps.stock > 0
  order by ps.stock desc limit 1
), chr(217) || 'nico')
where pu.product_id is not null
  and pu.size = (chr(217) || 'nico')
  and exists (
    select 1 from public.products p
    where p.id = pu.product_id and coalesce(array_length(p.sizes, 1), 0) = 1
  );

-- Los lotes de apertura viejos quedan consumidos y se recrean por talle.
update public.purchases
set remaining_quantity = 0, is_legacy = true
where is_opening and product_id is not null;

insert into public.purchases
  (product_id, product_name, size, quantity, remaining_quantity, unit_cost,
   supplier, purchased_at, is_opening, is_legacy)
select ps.product_id, p.name, ps.size, ps.stock, ps.stock, null, 'Apertura',
       coalesce(ps.purchased_at, p.purchased_at, p.created_at, now()), true, false
from public.product_sizes ps
join public.products p on p.id = ps.product_id
where ps.stock > 0
  and not exists (
    select 1 from public.purchases o
    where o.is_opening and o.product_id = ps.product_id and o.size = ps.size
  );

create or replace function public.sync_product_stock_from_sizes()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as E'declare
  v_product_id uuid := coalesce(NEW.product_id, OLD.product_id)\073
  v_total integer := 0\073
  v_oldest timestamptz := null\073
begin
  select coalesce(sum(stock), 0)::integer into v_total
    from public.product_sizes where product_id = v_product_id\073
  select min(purchased_at) into v_oldest
    from public.product_sizes where product_id = v_product_id and stock > 0\073
  update public.products
     set stock = least(9999, v_total),
         purchased_at = coalesce(v_oldest, purchased_at, now())
   where id = v_product_id\073
  return null\073
end\073';

drop trigger if exists products_sync_stock_from_sizes on public.product_sizes;
create trigger products_sync_stock_from_sizes
after insert or update or delete on public.product_sizes
for each row execute function public.sync_product_stock_from_sizes();

create or replace function public.validate_product_publication()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as E'declare
  v_missing_cost integer := 0\073
  v_with_stock integer := 0\073
begin
  if TG_OP = \047INSERT\047 then
    if coalesce(NEW.is_active, false) then
      if NEW.price is null or NEW.price <= 0 then
        raise exception \047PUBLISH_REQUIRES_PRICE\047\073
      end if\073
      select count(*) into v_with_stock from public.product_sizes
        where product_id = NEW.id and stock > 0\073
      if v_with_stock < 1 then raise exception \047PUBLISH_REQUIRES_STOCK\047\073 end if\073
      select count(*) into v_missing_cost from public.product_sizes ps
        where ps.product_id = NEW.id and ps.stock > 0
          and not exists (
            select 1 from public.purchases pu
            where pu.product_id = NEW.id and pu.size = ps.size
              and pu.is_opening = false and pu.unit_cost is not null
              and pu.remaining_quantity > 0
          )\073
      if v_missing_cost > 0 then raise exception \047PUBLISH_REQUIRES_COST\047\073 end if\073
    end if\073
    return NEW\073
  end if\073

  if coalesce(OLD.is_active, false) = false and coalesce(NEW.is_active, false) = true then
    if NEW.price is null or NEW.price <= 0 then
      raise exception \047PUBLISH_REQUIRES_PRICE\047\073
    end if\073
    select count(*) into v_with_stock from public.product_sizes
      where product_id = NEW.id and stock > 0\073
    if v_with_stock < 1 then raise exception \047PUBLISH_REQUIRES_STOCK\047\073 end if\073
    select count(*) into v_missing_cost from public.product_sizes ps
      where ps.product_id = NEW.id and ps.stock > 0
        and not exists (
          select 1 from public.purchases pu
          where pu.product_id = NEW.id and pu.size = ps.size
            and pu.is_opening = false and pu.unit_cost is not null
            and pu.remaining_quantity > 0
        )\073
    if v_missing_cost > 0 then raise exception \047PUBLISH_REQUIRES_COST\047\073 end if\073
  end if\073
  return NEW\073
end\073';

drop trigger if exists products_publication_gate on public.products;
create trigger products_publication_gate
before insert or update of is_active, price on public.products
for each row execute function public.validate_product_publication();

create or replace function public.register_purchase(
  p_product_id uuid,
  p_size text,
  p_quantity integer,
  p_unit_cost numeric,
  p_supplier text,
  p_purchased_at timestamptz
)
returns public.products
language plpgsql
security definer
set search_path = pg_catalog, public
as E'declare
  v_name text := null\073
  v_size text := null\073
  v_sizes text[] := null\073
  v_when timestamptz := coalesce(p_purchased_at, now())\073
begin
  if not public.is_store_admin() then raise exception \047NOT_ADMIN\047\073 end if\073
  if p_size is null or char_length(btrim(p_size)) < 1 or char_length(btrim(p_size)) > 20 then
    raise exception \047INVALID_SIZE\047\073
  end if\073
  v_size := btrim(p_size)\073
  if p_quantity is null or p_quantity < 1 or p_quantity > 9999 then
    raise exception \047INVALID_QUANTITY\047\073
  end if\073
  if p_unit_cost is null or p_unit_cost < 0 or p_unit_cost > 99999999 then
    raise exception \047INVALID_COST\047\073
  end if\073
  if p_supplier is not null and char_length(btrim(p_supplier)) > 80 then
    raise exception \047INVALID_SUPPLIER\047\073
  end if\073
  if v_when > now() + interval \0471 day\047 or v_when < timestamptz \0472000-01-01\047 then
    raise exception \047INVALID_DATE\047\073
  end if\073

  select name, sizes into v_name, v_sizes
    from public.products where id = p_product_id for update\073
  if not found then raise exception \047PRODUCT_NOT_FOUND\047\073 end if\073
  if coalesce(array_length(v_sizes, 1), 0) = 0 then
    if v_size <> (chr(217) || \047nico\047) then raise exception \047INVALID_SIZE\047\073 end if\073
  elsif not (v_size = any(v_sizes)) then
    raise exception \047INVALID_SIZE\047\073
  end if\073

  insert into public.product_sizes (product_id, size, stock, purchased_at)
  values (p_product_id, v_size, 0, null)
  on conflict (product_id, size) do nothing\073

  insert into public.purchases
    (product_id, product_name, size, quantity, remaining_quantity, unit_cost,
     supplier, purchased_at, is_opening, is_legacy)
  values
    (p_product_id, v_name, v_size, p_quantity, p_quantity, p_unit_cost,
     coalesce(btrim(p_supplier), \047\047), v_when, false, false)\073

  update public.product_sizes
     set stock = least(9999, stock + p_quantity),
         purchased_at = case
           when stock > 0 and purchased_at is not null then least(purchased_at, v_when)
           else v_when
         end
   where product_id = p_product_id and size = v_size\073

  return (select p from public.products p where p.id = p_product_id)\073
end\073';

revoke all on function public.register_purchase(uuid, text, integer, numeric, text, timestamptz) from public, anon;
grant execute on function public.register_purchase(uuid, text, integer, numeric, text, timestamptz) to authenticated;

create or replace function public.place_order(
  p_customer_name text,
  p_customer_phone text,
  p_delivery_notes text,
  p_items jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as E'declare
  v_order_id uuid := null\073
  v_order_item_id uuid := null\073
  v_item jsonb := null\073
  v_lot_id uuid := null\073
  v_lot_remaining integer := null\073
  v_lot_cost numeric(12,2) := null\073
  v_lot_opening boolean := null\073
  v_product_id uuid := null\073
  v_quantity integer := null\073
  v_left integer := null\073
  v_take integer := null\073
  v_size text := null\073
  v_size_stock integer := null\073
  v_name text := null\073
  v_price numeric(12,2) := null\073
  v_sizes text[] := null\073
  v_total numeric(12,2) := 0\073
begin
  if p_customer_name is null or char_length(btrim(p_customer_name)) < 2 or char_length(btrim(p_customer_name)) > 100 or p_customer_name ~ \047[<>[:cntrl:]]\047 then
    raise exception \047INVALID_CUSTOMER_NAME\047\073
  end if\073
  if p_customer_phone is null or char_length(btrim(p_customer_phone)) < 8 or char_length(btrim(p_customer_phone)) > 30
     or btrim(p_customer_phone) !~ \047^[+0-9 ().-]+$\047
     or char_length(regexp_replace(btrim(p_customer_phone), \047[^0-9]\047, \047\047, \047g\047)) not between 8 and 15 then
    raise exception \047INVALID_PHONE\047\073
  end if\073
  if p_delivery_notes is not null and char_length(p_delivery_notes) > 300 then
    raise exception \047INVALID_NOTES\047\073
  end if\073
  if p_items is null or jsonb_typeof(p_items) <> \047array\047 or jsonb_array_length(p_items) < 1 or jsonb_array_length(p_items) > 20 then
    raise exception \047INVALID_ITEMS\047\073
  end if\073

  insert into public.orders (customer_name, customer_phone, delivery_notes, status, total)
  values (btrim(p_customer_name), btrim(p_customer_phone), coalesce(btrim(p_delivery_notes), \047\047), \047pendiente\047, 0)
  returning id into v_order_id\073

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    begin
      v_product_id := (v_item->>\047product_id\047)::uuid\073
      v_quantity := (v_item->>\047quantity\047)::integer\073
    exception when others then
      raise exception \047INVALID_ITEM\047\073
    end\073
    v_size := coalesce(nullif(btrim(v_item->>\047size\047), \047\047), (chr(217) || \047nico\047))\073
    if v_quantity is null or v_quantity < 1 or v_quantity > 10 or char_length(v_size) > 20 then
      raise exception \047INVALID_ITEM\047\073
    end if\073

    select p.name, p.price, p.sizes into v_name, v_price, v_sizes
      from public.products p where p.id = v_product_id and p.is_active = true for update\073
    if not found then raise exception \047ITEM_UNAVAILABLE\047\073 end if\073
    if coalesce(array_length(v_sizes, 1), 0) = 0 then
      if v_size <> (chr(217) || \047nico\047) then raise exception \047INVALID_SIZE\047\073 end if\073
    elsif not (v_size = any(v_sizes)) then
      raise exception \047INVALID_SIZE\047\073
    end if\073

    select stock into v_size_stock from public.product_sizes
      where product_id = v_product_id and size = v_size for update\073
    if not found then raise exception \047INVALID_SIZE\047\073 end if\073
    if v_size_stock < v_quantity then raise exception \047STOCK_CHANGED\047\073 end if\073

    insert into public.order_items (order_id, product_id, product_name, size, quantity, unit_price)
      values (v_order_id, v_product_id, v_name, v_size, v_quantity, v_price)
      returning id into v_order_item_id\073

    v_left := v_quantity\073
    for v_lot_id, v_lot_remaining, v_lot_cost, v_lot_opening in
      select id, remaining_quantity, unit_cost, is_opening
      from public.purchases
      where product_id = v_product_id and size = v_size and remaining_quantity > 0
      order by is_opening desc, purchased_at asc, created_at asc, id asc
      for update
    loop
      exit when v_left < 1\073
      v_take := least(v_left, v_lot_remaining)\073
      insert into public.order_item_lots (order_item_id, purchase_id, quantity, unit_cost, is_opening)
        values (v_order_item_id, v_lot_id, v_take, v_lot_cost, v_lot_opening)\073
      update public.purchases set remaining_quantity = remaining_quantity - v_take where id = v_lot_id\073
      v_left := v_left - v_take\073
    end loop\073

    if v_left > 0 then
      insert into public.order_item_lots (order_item_id, purchase_id, quantity, unit_cost, is_opening)
        values (v_order_item_id, null, v_left, null, true)\073
    end if\073

    update public.product_sizes set stock = stock - v_quantity
      where product_id = v_product_id and size = v_size\073
    v_total := v_total + (v_price * v_quantity)\073
  end loop\073

  update public.orders set total = v_total where id = v_order_id\073
  return jsonb_build_object(\047order_id\047, v_order_id, \047total\047, v_total)\073
end\073';

revoke all on function public.place_order(text, text, text, jsonb) from public, authenticated;
grant execute on function public.place_order(text, text, text, jsonb) to anon, authenticated;

create or replace function public.admin_update_order_status(p_order_id uuid, p_status text)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as E'declare
  v_current_status text := null\073
  v_lot_purchase_id uuid := null\073
  v_lot_quantity integer := null\073
  v_product_id uuid := null\073
  v_size text := null\073
  v_quantity integer := null\073
begin
  if not public.is_store_admin() then raise exception \047NOT_ADMIN\047\073 end if\073
  if p_status not in (\047pendiente\047, \047confirmado\047, \047preparando\047, \047listo\047, \047entregado\047, \047cancelado\047) then
    raise exception \047INVALID_STATUS\047\073
  end if\073
  select status into v_current_status from public.orders where id = p_order_id for update\073
  if not found then raise exception \047ORDER_NOT_FOUND\047\073 end if\073
  if v_current_status in (\047entregado\047, \047cancelado\047) then raise exception \047ORDER_FINALIZED\047\073 end if\073

  if p_status = \047cancelado\047 then
    for v_product_id, v_size, v_quantity in
      select oi.product_id, oi.size, sum(oi.quantity)::integer
      from public.order_items oi
      where oi.order_id = p_order_id and oi.product_id is not null
      group by oi.product_id, oi.size
    loop
      insert into public.product_sizes (product_id, size, stock, purchased_at)
        values (v_product_id, v_size, 0, now())
        on conflict (product_id, size) do nothing\073
      update public.product_sizes
         set stock = least(9999, stock + v_quantity)
       where product_id = v_product_id and size = v_size\073
    end loop\073

    for v_lot_purchase_id, v_lot_quantity in
      select oil.purchase_id, oil.quantity
      from public.order_item_lots oil
      join public.order_items oi on oi.id = oil.order_item_id
      where oi.order_id = p_order_id and oil.purchase_id is not null
      for update
    loop
      update public.purchases set remaining_quantity = least(quantity, remaining_quantity + v_lot_quantity) where id = v_lot_purchase_id\073
    end loop\073
  end if\073
  update public.orders set status = p_status where id = p_order_id\073
end\073';

revoke all on function public.admin_update_order_status(uuid, text) from public, anon;
grant execute on function public.admin_update_order_status(uuid, text) to authenticated;

-- Convierte el stock de apertura de un talle en un lote con costo, sin sumar
-- unidades. Se usa para regularizar articulos que ya estaban en el catalogo.
create or replace function public.regularize_size_cost(
  p_product_id uuid,
  p_size text,
  p_unit_cost numeric,
  p_supplier text,
  p_purchased_at timestamptz
)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public
as E'declare
  v_size text := null;
  v_when timestamptz := coalesce(p_purchased_at, now());
  v_updated integer := 0;
  v_stock integer := 0;
begin
  if not public.is_store_admin() then raise exception using message = \047NOT_ADMIN\047; end if;
  if p_size is null or char_length(btrim(p_size)) < 1 or char_length(btrim(p_size)) > 20 then
    raise exception using message = \047INVALID_SIZE\047;
  end if;
  v_size := btrim(p_size);
  if p_unit_cost is null or p_unit_cost < 0 or p_unit_cost > 99999999 then
    raise exception using message = \047INVALID_COST\047;
  end if;
  if p_supplier is not null and char_length(btrim(p_supplier)) > 80 then
    raise exception using message = \047INVALID_SUPPLIER\047;
  end if;
  if v_when > now() + make_interval(days => 1) or v_when < make_date(2000,1,1)::timestamptz then
    raise exception using message = \047INVALID_DATE\047;
  end if;

  select stock into v_stock
    from public.product_sizes
   where product_id = p_product_id and size = v_size;
  if not found then raise exception using message = \047NO_OPENING_STOCK\047; end if;
  if v_stock < 1 then raise exception using message = \047NO_OPENING_STOCK\047; end if;

  update public.purchases
     set unit_cost = p_unit_cost,
         is_opening = false,
         is_legacy = false,
         supplier = coalesce(nullif(btrim(p_supplier), \047\047), supplier),
         purchased_at = v_when
   where product_id = p_product_id and size = v_size
     and is_opening = true and remaining_quantity > 0;
  get diagnostics v_updated = row_count;

  if v_updated < 1 then
    insert into public.purchases
      (product_id, product_name, size, quantity, remaining_quantity, unit_cost,
       supplier, purchased_at, is_opening, is_legacy)
    select ps.product_id, p.name, ps.size, ps.stock, ps.stock, p_unit_cost,
           coalesce(nullif(btrim(p_supplier), \047\047), \047\047), v_when, false, false
      from public.product_sizes ps
      join public.products p on p.id = ps.product_id
     where ps.product_id = p_product_id and ps.size = v_size;
  end if;

  update public.product_sizes
     set purchased_at = v_when
   where product_id = p_product_id and size = v_size and stock > 0;
end;';
revoke all on function public.regularize_size_cost(uuid, text, numeric, text, timestamptz) from public, anon;
grant execute on function public.regularize_size_cost(uuid, text, numeric, text, timestamptz) to authenticated;