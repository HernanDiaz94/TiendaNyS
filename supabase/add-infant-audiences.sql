-- NyS: ampliar el publico del catalogo con ninos, ninas y bebes.
-- ASCII-only. Ejecutar en el SQL Editor con "Run without RLS".
-- Idempotente: se puede correr mas de una vez.
-- Los valores se guardan sin acento (nino / nina / bebe); la interfaz
-- muestra "Niños", "Niñas" y "Bebés".

alter table public.products drop constraint if exists products_audience_check;
alter table public.products
  add constraint products_audience_check
  check (audience in ('unisex', 'hombre', 'mujer', 'nino', 'nina', 'bebe'));

-- Verificacion: debe mostrar los seis valores permitidos.
select conname, pg_get_constraintdef(oid) as definition
  from pg_constraint
 where conname = 'products_audience_check';
