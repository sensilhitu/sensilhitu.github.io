-- =========================================================
-- SENSILHITU · Base de datos (pegar entera en SQL Editor > Run)
-- =========================================================

-- 1. Tablas -------------------------------------------------
create table if not exists clases (
  id uuid primary key default gen_random_uuid(),
  nombre text not null,
  profesor uuid not null default auth.uid() references auth.users(id) on delete cascade,
  creada timestamptz not null default now()
);

create table if not exists alumnos (
  id uuid primary key default gen_random_uuid(),
  clase_id uuid not null references clases(id) on delete cascade,
  apodo text not null check (char_length(apodo) between 2 and 20),
  codigo text not null unique,
  creado timestamptz not null default now(),
  unique (clase_id, apodo)
);

create table if not exists retos (
  id bigint generated always as identity primary key,
  alumno_id uuid not null references alumnos(id) on delete cascade,
  dia date not null,
  puntos int not null check (puntos between 0 and 800),
  marcas jsonb,
  creado timestamptz not null default now(),
  unique (alumno_id, dia)
);

-- 2. Seguridad: nadie toca las tablas salvo el profesor dueño
alter table clases  enable row level security;
alter table alumnos enable row level security;
alter table retos   enable row level security;

drop policy if exists "profe clases" on clases;
create policy "profe clases" on clases for all to authenticated
  using (profesor = auth.uid()) with check (profesor = auth.uid());

drop policy if exists "profe alumnos" on alumnos;
create policy "profe alumnos" on alumnos for all to authenticated
  using (clase_id in (select id from clases where profesor = auth.uid()))
  with check (clase_id in (select id from clases where profesor = auth.uid()));

drop policy if exists "profe retos" on retos;
create policy "profe retos" on retos for select to authenticated
  using (alumno_id in (select a.id from alumnos a join clases c on c.id = a.clase_id where c.profesor = auth.uid()));

drop policy if exists "profe borra retos" on retos;
create policy "profe borra retos" on retos for delete to authenticated
  using (alumno_id in (select a.id from alumnos a join clases c on c.id = a.clase_id where c.profesor = auth.uid()));

-- 3. Funciones para los alumnos (solo con su código personal)
create or replace function hoy_madrid() returns date
language sql stable as $$ select (now() at time zone 'Europe/Madrid')::date $$;

create or replace function alumno_entrar(p_codigo text)
returns json language plpgsql security definer set search_path = public as $$
declare r record;
begin
  select a.id, a.apodo, c.nombre as clase into r
  from alumnos a join clases c on c.id = a.clase_id
  where a.codigo = upper(trim(p_codigo));
  if not found then return null; end if;
  return json_build_object('apodo', r.apodo, 'clase', r.clase);
end $$;

create or replace function reto_enviar(p_codigo text, p_puntos int, p_marcas jsonb)
returns json language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  select id into v_id from alumnos where codigo = upper(trim(p_codigo));
  if v_id is null then return json_build_object('ok', false, 'error', 'codigo'); end if;
  insert into retos (alumno_id, dia, puntos, marcas)
  values (v_id, hoy_madrid(), greatest(0, least(800, p_puntos)), p_marcas)
  on conflict (alumno_id, dia) do nothing;
  return json_build_object('ok', true);
end $$;

create or replace function ranking(p_codigo text)
returns json language plpgsql security definer set search_path = public as $$
declare v_clase uuid;
begin
  select clase_id into v_clase from alumnos where codigo = upper(trim(p_codigo));
  if v_clase is null then return null; end if;
  return json_build_object(
    'hoy', coalesce((select json_agg(x) from (
        select a.apodo, r.puntos from retos r join alumnos a on a.id = r.alumno_id
        where a.clase_id = v_clase and r.dia = hoy_madrid()
        order by r.puntos desc, r.creado asc) x), '[]'::json),
    'general', coalesce((select json_agg(x) from (
        select a.apodo, coalesce(sum(r.puntos),0)::int as puntos, count(r.id)::int as retos
        from alumnos a left join retos r on r.alumno_id = a.id
        where a.clase_id = v_clase
        group by a.apodo order by 2 desc, 1) x), '[]'::json)
  );
end $$;

revoke all on function alumno_entrar(text), reto_enviar(text,int,jsonb), ranking(text) from public;
grant execute on function alumno_entrar(text), reto_enviar(text,int,jsonb), ranking(text), hoy_madrid() to anon, authenticated;

grant select, insert, update, delete on clases, alumnos to authenticated;
grant select, delete on retos to authenticated;
