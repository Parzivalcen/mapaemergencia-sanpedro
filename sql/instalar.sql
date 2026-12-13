-- MAPA DE EMERGENCIA · Gran Asunción — instalación completa de la base (v2.1)
-- Supabase → SQL Editor → pegar todo → Run (en un proyecto nuevo).
-- Junta el esquema original y todas las actualizaciones hasta la v2.0.
-- Las versiones anteriores, paso a paso, quedan en el historial de GitHub.
-- Requiere las extensiones pg_cron y PostGIS, que Supabase trae incluidas.

-- ================= Esquema base =================
-- =====================================================================
--  Semáforo de barrios · Asunción — base de datos (Supabase / Postgres)
--  Pegá TODO este archivo en Supabase → SQL Editor → New query → Run
-- =====================================================================

-- 1) Tabla de reportes (anónimos)
create table if not exists public.reportes (
  id          bigint generated always as identity primary key,
  created_at  timestamptz not null default now(),
  device_id   text not null check (char_length(device_id) between 8 and 64),
  lat         double precision not null check (lat between -24.1678 and -23.8720),
  lng         double precision not null check (lng between -57.1650 and -56.6874),
  barrio_id   text check (barrio_id is null or barrio_id ~ '^[0-9]{7,8}$'),
  luz         boolean not null,
  agua        boolean not null,
  senal       boolean not null,              -- true si tiene algo de señal (buena o intermitente)
  senal_nivel smallint not null check (senal_nivel between 0 and 2), -- 0 sin señal · 1 intermitente/débil · 2 buena
  operadora   text not null check (operadora in ('Tigo','Personal','Claro')),
  nota        text check (nota is null or char_length(nota) <= 140),
  sin_luz_desde timestamptz,             -- inicio del corte general si sigue sin luz desde entonces
  recorte     boolean not null default false,  -- volvió la luz y se cortó otra vez
  arbol       smallint check (arbol between 0 and 4)  -- árbol caído: 0 no · 1 vereda · 2 un carril · 3 corta el paso · 4 sobre cables
);
alter table public.reportes add column if not exists sin_luz_desde timestamptz;
alter table public.reportes add column if not exists recorte boolean not null default false;
alter table public.reportes add column if not exists arbol smallint check (arbol between 0 and 4);
create index if not exists reportes_created_idx on public.reportes (created_at desc);
create index if not exists reportes_device_idx  on public.reportes (device_id, created_at desc);

-- 2) Antiabuso: 1 reporte por minuto por dispositivo, hora del servidor,
--    y ubicación redondeada a ~100 m (privacidad)
create or replace function public.reportes_antes_de_insertar()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (select count(*) from public.reportes where created_at > now() - interval '1 minute') > 400 then
    raise exception 'Demasiados reportes en este momento, probá en un minuto';
  end if;
  if exists (select 1 from public.reportes
             where device_id = new.device_id and created_at > now() - interval '1 minute') then
    raise exception 'Esperá un par de minutos antes de volver a reportar';
  end if;
  new.created_at := now();
  new.senal := new.senal_nivel > 0;
  if new.luz then new.sin_luz_desde := null; new.recorte := false;
  elsif new.sin_luz_desde > now() then new.sin_luz_desde := now();
  elsif new.sin_luz_desde < now() - interval '60 days' then new.sin_luz_desde := null;
  end if;
  new.lat := round(new.lat::numeric, 3);
  new.lng := round(new.lng::numeric, 3);
  new.nota := nullif(btrim(new.nota), '');
  return new;
end $$;
drop trigger if exists reportes_bi on public.reportes;
create trigger reportes_bi before insert on public.reportes
  for each row execute function public.reportes_antes_de_insertar();

-- 3) Permisos: cualquiera puede LEER (datos abiertos) y AGREGAR reportes.
--    Nadie puede editar ni borrar desde la web (solo vos desde el panel).
alter table public.reportes enable row level security;
drop policy if exists "leer publico" on public.reportes;
create policy "leer publico" on public.reportes for select to anon, authenticated using (true);
drop policy if exists "insertar publico" on public.reportes;
create policy "insertar publico" on public.reportes for insert to anon, authenticated with check (true);
grant select, insert on public.reportes to anon, authenticated;

-- 4) Vista: último reporte de cada dispositivo en las últimas 24 h (lo que usa el mapa)
drop view if exists public.ultimos;
create view public.ultimos with (security_invoker = true) as
  select distinct on (device_id)
         id, created_at, device_id, lat, lng, barrio_id, luz, agua, senal, senal_nivel,
         operadora, sin_luz_desde, recorte, arbol
  from public.reportes
  where created_at > now() - interval '24 hours'
  order by device_id, created_at desc;
grant select on public.ultimos to anon, authenticated;

-- 5) Tiempo real: desactivado a propósito. Con miles de personas conectadas sobrecargaba la base;
--    el mapa consulta los reportes nuevos cada 90 s (TIEMPO_REAL: false en config.js).

-- =====================================================================
--  PUNTOS DE AYUDA: locales o vecinos que ofrecen internet, carga, agua…
-- =====================================================================
create table if not exists public.puntos (
  id            bigint generated always as identity primary key,
  created_at    timestamptz not null default now(),
  device_id     text not null check (char_length(device_id) between 8 and 64),
  nombre        text not null check (char_length(btrim(nombre)) between 2 and 80),
  tipos         text[] not null check (cardinality(tipos) between 1 and 7
                  and tipos <@ array['internet','carga','agua','comida','bano','refugio','otro']),
  detalle       text check (detalle is null or char_length(detalle) <= 300),
  horario       text check (horario is null or char_length(horario) <= 80),
  contacto      text check (contacto is null or char_length(contacto) <= 40),
  es_responsable boolean not null default false,   -- lo cargó el propio local
  lat           double precision not null check (lat between -24.1678 and -23.8720),
  lng           double precision not null check (lng between -57.1650 and -56.6874),
  barrio_id     text check (barrio_id is null or barrio_id ~ '^[0-9]{7,8}$')
);
create index if not exists puntos_created_idx on public.puntos (created_at desc);

-- Confirmaciones: "sigue activo" / "ya no está"
create table if not exists public.puntos_votos (
  id          bigint generated always as identity primary key,
  created_at  timestamptz not null default now(),
  punto_id    bigint not null references public.puntos(id) on delete cascade,
  device_id   text not null check (char_length(device_id) between 8 and 64),
  activo      boolean not null
);
create index if not exists puntos_votos_idx on public.puntos_votos (punto_id, created_at desc);

-- Antiabuso: 1 punto nuevo cada 10 min y 1 voto por punto cada 10 min, por dispositivo
create or replace function public.puntos_antes_de_insertar()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.puntos where device_id = new.device_id and created_at > now() - interval '10 minutes') then
    raise exception 'Esperá unos minutos antes de cargar otro punto';
  end if;
  new.created_at := now();
  new.lat := round(new.lat::numeric, 5);
  new.lng := round(new.lng::numeric, 5);
  new.nombre := btrim(new.nombre);
  new.detalle := nullif(btrim(new.detalle), '');
  new.horario := nullif(btrim(new.horario), '');
  new.contacto := nullif(btrim(new.contacto), '');
  return new;
end $$;
drop trigger if exists puntos_bi on public.puntos;
create trigger puntos_bi before insert on public.puntos for each row execute function public.puntos_antes_de_insertar();

create or replace function public.votos_antes_de_insertar()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.puntos_votos where device_id = new.device_id and punto_id = new.punto_id
             and created_at > now() - interval '10 minutes') then
    raise exception 'Ya confirmaste este punto hace poco';
  end if;
  new.created_at := now();
  return new;
end $$;
drop trigger if exists votos_bi on public.puntos_votos;
create trigger votos_bi before insert on public.puntos_votos for each row execute function public.votos_antes_de_insertar();

alter table public.puntos enable row level security;
alter table public.puntos_votos enable row level security;
drop policy if exists "leer publico" on public.puntos;
create policy "leer publico" on public.puntos for select to anon, authenticated using (true);
drop policy if exists "insertar publico" on public.puntos;
create policy "insertar publico" on public.puntos for insert to anon, authenticated with check (true);
drop policy if exists "leer publico" on public.puntos_votos;
create policy "leer publico" on public.puntos_votos for select to anon, authenticated using (true);
drop policy if exists "insertar publico" on public.puntos_votos;
create policy "insertar publico" on public.puntos_votos for insert to anon, authenticated with check (true);
grant select, insert on public.puntos, public.puntos_votos to anon, authenticated;

-- =====================================================================
--  PEDIDOS DE ASISTENCIA: qué necesita un vecino (agua, abrigo, medicamentos…)
--  El mapa los pinta por barrio: más pedidos abiertos = más rojo.
-- =====================================================================
create table if not exists public.asistencias (
  id          bigint generated always as identity primary key,
  created_at  timestamptz not null default now(),
  device_id   text not null check (char_length(device_id) between 8 and 64),
  lat         double precision not null check (lat between -24.1678 and -23.8720),
  lng         double precision not null check (lng between -57.1650 and -56.6874),
  barrio_id   text check (barrio_id is null or barrio_id ~ '^[0-9]{7,8}$'),
  cats        text[] not null check (cardinality(cats) between 1 and 12),
  detalle     text check (detalle is null or char_length(detalle) <= 160),
  estado      text not null default 'pendiente' check (estado in ('pendiente','atendido'))
);
create index if not exists asistencias_created_idx on public.asistencias (created_at desc);
create index if not exists asistencias_barrio_idx on public.asistencias (barrio_id, created_at desc) where estado = 'pendiente';

-- Antiabuso: un pedido cada 2 minutos por dispositivo; ubicación redondeada.
-- El estado siempre arranca en 'pendiente': nadie puede marcarlo "atendido" desde la web.
create or replace function public.asistencias_antes_de_insertar()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.asistencias where device_id = new.device_id and created_at > now() - interval '2 minutes') then
    raise exception 'Esperá un momento antes de pedir ayuda otra vez';
  end if;
  new.created_at := now();
  new.lat := round(new.lat::numeric, 4);
  new.lng := round(new.lng::numeric, 4);
  new.detalle := nullif(btrim(new.detalle), '');
  new.estado := 'pendiente';
  return new;
end $$;
drop trigger if exists asistencias_bi on public.asistencias;
create trigger asistencias_bi before insert on public.asistencias for each row execute function public.asistencias_antes_de_insertar();

alter table public.asistencias enable row level security;
drop policy if exists "leer publico" on public.asistencias;
create policy "leer publico" on public.asistencias for select to anon, authenticated using (true);
drop policy if exists "insertar publico" on public.asistencias;
create policy "insertar publico" on public.asistencias for insert to anon, authenticated with check (true);
grant select, insert on public.asistencias to anon, authenticated;



-- =====================================================================
--  CONTADORES PÚBLICOS (para mostrar tracción en la app)
-- =====================================================================
create or replace view public.estadisticas with (security_invoker = true) as
select
  (select count(*) from public.reportes)                                                 as reportes,
  (select count(distinct device_id) from public.reportes)                                as vecinos,
  (select count(*) from public.reportes where created_at > now() - interval '1 hour')    as ultima_hora,
  (select count(distinct barrio_id) from public.reportes where barrio_id is not null)    as barrios,
  (select count(*) from public.puntos)                                                   as puntos;
grant select on public.estadisticas to anon, authenticated;

-- =====================================================================
--  CAMBIOS DE ESTADO (progreso en tiempo real)
-- =====================================================================
create or replace view public.cambios with (security_invoker = true) as
with r as (
  select device_id, barrio_id, created_at, luz, agua, senal_nivel, arbol,
         lag(luz)         over w as luz_ant,
         lag(agua)        over w as agua_ant,
         lag(senal_nivel) over w as senal_ant,
         lag(arbol)       over w as arbol_ant
  from public.reportes
  where created_at > now() - interval '48 hours'
  window w as (partition by device_id order by created_at)
)
select created_at, barrio_id, 'luz'::text as servicio,
       case when luz then 'volvio' else 'se_corto' end as cambio
  from r where luz_ant is not null and luz <> luz_ant
union all
select created_at, barrio_id, 'agua',
       case when agua then 'volvio' else 'se_corto' end
  from r where agua_ant is not null and agua <> agua_ant
union all
select created_at, barrio_id, 'senal',
       case when senal_nivel > senal_ant then 'mejoro' else 'empeoro' end
  from r where senal_ant is not null and senal_nivel <> senal_ant
union all
select created_at, barrio_id, 'arbol', 'levantado'
  from r where arbol_ant > 0 and arbol = 0;
grant select on public.cambios to anon, authenticated;

-- 4) Evolución de la ciudad hora por hora (últimas 48 h): liviano, 48 filas
create or replace view public.evolucion with (security_invoker = true) as
  select date_trunc('hour', created_at) as hora,
         count(*)                               as reportes,
         count(*) filter (where not luz)        as sin_luz,
         count(*) filter (where not agua)       as sin_agua
  from public.reportes
  where created_at > now() - interval '48 hours'
  group by 1;
grant select on public.evolucion to anon, authenticated;

-- =====================================================================
--  PRIVACIDAD: los comentarios no son públicos
-- =====================================================================
revoke select on public.reportes from anon, authenticated;
grant select (id, created_at, device_id, lat, lng, barrio_id, luz, agua, senal, senal_nivel,
              operadora, sin_luz_desde, recorte, arbol) on public.reportes to anon, authenticated;


-- ================= -- ===================================================================== =================
-- =====================================================================
--  PARCHE 5 · Niveles de urgencia y foto opcional del árbol caído
--  Correr UNA vez en SQL Editor, DESPUÉS del parche 4 y ANTES de subir
--  la versión de la app con FOTOS_ARBOL: true.
-- =====================================================================
begin;

-- 0) niveles de urgencia del árbol: 0 no · 1 vereda · 2 un carril · 3 corta el paso · 4 sobre cables
alter table public.reportes drop constraint if exists reportes_arbol_check;
alter table public.reportes add constraint reportes_arbol_check check (arbol between 0 and 4);

-- 1) columna con la ruta de la foto (dentro del bucket "arboles")
alter table public.reportes add column if not exists foto text
  check (foto is null or foto ~ '^[0-9a-z/_.-]{10,120}$');
grant select (foto) on public.reportes to anon, authenticated;

-- 2) la vista del mapa suma la foto
drop view if exists public.ultimos;
create view public.ultimos with (security_invoker = true) as
  select distinct on (device_id)
         id, created_at, device_id, lat, lng, barrio_id, luz, agua, senal, senal_nivel,
         operadora, sin_luz_desde, recorte, arbol, foto
  from public.reportes
  where created_at > now() - interval '24 hours'
  order by device_id, created_at desc;
grant select on public.ultimos to anon, authenticated;

-- 3) almacenamiento de fotos: público para ver, máx. 1 MB, solo JPEG
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('arboles', 'arboles', true, 1048576, array['image/jpeg'])
on conflict (id) do update set public = true, file_size_limit = 1048576, allowed_mime_types = array['image/jpeg'];

-- cualquiera puede SUBIR fotos a ese bucket; nadie puede borrarlas ni reemplazarlas desde la web
drop policy if exists "subir fotos de arboles" on storage.objects;
create policy "subir fotos de arboles" on storage.objects
  for insert to anon, authenticated
  with check (bucket_id = 'arboles');

commit;


-- ================= -- ===================================================================== =================
-- =====================================================================
--  PARCHE 6 · Ubicación propia del árbol caído
--  Correr UNA vez en SQL Editor, ANTES de subir la versión de la app
--  con UBICACION_ARBOL: true. (Requiere los parches 4 y 5.)
-- =====================================================================
begin;

-- 1) dónde está el árbol, si no es en la cuadra del vecino
alter table public.reportes add column if not exists arbol_lat double precision check (arbol_lat is null or arbol_lat between -24.1678 and -23.8720);
alter table public.reportes add column if not exists arbol_lng double precision check (arbol_lng is null or arbol_lng between -57.1650 and -56.6874);
grant select (arbol_lat, arbol_lng) on public.reportes to anon, authenticated;

-- 2) reglas al guardar: igual que antes + ubicación del árbol redondeada a ~10 m
create or replace function public.reportes_antes_de_insertar()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if (select count(*) from public.reportes where created_at > now() - interval '1 minute') > 400 then
    raise exception 'Demasiados reportes en este momento, probá en un minuto';
  end if;
  if exists (select 1 from public.reportes
             where device_id = new.device_id and created_at > now() - interval '1 minute') then
    raise exception 'Esperá un par de minutos antes de volver a reportar';
  end if;
  new.created_at := now();
  new.senal := new.senal_nivel > 0;
  if new.luz then new.sin_luz_desde := null; new.recorte := false;
  elsif new.sin_luz_desde > now() then new.sin_luz_desde := now();
  elsif new.sin_luz_desde < now() - interval '60 days' then new.sin_luz_desde := null;
  end if;
  new.lat := round(new.lat::numeric, 3);
  new.lng := round(new.lng::numeric, 3);
  if coalesce(new.arbol, 0) = 0 then
    new.arbol_lat := null; new.arbol_lng := null;
  else
    new.arbol_lat := round(new.arbol_lat::numeric, 4);
    new.arbol_lng := round(new.arbol_lng::numeric, 4);
  end if;
  new.nota := nullif(btrim(new.nota), '');
  return new;
end $$;

-- 3) la vista del mapa suma la ubicación del árbol
drop view if exists public.ultimos;
create view public.ultimos with (security_invoker = true) as
  select distinct on (device_id)
         id, created_at, device_id, lat, lng, barrio_id, luz, agua, senal, senal_nivel,
         operadora, sin_luz_desde, recorte, arbol, foto, arbol_lat, arbol_lng
  from public.reportes
  where created_at > now() - interval '24 hours'
  order by device_id, created_at desc;
grant select on public.ultimos to anon, authenticated;

commit;


-- ================= Actualización 7 · Contador anónimo de visitas (quién entra, quién vuelve, cuántos en simultáneo) =================
-- PARCHE 7 · Contador anónimo de visitas (quién entra, quién vuelve, cuántos en simultáneo)
-- Supabase → SQL Editor → pegar todo → Run. Se puede correr más de una vez.
-- Guarda solo: el identificador aleatorio del navegador, un id de la pestaña, la hora del servidor
-- y si era su primera visita. Nada de IP, ubicación ni datos personales. No es público:
-- los vecinos solo pueden insertar, nadie puede leerlo desde la página.

begin;

create table if not exists public.visitas (
  id         bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  device_id  text not null check (char_length(device_id) between 8 and 64),
  sesion     text not null check (char_length(sesion) between 8 and 64),
  tipo       text not null check (tipo in ('inicio', 'ping')),
  nuevo      boolean not null default false
);
create index if not exists visitas_created_idx on public.visitas (created_at);
create index if not exists visitas_device_idx  on public.visitas (device_id);

alter table public.visitas enable row level security;
drop policy if exists "visitas: insertar" on public.visitas;
create policy "visitas: insertar" on public.visitas for insert to anon with check (true);

-- solo insertar estas columnas (la hora la pone el servidor); sin lectura pública
revoke all on public.visitas from anon, authenticated;
grant insert (device_id, sesion, tipo, nuevo) on public.visitas to anon;

-- freno: máximo 3 registros por minuto por navegador
create or replace function public.visitas_antes_de_insertar() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.created_at := now();
  if (select count(*) from public.visitas
      where device_id = new.device_id and created_at > now() - interval '1 minute') >= 3 then
    return null;   -- se descarta en silencio
  end if;
  return new;
end $$;
drop trigger if exists visitas_antes_de_insertar on public.visitas;
create trigger visitas_antes_de_insertar before insert on public.visitas
  for each row execute function public.visitas_antes_de_insertar();

commit;


-- ================= Actualización 8 · Informe en vivo (mapaemergencia.org/informe.html) =================
-- PARCHE 8 · Informe en vivo (mapaemergencia.org/informe.html)
-- Supabase → SQL Editor → pegar todo → Run. Se puede correr más de una vez.
-- Requiere los parches 4 a 7.
--
-- La base recalcula el informe sola cada 5 minutos (pg_cron) y guarda una copia.
-- La página solo lee esa copia: aunque lo abran miles de personas, no carga la base.
-- Solo publica totales: nada de comentarios, ubicaciones exactas ni identificadores.

begin;

create table if not exists public.informe_cache (
  id          int primary key check (id = 1),
  datos       jsonb not null,
  actualizado timestamptz not null
);
alter table public.informe_cache enable row level security;
revoke all on public.informe_cache from anon, authenticated;

-- cálculo completo (no se puede llamar desde la página)
create or replace function public.informe_calcular() returns jsonb
language sql stable security definer set search_path = public as $$
with t as (
  select device_id, created_at, luz, arbol,
         lag(luz)   over w as luz_ant,
         lag(arbol) over w as arbol_ant
  from public.reportes
  window w as (partition by device_id order by created_at)
),
u as (select distinct on (device_id) * from public.reportes order by device_id, created_at desc),
ua as (select * from u where created_at > now() - interval '24 hours'),
serie as (
  select date_trunc('hour', created_at at time zone 'America/Asuncion') as h,
         count(*) as n,
         round(100.0 * avg(luz::int), 1) as luz_pct,
         count(*) filter (where arbol > 0 and coalesce(arbol_ant, 0) = 0) as arb_n,
         count(*) filter (where arbol_ant > 0 and arbol = 0) as arb_l
  from t where created_at > now() - interval '14 days'
  group by 1
),
v as (select * from public.visitas),
vd as (select device_id, count(distinct sesion) as s,
              count(distinct (created_at at time zone 'America/Asuncion')::date) as d
       from v group by 1),
tramos as (
  select to_timestamp(floor(extract(epoch from created_at) / 300) * 300) as tramo,
         count(distinct sesion) as p
  from v where created_at > now() - interval '14 days'
  group by 1
),
uso_h as (
  select date_trunc('hour', tramo at time zone 'America/Asuncion') as h, max(p) as pico
  from tramos group by 1
)
select jsonb_build_object(
  'stats', jsonb_build_object(
     'reportes',    (select count(*) from public.reportes),
     'vecinos',     (select count(distinct device_id) from public.reportes),
     'ultima_hora', (select count(*) from public.reportes where created_at > now() - interval '1 hour'),
     'barrios',     (select count(distinct barrio_id) from public.reportes where barrio_id is not null),
     'puntos',      (select count(*) from public.puntos)),
  'desde',        (select min(created_at) from public.reportes),
  'vecinos',      (select count(distinct device_id) from public.reportes),
  'reportes',     (select count(*) from public.reportes),
  'actualizaron', (select count(*) from (select 1 from public.reportes group by device_id having count(*) > 1) x),
  'pico_hora',    (select jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n) from serie order by n desc limit 1),
  'activos24',    (select count(*) from ua),
  'luz',          (select round(100.0 * avg(luz::int), 1) from ua),
  'agua',         (select round(100.0 * avg(agua::int), 1) from ua),
  'senal',        (select round(100.0 * avg(senal::int), 1) from ua),
  'luz_volvio',   (select count(*) from t where luz_ant = false and luz = true),
  'recortes',     (select count(*) from t where luz_ant = true and luz = false),
  'arboles', jsonb_build_object(
     'reportados', (select count(*) from t where arbol > 0 and coalesce(arbol_ant, 0) = 0),
     'levantados', (select count(*) from t where arbol_ant > 0 and arbol = 0),
     'vigentes',   (select count(*) from u where arbol > 0),
     'cuadras',    (select count(distinct round(coalesce(arbol_lat, lat)::numeric, 3)::text || ',' || round(coalesce(arbol_lng, lng)::numeric, 3)::text) from u where arbol > 0),
     'n1', (select count(*) from u where arbol = 1),
     'n2', (select count(*) from u where arbol = 2),
     'n3', (select count(*) from u where arbol = 3),
     'n4', (select count(*) from u where arbol = 4),
     'fotos', (select count(*) from public.reportes where foto is not null)),
  'barrios', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'n', n, 'l', l, 'a', a, 's', s)), '[]'::jsonb) from (
     select barrio_id, count(*) as n, round(100.0 * avg((not luz)::int)) as l, round(100.0 * avg((not agua)::int)) as a, round(100.0 * avg((not senal)::int)) as s
     from ua where barrio_id is not null group by 1 having count(*) >= 3) z),
  'barrios_arb', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'v', v, 'u', uu)), '[]'::jsonb) from (
     select barrio_id, count(*) as v, count(*) filter (where arbol >= 3) as uu
     from u where arbol > 0 and barrio_id is not null group by 1) z),
  'serie', (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n, 'luz', luz_pct, 'an', arb_n, 'al', arb_l) order by h), '[]'::jsonb) from serie),
  'uso', jsonb_build_object(
     'desde',      (select min(created_at) from v),
     'personas',   (select count(*) from vd),
     'nuevas',     (select count(distinct device_id) from v where nuevo),
     'volvieron',  (select count(*) from vd where s >= 2),
     'otro_dia',   (select count(*) from vd where d >= 2),
     'visitas',    (select coalesce(sum(s), 0) from vd),
     'reportaron', (select count(*) from vd where device_id in (select device_id from public.reportes)),
     'ahora',      (select count(distinct sesion) from v where created_at > now() - interval '5 minutes'),
     'p24',        (select count(distinct device_id) from v where created_at > now() - interval '24 hours'),
     'pico',       (select jsonb_build_object('n', p, 't', to_char(tramo at time zone 'America/Asuncion', 'YYYY-MM-DD"T"HH24:MI')) from tramos order by p desc limit 1),
     'serie',      (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'p', pico) order by h), '[]'::jsonb) from uso_h))
);
$$;
revoke all on function public.informe_calcular() from public, anon, authenticated;

-- recalcula y guarda (lo usa el reloj interno; no se puede llamar desde la página)
create or replace function public.informe_refrescar() returns void
language plpgsql security definer set search_path = public as $$
begin
  if pg_try_advisory_xact_lock(7342001) then
    insert into public.informe_cache (id, datos, actualizado) values (1, public.informe_calcular(), now())
      on conflict (id) do update set datos = excluded.datos, actualizado = excluded.actualizado;
  end if;
end $$;
revoke all on function public.informe_refrescar() from public, anon, authenticated;

-- lo que pide la página: la copia guardada (si el reloj se frenara, la recalcula ella)
create or replace function public.informe() returns jsonb
language plpgsql security definer set search_path = public as $$
declare d jsonb; a timestamptz;
begin
  select datos, actualizado into d, a from public.informe_cache where id = 1;
  if a is null or a < now() - interval '20 minutes' then
    perform public.informe_refrescar();
    select datos, actualizado into d, a from public.informe_cache where id = 1;
  end if;
  return coalesce(d, '{}'::jsonb) || jsonb_build_object('actualizado', a);
end $$;
revoke all on function public.informe() from public;
grant execute on function public.informe() to anon, authenticated;

-- contadores de la barra superior del mapa (antes cada visitante los recalculaba)
create or replace function public.estadisticas_rapidas() returns jsonb
language plpgsql security definer set search_path = public as $$
declare d jsonb; a timestamptz;
begin
  select datos -> 'stats', actualizado into d, a from public.informe_cache where id = 1;
  if a is null or a < now() - interval '20 minutes' then
    perform public.informe_refrescar();
    select datos -> 'stats', actualizado into d, a from public.informe_cache where id = 1;
  end if;
  return d;
end $$;
revoke all on function public.estadisticas_rapidas() from public;
grant execute on function public.estadisticas_rapidas() to anon, authenticated;

commit;

-- primera copia
select public.informe_refrescar();

-- reloj interno: recalcula cada 5 minutos.
-- Si SOLO esta parte da error, avisame: el informe igual funciona, se recalcula al abrirlo.
create extension if not exists pg_cron;
select cron.schedule('informe-en-vivo', '*/5 * * * *', 'select public.informe_refrescar()');


-- ================= Actualización 9 · Copia guardada de los "cambios de estado" + árboles confirmados en el informe =================
-- PARCHE 9 · Copia guardada de los "cambios de estado" + árboles confirmados en el informe
-- Supabase → SQL Editor → pegar todo → Run. Se puede correr más de una vez. Requiere el parche 8.
--
-- Antes, cada visitante que abría el Resumen o tocaba un barrio le pedía a la base recalcular
-- los cambios de las últimas 24 h (160 ms cada vez, decenas de miles de veces).
-- Ahora la base los calcula una vez cada 2 minutos y todos reciben la misma copia.
-- Además, el informe en vivo suma la cifra conservadora de árboles: zonas de ~100 m
-- donde 2 o más vecinos distintos reportaron un árbol caído.

begin;

create table if not exists public.cambios_cache (
  id          int primary key check (id = 1),
  datos       jsonb not null,
  actualizado timestamptz not null
);
alter table public.cambios_cache enable row level security;
revoke all on public.cambios_cache from anon, authenticated;

create or replace function public.cambios_refrescar() returns void
language plpgsql security definer set search_path = public as $$
begin
  if pg_try_advisory_xact_lock(7342002) then
    insert into public.cambios_cache (id, datos, actualizado)
    select 1, coalesce(jsonb_agg(jsonb_build_object('created_at', created_at, 'barrio_id', barrio_id, 'servicio', servicio, 'cambio', cambio) order by created_at desc), '[]'::jsonb), now()
    from (select created_at, barrio_id, servicio, cambio from public.cambios
          where created_at > now() - interval '24 hours' order by created_at desc limit 20000) z
    on conflict (id) do update set datos = excluded.datos, actualizado = excluded.actualizado;
  end if;
end $$;
revoke all on function public.cambios_refrescar() from public, anon, authenticated;

create or replace function public.cambios_rapidos() returns jsonb
language plpgsql security definer set search_path = public as $$
declare d jsonb; a timestamptz;
begin
  select datos, actualizado into d, a from public.cambios_cache where id = 1;
  if a is null or a < now() - interval '10 minutes' then   -- por si el reloj se frenara
    perform public.cambios_refrescar();
    select datos into d from public.cambios_cache where id = 1;
  end if;
  return coalesce(d, '[]'::jsonb);
end $$;
revoke all on function public.cambios_rapidos() from public;
grant execute on function public.cambios_rapidos() to anon, authenticated;

-- informe en vivo: suma árboles confirmados
create or replace function public.informe_calcular() returns jsonb
language sql stable security definer set search_path = public as $$
with t as (
  select device_id, created_at, luz, arbol,
         lag(luz)   over w as luz_ant,
         lag(arbol) over w as arbol_ant
  from public.reportes
  window w as (partition by device_id order by created_at)
),
u as (select distinct on (device_id) * from public.reportes order by device_id, created_at desc),
ua as (select * from u where created_at > now() - interval '24 hours'),
serie as (
  select date_trunc('hour', created_at at time zone 'America/Asuncion') as h,
         count(*) as n,
         round(100.0 * avg(luz::int), 1) as luz_pct,
         count(*) filter (where arbol > 0 and coalesce(arbol_ant, 0) = 0) as arb_n,
         count(*) filter (where arbol_ant > 0 and arbol = 0) as arb_l
  from t where created_at > now() - interval '14 days'
  group by 1
),
v as (select * from public.visitas),
vd as (select device_id, count(distinct sesion) as s,
              count(distinct (created_at at time zone 'America/Asuncion')::date) as d
       from v group by 1),
tramos as (
  select to_timestamp(floor(extract(epoch from created_at) / 300) * 300) as tramo,
         count(distinct sesion) as p
  from v where created_at > now() - interval '14 days'
  group by 1
),
uso_h as (
  select date_trunc('hour', tramo at time zone 'America/Asuncion') as h, max(p) as pico
  from tramos group by 1
)
select jsonb_build_object(
  'stats', jsonb_build_object(
     'reportes',    (select count(*) from public.reportes),
     'vecinos',     (select count(distinct device_id) from public.reportes),
     'ultima_hora', (select count(*) from public.reportes where created_at > now() - interval '1 hour'),
     'barrios',     (select count(distinct barrio_id) from public.reportes where barrio_id is not null),
     'puntos',      (select count(*) from public.puntos)),
  'desde',        (select min(created_at) from public.reportes),
  'vecinos',      (select count(distinct device_id) from public.reportes),
  'reportes',     (select count(*) from public.reportes),
  'actualizaron', (select count(*) from (select 1 from public.reportes group by device_id having count(*) > 1) x),
  'pico_hora',    (select jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n) from serie order by n desc limit 1),
  'activos24',    (select count(*) from ua),
  'luz',          (select round(100.0 * avg(luz::int), 1) from ua),
  'agua',         (select round(100.0 * avg(agua::int), 1) from ua),
  'senal',        (select round(100.0 * avg(senal::int), 1) from ua),
  'luz_volvio',   (select count(*) from t where luz_ant = false and luz = true),
  'recortes',     (select count(*) from t where luz_ant = true and luz = false),
  'arboles', jsonb_build_object(
     'reportados', (select count(*) from t where arbol > 0 and coalesce(arbol_ant, 0) = 0),
     'levantados', (select count(*) from t where arbol_ant > 0 and arbol = 0),
     'vigentes',   (select count(*) from u where arbol > 0),
     'cuadras',    (select count(distinct round(coalesce(arbol_lat, lat)::numeric, 3)::text || ',' || round(coalesce(arbol_lng, lng)::numeric, 3)::text) from u where arbol > 0),
     -- zonas de ~100 m con árbol reportado por 2 o más vecinos distintos (cifra conservadora)
     'confirmados', (select count(*) from (select 1 from u where arbol > 0
                      group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                      having count(*) >= 2) z),
     'conf_urg',    (select count(*) from (select 1 from u where arbol > 0
                      group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                      having count(*) >= 2 and max(arbol) >= 3) z),
     'n1', (select count(*) from u where arbol = 1),
     'n2', (select count(*) from u where arbol = 2),
     'n3', (select count(*) from u where arbol = 3),
     'n4', (select count(*) from u where arbol = 4),
     'fotos', (select count(*) from public.reportes where foto is not null)),
  'barrios', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'n', n, 'l', l, 'a', a, 's', s)), '[]'::jsonb) from (
     select barrio_id, count(*) as n, round(100.0 * avg((not luz)::int)) as l, round(100.0 * avg((not agua)::int)) as a, round(100.0 * avg((not senal)::int)) as s
     from ua where barrio_id is not null group by 1 having count(*) >= 3) z),
  'barrios_arb', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'v', v, 'u', uu)), '[]'::jsonb) from (
     select barrio_id, count(*) as v, count(*) filter (where arbol >= 3) as uu
     from u where arbol > 0 and barrio_id is not null group by 1) z),
  'serie', (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n, 'luz', luz_pct, 'an', arb_n, 'al', arb_l) order by h), '[]'::jsonb) from serie),
  'uso', jsonb_build_object(
     'desde',      (select min(created_at) from v),
     'personas',   (select count(*) from vd),
     'nuevas',     (select count(distinct device_id) from v where nuevo),
     'volvieron',  (select count(*) from vd where s >= 2),
     'otro_dia',   (select count(*) from vd where d >= 2),
     'visitas',    (select coalesce(sum(s), 0) from vd),
     'reportaron', (select count(*) from vd where device_id in (select device_id from public.reportes)),
     'ahora',      (select count(distinct sesion) from v where created_at > now() - interval '5 minutes'),
     'p24',        (select count(distinct device_id) from v where created_at > now() - interval '24 hours'),
     'pico',       (select jsonb_build_object('n', p, 't', to_char(tramo at time zone 'America/Asuncion', 'YYYY-MM-DD"T"HH24:MI')) from tramos order by p desc limit 1),
     'serie',      (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'p', pico) order by h), '[]'::jsonb) from uso_h))
);
$$;
revoke all on function public.informe_calcular() from public, anon, authenticated;

commit;

select public.cambios_refrescar();
select public.informe_refrescar();
select cron.schedule('cambios-rapidos', '*/2 * * * *', 'select public.cambios_refrescar()');


-- ================= Actualización 10 · Informe en vivo: barras de urgencia y ranking de barrios con los puntos confirmados =================
-- PARCHE 10 · Informe en vivo: barras de urgencia y ranking de barrios con los puntos confirmados
-- Supabase → SQL Editor → pegar todo → Run. Se puede correr más de una vez. Requiere el parche 9.
-- Cada punto confirmado (2 o más vecinos) se cuenta una vez, en su nivel más urgente,
-- así las barras suman lo mismo que la cifra principal.

begin;

create or replace function public.informe_calcular() returns jsonb
language sql stable security definer set search_path = public as $$
with t as (
  select device_id, created_at, luz, arbol,
         lag(luz)   over w as luz_ant,
         lag(arbol) over w as arbol_ant
  from public.reportes
  window w as (partition by device_id order by created_at)
),
u as (select distinct on (device_id) * from public.reportes order by device_id, created_at desc),
ua as (select * from u where created_at > now() - interval '24 hours'),
serie as (
  select date_trunc('hour', created_at at time zone 'America/Asuncion') as h,
         count(*) as n,
         round(100.0 * avg(luz::int), 1) as luz_pct,
         count(*) filter (where arbol > 0 and coalesce(arbol_ant, 0) = 0) as arb_n,
         count(*) filter (where arbol_ant > 0 and arbol = 0) as arb_l
  from t where created_at > now() - interval '14 days'
  group by 1
),
v as (select * from public.visitas),
vd as (select device_id, count(distinct sesion) as s,
              count(distinct (created_at at time zone 'America/Asuncion')::date) as d
       from v group by 1),
tramos as (
  select to_timestamp(floor(extract(epoch from created_at) / 300) * 300) as tramo,
         count(distinct sesion) as p
  from v where created_at > now() - interval '14 days'
  group by 1
),
uso_h as (
  select date_trunc('hour', tramo at time zone 'America/Asuncion') as h, max(p) as pico
  from tramos group by 1
)
select jsonb_build_object(
  'stats', jsonb_build_object(
     'reportes',    (select count(*) from public.reportes),
     'vecinos',     (select count(distinct device_id) from public.reportes),
     'ultima_hora', (select count(*) from public.reportes where created_at > now() - interval '1 hour'),
     'barrios',     (select count(distinct barrio_id) from public.reportes where barrio_id is not null),
     'puntos',      (select count(*) from public.puntos),
     -- total de la ciudad, igual que el informe en vivo
     'arb_conf',    (select count(*) from (select 1 from u where arbol > 0
                      group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                      having count(*) >= 2) z)),
  'desde',        (select min(created_at) from public.reportes),
  'vecinos',      (select count(distinct device_id) from public.reportes),
  'reportes',     (select count(*) from public.reportes),
  'actualizaron', (select count(*) from (select 1 from public.reportes group by device_id having count(*) > 1) x),
  'pico_hora',    (select jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n) from serie order by n desc limit 1),
  'activos24',    (select count(*) from ua),
  'luz',          (select round(100.0 * avg(luz::int), 1) from ua),
  'agua',         (select round(100.0 * avg(agua::int), 1) from ua),
  'senal',        (select round(100.0 * avg(senal::int), 1) from ua),
  'luz_volvio',   (select count(*) from t where luz_ant = false and luz = true),
  'recortes',     (select count(*) from t where luz_ant = true and luz = false),
  'arboles', jsonb_build_object(
     'reportados', (select count(*) from t where arbol > 0 and coalesce(arbol_ant, 0) = 0),
     'levantados', (select count(*) from t where arbol_ant > 0 and arbol = 0),
     'vigentes',   (select count(*) from u where arbol > 0),
     'cuadras',    (select count(distinct round(coalesce(arbol_lat, lat)::numeric, 3)::text || ',' || round(coalesce(arbol_lng, lng)::numeric, 3)::text) from u where arbol > 0),
     -- zonas de ~100 m con árbol reportado por 2 o más vecinos distintos (cifra conservadora)
     'confirmados', (select count(*) from (select 1 from u where arbol > 0
                      group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                      having count(*) >= 2) z),
     'conf_urg',    (select count(*) from (select 1 from u where arbol > 0
                      group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                      having count(*) >= 2 and max(arbol) >= 3) z),
     -- puntos confirmados por su nivel más urgente (suman 'confirmados')
     'conf_niv',    (select jsonb_build_object('n1', count(*) filter (where peor = 1), 'n2', count(*) filter (where peor = 2),
                                               'n3', count(*) filter (where peor = 3), 'n4', count(*) filter (where peor = 4))
                     from (select max(arbol) as peor from u where arbol > 0
                           group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                           having count(*) >= 2) z),
     'n1', (select count(*) from u where arbol = 1),
     'n2', (select count(*) from u where arbol = 2),
     'n3', (select count(*) from u where arbol = 3),
     'n4', (select count(*) from u where arbol = 4),
     'fotos', (select count(*) from public.reportes where foto is not null)),
  'barrios', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'n', n, 'l', l, 'a', a, 's', s)), '[]'::jsonb) from (
     select barrio_id, count(*) as n, round(100.0 * avg((not luz)::int)) as l, round(100.0 * avg((not agua)::int)) as a, round(100.0 * avg((not senal)::int)) as s
     from ua where barrio_id is not null group by 1 having count(*) >= 3) z),
  -- ranking de barrios: puntos confirmados (2 o más vecinos) y cuántos son urgentes
  'barrios_arb', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'v', v, 'u', uu)), '[]'::jsonb) from (
     select barrio_id, count(*) as v, count(*) filter (where peor >= 3) as uu
     from (select min(barrio_id) as barrio_id, max(arbol) as peor from u where arbol > 0
           group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
           having count(*) >= 2) zc
     where barrio_id is not null group by 1) z),
  'serie', (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n, 'luz', luz_pct, 'an', arb_n, 'al', arb_l) order by h), '[]'::jsonb) from serie),
  'uso', jsonb_build_object(
     'desde',      (select min(created_at) from v),
     'personas',   (select count(*) from vd),
     'nuevas',     (select count(distinct device_id) from v where nuevo),
     'volvieron',  (select count(*) from vd where s >= 2),
     'otro_dia',   (select count(*) from vd where d >= 2),
     'visitas',    (select coalesce(sum(s), 0) from vd),
     'reportaron', (select count(*) from vd where device_id in (select device_id from public.reportes)),
     'ahora',      (select count(distinct sesion) from v where created_at > now() - interval '5 minutes'),
     'p24',        (select count(distinct device_id) from v where created_at > now() - interval '24 hours'),
     'pico',       (select jsonb_build_object('n', p, 't', to_char(tramo at time zone 'America/Asuncion', 'YYYY-MM-DD"T"HH24:MI')) from tramos order by p desc limit 1),
     'serie',      (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'p', pico) order by h), '[]'::jsonb) from uso_h))
);
$$;
revoke all on function public.informe_calcular() from public, anon, authenticated;

commit;

select public.informe_refrescar();


-- ================= Actualización 11 · Gran Asunción: la base acepta códigos de barrio de Central (además de Asunción) =================
-- PARCHE 11 · Gran Asunción: la base acepta códigos de barrio de Central (además de Asunción)
-- Supabase → SQL Editor → pegar todo → Run. Se puede correr más de una vez.
-- Correr ANTES de subir la versión del mapa con el Gran Asunción.
-- Códigos del INE: Asunción "00" + 5 dígitos (7) · Central "11" + 6 dígitos (8).

begin;

do $$
declare c record;
begin
  for c in
    select conrelid::regclass as tabla, conname
    from pg_constraint
    where contype = 'c' and conrelid in ('public.reportes'::regclass, 'public.puntos'::regclass)
      and pg_get_constraintdef(oid) ilike '%barrio_id%'
  loop
    execute format('alter table %s drop constraint %I', c.tabla, c.conname);
  end loop;
end $$;

alter table public.reportes add constraint reportes_barrio_id_check
  check (barrio_id is null or barrio_id ~ '^[0-9]{7,8}$');
alter table public.puntos add constraint puntos_barrio_id_check
  check (barrio_id is null or barrio_id ~ '^[0-9]{7,8}$');

commit;


-- ================= Actualización 12 · Informe en vivo: señal por operadora (Tigo, Personal, Claro) =================
-- PARCHE 12 · Informe en vivo: señal por operadora (Tigo, Personal, Claro)
-- Supabase → SQL Editor → pegar todo → Run. Se puede correr más de una vez. Requiere el parche 10.

begin;

create or replace function public.informe_calcular() returns jsonb
language sql stable security definer set search_path = public as $$
with t as (
  select device_id, created_at, luz, arbol,
         lag(luz)   over w as luz_ant,
         lag(arbol) over w as arbol_ant
  from public.reportes
  window w as (partition by device_id order by created_at)
),
u as (select distinct on (device_id) * from public.reportes order by device_id, created_at desc),
ua as (select * from u where created_at > now() - interval '24 hours'),
serie as (
  select date_trunc('hour', created_at at time zone 'America/Asuncion') as h,
         count(*) as n,
         round(100.0 * avg(luz::int), 1) as luz_pct,
         count(*) filter (where arbol > 0 and coalesce(arbol_ant, 0) = 0) as arb_n,
         count(*) filter (where arbol_ant > 0 and arbol = 0) as arb_l
  from t where created_at > now() - interval '14 days'
  group by 1
),
v as (select * from public.visitas),
vd as (select device_id, count(distinct sesion) as s,
              count(distinct (created_at at time zone 'America/Asuncion')::date) as d
       from v group by 1),
tramos as (
  select to_timestamp(floor(extract(epoch from created_at) / 300) * 300) as tramo,
         count(distinct sesion) as p
  from v where created_at > now() - interval '14 days'
  group by 1
),
uso_h as (
  select date_trunc('hour', tramo at time zone 'America/Asuncion') as h, max(p) as pico
  from tramos group by 1
)
select jsonb_build_object(
  'stats', jsonb_build_object(
     'reportes',    (select count(*) from public.reportes),
     'vecinos',     (select count(distinct device_id) from public.reportes),
     'ultima_hora', (select count(*) from public.reportes where created_at > now() - interval '1 hour'),
     'barrios',     (select count(distinct barrio_id) from public.reportes where barrio_id is not null),
     'puntos',      (select count(*) from public.puntos),
     -- total de la ciudad, igual que el informe en vivo
     'arb_conf',    (select count(*) from (select 1 from u where arbol > 0
                      group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                      having count(*) >= 2) z)),
  'desde',        (select min(created_at) from public.reportes),
  'vecinos',      (select count(distinct device_id) from public.reportes),
  'reportes',     (select count(*) from public.reportes),
  'actualizaron', (select count(*) from (select 1 from public.reportes group by device_id having count(*) > 1) x),
  'pico_hora',    (select jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n) from serie order by n desc limit 1),
  'activos24',    (select count(*) from ua),
  'luz',          (select round(100.0 * avg(luz::int), 1) from ua),
  'agua',         (select round(100.0 * avg(agua::int), 1) from ua),
  'senal',        (select round(100.0 * avg(senal::int), 1) from ua),
  -- señal por operadora (último reporte de cada vecino en 24 h)
  'operadoras', (select coalesce(jsonb_agg(jsonb_build_object('op', operadora, 'n', n, 'sin', s0, 'va', s1, 'buena', s2) order by n desc), '[]'::jsonb) from (
     select operadora, count(*) as n, count(*) filter (where senal_nivel = 0) as s0,
            count(*) filter (where senal_nivel = 1) as s1, count(*) filter (where senal_nivel = 2) as s2
     from ua where operadora is not null and operadora <> '' group by 1) z),
  'luz_volvio',   (select count(*) from t where luz_ant = false and luz = true),
  'recortes',     (select count(*) from t where luz_ant = true and luz = false),
  'arboles', jsonb_build_object(
     'reportados', (select count(*) from t where arbol > 0 and coalesce(arbol_ant, 0) = 0),
     'levantados', (select count(*) from t where arbol_ant > 0 and arbol = 0),
     'vigentes',   (select count(*) from u where arbol > 0),
     'cuadras',    (select count(distinct round(coalesce(arbol_lat, lat)::numeric, 3)::text || ',' || round(coalesce(arbol_lng, lng)::numeric, 3)::text) from u where arbol > 0),
     -- zonas de ~100 m con árbol reportado por 2 o más vecinos distintos (cifra conservadora)
     'confirmados', (select count(*) from (select 1 from u where arbol > 0
                      group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                      having count(*) >= 2) z),
     'conf_urg',    (select count(*) from (select 1 from u where arbol > 0
                      group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                      having count(*) >= 2 and max(arbol) >= 3) z),
     -- puntos confirmados por su nivel más urgente (suman 'confirmados')
     'conf_niv',    (select jsonb_build_object('n1', count(*) filter (where peor = 1), 'n2', count(*) filter (where peor = 2),
                                               'n3', count(*) filter (where peor = 3), 'n4', count(*) filter (where peor = 4))
                     from (select max(arbol) as peor from u where arbol > 0
                           group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                           having count(*) >= 2) z),
     'n1', (select count(*) from u where arbol = 1),
     'n2', (select count(*) from u where arbol = 2),
     'n3', (select count(*) from u where arbol = 3),
     'n4', (select count(*) from u where arbol = 4),
     'fotos', (select count(*) from public.reportes where foto is not null)),
  'barrios', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'n', n, 'l', l, 'a', a, 's', s)), '[]'::jsonb) from (
     select barrio_id, count(*) as n, round(100.0 * avg((not luz)::int)) as l, round(100.0 * avg((not agua)::int)) as a, round(100.0 * avg((not senal)::int)) as s
     from ua where barrio_id is not null group by 1 having count(*) >= 3) z),
  -- ranking de barrios: puntos confirmados (2 o más vecinos) y cuántos son urgentes
  'barrios_arb', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'v', v, 'u', uu)), '[]'::jsonb) from (
     select barrio_id, count(*) as v, count(*) filter (where peor >= 3) as uu
     from (select min(barrio_id) as barrio_id, max(arbol) as peor from u where arbol > 0
           group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
           having count(*) >= 2) zc
     where barrio_id is not null group by 1) z),
  'serie', (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n, 'luz', luz_pct, 'an', arb_n, 'al', arb_l) order by h), '[]'::jsonb) from serie),
  'uso', jsonb_build_object(
     'desde',      (select min(created_at) from v),
     'personas',   (select count(*) from vd),
     'nuevas',     (select count(distinct device_id) from v where nuevo),
     'volvieron',  (select count(*) from vd where s >= 2),
     'otro_dia',   (select count(*) from vd where d >= 2),
     'visitas',    (select coalesce(sum(s), 0) from vd),
     'reportaron', (select count(*) from vd where device_id in (select device_id from public.reportes)),
     'ahora',      (select count(distinct sesion) from v where created_at > now() - interval '5 minutes'),
     'p24',        (select count(distinct device_id) from v where created_at > now() - interval '24 hours'),
     'pico',       (select jsonb_build_object('n', p, 't', to_char(tramo at time zone 'America/Asuncion', 'YYYY-MM-DD"T"HH24:MI')) from tramos order by p desc limit 1),
     'serie',      (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'p', pico) order by h), '[]'::jsonb) from uso_h))
);
$$;
revoke all on function public.informe_calcular() from public, anon, authenticated;

commit;

select public.informe_refrescar();


-- ================= Actualización 13 · Panel técnico (/panel.html) y visitas fuera del informe público =================
-- PARCHE 13 · Panel técnico (/panel.html) y visitas fuera del informe público
-- Supabase → SQL Editor → pegar todo → Run. Se puede correr más de una vez. Requiere el parche 12.
-- El panel es público (open data) pero no está enlazado desde el mapa.
-- Los datos técnicos se calculan como mucho una vez cada 5 minutos.

begin;

drop table if exists public.panel_clave;
drop function if exists public.panel(text);

create table if not exists public.panel_cache (
  id          int primary key check (id = 1),
  datos       jsonb not null,
  actualizado timestamptz not null
);
alter table public.panel_cache enable row level security;
revoke all on public.panel_cache from anon, authenticated;

-- el informe público ya no muestra datos de visitas
create or replace function public.informe() returns jsonb
language plpgsql security definer set search_path = public as $$
declare d jsonb; a timestamptz;
begin
  select datos, actualizado into d, a from public.informe_cache where id = 1;
  if a is null or a < now() - interval '20 minutes' then
    perform public.informe_refrescar();
    select datos, actualizado into d, a from public.informe_cache where id = 1;
  end if;
  return (coalesce(d, '{}'::jsonb) - 'uso') || jsonb_build_object('actualizado', a);
end $$;
revoke all on function public.informe() from public;
grant execute on function public.informe() to anon, authenticated;

-- datos técnicos (se guardan en panel_cache)
create or replace function public.panel_tecnico() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  with t as (
    select luz, agua, senal, arbol,
           lag(luz) over w as luz_a, lag(agua) over w as agua_a, lag(senal) over w as senal_a, lag(arbol) over w as arbol_a,
           row_number() over w as nro
    from public.reportes window w as (partition by device_id order by created_at)
  ), upd as (select * from t where nro > 1)
  select jsonb_build_object(
    'act_total',  (select count(*) from upd),
    'act_igual',  (select count(*) from upd where luz = luz_a and agua = agua_a and senal = senal_a and arbol is not distinct from arbol_a),
    'act_arbol',  (select count(*) from upd where luz = luz_a and agua = agua_a and senal = senal_a and arbol is distinct from arbol_a),
    'act_cambio', (select count(*) from upd where luz <> luz_a or agua <> agua_a or senal <> senal_a),
    'sin_barrio', (select count(*) from (select distinct on (device_id) barrio_id from public.reportes order by device_id, created_at desc) z where barrio_id is null),
    'db_tamano',  pg_size_pretty(pg_database_size(current_database())),
    'tablas',     (select jsonb_agg(jsonb_build_object('t', relname, 'filas', n_live_tup, 'tam', pg_size_pretty(pg_total_relation_size(relid))) order by pg_total_relation_size(relid) desc) from pg_stat_user_tables where schemaname = 'public'),
    'cron_ok',    (select count(*) from cron.job_run_details where status = 'succeeded' and start_time > now() - interval '24 hours'),
    'cron_error', (select count(*) from cron.job_run_details where status = 'failed' and start_time > now() - interval '24 hours'),
    'conexiones', (select count(*) from pg_stat_activity where datname = current_database())
  );
$$;
revoke all on function public.panel_tecnico() from public, anon, authenticated;

create or replace function public.panel() returns jsonb
language plpgsql security definer set search_path = public as $$
declare d jsonb; a timestamptz; t jsonb; ta timestamptz;
begin
  select datos, actualizado into t, ta from public.panel_cache where id = 1;
  if ta is null or ta < now() - interval '5 minutes' then
    if pg_try_advisory_xact_lock(7342003) then
      t := public.panel_tecnico(); ta := now();
      insert into public.panel_cache (id, datos, actualizado) values (1, t, ta)
        on conflict (id) do update set datos = excluded.datos, actualizado = excluded.actualizado;
    end if;
  end if;
  select datos, actualizado into d, a from public.informe_cache where id = 1;
  return coalesce(d, '{}'::jsonb) || jsonb_build_object('actualizado', a, 'tecnico', coalesce(t, '{}'::jsonb));
end $$;
revoke all on function public.panel() from public;
grant execute on function public.panel() to anon, authenticated;

commit;


-- ================= Actualización 14 · Gran Asunción en la base: barrios de Central, reportes viejos ubicados y "Por ciudad" en el informe =================
-- PARCHE 14 · Gran Asunción en la base: barrios de Central, reportes viejos ubicados y "Por ciudad" en el informe
-- Supabase → SQL Editor → pegar todo → Run. Se puede correr más de una vez. Requiere los parches 11 y 12.
-- Puede tardar unos segundos: ubica en su barrio los reportes que se guardaron sin barrio.
-- Usa PostGIS, la extensión de mapas que Supabase trae incluida.

begin;
set local search_path = public, extensions;

create extension if not exists postgis with schema extensions;

create table if not exists public.barrios_geo (
  id     text primary key,
  nombre text not null,
  ciudad text not null,
  geom   extensions.geometry(MultiPolygon, 4326) not null
);
create index if not exists barrios_geo_gix on public.barrios_geo using gist (geom);
alter table public.barrios_geo enable row level security;
revoke all on public.barrios_geo from anon, authenticated;

-- 221 barrios de Lambaré, Fernando de la Mora, Villa Elisa, Luque, San Lorenzo, Ñemby,
-- Mariano Roque Alonso, San Antonio y Capiatá (INE, Censo 2022, simplificados)
insert into public.barrios_geo (id, nombre, ciudad, geom) values
('11091007','Loma Merlo','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51232,-25.24893],[-57.51019,-25.24016],[-57.51007,-25.23783],[-57.50936,-25.23767],[-57.50911,-25.2381],[-57.50603,-25.23746],[-57.5029,-25.23777],[-57.50159,-25.23772],[-57.49873,-25.23711],[-57.49597,-25.23835],[-57.4932,-25.23853],[-57.49319,-25.23964],[-57.49334,-25.23976],[-57.49316,-25.24106],[-57.49297,-25.24156],[-57.49247,-25.24192],[-57.49226,-25.24282],[-57.4919,-25.24314],[-57.49154,-25.2449],[-57.49117,-25.24525],[-57.49084,-25.24793],[-57.49077,-25.24927],[-57.49136,-25.25094],[-57.49194,-25.25165],[-57.49827,-25.25096],[-57.50273,-25.25009],[-57.50126,-25.25321],[-57.50466,-25.25438],[-57.50569,-25.25464],[-57.50695,-25.25467],[-57.50772,-25.2545],[-57.50696,-25.25287],[-57.50824,-25.25237],[-57.50746,-25.25072],[-57.51232,-25.24893]]]}'),4326))),
('11091005','Cañada Garay','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47585,-25.26136],[-57.47373,-25.25929],[-57.47328,-25.2582],[-57.47304,-25.2567],[-57.4722,-25.25533],[-57.47111,-25.25451],[-57.47015,-25.25408],[-57.46759,-25.25386],[-57.46758,-25.25369],[-57.47119,-25.25389],[-57.46926,-25.2451],[-57.46944,-25.2451],[-57.46971,-25.24429],[-57.46719,-25.24371],[-57.46683,-25.24234],[-57.46604,-25.24121],[-57.46345,-25.23926],[-57.46215,-25.23991],[-57.45878,-25.2409],[-57.45795,-25.24132],[-57.45806,-25.24188],[-57.45717,-25.24183],[-57.45469,-25.2422],[-57.4488,-25.24414],[-57.45165,-25.25148],[-57.45051,-25.25195],[-57.45095,-25.25264],[-57.45053,-25.25287],[-57.45021,-25.2524],[-57.44908,-25.25304],[-57.4475,-25.2508],[-57.44777,-25.25072],[-57.44576,-25.24842],[-57.44601,-25.24824],[-57.44554,-25.24773],[-57.44417,-25.24858],[-57.44048,-25.24427],[-57.43868,-25.24516],[-57.43799,-25.24523],[-57.43743,-25.245],[-57.43615,-25.24569],[-57.43464,-25.24688],[-57.43354,-25.24701],[-57.43192,-25.24792],[-57.43068,-25.24828],[-57.42904,-25.24973],[-57.4277,-25.24955],[-57.4272,-25.24967],[-57.42749,-25.25018],[-57.42722,-25.25069],[-57.4277,-25.25135],[-57.43797,-25.26267],[-57.43488,-25.26431],[-57.43488,-25.26451],[-57.43576,-25.26608],[-57.43846,-25.27216],[-57.44026,-25.27405],[-57.44168,-25.27485],[-57.44432,-25.27383],[-57.44494,-25.27408],[-57.44531,-25.27624],[-57.44974,-25.27503],[-57.45093,-25.27553],[-57.45331,-25.27562],[-57.45689,-25.2746],[-57.45507,-25.27122],[-57.45556,-25.27063],[-57.45544,-25.26996],[-57.45587,-25.26981],[-57.45543,-25.26851],[-57.45692,-25.26797],[-57.45663,-25.26735],[-57.45776,-25.26693],[-57.45726,-25.2656],[-57.45781,-25.26541],[-57.45814,-25.26604],[-57.45868,-25.26587],[-57.45809,-25.26451],[-57.45971,-25.26391],[-57.45989,-25.26428],[-57.4606,-25.26396],[-57.46923,-25.26275],[-57.4696,-25.26366],[-57.47142,-25.26314],[-57.47148,-25.26327],[-57.47493,-25.26276],[-57.47536,-25.26146],[-57.47585,-25.26136]]]}'),4326))),
('11091006','Yka''a','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.48996,-25.25098],[-57.4897,-25.25035],[-57.48603,-25.24821],[-57.47854,-25.2433],[-57.47747,-25.24463],[-57.47541,-25.24317],[-57.4757,-25.24276],[-57.47441,-25.24197],[-57.47434,-25.24464],[-57.47354,-25.24446],[-57.47313,-25.24583],[-57.47048,-25.24626],[-57.46942,-25.24506],[-57.46926,-25.2451],[-57.47119,-25.25389],[-57.46758,-25.25369],[-57.46759,-25.25386],[-57.47015,-25.25408],[-57.47111,-25.25451],[-57.4722,-25.25533],[-57.47304,-25.2567],[-57.47328,-25.2582],[-57.47373,-25.25929],[-57.47463,-25.26032],[-57.47701,-25.26235],[-57.47887,-25.2614],[-57.47936,-25.26189],[-57.48039,-25.26112],[-57.48113,-25.26187],[-57.48152,-25.26113],[-57.48145,-25.25877],[-57.48125,-25.25818],[-57.4806,-25.25683],[-57.47912,-25.25731],[-57.47891,-25.25566],[-57.48097,-25.2549],[-57.48203,-25.25396],[-57.48533,-25.25262],[-57.48787,-25.25408],[-57.48996,-25.25098]]]}'),4326))),
('11091003','Ykua Karanday','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49472,-25.21123],[-57.4941,-25.21177],[-57.49368,-25.21174],[-57.49295,-25.2122],[-57.49188,-25.21251],[-57.49171,-25.21293],[-57.4911,-25.21334],[-57.49013,-25.21334],[-57.48875,-25.21374],[-57.4882,-25.21362],[-57.48783,-25.2131],[-57.48635,-25.21313],[-57.48594,-25.2127],[-57.48554,-25.21273],[-57.48515,-25.21226],[-57.48282,-25.21268],[-57.48215,-25.21187],[-57.48142,-25.2119],[-57.48086,-25.21233],[-57.4813,-25.21253],[-57.47974,-25.21728],[-57.48115,-25.21736],[-57.48089,-25.21853],[-57.48224,-25.21858],[-57.48121,-25.22191],[-57.48103,-25.22344],[-57.48062,-25.2234],[-57.48098,-25.22416],[-57.48055,-25.22441],[-57.47999,-25.22532],[-57.48032,-25.22711],[-57.4805,-25.22706],[-57.48107,-25.22815],[-57.48158,-25.22794],[-57.48255,-25.2302],[-57.48103,-25.23055],[-57.48067,-25.23084],[-57.48056,-25.23198],[-57.48128,-25.23206],[-57.48065,-25.23788],[-57.48114,-25.23792],[-57.4795,-25.24139],[-57.47824,-25.2431],[-57.48603,-25.24821],[-57.4897,-25.25035],[-57.48996,-25.25098],[-57.49077,-25.24927],[-57.49117,-25.24525],[-57.49154,-25.2449],[-57.4919,-25.24314],[-57.49226,-25.24282],[-57.49247,-25.24192],[-57.49297,-25.24156],[-57.49331,-25.2403],[-57.49321,-25.23845],[-57.49298,-25.23811],[-57.49306,-25.23767],[-57.49251,-25.23666],[-57.49263,-25.23556],[-57.49247,-25.2347],[-57.49177,-25.23445],[-57.49178,-25.23406],[-57.49135,-25.23358],[-57.49122,-25.23283],[-57.49153,-25.23035],[-57.49107,-25.22979],[-57.49117,-25.22923],[-57.49094,-25.22895],[-57.49093,-25.2284],[-57.49133,-25.22764],[-57.49151,-25.22611],[-57.49219,-25.22476],[-57.49203,-25.22445],[-57.4923,-25.22401],[-57.49201,-25.22343],[-57.49141,-25.22321],[-57.49132,-25.22282],[-57.49195,-25.22192],[-57.49241,-25.22161],[-57.49246,-25.22087],[-57.49404,-25.21958],[-57.4946,-25.21845],[-57.49515,-25.21822],[-57.49472,-25.21779],[-57.49511,-25.2171],[-57.4955,-25.21734],[-57.49574,-25.21721],[-57.49568,-25.21672],[-57.4954,-25.2164],[-57.49594,-25.21599],[-57.49612,-25.21536],[-57.49516,-25.21241],[-57.49471,-25.21165],[-57.49472,-25.21123]]]}'),4326))),
('11091012','Campo Grande','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51617,-25.26254],[-57.51554,-25.26494],[-57.5167,-25.26766],[-57.5176,-25.27068],[-57.51934,-25.27281],[-57.51883,-25.27735],[-57.51898,-25.28261],[-57.51821,-25.28373],[-57.51845,-25.28535],[-57.5193,-25.2848],[-57.52182,-25.29151],[-57.52263,-25.29648],[-57.52652,-25.29674],[-57.52964,-25.29655],[-57.53015,-25.29669],[-57.53127,-25.29747],[-57.53262,-25.29755],[-57.53569,-25.29597],[-57.54182,-25.29173],[-57.5421,-25.29141],[-57.54162,-25.29002],[-57.54184,-25.28973],[-57.54155,-25.28933],[-57.54174,-25.28879],[-57.54122,-25.28807],[-57.54132,-25.28751],[-57.54109,-25.28701],[-57.54122,-25.28639],[-57.54051,-25.28575],[-57.54116,-25.2845],[-57.54104,-25.28304],[-57.54054,-25.2816],[-57.54075,-25.28076],[-57.54141,-25.28023],[-57.54149,-25.2782],[-57.5413,-25.27775],[-57.54154,-25.27758],[-57.54174,-25.27696],[-57.54248,-25.27648],[-57.54239,-25.27491],[-57.54279,-25.27383],[-57.5425,-25.27207],[-57.54183,-25.27092],[-57.54163,-25.2698],[-57.54074,-25.26881],[-57.54015,-25.26754],[-57.53863,-25.26519],[-57.53797,-25.26344],[-57.53622,-25.26075],[-57.53622,-25.26006],[-57.53547,-25.25759],[-57.53387,-25.25414],[-57.53353,-25.2528],[-57.53234,-25.2539],[-57.52977,-25.2555],[-57.52879,-25.25646],[-57.52628,-25.25692],[-57.52557,-25.25724],[-57.52467,-25.25893],[-57.52468,-25.25919],[-57.52502,-25.25934],[-57.52457,-25.25964],[-57.52497,-25.26044],[-57.52545,-25.26032],[-57.52536,-25.2609],[-57.51781,-25.26209],[-57.51617,-25.26254]]]}'),4326))),
('11091011','Cuarto Barrio','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51617,-25.26254],[-57.51485,-25.26304],[-57.49945,-25.26571],[-57.49245,-25.26738],[-57.49513,-25.27637],[-57.49612,-25.2762],[-57.49613,-25.27673],[-57.49705,-25.27652],[-57.49776,-25.27886],[-57.49941,-25.28071],[-57.50168,-25.28129],[-57.5041,-25.28112],[-57.50358,-25.27948],[-57.50433,-25.27926],[-57.50867,-25.27929],[-57.50956,-25.27902],[-57.51008,-25.28029],[-57.51766,-25.27776],[-57.51775,-25.2773],[-57.51884,-25.27717],[-57.51934,-25.27281],[-57.5176,-25.27068],[-57.5167,-25.26766],[-57.51554,-25.26494],[-57.51617,-25.26254]]]}'),4326))),
('11091009','Segundo Barrio','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49245,-25.26738],[-57.48857,-25.2539],[-57.48851,-25.25324],[-57.48787,-25.25408],[-57.48546,-25.25261],[-57.48203,-25.25396],[-57.48097,-25.2549],[-57.47891,-25.25566],[-57.47912,-25.25731],[-57.4806,-25.25683],[-57.48125,-25.25818],[-57.48145,-25.25877],[-57.48152,-25.26113],[-57.48113,-25.26187],[-57.48039,-25.26112],[-57.47936,-25.26189],[-57.47887,-25.2614],[-57.47735,-25.26216],[-57.47701,-25.26235],[-57.47882,-25.26371],[-57.47406,-25.26546],[-57.47511,-25.26911],[-57.47457,-25.27082],[-57.47458,-25.27171],[-57.47814,-25.27049],[-57.47896,-25.27067],[-57.49245,-25.26738]]]}'),4326))),
('11091008','Primer Barrio','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51617,-25.26254],[-57.51461,-25.25866],[-57.51232,-25.24893],[-57.50746,-25.25072],[-57.50824,-25.25237],[-57.50696,-25.25287],[-57.50772,-25.2545],[-57.50716,-25.25463],[-57.50529,-25.25454],[-57.50126,-25.25321],[-57.50273,-25.25009],[-57.49827,-25.25096],[-57.49194,-25.25165],[-57.49136,-25.25094],[-57.49077,-25.24927],[-57.49021,-25.25061],[-57.48851,-25.25324],[-57.48857,-25.2539],[-57.49245,-25.26738],[-57.49945,-25.26571],[-57.51485,-25.26304],[-57.51617,-25.26254]]]}'),4326))),
('11091002','Zarate Isla','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53353,-25.2528],[-57.53368,-25.25043],[-57.53318,-25.24927],[-57.53194,-25.24837],[-57.53052,-25.24815],[-57.52603,-25.24468],[-57.52504,-25.2437],[-57.52314,-25.2378],[-57.52263,-25.23673],[-57.52155,-25.23548],[-57.52015,-25.23118],[-57.51828,-25.22822],[-57.51725,-25.22398],[-57.51537,-25.22045],[-57.51477,-25.21814],[-57.514,-25.21722],[-57.51235,-25.21597],[-57.50902,-25.21144],[-57.50699,-25.21039],[-57.50511,-25.2108],[-57.50421,-25.21132],[-57.50278,-25.21017],[-57.50207,-25.20919],[-57.50196,-25.20872],[-57.50242,-25.20824],[-57.50353,-25.20797],[-57.50364,-25.20763],[-57.50278,-25.20683],[-57.50243,-25.20587],[-57.50127,-25.2057],[-57.5008,-25.20545],[-57.50079,-25.20508],[-57.50167,-25.20459],[-57.50144,-25.20402],[-57.50013,-25.20403],[-57.49946,-25.20348],[-57.49876,-25.20453],[-57.49809,-25.20511],[-57.4979,-25.20689],[-57.49713,-25.20769],[-57.4958,-25.20812],[-57.49582,-25.20886],[-57.49513,-25.20969],[-57.49502,-25.21057],[-57.49467,-25.21136],[-57.49612,-25.21536],[-57.49594,-25.21599],[-57.4954,-25.2164],[-57.49568,-25.21672],[-57.49574,-25.21721],[-57.4955,-25.21734],[-57.49511,-25.2171],[-57.49472,-25.21779],[-57.49515,-25.21822],[-57.4946,-25.21845],[-57.49404,-25.21958],[-57.49246,-25.22087],[-57.49241,-25.22161],[-57.49195,-25.22192],[-57.49132,-25.22282],[-57.49141,-25.22321],[-57.49201,-25.22343],[-57.4923,-25.22386],[-57.49203,-25.22445],[-57.49219,-25.22476],[-57.49151,-25.22611],[-57.49133,-25.22764],[-57.49093,-25.22834],[-57.49094,-25.22895],[-57.49117,-25.22923],[-57.49107,-25.22979],[-57.49153,-25.23035],[-57.49122,-25.23283],[-57.49139,-25.23376],[-57.49187,-25.2343],[-57.49177,-25.23445],[-57.49247,-25.2347],[-57.49263,-25.23556],[-57.49251,-25.23666],[-57.49304,-25.23761],[-57.49298,-25.23811],[-57.4932,-25.23853],[-57.49597,-25.23835],[-57.49873,-25.23711],[-57.50159,-25.23772],[-57.5029,-25.23777],[-57.50603,-25.23746],[-57.50911,-25.2381],[-57.50936,-25.23767],[-57.51007,-25.23783],[-57.51019,-25.24016],[-57.51461,-25.25866],[-57.51617,-25.26254],[-57.51781,-25.26209],[-57.52536,-25.2609],[-57.52545,-25.26032],[-57.52497,-25.26044],[-57.52457,-25.25964],[-57.52502,-25.25934],[-57.52468,-25.25919],[-57.52467,-25.25893],[-57.52557,-25.25724],[-57.52628,-25.25692],[-57.52879,-25.25646],[-57.52977,-25.2555],[-57.53234,-25.2539],[-57.53353,-25.2528]]]}'),4326))),
('11071028','Valle Apu''a II','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.59689,-25.34957],[-57.59762,-25.35135],[-57.59831,-25.35129],[-57.59829,-25.35149],[-57.59875,-25.35163],[-57.60046,-25.3518],[-57.60032,-25.35385],[-57.59968,-25.35472],[-57.59961,-25.35511],[-57.59959,-25.35672],[-57.60634,-25.35563],[-57.60628,-25.35261],[-57.60561,-25.35075],[-57.60822,-25.34109],[-57.60758,-25.34125],[-57.60684,-25.34078],[-57.60581,-25.3408],[-57.60463,-25.33998],[-57.60404,-25.33903],[-57.60235,-25.33841],[-57.6007,-25.33733],[-57.59897,-25.34139],[-57.59964,-25.34158],[-57.59689,-25.34957]]]}'),4326))),
('11071027','Parques del Yacht','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.6353,-25.36754],[-57.63464,-25.36817],[-57.63401,-25.36657],[-57.63312,-25.36676],[-57.63296,-25.3659],[-57.63248,-25.36599],[-57.63057,-25.35571],[-57.62981,-25.35312],[-57.62855,-25.35313],[-57.62823,-25.35191],[-57.62689,-25.35187],[-57.62817,-25.36098],[-57.62977,-25.36569],[-57.62833,-25.3696],[-57.62587,-25.37193],[-57.62352,-25.37311],[-57.62208,-25.37474],[-57.623,-25.37517],[-57.62261,-25.37604],[-57.62525,-25.37838],[-57.63115,-25.38571],[-57.63471,-25.38467],[-57.63873,-25.38312],[-57.64145,-25.3809],[-57.6353,-25.36754]]]}'),4326))),
('11071026','Mbachio I','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.62064,-25.36055],[-57.62641,-25.36022],[-57.62631,-25.35959],[-57.625,-25.3597],[-57.62482,-25.35841],[-57.62774,-25.35815],[-57.62689,-25.35187],[-57.62387,-25.35217],[-57.62035,-25.35385],[-57.62075,-25.35947],[-57.62064,-25.36055]]]}'),4326))),
('11071025','Santa Rosa I','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.59762,-25.35135],[-57.59658,-25.34892],[-57.59366,-25.35099],[-57.59215,-25.35173],[-57.59574,-25.35782],[-57.59948,-25.35615],[-57.59968,-25.35472],[-57.60034,-25.35375],[-57.60046,-25.3518],[-57.59875,-25.35163],[-57.59829,-25.35149],[-57.59831,-25.35129],[-57.59762,-25.35135]]]}'),4326))),
('11071020','San Roque Gonzalez de Santa Cruz','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.61979,-25.36361],[-57.61873,-25.36365],[-57.61859,-25.36504],[-57.61781,-25.36494],[-57.61801,-25.3636],[-57.61169,-25.36275],[-57.60948,-25.3622],[-57.61028,-25.36026],[-57.60942,-25.36001],[-57.6068,-25.36792],[-57.60631,-25.36991],[-57.61281,-25.36979],[-57.6128,-25.36997],[-57.61623,-25.37032],[-57.61647,-25.36952],[-57.61894,-25.36673],[-57.61979,-25.36361]]]}'),4326))),
('11071019','San Antonio','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.62049,-25.35553],[-57.61919,-25.35593],[-57.61617,-25.35627],[-57.61457,-25.35625],[-57.61355,-25.3559],[-57.61185,-25.35441],[-57.61027,-25.35445],[-57.6105,-25.35611],[-57.60942,-25.36001],[-57.61028,-25.36026],[-57.60948,-25.3622],[-57.61169,-25.36275],[-57.61801,-25.3636],[-57.61781,-25.36494],[-57.61859,-25.36504],[-57.61873,-25.36365],[-57.61979,-25.36361],[-57.62071,-25.36031],[-57.62049,-25.35553]]]}'),4326))),
('11071018','Cuatro Mojones','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.6007,-25.33733],[-57.59966,-25.33657],[-57.59905,-25.33636],[-57.59706,-25.33643],[-57.59631,-25.33582],[-57.59453,-25.33533],[-57.59396,-25.33485],[-57.59292,-25.33444],[-57.59246,-25.33398],[-57.59189,-25.33574],[-57.58979,-25.33513],[-57.58816,-25.33805],[-57.59049,-25.33885],[-57.58948,-25.34044],[-57.58852,-25.34003],[-57.58835,-25.34033],[-57.58614,-25.34141],[-57.59215,-25.35173],[-57.59366,-25.35099],[-57.59658,-25.34892],[-57.59689,-25.34957],[-57.59964,-25.34158],[-57.59897,-25.34139],[-57.6007,-25.33733]]]}'),4326))),
('11071017','Valle Apu''a I','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.6141,-25.35614],[-57.61374,-25.35475],[-57.6145,-25.35459],[-57.61412,-25.35318],[-57.61631,-25.35268],[-57.61749,-25.352],[-57.61586,-25.34967],[-57.61552,-25.34887],[-57.61606,-25.34097],[-57.61439,-25.34113],[-57.61349,-25.34101],[-57.61259,-25.34144],[-57.61086,-25.34167],[-57.60983,-25.34162],[-57.60887,-25.34109],[-57.60822,-25.34109],[-57.60561,-25.35075],[-57.60628,-25.35261],[-57.60634,-25.35563],[-57.60874,-25.35525],[-57.60878,-25.35463],[-57.61158,-25.35436],[-57.61185,-25.35441],[-57.61355,-25.3559],[-57.6141,-25.35614]]]}'),4326))),
('11071024','San Isidro','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.60261,-25.36937],[-57.60631,-25.36991],[-57.61034,-25.35678],[-57.6105,-25.35611],[-57.61027,-25.35445],[-57.60878,-25.35463],[-57.60874,-25.35525],[-57.60138,-25.35649],[-57.59959,-25.35672],[-57.59948,-25.35615],[-57.59574,-25.35782],[-57.60261,-25.36937]]]}'),4326))),
('11071023','Puerto Pabla','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.61623,-25.37032],[-57.6128,-25.36997],[-57.61281,-25.36979],[-57.60704,-25.36998],[-57.60261,-25.36937],[-57.60425,-25.37154],[-57.60597,-25.37536],[-57.6074,-25.37709],[-57.60819,-25.37932],[-57.60816,-25.37997],[-57.61192,-25.38608],[-57.61139,-25.38658],[-57.61126,-25.38698],[-57.61423,-25.38912],[-57.61613,-25.38792],[-57.62053,-25.38816],[-57.62299,-25.38768],[-57.62003,-25.3818],[-57.61943,-25.38104],[-57.61623,-25.37032]]]}'),4326))),
('11071022','Mbachio II','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.62064,-25.36055],[-57.61894,-25.36673],[-57.61647,-25.36952],[-57.61622,-25.37015],[-57.61632,-25.37101],[-57.61943,-25.38104],[-57.62003,-25.3818],[-57.62299,-25.38768],[-57.62729,-25.38683],[-57.63115,-25.38571],[-57.62525,-25.37838],[-57.62261,-25.37604],[-57.623,-25.37517],[-57.62208,-25.37474],[-57.62352,-25.37311],[-57.62587,-25.37193],[-57.62833,-25.3696],[-57.62977,-25.36569],[-57.62817,-25.36098],[-57.62774,-25.35815],[-57.62482,-25.35841],[-57.625,-25.3597],[-57.62631,-25.35959],[-57.62641,-25.36022],[-57.62064,-25.36055]]]}'),4326))),
('11071021','Cañada San Miguel','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.63531,-25.34939],[-57.62976,-25.35075],[-57.62947,-25.34975],[-57.62569,-25.35071],[-57.62577,-25.35196],[-57.62823,-25.35191],[-57.62855,-25.35313],[-57.62981,-25.35312],[-57.63057,-25.35571],[-57.63248,-25.36599],[-57.63296,-25.3659],[-57.63312,-25.36676],[-57.63401,-25.36657],[-57.63464,-25.36817],[-57.6353,-25.36754],[-57.63619,-25.36719],[-57.63746,-25.36602],[-57.63862,-25.36538],[-57.63816,-25.36465],[-57.63768,-25.36224],[-57.6369,-25.36226],[-57.63655,-25.35848],[-57.63669,-25.35508],[-57.63597,-25.35503],[-57.63608,-25.35369],[-57.63636,-25.3537],[-57.63641,-25.3531],[-57.63531,-25.34939]]]}'),4326))),
('11071012','La Victoria','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.5986,-25.33632],[-57.5985,-25.33608],[-57.59895,-25.33455],[-57.60121,-25.33049],[-57.59896,-25.32801],[-57.59747,-25.3291],[-57.59636,-25.32795],[-57.59571,-25.32848],[-57.59636,-25.32915],[-57.59561,-25.32987],[-57.59619,-25.33033],[-57.59438,-25.33283],[-57.59347,-25.33231],[-57.5924,-25.33398],[-57.59453,-25.33533],[-57.59631,-25.33582],[-57.59706,-25.33643],[-57.5986,-25.33632]]]}'),4326))),
('11071011','Santa Lucia','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.60517,-25.34028],[-57.60845,-25.33211],[-57.60773,-25.3319],[-57.60683,-25.33074],[-57.60571,-25.33166],[-57.60519,-25.33255],[-57.60121,-25.33049],[-57.59895,-25.33455],[-57.5985,-25.33608],[-57.5986,-25.33632],[-57.59966,-25.33657],[-57.60165,-25.33804],[-57.60404,-25.33903],[-57.60463,-25.33998],[-57.60517,-25.34028]]]}'),4326))),
('11071010','Santa Luisa','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.61281,-25.33367],[-57.60841,-25.33222],[-57.60517,-25.34028],[-57.60581,-25.3408],[-57.60684,-25.34078],[-57.60746,-25.34123],[-57.60879,-25.34108],[-57.6096,-25.34156],[-57.61044,-25.34163],[-57.61067,-25.33977],[-57.61124,-25.33739],[-57.61281,-25.33367]]]}'),4326))),
('11071009','Valle Yvate','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.61758,-25.32671],[-57.61729,-25.32678],[-57.61715,-25.32763],[-57.61348,-25.32709],[-57.61336,-25.32811],[-57.61254,-25.32802],[-57.61327,-25.33097],[-57.61322,-25.33265],[-57.61124,-25.33739],[-57.61067,-25.33977],[-57.61044,-25.34163],[-57.61259,-25.34144],[-57.61364,-25.341],[-57.61439,-25.34113],[-57.61596,-25.34095],[-57.61802,-25.34136],[-57.61884,-25.34113],[-57.61946,-25.34123],[-57.6208,-25.34076],[-57.62282,-25.34161],[-57.62421,-25.34153],[-57.62441,-25.34172],[-57.62469,-25.34169],[-57.62422,-25.34079],[-57.62359,-25.34024],[-57.61758,-25.32671]]]}'),4326))),
('11071016','Villa Cerro Cora','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.62035,-25.35385],[-57.61958,-25.35028],[-57.61968,-25.34854],[-57.62013,-25.34771],[-57.6202,-25.34498],[-57.61991,-25.34401],[-57.61918,-25.34412],[-57.61915,-25.3434],[-57.61847,-25.34351],[-57.61844,-25.3428],[-57.61919,-25.34269],[-57.61921,-25.3412],[-57.61793,-25.34135],[-57.61606,-25.34097],[-57.61552,-25.34887],[-57.61586,-25.34967],[-57.61749,-25.352],[-57.61631,-25.35268],[-57.61412,-25.35318],[-57.6145,-25.35459],[-57.61374,-25.35475],[-57.6141,-25.35614],[-57.61617,-25.35627],[-57.61919,-25.35593],[-57.62049,-25.35553],[-57.62035,-25.35385]]]}'),4326))),
('11071015','Villa Virginia','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.62577,-25.35198],[-57.62532,-25.34503],[-57.62577,-25.34343],[-57.62519,-25.34231],[-57.62474,-25.34165],[-57.62282,-25.34161],[-57.62099,-25.34078],[-57.61921,-25.3412],[-57.61919,-25.34269],[-57.61844,-25.3428],[-57.61847,-25.34351],[-57.61915,-25.3434],[-57.61918,-25.34412],[-57.61991,-25.34401],[-57.6202,-25.34498],[-57.62013,-25.34771],[-57.61968,-25.34854],[-57.61958,-25.35028],[-57.62035,-25.35385],[-57.62387,-25.35217],[-57.62577,-25.35198]]]}'),4326))),
('11071014','Centro Urbano','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.63089,-25.35048],[-57.6284,-25.34211],[-57.62707,-25.34199],[-57.62525,-25.34243],[-57.62577,-25.34343],[-57.62532,-25.34503],[-57.62569,-25.35071],[-57.62947,-25.34975],[-57.62976,-25.35075],[-57.63089,-25.35048]]]}'),4326))),
('11071013','Kennedy','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.63452,-25.34267],[-57.6284,-25.34211],[-57.63089,-25.35048],[-57.63643,-25.34909],[-57.63452,-25.34267]]]}'),4326))),
('11071003','Santo Domingo','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.61758,-25.32671],[-57.61271,-25.31588],[-57.61115,-25.31674],[-57.61147,-25.31735],[-57.60788,-25.31827],[-57.60835,-25.31978],[-57.60942,-25.32172],[-57.60951,-25.32573],[-57.61084,-25.32586],[-57.60841,-25.33222],[-57.61281,-25.33367],[-57.61322,-25.33265],[-57.61327,-25.33097],[-57.61254,-25.32802],[-57.61336,-25.32811],[-57.61348,-25.32709],[-57.61715,-25.32763],[-57.61729,-25.32678],[-57.61758,-25.32671]]]}'),4326))),
('11071001','Palomar','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.61837,-25.31784],[-57.61631,-25.31411],[-57.61463,-25.31252],[-57.61223,-25.3149],[-57.61475,-25.32049],[-57.6154,-25.32023],[-57.61837,-25.31784]]]}'),4326))),
('11071008','Mariscal Lopez','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.62599,-25.33167],[-57.62491,-25.33033],[-57.6247,-25.32964],[-57.61888,-25.32951],[-57.62359,-25.34024],[-57.62422,-25.34079],[-57.62397,-25.3403],[-57.62396,-25.33951],[-57.62599,-25.33167]]]}'),4326))),
('11071007','Santa Rosa II','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.63397,-25.34262],[-57.63391,-25.34119],[-57.63348,-25.34112],[-57.6333,-25.33966],[-57.63255,-25.33974],[-57.63237,-25.33843],[-57.63086,-25.3386],[-57.62928,-25.33843],[-57.62818,-25.33882],[-57.62721,-25.33865],[-57.62698,-25.3388],[-57.62683,-25.33931],[-57.62623,-25.33948],[-57.62629,-25.34045],[-57.62474,-25.34165],[-57.62525,-25.34243],[-57.62707,-25.34199],[-57.63397,-25.34262]]]}'),4326))),
('11071005','Pilar','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.60683,-25.33074],[-57.60235,-25.3256],[-57.59896,-25.32801],[-57.60147,-25.33071],[-57.60519,-25.33255],[-57.60571,-25.33166],[-57.60683,-25.33074]]]}'),4326))),
('11071004','Panambireta','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.60845,-25.33211],[-57.61084,-25.32586],[-57.60951,-25.32573],[-57.60946,-25.32237],[-57.60786,-25.3208],[-57.60445,-25.3237],[-57.60541,-25.32469],[-57.60314,-25.32652],[-57.60773,-25.3319],[-57.60845,-25.33211]]]}'),4326))),
('11141010','San Francisco','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50812,-25.33698],[-57.50599,-25.33591],[-57.50526,-25.33525],[-57.50438,-25.3337],[-57.50398,-25.33369],[-57.50318,-25.33301],[-57.50215,-25.33267],[-57.50146,-25.33207],[-57.50123,-25.33289],[-57.50237,-25.33304],[-57.50253,-25.33473],[-57.50241,-25.33549],[-57.50103,-25.33811],[-57.50232,-25.3387],[-57.50193,-25.33944],[-57.50559,-25.34119],[-57.50812,-25.33698]]]}'),4326))),
('11141009','San Isidro','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50344,-25.32977],[-57.503,-25.33095],[-57.50226,-25.33191],[-57.50174,-25.3317],[-57.50148,-25.33205],[-57.50162,-25.33225],[-57.50255,-25.33288],[-57.50318,-25.33301],[-57.50398,-25.33369],[-57.50438,-25.3337],[-57.50526,-25.33525],[-57.50616,-25.33603],[-57.50803,-25.33686],[-57.509,-25.33803],[-57.51028,-25.33656],[-57.51065,-25.33461],[-57.5092,-25.32564],[-57.50541,-25.32796],[-57.50344,-25.32977]]]}'),4326))),
('11141008','San Juan - Calle''i','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50018,-25.32432],[-57.49804,-25.3262],[-57.4977,-25.32585],[-57.49774,-25.32528],[-57.49598,-25.32608],[-57.49542,-25.32658],[-57.4939,-25.32734],[-57.49426,-25.32807],[-57.49378,-25.32827],[-57.49383,-25.32874],[-57.49413,-25.3287],[-57.49441,-25.32894],[-57.49596,-25.33084],[-57.49666,-25.33065],[-57.49796,-25.33126],[-57.49852,-25.33119],[-57.49921,-25.33155],[-57.50031,-25.3313],[-57.50144,-25.33203],[-57.50174,-25.3317],[-57.50219,-25.33195],[-57.503,-25.33095],[-57.50366,-25.32871],[-57.50451,-25.32761],[-57.50254,-25.3264],[-57.50018,-25.32432]]]}'),4326))),
('11141007','Sagrada Familia','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49632,-25.31995],[-57.49703,-25.32105],[-57.49904,-25.32332],[-57.50254,-25.3264],[-57.50449,-25.32754],[-57.50366,-25.32871],[-57.50344,-25.32977],[-57.50541,-25.32796],[-57.5092,-25.32564],[-57.5074,-25.31629],[-57.50335,-25.31771],[-57.50221,-25.31788],[-57.502,-25.31758],[-57.50064,-25.31828],[-57.49928,-25.31866],[-57.49632,-25.31995]]]}'),4326))),
('11141016','Santa Lucia','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49215,-25.34287],[-57.49118,-25.33893],[-57.48965,-25.33826],[-57.48957,-25.3386],[-57.48985,-25.33966],[-57.4881,-25.34002],[-57.48822,-25.34085],[-57.48982,-25.34339],[-57.49215,-25.34287]]]}'),4326))),
('11141014','Las Mercedes','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49118,-25.33893],[-57.49198,-25.33474],[-57.48985,-25.33376],[-57.48414,-25.33282],[-57.48554,-25.33627],[-57.48756,-25.33854],[-57.4881,-25.34002],[-57.48985,-25.33966],[-57.48957,-25.3386],[-57.48965,-25.33826],[-57.49118,-25.33893]]]}'),4326))),
('11141015','San Jose','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50309,-25.33999],[-57.50193,-25.33944],[-57.50232,-25.3387],[-57.5001,-25.3377],[-57.49996,-25.33845],[-57.49644,-25.33832],[-57.49518,-25.338],[-57.49397,-25.33679],[-57.4929,-25.33527],[-57.49198,-25.33474],[-57.49117,-25.33905],[-57.49215,-25.34287],[-57.49896,-25.34132],[-57.49967,-25.34137],[-57.50175,-25.34232],[-57.50309,-25.33999]]]}'),4326))),
('11141011','Santa Maria','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50103,-25.33811],[-57.50241,-25.33549],[-57.50253,-25.33473],[-57.50237,-25.33304],[-57.50123,-25.33289],[-57.50148,-25.33205],[-57.50042,-25.33133],[-57.49921,-25.33155],[-57.49852,-25.33119],[-57.49796,-25.33126],[-57.49666,-25.33065],[-57.49596,-25.33084],[-57.49441,-25.32894],[-57.49413,-25.3287],[-57.49383,-25.32874],[-57.49274,-25.33154],[-57.49261,-25.33149],[-57.49198,-25.33474],[-57.4929,-25.33527],[-57.49397,-25.33679],[-57.4954,-25.3381],[-57.49644,-25.33832],[-57.49996,-25.33845],[-57.5001,-25.3377],[-57.50103,-25.33811]]]}'),4326))),
('11141002','Villa Amelia','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.52148,-25.32353],[-57.52003,-25.32179],[-57.51951,-25.32146],[-57.51999,-25.32081],[-57.51884,-25.32011],[-57.51797,-25.31877],[-57.51134,-25.32381],[-57.51004,-25.32451],[-57.50906,-25.32472],[-57.51065,-25.33461],[-57.51028,-25.33656],[-57.509,-25.33803],[-57.50983,-25.33832],[-57.51081,-25.33697],[-57.5122,-25.33559],[-57.51724,-25.32939],[-57.52148,-25.32353]]]}'),4326))),
('11141001','Laurelty','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51134,-25.32381],[-57.52031,-25.31705],[-57.51751,-25.31483],[-57.51635,-25.30735],[-57.51666,-25.30688],[-57.51743,-25.30727],[-57.52186,-25.30312],[-57.52053,-25.30157],[-57.51602,-25.30415],[-57.51472,-25.30163],[-57.51376,-25.30187],[-57.51227,-25.30272],[-57.51142,-25.30267],[-57.5113,-25.30321],[-57.51014,-25.30472],[-57.50885,-25.306],[-57.5076,-25.3069],[-57.50547,-25.308],[-57.50804,-25.31915],[-57.50906,-25.32472],[-57.51004,-25.32451],[-57.51134,-25.32381]]]}'),4326))),
('11131017','Antigua Imagen','San Antonio',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.55199,-25.41656],[-57.54914,-25.41855],[-57.55514,-25.42581],[-57.56166,-25.43314],[-57.56583,-25.42875],[-57.56447,-25.42803],[-57.56261,-25.42643],[-57.56039,-25.42396],[-57.55945,-25.42447],[-57.5557,-25.42036],[-57.55539,-25.42038],[-57.55431,-25.41925],[-57.55199,-25.41656]]]}'),4326))),
('11131016','San Francisco','San Antonio',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.58843,-25.41198],[-57.5945,-25.40478],[-57.59779,-25.40177],[-57.5941,-25.39825],[-57.59278,-25.39725],[-57.57236,-25.39264],[-57.57258,-25.3871],[-57.57235,-25.38707],[-57.57198,-25.38489],[-57.57172,-25.3847],[-57.56765,-25.38865],[-57.56404,-25.39404],[-57.56339,-25.39434],[-57.56257,-25.39527],[-57.5641,-25.39698],[-57.56566,-25.39831],[-57.56586,-25.40003],[-57.56826,-25.40366],[-57.56936,-25.40416],[-57.57087,-25.40567],[-57.57222,-25.40631],[-57.57192,-25.40509],[-57.57245,-25.40532],[-57.57362,-25.4064],[-57.57514,-25.40728],[-57.5758,-25.40904],[-57.57697,-25.40907],[-57.57745,-25.40949],[-57.57814,-25.40972],[-57.57892,-25.40977],[-57.57986,-25.40953],[-57.58125,-25.41002],[-57.58319,-25.41015],[-57.58843,-25.41198]]]}'),4326))),
('11141006','Los Laureles','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49534,-25.31829],[-57.49093,-25.32172],[-57.49036,-25.32084],[-57.48725,-25.32236],[-57.48662,-25.32118],[-57.48444,-25.32229],[-57.4859,-25.32472],[-57.48502,-25.32478],[-57.48446,-25.32505],[-57.48482,-25.32519],[-57.48568,-25.32622],[-57.48621,-25.32647],[-57.488,-25.32672],[-57.48929,-25.32726],[-57.49173,-25.32736],[-57.49219,-25.32866],[-57.49264,-25.32886],[-57.49383,-25.32874],[-57.49378,-25.32827],[-57.49426,-25.32807],[-57.4939,-25.32734],[-57.49542,-25.32658],[-57.49598,-25.32608],[-57.49774,-25.32528],[-57.4977,-25.32585],[-57.49804,-25.3262],[-57.50018,-25.32432],[-57.49845,-25.32275],[-57.49703,-25.32105],[-57.49534,-25.31829]]]}'),4326))),
('11141005','Virgen de los Remedios','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49534,-25.31829],[-57.49379,-25.31482],[-57.4933,-25.31411],[-57.49282,-25.31468],[-57.49225,-25.31501],[-57.49196,-25.31552],[-57.49105,-25.31577],[-57.49092,-25.316],[-57.4903,-25.316],[-57.48982,-25.31633],[-57.48942,-25.31613],[-57.48854,-25.31607],[-57.48769,-25.31687],[-57.4867,-25.31725],[-57.4862,-25.31766],[-57.48555,-25.31723],[-57.48288,-25.31807],[-57.48067,-25.31849],[-57.48076,-25.31961],[-57.48024,-25.31985],[-57.47849,-25.32187],[-57.47741,-25.32284],[-57.47498,-25.32446],[-57.47405,-25.32473],[-57.47706,-25.32488],[-57.4777,-25.32459],[-57.47862,-25.3246],[-57.47932,-25.32483],[-57.48005,-25.32448],[-57.48225,-25.32463],[-57.48267,-25.32448],[-57.48309,-25.32401],[-57.48352,-25.32394],[-57.48415,-25.32439],[-57.48446,-25.32505],[-57.48502,-25.32478],[-57.4859,-25.32472],[-57.48444,-25.32229],[-57.48662,-25.32118],[-57.48725,-25.32236],[-57.49036,-25.32084],[-57.49093,-25.32172],[-57.49534,-25.31829]]]}'),4326))),
('11141004','Santo Rey','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.5074,-25.31629],[-57.5055,-25.30815],[-57.50303,-25.30927],[-57.50174,-25.31008],[-57.50107,-25.31009],[-57.50042,-25.31051],[-57.49959,-25.31057],[-57.49905,-25.31094],[-57.49761,-25.3114],[-57.49664,-25.31119],[-57.49617,-25.31132],[-57.49566,-25.31177],[-57.49555,-25.31145],[-57.49479,-25.31157],[-57.49434,-25.3113],[-57.49315,-25.31378],[-57.49379,-25.31482],[-57.49552,-25.31865],[-57.49632,-25.31995],[-57.49928,-25.31866],[-57.50064,-25.31828],[-57.502,-25.31758],[-57.50221,-25.31788],[-57.50335,-25.31771],[-57.5074,-25.31629]]]}'),4326))),
('11141003','San Miguel','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.52384,-25.30138],[-57.51743,-25.30727],[-57.51666,-25.30688],[-57.51633,-25.30745],[-57.51751,-25.31483],[-57.52031,-25.31705],[-57.52575,-25.31136],[-57.52866,-25.30728],[-57.53119,-25.30435],[-57.53328,-25.30266],[-57.53423,-25.29912],[-57.53596,-25.2958],[-57.53262,-25.29755],[-57.53127,-25.29747],[-57.53015,-25.29669],[-57.52964,-25.29655],[-57.52833,-25.29662],[-57.52711,-25.29836],[-57.5273,-25.29848],[-57.52618,-25.30014],[-57.52521,-25.30098],[-57.52452,-25.30038],[-57.52365,-25.3012],[-57.52384,-25.30138]]]}'),4326))),
('11131007','La Merced','San Antonio',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.56047,-25.40865],[-57.56085,-25.40899],[-57.56397,-25.40813],[-57.5709,-25.40568],[-57.56936,-25.40416],[-57.56826,-25.40366],[-57.56586,-25.40003],[-57.5656,-25.39823],[-57.5641,-25.39698],[-57.56214,-25.3949],[-57.56074,-25.39476],[-57.55953,-25.39419],[-57.55746,-25.39674],[-57.55568,-25.39958],[-57.55655,-25.39984],[-57.55749,-25.40051],[-57.5571,-25.40101],[-57.55925,-25.40266],[-57.56251,-25.40699],[-57.56047,-25.40865]]]}'),4326))),
('11131004','Maria Auxiliadora','San Antonio',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.56495,-25.43637],[-57.57462,-25.42598],[-57.56928,-25.42298],[-57.56642,-25.42105],[-57.56044,-25.42401],[-57.56261,-25.42643],[-57.56447,-25.42803],[-57.56583,-25.42875],[-57.56166,-25.43314],[-57.56495,-25.43637]]]}'),4326))),
('11131003','San Blas','San Antonio',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.57462,-25.42598],[-57.58013,-25.42082],[-57.5745,-25.41691],[-57.57257,-25.41616],[-57.57222,-25.41695],[-57.56813,-25.4158],[-57.56044,-25.41198],[-57.56019,-25.41254],[-57.55902,-25.41203],[-57.55794,-25.41119],[-57.55434,-25.41445],[-57.56008,-25.41845],[-57.566,-25.42128],[-57.56642,-25.42105],[-57.56928,-25.42298],[-57.57462,-25.42598]]]}'),4326))),
('11131002','Pueblo','San Antonio',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.58013,-25.42082],[-57.58446,-25.41694],[-57.58843,-25.41198],[-57.58319,-25.41015],[-57.58125,-25.41002],[-57.57986,-25.40953],[-57.57892,-25.40977],[-57.57814,-25.40972],[-57.57745,-25.40949],[-57.57697,-25.40907],[-57.57595,-25.4091],[-57.57568,-25.40895],[-57.57514,-25.40728],[-57.57362,-25.4064],[-57.57203,-25.40508],[-57.57222,-25.40631],[-57.5709,-25.40568],[-57.56397,-25.40813],[-57.56085,-25.40899],[-57.56053,-25.40877],[-57.55794,-25.41119],[-57.55902,-25.41203],[-57.56019,-25.41254],[-57.56044,-25.41198],[-57.56813,-25.4158],[-57.57222,-25.41695],[-57.57257,-25.41616],[-57.5745,-25.41691],[-57.58013,-25.42082]]]}'),4326))),
('11131013','San Jorge','San Antonio',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.56495,-25.43637],[-57.56114,-25.43264],[-57.55514,-25.42581],[-57.54914,-25.41855],[-57.54335,-25.42225],[-57.54083,-25.42324],[-57.54473,-25.42679],[-57.54573,-25.4268],[-57.54657,-25.4275],[-57.54654,-25.4284],[-57.55207,-25.43321],[-57.54882,-25.43661],[-57.54996,-25.43761],[-57.5504,-25.43743],[-57.55387,-25.4405],[-57.55941,-25.44375],[-57.56275,-25.43887],[-57.56495,-25.43637]]]}'),4326))),
('11131012','Acosta Ñu','San Antonio',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.54914,-25.41855],[-57.54485,-25.41341],[-57.54125,-25.41041],[-57.53917,-25.41808],[-57.53861,-25.42151],[-57.54083,-25.42324],[-57.54335,-25.42225],[-57.54914,-25.41855]]]}'),4326))),
('11131009','Naranjaty','San Antonio',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.55945,-25.42447],[-57.566,-25.42128],[-57.56008,-25.41845],[-57.55434,-25.41445],[-57.55199,-25.41656],[-57.55431,-25.41925],[-57.55539,-25.42038],[-57.5557,-25.42036],[-57.55945,-25.42447]]]}'),4326))),
('11131008','San Roque','San Antonio',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.55155,-25.41696],[-57.56053,-25.40877],[-57.56047,-25.40865],[-57.56251,-25.40699],[-57.55925,-25.40266],[-57.5571,-25.40101],[-57.55749,-25.40051],[-57.55655,-25.39984],[-57.55568,-25.39958],[-57.55123,-25.40734],[-57.55072,-25.40717],[-57.54776,-25.41037],[-57.5469,-25.40958],[-57.54649,-25.40989],[-57.54594,-25.41203],[-57.54425,-25.41289],[-57.54914,-25.41855],[-57.55155,-25.41696]]]}'),4326))),
('11121007','Salinas','Ñemby',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.55288,-25.38858],[-57.55157,-25.38907],[-57.55094,-25.38966],[-57.55199,-25.38995],[-57.55145,-25.39329],[-57.54935,-25.39381],[-57.54783,-25.40481],[-57.54752,-25.40478],[-57.54698,-25.40885],[-57.54654,-25.40916],[-57.54776,-25.41037],[-57.55072,-25.40717],[-57.55123,-25.40734],[-57.55746,-25.39674],[-57.55953,-25.39419],[-57.56074,-25.39476],[-57.562,-25.39484],[-57.56257,-25.39527],[-57.56368,-25.39419],[-57.56311,-25.39365],[-57.56196,-25.39323],[-57.56103,-25.39361],[-57.56056,-25.39227],[-57.5599,-25.3921],[-57.55864,-25.39081],[-57.55632,-25.38963],[-57.55288,-25.38858]]]}'),4326))),
('11121002','Pa''i Ñu','Ñemby',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.54446,-25.39416],[-57.54471,-25.39271],[-57.54708,-25.39008],[-57.54872,-25.38605],[-57.55163,-25.38265],[-57.5572,-25.37406],[-57.56518,-25.36319],[-57.5569,-25.36682],[-57.55682,-25.36763],[-57.55639,-25.36784],[-57.55311,-25.36752],[-57.55333,-25.3638],[-57.55097,-25.36388],[-57.55088,-25.36553],[-57.55015,-25.36544],[-57.55006,-25.36571],[-57.54544,-25.3654],[-57.54028,-25.36592],[-57.54064,-25.36717],[-57.53908,-25.36788],[-57.53219,-25.36974],[-57.53246,-25.37062],[-57.52688,-25.37239],[-57.53301,-25.38382],[-57.53361,-25.38528],[-57.53414,-25.38519],[-57.53669,-25.39406],[-57.5388,-25.39358],[-57.53961,-25.39607],[-57.54446,-25.39416]]]}'),4326))),
('11121005','Centro','Ñemby',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.54379,-25.39997],[-57.54853,-25.40006],[-57.54935,-25.39381],[-57.55145,-25.39329],[-57.55199,-25.38995],[-57.55094,-25.38966],[-57.55157,-25.38907],[-57.55288,-25.38858],[-57.55079,-25.38751],[-57.54973,-25.38491],[-57.54872,-25.38605],[-57.54708,-25.39008],[-57.54501,-25.39225],[-57.54457,-25.39304],[-57.54444,-25.39385],[-57.54466,-25.39562],[-57.54431,-25.39819],[-57.54379,-25.39997]]]}'),4326))),
('11121004','Vista Alegre','Ñemby',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.54853,-25.40006],[-57.54379,-25.39997],[-57.5426,-25.40473],[-57.54654,-25.40916],[-57.54698,-25.40885],[-57.54735,-25.40578],[-57.54752,-25.40478],[-57.54783,-25.40481],[-57.54853,-25.40006]]]}'),4326))),
('11121018','3 de Mayo','Ñemby',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.5469,-25.40958],[-57.54391,-25.40612],[-57.5426,-25.40473],[-57.54125,-25.41041],[-57.54425,-25.41289],[-57.54594,-25.41203],[-57.54649,-25.40989],[-57.5469,-25.40958]]]}'),4326))),
('11121017','Los Naranjos','Ñemby',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53961,-25.39607],[-57.53543,-25.39796],[-57.5364,-25.39895],[-57.53803,-25.40216],[-57.53946,-25.40186],[-57.5393,-25.40146],[-57.54056,-25.40116],[-57.54077,-25.40187],[-57.54052,-25.40194],[-57.54157,-25.40589],[-57.54231,-25.40607],[-57.54431,-25.39819],[-57.54468,-25.39525],[-57.54446,-25.39416],[-57.53961,-25.39607]]]}'),4326))),
('11121013','Caaguazu','Ñemby',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53543,-25.39796],[-57.53466,-25.39821],[-57.53313,-25.39776],[-57.53128,-25.39916],[-57.52236,-25.40425],[-57.52179,-25.40347],[-57.5198,-25.40452],[-57.51937,-25.40397],[-57.5198,-25.40374],[-57.51906,-25.40298],[-57.51662,-25.40474],[-57.51673,-25.40516],[-57.51155,-25.40598],[-57.51163,-25.40658],[-57.5085,-25.40708],[-57.50878,-25.40835],[-57.51532,-25.40734],[-57.51314,-25.41572],[-57.51392,-25.41594],[-57.51366,-25.41705],[-57.51889,-25.41807],[-57.52144,-25.41925],[-57.52661,-25.41794],[-57.52618,-25.41575],[-57.53216,-25.41293],[-57.53253,-25.41384],[-57.53871,-25.41347],[-57.54044,-25.41365],[-57.54231,-25.40607],[-57.54157,-25.40589],[-57.54052,-25.40194],[-57.54077,-25.40187],[-57.54056,-25.40116],[-57.5393,-25.40146],[-57.53946,-25.40186],[-57.53803,-25.40216],[-57.5364,-25.39895],[-57.53543,-25.39796]]]}'),4326))),
('11121012','Rincon','Ñemby',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53961,-25.39607],[-57.5388,-25.39358],[-57.53669,-25.39406],[-57.53414,-25.38519],[-57.53361,-25.38528],[-57.53301,-25.38382],[-57.53192,-25.38204],[-57.52916,-25.38321],[-57.52689,-25.37888],[-57.52554,-25.37949],[-57.52422,-25.37693],[-57.52151,-25.37813],[-57.5202,-25.37564],[-57.51831,-25.37648],[-57.52039,-25.3794],[-57.51971,-25.37971],[-57.52327,-25.38577],[-57.52129,-25.38673],[-57.52054,-25.38542],[-57.51929,-25.38611],[-57.51974,-25.38717],[-57.51907,-25.38747],[-57.51922,-25.38851],[-57.51828,-25.38851],[-57.51825,-25.38823],[-57.51749,-25.3882],[-57.51733,-25.38959],[-57.5162,-25.38927],[-57.51437,-25.39379],[-57.51456,-25.39376],[-57.51446,-25.39409],[-57.50734,-25.40311],[-57.51581,-25.40186],[-57.51662,-25.40474],[-57.51906,-25.40298],[-57.5198,-25.40374],[-57.51937,-25.40397],[-57.5198,-25.40452],[-57.52179,-25.40347],[-57.52236,-25.40425],[-57.53128,-25.39916],[-57.53313,-25.39776],[-57.53489,-25.39819],[-57.53961,-25.39607]]]}'),4326))),
('11101019','Central II','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53452,-25.19445],[-57.52486,-25.20251],[-57.52402,-25.20254],[-57.52311,-25.20201],[-57.52282,-25.2022],[-57.52446,-25.20369],[-57.52596,-25.20554],[-57.52758,-25.20819],[-57.53123,-25.20653],[-57.53146,-25.20666],[-57.53245,-25.20371],[-57.53302,-25.20103],[-57.53537,-25.19769],[-57.53452,-25.19445]]]}'),4326))),
('11101018','La Concordia Monseñor Bogarin','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.52317,-25.20247],[-57.51398,-25.2101],[-57.51253,-25.20872],[-57.51072,-25.2103],[-57.51647,-25.21472],[-57.51736,-25.21623],[-57.52013,-25.2185],[-57.52508,-25.22178],[-57.52622,-25.22028],[-57.5278,-25.21954],[-57.53083,-25.21761],[-57.52914,-25.21306],[-57.52863,-25.21063],[-57.52792,-25.20883],[-57.52596,-25.20554],[-57.52446,-25.20369],[-57.52317,-25.20247]]]}'),4326))),
('11101016','San Jorge','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.5487,-25.2255],[-57.53577,-25.22922],[-57.53791,-25.2324],[-57.53985,-25.23621],[-57.55082,-25.23247],[-57.55307,-25.23132],[-57.55213,-25.22965],[-57.55175,-25.22982],[-57.55234,-25.22896],[-57.55182,-25.22782],[-57.54974,-25.22866],[-57.54968,-25.2283],[-57.54993,-25.22794],[-57.5487,-25.2255]]]}'),4326))),
('11101015','San Blas','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53791,-25.2324],[-57.53487,-25.22789],[-57.53279,-25.22848],[-57.52998,-25.22998],[-57.52599,-25.23012],[-57.52341,-25.23075],[-57.52081,-25.23046],[-57.51975,-25.23053],[-57.52015,-25.23118],[-57.52155,-25.23548],[-57.52263,-25.23673],[-57.52314,-25.2378],[-57.52481,-25.24279],[-57.52785,-25.24119],[-57.52876,-25.24196],[-57.53061,-25.24128],[-57.53011,-25.23992],[-57.53274,-25.23834],[-57.53311,-25.2389],[-57.53598,-25.23716],[-57.53654,-25.23783],[-57.53836,-25.23649],[-57.53884,-25.23707],[-57.5399,-25.23632],[-57.53791,-25.2324]]]}'),4326))),
('11101010','Bañado','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.56033,-25.19936],[-57.55135,-25.20124],[-57.55311,-25.21203],[-57.55522,-25.21159],[-57.55585,-25.21246],[-57.5564,-25.21337],[-57.55679,-25.21463],[-57.5578,-25.21631],[-57.55851,-25.21822],[-57.56079,-25.22153],[-57.56226,-25.22497],[-57.56306,-25.22474],[-57.5646,-25.22558],[-57.56573,-25.22568],[-57.57399,-25.22311],[-57.57064,-25.21666],[-57.56475,-25.20763],[-57.56033,-25.19936]]]}'),4326))),
('11101009','Remanso','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.54216,-25.18809],[-57.54272,-25.18914],[-57.5447,-25.19956],[-57.54522,-25.19948],[-57.54568,-25.20217],[-57.55135,-25.20124],[-57.56033,-25.19936],[-57.55935,-25.19746],[-57.55635,-25.19317],[-57.55397,-25.19024],[-57.54639,-25.1845],[-57.54216,-25.18809]]]}'),4326))),
('11101008','Maria Auxiliadora','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53245,-25.20371],[-57.53259,-25.20438],[-57.53982,-25.20467],[-57.54043,-25.20317],[-57.54569,-25.20219],[-57.54522,-25.19948],[-57.5447,-25.19956],[-57.54272,-25.18914],[-57.54216,-25.18809],[-57.53452,-25.19445],[-57.53537,-25.19769],[-57.53308,-25.20089],[-57.53245,-25.20371]]]}'),4326))),
('11101007','Central','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53996,-25.20466],[-57.53259,-25.20438],[-57.53235,-25.2037],[-57.53146,-25.20666],[-57.53123,-25.20653],[-57.52758,-25.20819],[-57.5285,-25.21021],[-57.52914,-25.21306],[-57.53162,-25.21984],[-57.53715,-25.218],[-57.54337,-25.21632],[-57.54296,-25.21437],[-57.54158,-25.21477],[-57.54108,-25.21094],[-57.53996,-25.20466]]]}'),4326))),
('11101014','La Asuncion','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53487,-25.22789],[-57.53412,-25.22668],[-57.53083,-25.21761],[-57.5278,-25.21954],[-57.52598,-25.22046],[-57.52508,-25.22178],[-57.52492,-25.22383],[-57.52523,-25.22537],[-57.52693,-25.22933],[-57.52704,-25.23008],[-57.52998,-25.22998],[-57.53279,-25.22848],[-57.53487,-25.22789]]]}'),4326))),
('11101013','Defensores del Chaco','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.54678,-25.2155],[-57.53715,-25.218],[-57.53162,-25.21984],[-57.53412,-25.22668],[-57.53577,-25.22922],[-57.5487,-25.2255],[-57.54851,-25.22515],[-57.54762,-25.22542],[-57.54709,-25.22425],[-57.54649,-25.22206],[-57.54761,-25.22182],[-57.54676,-25.21818],[-57.54678,-25.2155]]]}'),4326))),
('11101011','Villa Margarita','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.55135,-25.20124],[-57.54043,-25.20317],[-57.53982,-25.20467],[-57.53996,-25.20466],[-57.54108,-25.21094],[-57.54158,-25.21477],[-57.54296,-25.21437],[-57.54337,-25.21632],[-57.55629,-25.21313],[-57.55522,-25.21159],[-57.55311,-25.21203],[-57.55135,-25.20124]]]}'),4326))),
('11101012','Rosa Mistica','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.56091,-25.22179],[-57.55851,-25.21822],[-57.5578,-25.21631],[-57.55679,-25.21463],[-57.55629,-25.21313],[-57.54678,-25.2155],[-57.54676,-25.21818],[-57.54761,-25.22182],[-57.54649,-25.22206],[-57.54709,-25.22425],[-57.54762,-25.22542],[-57.55959,-25.22179],[-57.55975,-25.22212],[-57.56091,-25.22179]]]}'),4326))),
('11091026','Ita Angu''a','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.43868,-25.24516],[-57.43701,-25.24312],[-57.43629,-25.24252],[-57.43455,-25.23805],[-57.43074,-25.23916],[-57.42755,-25.23958],[-57.4249,-25.23879],[-57.42268,-25.23785],[-57.42215,-25.23743],[-57.41873,-25.2392],[-57.41927,-25.24243],[-57.41936,-25.24867],[-57.42357,-25.24903],[-57.425,-25.24947],[-57.42566,-25.24906],[-57.4272,-25.24967],[-57.4277,-25.24955],[-57.42883,-25.24978],[-57.42925,-25.24962],[-57.43068,-25.24828],[-57.43192,-25.24792],[-57.43354,-25.24701],[-57.43464,-25.24688],[-57.43615,-25.24569],[-57.43743,-25.245],[-57.43799,-25.24523],[-57.43868,-25.24516]]]}'),4326))),
('11091025','Marin Ka''aguy','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.43868,-25.24516],[-57.44048,-25.24427],[-57.44417,-25.24858],[-57.44554,-25.24773],[-57.44601,-25.24824],[-57.44576,-25.24842],[-57.44777,-25.25072],[-57.4475,-25.2508],[-57.44908,-25.25304],[-57.45021,-25.2524],[-57.45053,-25.25287],[-57.45095,-25.25264],[-57.45051,-25.25195],[-57.45165,-25.25148],[-57.4488,-25.24414],[-57.45469,-25.2422],[-57.45717,-25.24183],[-57.45806,-25.24188],[-57.45795,-25.24132],[-57.45878,-25.2409],[-57.46215,-25.23991],[-57.46341,-25.2393],[-57.46577,-25.23631],[-57.46725,-25.23511],[-57.46639,-25.23475],[-57.4673,-25.23249],[-57.46604,-25.23216],[-57.46592,-25.23253],[-57.46276,-25.23148],[-57.4612,-25.2314],[-57.4612,-25.22966],[-57.45851,-25.22992],[-57.44897,-25.23156],[-57.44958,-25.23394],[-57.45072,-25.23597],[-57.44992,-25.23575],[-57.44818,-25.23566],[-57.44778,-25.23476],[-57.44729,-25.2343],[-57.44676,-25.23383],[-57.44616,-25.23383],[-57.44522,-25.23295],[-57.44405,-25.23233],[-57.44342,-25.23124],[-57.44179,-25.22991],[-57.43956,-25.23034],[-57.43999,-25.23146],[-57.44098,-25.23314],[-57.44139,-25.2341],[-57.44117,-25.23419],[-57.44202,-25.23603],[-57.43992,-25.23687],[-57.43744,-25.2371],[-57.43455,-25.23805],[-57.43629,-25.24252],[-57.43701,-25.24312],[-57.43868,-25.24516]]]}'),4326))),
('11091024','Tarumandy','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44179,-25.22991],[-57.44075,-25.22942],[-57.44026,-25.22884],[-57.43997,-25.22644],[-57.44007,-25.22521],[-57.44116,-25.22283],[-57.44247,-25.22172],[-57.44366,-25.22173],[-57.4435,-25.221],[-57.44333,-25.22106],[-57.44302,-25.22051],[-57.43611,-25.21876],[-57.43604,-25.21835],[-57.43495,-25.21753],[-57.43431,-25.21729],[-57.43129,-25.2172],[-57.43206,-25.19179],[-57.43073,-25.19184],[-57.43014,-25.19168],[-57.42843,-25.18995],[-57.42702,-25.18946],[-57.42579,-25.18951],[-57.4246,-25.19051],[-57.42277,-25.19329],[-57.4187,-25.19583],[-57.41696,-25.19733],[-57.41664,-25.19747],[-57.41624,-25.19737],[-57.415,-25.19673],[-57.41431,-25.19568],[-57.41304,-25.19202],[-57.41235,-25.18886],[-57.41172,-25.18698],[-57.41018,-25.1847],[-57.40957,-25.18427],[-57.40959,-25.18309],[-57.40872,-25.18277],[-57.40777,-25.18282],[-57.40548,-25.18246],[-57.40514,-25.18261],[-57.40471,-25.18248],[-57.4045,-25.18292],[-57.40358,-25.18252],[-57.40276,-25.1828],[-57.40249,-25.18225],[-57.40195,-25.18225],[-57.40143,-25.18169],[-57.40149,-25.18121],[-57.40212,-25.18053],[-57.40192,-25.1802],[-57.40139,-25.18032],[-57.40066,-25.18001],[-57.40026,-25.18051],[-57.40052,-25.18164],[-57.40149,-25.18284],[-57.40072,-25.18403],[-57.40064,-25.18466],[-57.40087,-25.18583],[-57.40069,-25.18616],[-57.39983,-25.18679],[-57.39899,-25.18697],[-57.3986,-25.18656],[-57.39892,-25.1855],[-57.39875,-25.18521],[-57.39772,-25.185],[-57.39644,-25.18543],[-57.39523,-25.18553],[-57.39591,-25.18685],[-57.39561,-25.18709],[-57.39473,-25.18726],[-57.39465,-25.18787],[-57.39419,-25.18865],[-57.3945,-25.18884],[-57.39494,-25.1883],[-57.39517,-25.18843],[-57.396,-25.1908],[-57.3961,-25.19221],[-57.39594,-25.19254],[-57.39498,-25.19324],[-57.39445,-25.19346],[-57.39406,-25.1934],[-57.3937,-25.19279],[-57.39446,-25.19181],[-57.39445,-25.19145],[-57.3937,-25.1905],[-57.39286,-25.19044],[-57.39328,-25.19284],[-57.39302,-25.19463],[-57.39277,-25.19487],[-57.39236,-25.19489],[-57.39184,-25.19415],[-57.39172,-25.19512],[-57.39146,-25.19541],[-57.39051,-25.19556],[-57.38996,-25.19517],[-57.38949,-25.19543],[-57.38909,-25.19606],[-57.38803,-25.19617],[-57.38796,-25.19691],[-57.3874,-25.19803],[-57.38749,-25.1982],[-57.38793,-25.19825],[-57.38802,-25.19875],[-57.38785,-25.19898],[-57.38729,-25.19905],[-57.38706,-25.19927],[-57.38679,-25.19984],[-57.38673,-25.20063],[-57.38626,-25.2005],[-57.38536,-25.19913],[-57.38424,-25.19921],[-57.38418,-25.19902],[-57.38459,-25.19847],[-57.38394,-25.19816],[-57.38263,-25.19838],[-57.38207,-25.19917],[-57.38243,-25.19962],[-57.38383,-25.19946],[-57.38398,-25.20058],[-57.38283,-25.20192],[-57.38262,-25.20193],[-57.38218,-25.20141],[-57.37945,-25.20089],[-57.37913,-25.20101],[-57.37916,-25.20144],[-57.37885,-25.20168],[-57.37762,-25.20189],[-57.37675,-25.20257],[-57.37652,-25.20253],[-57.37644,-25.20198],[-57.37528,-25.20181],[-57.37509,-25.20224],[-57.37516,-25.20271],[-57.37435,-25.20292],[-57.37441,-25.20358],[-57.37408,-25.20404],[-57.37477,-25.20447],[-57.37506,-25.20509],[-57.37519,-25.20621],[-57.37437,-25.20635],[-57.37355,-25.20727],[-57.37371,-25.20866],[-57.37203,-25.2088],[-57.37172,-25.20835],[-57.3712,-25.20826],[-57.37105,-25.20923],[-57.37024,-25.20988],[-57.36975,-25.21062],[-57.36913,-25.21096],[-57.36857,-25.2118],[-57.36812,-25.21168],[-57.36796,-25.21117],[-57.36742,-25.21093],[-57.36586,-25.21142],[-57.36559,-25.21191],[-57.36558,-25.2125],[-57.36604,-25.21287],[-57.36626,-25.21368],[-57.36594,-25.21388],[-57.36502,-25.21541],[-57.36407,-25.21522],[-57.36365,-25.21552],[-57.36338,-25.21624],[-57.38193,-25.21955],[-57.3927,-25.21223],[-57.39659,-25.21636],[-57.40016,-25.21901],[-57.40386,-25.2212],[-57.40539,-25.22235],[-57.40602,-25.22327],[-57.4077,-25.23067],[-57.40745,-25.23221],[-57.40498,-25.23236],[-57.40507,-25.23636],[-57.40757,-25.23639],[-57.40826,-25.23762],[-57.40977,-25.23921],[-57.4112,-25.23973],[-57.41231,-25.24076],[-57.41385,-25.24077],[-57.41477,-25.24103],[-57.41526,-25.24142],[-57.4159,-25.24246],[-57.41747,-25.24299],[-57.41926,-25.24299],[-57.41873,-25.2392],[-57.42215,-25.23743],[-57.42268,-25.23785],[-57.42543,-25.239],[-57.42776,-25.23958],[-57.43129,-25.23903],[-57.4371,-25.23719],[-57.4401,-25.23682],[-57.44202,-25.23603],[-57.44117,-25.23419],[-57.44139,-25.2341],[-57.44098,-25.23314],[-57.43999,-25.23146],[-57.43956,-25.23034],[-57.44179,-25.22991]]]}'),4326))),
('11091023','Itapuami','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.43206,-25.19179],[-57.43129,-25.2172],[-57.43431,-25.21729],[-57.43495,-25.21753],[-57.43604,-25.21835],[-57.43611,-25.21876],[-57.44302,-25.22051],[-57.44333,-25.22106],[-57.4435,-25.221],[-57.44366,-25.22173],[-57.44247,-25.22172],[-57.44116,-25.22283],[-57.44007,-25.22521],[-57.43997,-25.22644],[-57.44018,-25.22861],[-57.44058,-25.22927],[-57.44179,-25.22991],[-57.44342,-25.23124],[-57.44405,-25.23233],[-57.44522,-25.23295],[-57.44616,-25.23383],[-57.44676,-25.23383],[-57.44778,-25.23476],[-57.44818,-25.23566],[-57.44992,-25.23575],[-57.45072,-25.23597],[-57.44958,-25.23394],[-57.44897,-25.23156],[-57.45851,-25.22992],[-57.4612,-25.22966],[-57.4612,-25.2314],[-57.46276,-25.23148],[-57.46592,-25.23253],[-57.46604,-25.23216],[-57.4673,-25.23249],[-57.46863,-25.22918],[-57.46717,-25.2288],[-57.46744,-25.22784],[-57.46782,-25.22797],[-57.46808,-25.22714],[-57.46839,-25.22724],[-57.47132,-25.21988],[-57.46453,-25.21891],[-57.46142,-25.21704],[-57.45843,-25.21415],[-57.45711,-25.21353],[-57.45517,-25.21312],[-57.45092,-25.21263],[-57.44873,-25.21278],[-57.44923,-25.20986],[-57.44838,-25.20763],[-57.44869,-25.20642],[-57.44728,-25.20589],[-57.44534,-25.2055],[-57.44462,-25.20514],[-57.4431,-25.20353],[-57.4416,-25.20234],[-57.44054,-25.19871],[-57.43938,-25.19623],[-57.43954,-25.19573],[-57.4388,-25.19565],[-57.43812,-25.19492],[-57.43758,-25.19393],[-57.43599,-25.1925],[-57.43317,-25.19206],[-57.43242,-25.19177],[-57.43206,-25.19179]]]}'),4326))),
('11101004','Ka''aguy Kupe','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51603,-25.20827],[-57.51436,-25.20661],[-57.51467,-25.20618],[-57.51294,-25.20527],[-57.51255,-25.20579],[-57.50671,-25.2036],[-57.50919,-25.19763],[-57.50776,-25.19714],[-57.50802,-25.19649],[-57.50559,-25.19563],[-57.50521,-25.19642],[-57.50315,-25.19568],[-57.50037,-25.19545],[-57.50054,-25.19682],[-57.49979,-25.1986],[-57.50015,-25.20057],[-57.49963,-25.20202],[-57.49946,-25.20348],[-57.50013,-25.20403],[-57.50144,-25.20402],[-57.50167,-25.20459],[-57.50079,-25.20508],[-57.5008,-25.20545],[-57.50127,-25.2057],[-57.50243,-25.20587],[-57.50278,-25.20683],[-57.50364,-25.20763],[-57.50353,-25.20797],[-57.50221,-25.20838],[-57.50195,-25.20888],[-57.50278,-25.21017],[-57.50384,-25.21109],[-57.50441,-25.21128],[-57.50511,-25.2108],[-57.50699,-25.21039],[-57.5089,-25.2114],[-57.51072,-25.2103],[-57.51253,-25.20872],[-57.51398,-25.2101],[-57.51603,-25.20827]]]}'),4326))),
('11101003','Arekaja','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.52317,-25.20247],[-57.52093,-25.20061],[-57.50505,-25.1921],[-57.50136,-25.1909],[-57.50019,-25.19164],[-57.50006,-25.19318],[-57.50049,-25.19426],[-57.50037,-25.19545],[-57.50315,-25.19568],[-57.50521,-25.19642],[-57.50559,-25.19563],[-57.50802,-25.19649],[-57.50776,-25.19714],[-57.50919,-25.19763],[-57.50671,-25.2036],[-57.51255,-25.20579],[-57.51294,-25.20527],[-57.51467,-25.20618],[-57.51436,-25.20661],[-57.51603,-25.20827],[-57.52264,-25.20299],[-57.52317,-25.20247]]]}'),4326))),
('11101002','Surubi-Y','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51926,-25.19969],[-57.52033,-25.19834],[-57.52381,-25.19272],[-57.52198,-25.19104],[-57.52115,-25.19074],[-57.5211,-25.19004],[-57.51802,-25.18706],[-57.51913,-25.18635],[-57.51802,-25.18478],[-57.53276,-25.17927],[-57.53382,-25.1786],[-57.53155,-25.17639],[-57.52994,-25.17439],[-57.5288,-25.17154],[-57.52873,-25.17018],[-57.53044,-25.16632],[-57.53056,-25.16374],[-57.5299,-25.16153],[-57.52922,-25.16061],[-57.52755,-25.15947],[-57.52507,-25.15821],[-57.52297,-25.1576],[-57.51721,-25.15397],[-57.51619,-25.15402],[-57.51638,-25.15428],[-57.51527,-25.15411],[-57.51403,-25.15441],[-57.51284,-25.1554],[-57.51195,-25.15572],[-57.50939,-25.15544],[-57.50796,-25.15661],[-57.50701,-25.15671],[-57.5064,-25.15698],[-57.50629,-25.1574],[-57.50677,-25.15901],[-57.5059,-25.15994],[-57.50661,-25.1611],[-57.50668,-25.16166],[-57.50606,-25.16207],[-57.50564,-25.162],[-57.50468,-25.16128],[-57.5038,-25.16152],[-57.50171,-25.16121],[-57.50123,-25.16139],[-57.50101,-25.16175],[-57.5006,-25.16343],[-57.50087,-25.16356],[-57.50184,-25.16326],[-57.5022,-25.16351],[-57.50244,-25.16429],[-57.50323,-25.16475],[-57.50303,-25.16523],[-57.50163,-25.16556],[-57.5011,-25.16599],[-57.50076,-25.16668],[-57.50092,-25.16734],[-57.50158,-25.16786],[-57.50172,-25.16822],[-57.50228,-25.16844],[-57.50258,-25.1683],[-57.50283,-25.16743],[-57.50319,-25.16701],[-57.50479,-25.16703],[-57.50532,-25.16767],[-57.5053,-25.1694],[-57.50418,-25.17012],[-57.50351,-25.17113],[-57.50423,-25.17256],[-57.5046,-25.17472],[-57.50431,-25.17623],[-57.50526,-25.17824],[-57.50539,-25.18017],[-57.50574,-25.18099],[-57.5057,-25.18183],[-57.50619,-25.18276],[-57.50536,-25.18425],[-57.50499,-25.18539],[-57.50413,-25.18593],[-57.50322,-25.18728],[-57.50136,-25.1909],[-57.5054,-25.19226],[-57.51926,-25.19969]]]}'),4326))),
('11101001','Corumba Cue - Universo','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.54323,-25.18094],[-57.54096,-25.18199],[-57.5395,-25.18186],[-57.5368,-25.18064],[-57.53477,-25.1794],[-57.53382,-25.1786],[-57.53276,-25.17927],[-57.51802,-25.18478],[-57.51913,-25.18635],[-57.51802,-25.18706],[-57.5211,-25.19004],[-57.52115,-25.19074],[-57.52198,-25.19104],[-57.52381,-25.19272],[-57.52033,-25.19834],[-57.51926,-25.19969],[-57.52093,-25.20061],[-57.52282,-25.2022],[-57.52311,-25.20201],[-57.52434,-25.2026],[-57.52504,-25.20239],[-57.54639,-25.1845],[-57.54548,-25.18376],[-57.54323,-25.18094]]]}'),4326))),
('11091018','Ykua Dure','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47774,-25.28369],[-57.47812,-25.28342],[-57.47899,-25.28351],[-57.47861,-25.27916],[-57.47546,-25.27953],[-57.47431,-25.28111],[-57.47408,-25.28306],[-57.47194,-25.28295],[-57.47267,-25.28044],[-57.46723,-25.28367],[-57.4647,-25.28422],[-57.46225,-25.28568],[-57.46028,-25.2876],[-57.45716,-25.28883],[-57.45981,-25.29503],[-57.46511,-25.29332],[-57.47193,-25.29242],[-57.47311,-25.29529],[-57.47378,-25.29643],[-57.47487,-25.29531],[-57.47898,-25.29347],[-57.47911,-25.29338],[-57.47907,-25.28645],[-57.47771,-25.28639],[-57.47774,-25.28369]]]}'),4326))),
('11091016','Jaguarete Kora','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.46723,-25.28367],[-57.47343,-25.27994],[-57.47379,-25.27564],[-57.47419,-25.27443],[-57.47454,-25.27105],[-57.47511,-25.26911],[-57.47504,-25.2687],[-57.4726,-25.26984],[-57.47242,-25.26956],[-57.46479,-25.27335],[-57.46547,-25.27447],[-57.46038,-25.277],[-57.45846,-25.27807],[-57.45864,-25.27841],[-57.4567,-25.27933],[-57.45696,-25.2822],[-57.45715,-25.28158],[-57.45775,-25.28155],[-57.45785,-25.28174],[-57.45765,-25.28197],[-57.45796,-25.28213],[-57.45805,-25.28191],[-57.45815,-25.28213],[-57.45819,-25.28239],[-57.45792,-25.28249],[-57.45862,-25.28279],[-57.45868,-25.28327],[-57.45978,-25.28336],[-57.46036,-25.28633],[-57.46066,-25.28628],[-57.46082,-25.28713],[-57.46225,-25.28568],[-57.4647,-25.28422],[-57.46723,-25.28367]]]}'),4326))),
('11091014','Tercer Barrio','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49614,-25.27867],[-57.49612,-25.2762],[-57.49513,-25.27637],[-57.49492,-25.2759],[-57.49245,-25.26738],[-57.47896,-25.27067],[-57.47814,-25.27049],[-57.47444,-25.27179],[-57.47419,-25.27443],[-57.47379,-25.27564],[-57.47343,-25.27994],[-57.47267,-25.28044],[-57.47194,-25.28295],[-57.47408,-25.28306],[-57.47431,-25.28111],[-57.47546,-25.27953],[-57.47861,-25.27916],[-57.47899,-25.28351],[-57.47812,-25.28342],[-57.47774,-25.28369],[-57.47804,-25.28385],[-57.47985,-25.28362],[-57.48042,-25.28375],[-57.48159,-25.28363],[-57.48171,-25.28295],[-57.48201,-25.28258],[-57.4823,-25.28253],[-57.48245,-25.28219],[-57.48375,-25.28205],[-57.48601,-25.28125],[-57.49388,-25.27956],[-57.49614,-25.27867]]]}'),4326))),
('11091013','Hugua de Seda','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51884,-25.27717],[-57.51775,-25.2773],[-57.51766,-25.27776],[-57.51008,-25.28029],[-57.50956,-25.27902],[-57.50867,-25.27929],[-57.50433,-25.27926],[-57.50358,-25.27948],[-57.5041,-25.28112],[-57.50168,-25.28129],[-57.49941,-25.28071],[-57.49776,-25.27886],[-57.49705,-25.27652],[-57.49613,-25.27673],[-57.49614,-25.27872],[-57.49534,-25.28266],[-57.49397,-25.28586],[-57.49361,-25.28641],[-57.49185,-25.28797],[-57.49138,-25.28883],[-57.49106,-25.29106],[-57.49135,-25.29235],[-57.50087,-25.28987],[-57.50062,-25.28901],[-57.50417,-25.28818],[-57.50372,-25.28595],[-57.50628,-25.28687],[-57.50865,-25.28677],[-57.51544,-25.28466],[-57.51823,-25.28397],[-57.51824,-25.28356],[-57.51898,-25.28261],[-57.51884,-25.27717]]]}'),4326))),
('11091022','Laurelty','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51823,-25.28397],[-57.51544,-25.28466],[-57.50865,-25.28677],[-57.50628,-25.28687],[-57.50372,-25.28595],[-57.50417,-25.28818],[-57.50062,-25.28901],[-57.50087,-25.28987],[-57.49135,-25.29235],[-57.4918,-25.29617],[-57.49321,-25.29607],[-57.49553,-25.29534],[-57.4964,-25.29798],[-57.49785,-25.30141],[-57.49772,-25.30154],[-57.49801,-25.30245],[-57.49834,-25.30239],[-57.49954,-25.30817],[-57.50022,-25.30798],[-57.50088,-25.31022],[-57.50174,-25.31008],[-57.50303,-25.30927],[-57.5055,-25.30815],[-57.50547,-25.308],[-57.50836,-25.3064],[-57.51014,-25.30472],[-57.5113,-25.30321],[-57.51142,-25.30267],[-57.51227,-25.30272],[-57.51376,-25.30187],[-57.51472,-25.30163],[-57.51602,-25.30415],[-57.52053,-25.30157],[-57.52186,-25.30312],[-57.52384,-25.30138],[-57.52365,-25.3012],[-57.52452,-25.30038],[-57.52521,-25.30098],[-57.52636,-25.29993],[-57.5273,-25.29848],[-57.52711,-25.29836],[-57.52833,-25.29662],[-57.52652,-25.29674],[-57.52263,-25.29648],[-57.52182,-25.29151],[-57.5193,-25.2848],[-57.51845,-25.28535],[-57.51823,-25.28397]]]}'),4326))),
('11091021','Isla Bogado','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.4918,-25.29617],[-57.49106,-25.29106],[-57.49138,-25.28883],[-57.49189,-25.28793],[-57.49361,-25.28641],[-57.49433,-25.28513],[-57.49545,-25.28234],[-57.49614,-25.27867],[-57.49388,-25.27956],[-57.48777,-25.28088],[-57.48797,-25.28291],[-57.48752,-25.28295],[-57.48784,-25.28566],[-57.48809,-25.28562],[-57.48824,-25.28642],[-57.48975,-25.2862],[-57.48986,-25.28819],[-57.48817,-25.28867],[-57.48579,-25.28889],[-57.48667,-25.29276],[-57.48211,-25.29358],[-57.48213,-25.29371],[-57.4782,-25.29424],[-57.48118,-25.2992],[-57.47741,-25.30112],[-57.47868,-25.30302],[-57.47963,-25.3059],[-57.47831,-25.30638],[-57.47883,-25.30725],[-57.4735,-25.30942],[-57.47054,-25.30896],[-57.46943,-25.30956],[-57.46929,-25.30931],[-57.46867,-25.30962],[-57.4664,-25.31262],[-57.46377,-25.31353],[-57.45852,-25.31485],[-57.45664,-25.31469],[-57.45506,-25.3156],[-57.45582,-25.31586],[-57.4568,-25.31564],[-57.45735,-25.3163],[-57.45791,-25.31649],[-57.45798,-25.31613],[-57.45835,-25.31599],[-57.46,-25.31616],[-57.46003,-25.3166],[-57.46031,-25.31689],[-57.46123,-25.31686],[-57.46094,-25.31736],[-57.46101,-25.3176],[-57.4618,-25.31798],[-57.46221,-25.31783],[-57.46243,-25.31805],[-57.46297,-25.31811],[-57.46399,-25.31933],[-57.46421,-25.31985],[-57.46771,-25.32033],[-57.46789,-25.32048],[-57.46811,-25.32156],[-57.46918,-25.32215],[-57.47023,-25.32341],[-57.47054,-25.32356],[-57.47099,-25.32341],[-57.47293,-25.32461],[-57.47405,-25.32473],[-57.47498,-25.32446],[-57.47741,-25.32284],[-57.47849,-25.32187],[-57.48024,-25.31985],[-57.48076,-25.31961],[-57.48067,-25.31849],[-57.48288,-25.31807],[-57.48555,-25.31723],[-57.4862,-25.31766],[-57.4867,-25.31725],[-57.48769,-25.31687],[-57.48854,-25.31607],[-57.48942,-25.31613],[-57.48982,-25.31633],[-57.4903,-25.316],[-57.49092,-25.316],[-57.49105,-25.31577],[-57.49199,-25.3155],[-57.49225,-25.31501],[-57.49282,-25.31468],[-57.49332,-25.31409],[-57.49315,-25.31378],[-57.49434,-25.3113],[-57.49479,-25.31157],[-57.49555,-25.31145],[-57.49566,-25.31177],[-57.4966,-25.3112],[-57.49761,-25.3114],[-57.49905,-25.31094],[-57.49959,-25.31057],[-57.50047,-25.31049],[-57.50088,-25.31022],[-57.50066,-25.30933],[-57.50022,-25.30798],[-57.49954,-25.30817],[-57.49834,-25.30239],[-57.49801,-25.30245],[-57.49772,-25.30154],[-57.49785,-25.30141],[-57.4964,-25.29798],[-57.49553,-25.29534],[-57.49321,-25.29607],[-57.4918,-25.29617]]]}'),4326))),
('11091020','Cañada San Rafael','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47802,-25.29395],[-57.47487,-25.29531],[-57.47378,-25.29643],[-57.47311,-25.29529],[-57.47193,-25.29242],[-57.46511,-25.29332],[-57.45981,-25.29503],[-57.46125,-25.29978],[-57.45925,-25.30076],[-57.4567,-25.30169],[-57.45215,-25.30283],[-57.45277,-25.30417],[-57.45146,-25.30493],[-57.45305,-25.30676],[-57.45363,-25.3079],[-57.45295,-25.30818],[-57.45432,-25.31052],[-57.45506,-25.3156],[-57.45664,-25.31469],[-57.45852,-25.31485],[-57.46377,-25.31353],[-57.4664,-25.31262],[-57.46867,-25.30962],[-57.46929,-25.30931],[-57.46943,-25.30956],[-57.47054,-25.30896],[-57.4735,-25.30942],[-57.47883,-25.30725],[-57.47831,-25.30638],[-57.47963,-25.3059],[-57.47868,-25.30302],[-57.47741,-25.30112],[-57.48118,-25.2992],[-57.47802,-25.29395]]]}'),4326))),
('11091019','Maka''i','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.48777,-25.28088],[-57.48577,-25.28132],[-57.48375,-25.28205],[-57.4824,-25.28221],[-57.4823,-25.28253],[-57.48201,-25.28258],[-57.48171,-25.28295],[-57.48148,-25.28367],[-57.47985,-25.28362],[-57.47804,-25.28385],[-57.47769,-25.28368],[-57.47771,-25.28639],[-57.47907,-25.28645],[-57.47911,-25.29338],[-57.47802,-25.29395],[-57.4782,-25.29424],[-57.48213,-25.29371],[-57.48211,-25.29358],[-57.48667,-25.29276],[-57.48579,-25.28889],[-57.48817,-25.28867],[-57.48986,-25.28819],[-57.48975,-25.2862],[-57.48824,-25.28642],[-57.48809,-25.28562],[-57.48784,-25.28566],[-57.48752,-25.28295],[-57.48797,-25.28291],[-57.48777,-25.28088]]]}'),4326))),
('11021004','San Patricio','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44502,-25.33988],[-57.44538,-25.34027],[-57.44221,-25.3418],[-57.44231,-25.34229],[-57.44032,-25.34427],[-57.44387,-25.34774],[-57.44464,-25.347],[-57.44545,-25.34762],[-57.44636,-25.34682],[-57.44802,-25.34595],[-57.44782,-25.34575],[-57.44864,-25.3451],[-57.44753,-25.34392],[-57.44785,-25.3437],[-57.44616,-25.34175],[-57.44563,-25.33977],[-57.44502,-25.33988]]]}'),4326))),
('11021012','Puerta del Sol','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47036,-25.34723],[-57.47492,-25.34655],[-57.47073,-25.33783],[-57.46967,-25.33498],[-57.46804,-25.33593],[-57.4688,-25.3375],[-57.46807,-25.33772],[-57.46779,-25.34057],[-57.46936,-25.34075],[-57.46921,-25.34196],[-57.46893,-25.34204],[-57.46886,-25.34289],[-57.47036,-25.34723]]]}'),4326))),
('11021023','Loma Barrero','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.46806,-25.39358],[-57.46689,-25.39302],[-57.46594,-25.39076],[-57.46561,-25.39079],[-57.4646,-25.39032],[-57.46437,-25.39044],[-57.46399,-25.39004],[-57.46388,-25.38911],[-57.46325,-25.38943],[-57.46309,-25.389],[-57.46247,-25.38853],[-57.46212,-25.38855],[-57.46178,-25.38829],[-57.46126,-25.38754],[-57.46093,-25.38753],[-57.46079,-25.38712],[-57.46046,-25.3869],[-57.45986,-25.38686],[-57.45965,-25.38643],[-57.45924,-25.38646],[-57.45822,-25.38541],[-57.45679,-25.38579],[-57.45677,-25.38609],[-57.45628,-25.38609],[-57.45601,-25.38578],[-57.45455,-25.38529],[-57.45432,-25.38536],[-57.45422,-25.38519],[-57.45389,-25.38532],[-57.45398,-25.3859],[-57.45208,-25.38594],[-57.45172,-25.38542],[-57.45125,-25.38526],[-57.45069,-25.38433],[-57.45021,-25.38437],[-57.44988,-25.38397],[-57.44908,-25.38402],[-57.4491,-25.38486],[-57.44942,-25.38513],[-57.44952,-25.38576],[-57.44907,-25.3862],[-57.44906,-25.38737],[-57.44913,-25.38771],[-57.4493,-25.38768],[-57.4493,-25.38867],[-57.44965,-25.38926],[-57.44948,-25.39054],[-57.44919,-25.3908],[-57.44902,-25.39134],[-57.44926,-25.39141],[-57.44915,-25.39163],[-57.44945,-25.39193],[-57.44932,-25.39231],[-57.44955,-25.39234],[-57.44975,-25.39283],[-57.44966,-25.39364],[-57.45018,-25.39408],[-57.44956,-25.39456],[-57.44966,-25.39517],[-57.44932,-25.39559],[-57.44937,-25.39631],[-57.44957,-25.39644],[-57.44946,-25.39732],[-57.44972,-25.39761],[-57.45427,-25.39671],[-57.45468,-25.39811],[-57.45001,-25.39912],[-57.4499,-25.39997],[-57.45025,-25.40084],[-57.4505,-25.40098],[-57.4505,-25.40157],[-57.45074,-25.40164],[-57.45083,-25.40223],[-57.4514,-25.4025],[-57.45128,-25.40291],[-57.45175,-25.40347],[-57.45181,-25.40427],[-57.45228,-25.40472],[-57.45242,-25.40544],[-57.4528,-25.406],[-57.45273,-25.4063],[-57.45297,-25.40658],[-57.45278,-25.407],[-57.45263,-25.40698],[-57.4526,-25.40777],[-57.45231,-25.40806],[-57.45207,-25.40898],[-57.45215,-25.41024],[-57.45238,-25.41034],[-57.45246,-25.41095],[-57.45196,-25.41119],[-57.45186,-25.41193],[-57.45268,-25.41342],[-57.45313,-25.41357],[-57.45352,-25.41422],[-57.45385,-25.41436],[-57.4541,-25.41521],[-57.45396,-25.41558],[-57.45451,-25.41573],[-57.45478,-25.41633],[-57.45541,-25.41654],[-57.45544,-25.41725],[-57.45451,-25.41791],[-57.4555,-25.41881],[-57.46806,-25.39358]]]}'),4326))),
('11021019','San Luis','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44071,-25.37972],[-57.44092,-25.37835],[-57.44042,-25.37629],[-57.43975,-25.3753],[-57.4375,-25.37295],[-57.43623,-25.37109],[-57.43604,-25.37036],[-57.43163,-25.37123],[-57.43191,-25.37256],[-57.43001,-25.37293],[-57.43017,-25.37361],[-57.42621,-25.37439],[-57.42639,-25.37522],[-57.42808,-25.37866],[-57.4284,-25.37861],[-57.4302,-25.38236],[-57.43071,-25.38262],[-57.43086,-25.38296],[-57.4394,-25.37954],[-57.43966,-25.38009],[-57.44071,-25.37972]]]}'),4326))),
('11021025','San Jorge','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44677,-25.36327],[-57.45057,-25.36841],[-57.45637,-25.368],[-57.46216,-25.36633],[-57.46196,-25.36568],[-57.46323,-25.3653],[-57.46304,-25.36445],[-57.46237,-25.36426],[-57.46199,-25.36394],[-57.46022,-25.3607],[-57.45569,-25.36239],[-57.45559,-25.36201],[-57.44677,-25.36327]]]}'),4326))),
('11021005','Las Mercedes','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.4357,-25.35875],[-57.43605,-25.35929],[-57.43653,-25.36087],[-57.43651,-25.36205],[-57.43673,-25.36243],[-57.44118,-25.36112],[-57.44145,-25.36184],[-57.44289,-25.36113],[-57.44539,-25.3605],[-57.4453,-25.35988],[-57.44429,-25.35884],[-57.44072,-25.35587],[-57.43902,-25.35749],[-57.4357,-25.35875]]]}'),4326))),
('11021003','San Blas','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44352,-25.35309],[-57.44072,-25.35587],[-57.44429,-25.35884],[-57.4453,-25.35988],[-57.44539,-25.3605],[-57.44888,-25.36007],[-57.45148,-25.35944],[-57.45155,-25.35977],[-57.45258,-25.35958],[-57.45261,-25.35872],[-57.44971,-25.35791],[-57.44888,-25.35801],[-57.44873,-25.35735],[-57.44911,-25.35586],[-57.44566,-25.35492],[-57.44352,-25.35309]]]}'),4326))),
('11021034','San Wenceslao','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44231,-25.34229],[-57.44221,-25.34082],[-57.44017,-25.33937],[-57.43822,-25.34137],[-57.4326,-25.3485],[-57.43016,-25.3512],[-57.43114,-25.3524],[-57.43147,-25.35254],[-57.43206,-25.35232],[-57.43372,-25.35053],[-57.4343,-25.35105],[-57.43619,-25.35197],[-57.4423,-25.34632],[-57.44177,-25.34583],[-57.4419,-25.34571],[-57.44032,-25.34427],[-57.44231,-25.34229]]]}'),4326))),
('11021017','San Lorenzo','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.4465,-25.37893],[-57.44655,-25.37849],[-57.44634,-25.37824],[-57.44652,-25.37816],[-57.44658,-25.37772],[-57.44615,-25.37769],[-57.44596,-25.37801],[-57.44553,-25.37782],[-57.44578,-25.37738],[-57.44567,-25.37719],[-57.44594,-25.37696],[-57.44573,-25.37664],[-57.44589,-25.37628],[-57.44564,-25.37625],[-57.44577,-25.37607],[-57.44516,-25.37595],[-57.44522,-25.37547],[-57.44419,-25.37491],[-57.44415,-25.37446],[-57.44364,-25.37414],[-57.4434,-25.37351],[-57.44168,-25.37357],[-57.44144,-25.37157],[-57.44043,-25.37089],[-57.44046,-25.37027],[-57.44021,-25.37007],[-57.43994,-25.36923],[-57.4393,-25.36823],[-57.43938,-25.36766],[-57.43896,-25.36607],[-57.43822,-25.36495],[-57.43746,-25.36283],[-57.43703,-25.36244],[-57.43669,-25.3624],[-57.43652,-25.36212],[-57.43653,-25.36087],[-57.43605,-25.35929],[-57.4357,-25.35875],[-57.43166,-25.36048],[-57.43517,-25.36678],[-57.43623,-25.37109],[-57.43784,-25.37337],[-57.43975,-25.3753],[-57.44042,-25.37629],[-57.4409,-25.37819],[-57.4407,-25.38007],[-57.44092,-25.38097],[-57.4465,-25.37893]]]}'),4326))),
('11021024','Yataity','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47396,-25.38158],[-57.47027,-25.37851],[-57.47001,-25.37794],[-57.46916,-25.3774],[-57.46864,-25.37598],[-57.46792,-25.37477],[-57.46741,-25.37301],[-57.4664,-25.3706],[-57.46791,-25.36959],[-57.467,-25.36764],[-57.46491,-25.36467],[-57.46304,-25.36445],[-57.46323,-25.3653],[-57.46196,-25.36568],[-57.46216,-25.36633],[-57.45637,-25.368],[-57.45057,-25.36841],[-57.4492,-25.36649],[-57.44475,-25.36708],[-57.44364,-25.36758],[-57.44067,-25.36813],[-57.44008,-25.3684],[-57.44019,-25.36905],[-57.43986,-25.36911],[-57.44005,-25.36974],[-57.44046,-25.37027],[-57.44045,-25.37092],[-57.44144,-25.37157],[-57.44168,-25.37357],[-57.4434,-25.37351],[-57.44364,-25.37414],[-57.44415,-25.37446],[-57.44419,-25.37491],[-57.44522,-25.37547],[-57.44516,-25.37595],[-57.44579,-25.37609],[-57.44564,-25.37625],[-57.44589,-25.37628],[-57.44573,-25.37664],[-57.44594,-25.37696],[-57.44567,-25.37719],[-57.44578,-25.37738],[-57.44553,-25.37782],[-57.44596,-25.37801],[-57.44615,-25.37769],[-57.44658,-25.37772],[-57.44652,-25.37816],[-57.44634,-25.37824],[-57.44655,-25.37849],[-57.44651,-25.37906],[-57.44697,-25.37952],[-57.4477,-25.37961],[-57.44767,-25.38046],[-57.44826,-25.38082],[-57.44804,-25.38164],[-57.44777,-25.38195],[-57.44815,-25.38223],[-57.44819,-25.38298],[-57.44867,-25.38305],[-57.44863,-25.38365],[-57.44988,-25.38397],[-57.45021,-25.38437],[-57.45069,-25.38433],[-57.45125,-25.38526],[-57.45172,-25.38542],[-57.45208,-25.38594],[-57.45398,-25.3859],[-57.45389,-25.38532],[-57.45422,-25.38519],[-57.45432,-25.38536],[-57.45455,-25.38529],[-57.45601,-25.38578],[-57.45628,-25.38609],[-57.45677,-25.38609],[-57.45679,-25.38579],[-57.45822,-25.38541],[-57.45924,-25.38646],[-57.45965,-25.38643],[-57.45986,-25.38686],[-57.46046,-25.3869],[-57.46079,-25.38712],[-57.46093,-25.38753],[-57.46126,-25.38754],[-57.46178,-25.38829],[-57.46212,-25.38855],[-57.46247,-25.38853],[-57.46309,-25.389],[-57.46325,-25.38943],[-57.46388,-25.38911],[-57.46399,-25.39004],[-57.46437,-25.39044],[-57.4646,-25.39032],[-57.46561,-25.39079],[-57.46594,-25.39076],[-57.46689,-25.39302],[-57.46761,-25.39346],[-57.46806,-25.39358],[-57.47396,-25.38158]]]}'),4326))),
('11021033','Santa Rita','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47503,-25.36684],[-57.47279,-25.36525],[-57.4701,-25.36558],[-57.46628,-25.36664],[-57.46718,-25.36795],[-57.46791,-25.36959],[-57.4664,-25.3706],[-57.46741,-25.37301],[-57.46792,-25.37477],[-57.46864,-25.37598],[-57.46916,-25.3774],[-57.47001,-25.37794],[-57.47027,-25.37851],[-57.47396,-25.38158],[-57.4784,-25.37263],[-57.47598,-25.37085],[-57.47686,-25.36905],[-57.47707,-25.368],[-57.47513,-25.36809],[-57.47503,-25.36684]]]}'),4326))),
('11021040','Virgen del Carmen','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.48414,-25.36181],[-57.48046,-25.36869],[-57.48419,-25.37023],[-57.48467,-25.36639],[-57.48455,-25.36292],[-57.48414,-25.36181]]]}'),4326))),
('11021027','Retiro','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47641,-25.37657],[-57.47151,-25.38667],[-57.47773,-25.38909],[-57.47806,-25.39139],[-57.48539,-25.39064],[-57.4852,-25.38936],[-57.48423,-25.38689],[-57.48348,-25.38398],[-57.48333,-25.3826],[-57.48365,-25.37993],[-57.48171,-25.37968],[-57.47641,-25.37657]]]}'),4326))),
('11021036','Santo Domingo','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44911,-25.35586],[-57.44986,-25.35283],[-57.44757,-25.35075],[-57.44434,-25.35238],[-57.44352,-25.35309],[-57.44566,-25.35492],[-57.44911,-25.35586]]]}'),4326))),
('11021008','Candelaria','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.43619,-25.35197],[-57.43927,-25.3537],[-57.43876,-25.3542],[-57.44072,-25.35587],[-57.44434,-25.35238],[-57.44757,-25.35075],[-57.44472,-25.34833],[-57.44545,-25.34762],[-57.44464,-25.347],[-57.44387,-25.34774],[-57.4423,-25.34632],[-57.43619,-25.35197]]]}'),4326))),
('11021035','San Roque','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44072,-25.35587],[-57.43876,-25.3542],[-57.43927,-25.3537],[-57.43892,-25.35344],[-57.43462,-25.35123],[-57.43372,-25.35053],[-57.43206,-25.35232],[-57.43236,-25.35259],[-57.43294,-25.35255],[-57.43349,-25.35333],[-57.43401,-25.35344],[-57.43472,-25.35435],[-57.43462,-25.35596],[-57.43501,-25.35732],[-57.43541,-25.35786],[-57.4357,-25.35875],[-57.43902,-25.35749],[-57.44072,-25.35587]]]}'),4326))),
('11021031','Cerrito','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47309,-25.34686],[-57.47397,-25.34929],[-57.47526,-25.35006],[-57.4758,-25.35163],[-57.47613,-25.35433],[-57.47883,-25.35459],[-57.47938,-25.35697],[-57.48058,-25.35966],[-57.48082,-25.36092],[-57.48445,-25.35999],[-57.4851,-25.36017],[-57.48756,-25.35691],[-57.48705,-25.35634],[-57.48757,-25.35547],[-57.48725,-25.35509],[-57.48698,-25.35411],[-57.4867,-25.35221],[-57.48595,-25.35132],[-57.48519,-25.34983],[-57.48323,-25.34837],[-57.48211,-25.34825],[-57.48212,-25.34762],[-57.48153,-25.34715],[-57.48127,-25.34649],[-57.48136,-25.34623],[-57.48244,-25.34603],[-57.48313,-25.34559],[-57.48369,-25.34459],[-57.47967,-25.34533],[-57.47578,-25.34636],[-57.47309,-25.34686]]]}'),4326))),
('11021002','Naranjaty','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44559,-25.33583],[-57.44717,-25.33413],[-57.44721,-25.33298],[-57.44265,-25.331],[-57.44209,-25.33184],[-57.43866,-25.33009],[-57.43831,-25.33025],[-57.4368,-25.32963],[-57.43048,-25.32654],[-57.43048,-25.3275],[-57.4299,-25.32771],[-57.42934,-25.3282],[-57.42869,-25.32821],[-57.42866,-25.32894],[-57.4278,-25.32995],[-57.42753,-25.32986],[-57.42732,-25.33017],[-57.42686,-25.33],[-57.42701,-25.33098],[-57.42657,-25.33151],[-57.42715,-25.33181],[-57.4269,-25.33215],[-57.42699,-25.3324],[-57.42759,-25.33245],[-57.42777,-25.33267],[-57.42737,-25.33327],[-57.42662,-25.33333],[-57.42649,-25.33373],[-57.42563,-25.33384],[-57.42555,-25.3342],[-57.42581,-25.3344],[-57.42542,-25.3348],[-57.42551,-25.33557],[-57.425,-25.33633],[-57.42466,-25.33625],[-57.42446,-25.33642],[-57.42512,-25.33657],[-57.42496,-25.33686],[-57.42543,-25.337],[-57.42515,-25.33863],[-57.42553,-25.33913],[-57.42548,-25.33987],[-57.42571,-25.34036],[-57.42503,-25.34122],[-57.42523,-25.34203],[-57.425,-25.34249],[-57.42449,-25.34231],[-57.42436,-25.34319],[-57.42421,-25.34329],[-57.4251,-25.34379],[-57.42531,-25.34521],[-57.42553,-25.34504],[-57.42584,-25.34541],[-57.42581,-25.34597],[-57.42597,-25.34609],[-57.4258,-25.34663],[-57.42628,-25.34691],[-57.42659,-25.34665],[-57.42673,-25.34718],[-57.42715,-25.34694],[-57.42742,-25.34754],[-57.42806,-25.3481],[-57.42828,-25.34875],[-57.42812,-25.34923],[-57.42887,-25.34943],[-57.42916,-25.34933],[-57.4293,-25.34965],[-57.42956,-25.34968],[-57.42953,-25.35066],[-57.43016,-25.3512],[-57.4326,-25.3485],[-57.43822,-25.34137],[-57.44017,-25.33937],[-57.44221,-25.34082],[-57.44221,-25.3418],[-57.44538,-25.34027],[-57.44434,-25.33908],[-57.4448,-25.3385],[-57.44559,-25.33583]]]}'),4326))),
('11021011','Santa Librada','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44762,-25.33076],[-57.44717,-25.33413],[-57.44629,-25.335],[-57.46029,-25.33228],[-57.46014,-25.33104],[-57.46319,-25.33063],[-57.46639,-25.32938],[-57.47046,-25.3282],[-57.47008,-25.3269],[-57.47031,-25.32455],[-57.46961,-25.32363],[-57.46982,-25.3229],[-57.46901,-25.32201],[-57.46811,-25.32156],[-57.46784,-25.32041],[-57.46421,-25.31985],[-57.46399,-25.31933],[-57.46297,-25.31811],[-57.46243,-25.31805],[-57.46221,-25.31783],[-57.4618,-25.31798],[-57.46101,-25.3176],[-57.46094,-25.31736],[-57.46123,-25.31686],[-57.46031,-25.31689],[-57.46003,-25.3166],[-57.46,-25.31616],[-57.45835,-25.31599],[-57.45798,-25.31613],[-57.45791,-25.31649],[-57.45735,-25.3163],[-57.4568,-25.31564],[-57.45582,-25.31586],[-57.45509,-25.31563],[-57.45419,-25.31625],[-57.45293,-25.31809],[-57.45353,-25.31865],[-57.45368,-25.32011],[-57.44827,-25.325],[-57.44803,-25.32477],[-57.44704,-25.32571],[-57.44681,-25.32713],[-57.44762,-25.33076]]]}'),4326))),
('11021032','Santisima Cruz','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.4851,-25.36017],[-57.48445,-25.35999],[-57.48082,-25.36092],[-57.48069,-25.36026],[-57.4792,-25.36058],[-57.47948,-25.36195],[-57.47465,-25.36319],[-57.47508,-25.36579],[-57.47513,-25.36809],[-57.47707,-25.368],[-57.47686,-25.36905],[-57.47598,-25.37085],[-57.4784,-25.37263],[-57.4851,-25.36017]]]}'),4326))),
('11021009','Roberto L Petit','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44757,-25.35075],[-57.44992,-25.3499],[-57.4618,-25.34835],[-57.46144,-25.34594],[-57.46076,-25.34426],[-57.46092,-25.34291],[-57.45278,-25.34305],[-57.45124,-25.3433],[-57.45128,-25.34366],[-57.45101,-25.34387],[-57.44935,-25.34452],[-57.44782,-25.34575],[-57.44802,-25.34595],[-57.44636,-25.34682],[-57.44472,-25.34833],[-57.44757,-25.35075]]]}'),4326))),
('11021014','Loma Clavel','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47575,-25.36291],[-57.47526,-25.36092],[-57.47485,-25.36094],[-57.47395,-25.35872],[-57.47275,-25.35937],[-57.46771,-25.35936],[-57.46767,-25.35898],[-57.46651,-25.35914],[-57.46512,-25.35501],[-57.46453,-25.35393],[-57.46323,-25.35447],[-57.46466,-25.34796],[-57.44992,-25.3499],[-57.44757,-25.35075],[-57.44986,-25.35283],[-57.44873,-25.35735],[-57.44888,-25.35801],[-57.44971,-25.35791],[-57.45277,-25.35874],[-57.45495,-25.35835],[-57.45913,-25.35989],[-57.46022,-25.3607],[-57.46217,-25.36413],[-57.46304,-25.36445],[-57.46491,-25.36467],[-57.46628,-25.36664],[-57.4701,-25.36558],[-57.47279,-25.36525],[-57.47503,-25.36684],[-57.47508,-25.36579],[-57.47465,-25.36319],[-57.47575,-25.36291]]]}'),4326))),
('11021015','Torremolinos','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.48069,-25.36026],[-57.48058,-25.35966],[-57.47938,-25.35697],[-57.47883,-25.35459],[-57.47613,-25.35433],[-57.4758,-25.35163],[-57.47526,-25.35006],[-57.47397,-25.34929],[-57.47309,-25.34686],[-57.46466,-25.34796],[-57.46323,-25.35447],[-57.46453,-25.35393],[-57.46512,-25.35501],[-57.46656,-25.35919],[-57.46767,-25.35898],[-57.46771,-25.35936],[-57.47275,-25.35937],[-57.47395,-25.35872],[-57.47485,-25.36094],[-57.47526,-25.36092],[-57.47575,-25.36291],[-57.47948,-25.36195],[-57.4792,-25.36058],[-57.48069,-25.36026]]]}'),4326))),
('11031013','Ita Ka''aguy','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.55711,-25.34542],[-57.55455,-25.34132],[-57.55356,-25.34181],[-57.55337,-25.34093],[-57.55322,-25.34101],[-57.5521,-25.3392],[-57.55137,-25.33957],[-57.55113,-25.33926],[-57.54982,-25.33581],[-57.54874,-25.3319],[-57.54609,-25.32805],[-57.54011,-25.33241],[-57.54544,-25.34033],[-57.55103,-25.34991],[-57.55187,-25.35695],[-57.5578,-25.35625],[-57.55903,-25.35642],[-57.55652,-25.3471],[-57.55607,-25.34598],[-57.55711,-25.34542]]]}'),4326))),
('11031012','Pitiantuta','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.56648,-25.34228],[-57.55763,-25.33103],[-57.55275,-25.32426],[-57.54609,-25.32805],[-57.54874,-25.3319],[-57.54982,-25.33581],[-57.55113,-25.33926],[-57.55137,-25.33957],[-57.5521,-25.3392],[-57.55322,-25.34101],[-57.55337,-25.34093],[-57.55356,-25.34181],[-57.55455,-25.34132],[-57.55711,-25.34542],[-57.55983,-25.344],[-57.56009,-25.34447],[-57.56259,-25.34318],[-57.56272,-25.3434],[-57.56352,-25.34307],[-57.56446,-25.3442],[-57.56507,-25.34378],[-57.56479,-25.34344],[-57.56648,-25.34228]]]}'),4326))),
('11031011','Kokue Guasu','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.57163,-25.3392],[-57.5599,-25.3259],[-57.55893,-25.32455],[-57.55621,-25.32598],[-57.55526,-25.32491],[-57.5541,-25.32624],[-57.56376,-25.33898],[-57.56648,-25.34228],[-57.56869,-25.34072],[-57.57035,-25.34233],[-57.57093,-25.34158],[-57.57053,-25.34128],[-57.57121,-25.33967],[-57.57163,-25.3392]]]}'),4326))),
('11031010','Bernardino Caballero','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.57715,-25.33321],[-57.56308,-25.3223],[-57.55893,-25.32455],[-57.5599,-25.3259],[-57.57163,-25.3392],[-57.57715,-25.33321]]]}'),4326))),
('11031017','Central','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.54318,-25.31822],[-57.54332,-25.32018],[-57.5495,-25.32326],[-57.55083,-25.32528],[-57.55275,-25.32426],[-57.5541,-25.32624],[-57.55526,-25.32491],[-57.55621,-25.32598],[-57.56308,-25.3223],[-57.56,-25.3198],[-57.55708,-25.31578],[-57.55575,-25.31351],[-57.5545,-25.31437],[-57.55415,-25.31395],[-57.55389,-25.31396],[-57.55171,-25.31641],[-57.54633,-25.31654],[-57.54715,-25.31681],[-57.54415,-25.31871],[-57.54318,-25.31822]]]}'),4326))),
('11031016','San Antonio','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53789,-25.30403],[-57.5379,-25.31506],[-57.54238,-25.31469],[-57.54223,-25.31407],[-57.54316,-25.31408],[-57.54368,-25.31384],[-57.54315,-25.31321],[-57.54317,-25.30921],[-57.54414,-25.30547],[-57.54194,-25.30456],[-57.53789,-25.30403]]]}'),4326))),
('11031015','San Juan','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.57715,-25.33321],[-57.57141,-25.33942],[-57.57053,-25.34128],[-57.57768,-25.34653],[-57.58041,-25.34458],[-57.58267,-25.34144],[-57.58492,-25.33939],[-57.58442,-25.33883],[-57.57715,-25.33321]]]}'),4326))),
('11031014','Tres Bocas','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.55983,-25.344],[-57.55607,-25.34598],[-57.55652,-25.3471],[-57.55903,-25.35642],[-57.5626,-25.35682],[-57.57031,-25.35554],[-57.57297,-25.35023],[-57.57768,-25.34653],[-57.57093,-25.34158],[-57.57035,-25.34233],[-57.56869,-25.34072],[-57.56479,-25.34344],[-57.56507,-25.34378],[-57.56446,-25.3442],[-57.56352,-25.34307],[-57.56272,-25.3434],[-57.56259,-25.34318],[-57.56009,-25.34447],[-57.55983,-25.344]]]}'),4326))),
('11031002','Villa Ofelia','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53789,-25.30403],[-57.53766,-25.30404],[-57.53731,-25.30354],[-57.53697,-25.30352],[-57.53394,-25.30012],[-57.53328,-25.30266],[-57.53119,-25.30435],[-57.52785,-25.30833],[-57.53138,-25.31004],[-57.53064,-25.31102],[-57.53418,-25.31373],[-57.53572,-25.31449],[-57.53688,-25.31453],[-57.53697,-25.315],[-57.5378,-25.31483],[-57.53789,-25.30403]]]}'),4326))),
('11031001','Orilla del Campo Grande','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.54671,-25.30093],[-57.54521,-25.29871],[-57.5432,-25.29633],[-57.54355,-25.29489],[-57.54335,-25.29447],[-57.54384,-25.29374],[-57.54295,-25.2927],[-57.54242,-25.2925],[-57.54182,-25.29173],[-57.53596,-25.2958],[-57.53423,-25.29912],[-57.53394,-25.30012],[-57.53697,-25.30352],[-57.53731,-25.30354],[-57.53766,-25.30404],[-57.54156,-25.30448],[-57.54365,-25.30522],[-57.54603,-25.30143],[-57.54671,-25.30093]]]}'),4326))),
('11021041','Santa Silvia','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47036,-25.34723],[-57.46886,-25.34289],[-57.46893,-25.34204],[-57.46921,-25.34196],[-57.46936,-25.34075],[-57.46779,-25.34057],[-57.46807,-25.33772],[-57.4688,-25.3375],[-57.46804,-25.33593],[-57.4634,-25.33868],[-57.46138,-25.33915],[-57.46138,-25.34033],[-57.46075,-25.3441],[-57.46144,-25.34594],[-57.4618,-25.34835],[-57.47036,-25.34723]]]}'),4326))),
('11021018','Capsa','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.42634,-25.37506],[-57.42621,-25.37439],[-57.43017,-25.37361],[-57.43001,-25.37293],[-57.43191,-25.37256],[-57.43163,-25.37123],[-57.43604,-25.37036],[-57.43517,-25.36678],[-57.43166,-25.36048],[-57.41979,-25.36793],[-57.4202,-25.36876],[-57.42097,-25.3716],[-57.42189,-25.373],[-57.42347,-25.3726],[-57.42459,-25.37541],[-57.42634,-25.37506]]]}'),4326))),
('11031008','Domingo Savio','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.54645,-25.3278],[-57.54474,-25.32608],[-57.53976,-25.32224],[-57.53853,-25.32038],[-57.53825,-25.31962],[-57.53517,-25.32043],[-57.53468,-25.32071],[-57.53065,-25.32149],[-57.52724,-25.32407],[-57.52816,-25.32492],[-57.52716,-25.32507],[-57.52754,-25.33376],[-57.53412,-25.33315],[-57.53468,-25.33472],[-57.53798,-25.33348],[-57.54011,-25.33241],[-57.54645,-25.3278]]]}'),4326))),
('11031007','Laguna Sati','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53697,-25.315],[-57.53745,-25.31725],[-57.53842,-25.32014],[-57.53976,-25.32224],[-57.54474,-25.32608],[-57.54645,-25.3278],[-57.55083,-25.32528],[-57.5495,-25.32326],[-57.54324,-25.32009],[-57.54318,-25.31784],[-57.54238,-25.31469],[-57.5379,-25.31506],[-57.5378,-25.31483],[-57.53697,-25.315]]]}'),4326))),
('11031005','Estanzuela','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.55246,-25.30935],[-57.54671,-25.30093],[-57.5461,-25.30134],[-57.54365,-25.30522],[-57.54414,-25.30547],[-57.54317,-25.30921],[-57.5432,-25.31335],[-57.54456,-25.31481],[-57.54514,-25.31445],[-57.54533,-25.31471],[-57.55001,-25.31207],[-57.55297,-25.31101],[-57.55246,-25.30935]]]}'),4326))),
('11031003','Laguna Grande','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53745,-25.31725],[-57.53688,-25.31453],[-57.53572,-25.31449],[-57.53418,-25.31373],[-57.53064,-25.31102],[-57.53138,-25.31004],[-57.52785,-25.30833],[-57.52575,-25.31136],[-57.52168,-25.31579],[-57.52067,-25.31678],[-57.51797,-25.31877],[-57.51884,-25.32011],[-57.51999,-25.32081],[-57.51951,-25.32146],[-57.52003,-25.32179],[-57.52148,-25.32353],[-57.52343,-25.32084],[-57.52724,-25.32407],[-57.53065,-25.32149],[-57.53468,-25.32071],[-57.53517,-25.32043],[-57.53825,-25.31962],[-57.53745,-25.31725]]]}'),4326))),
('11021039','Maria Cristina','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44972,-25.39761],[-57.44992,-25.39793],[-57.44982,-25.39826],[-57.45001,-25.39912],[-57.45468,-25.39811],[-57.45427,-25.39671],[-57.44972,-25.39761]]]}'),4326))),
('11021038','Rojas Cañada-Cia. 8','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.44947,-25.39635],[-57.44758,-25.3969],[-57.44853,-25.39912],[-57.44874,-25.40141],[-57.44902,-25.40244],[-57.45041,-25.40544],[-57.45054,-25.40759],[-57.45028,-25.41066],[-57.45074,-25.41212],[-57.4532,-25.41667],[-57.45451,-25.41791],[-57.45544,-25.41725],[-57.45546,-25.41666],[-57.45478,-25.41633],[-57.45451,-25.41573],[-57.45396,-25.41558],[-57.4541,-25.41521],[-57.45385,-25.41436],[-57.45352,-25.41422],[-57.45313,-25.41357],[-57.45268,-25.41342],[-57.45186,-25.41193],[-57.45196,-25.41119],[-57.45246,-25.41095],[-57.45238,-25.41034],[-57.45215,-25.41024],[-57.45207,-25.40898],[-57.45231,-25.40806],[-57.4526,-25.40777],[-57.45263,-25.40698],[-57.45278,-25.407],[-57.45297,-25.40658],[-57.45273,-25.4063],[-57.4528,-25.406],[-57.45242,-25.40544],[-57.45228,-25.40472],[-57.45181,-25.40427],[-57.45175,-25.40347],[-57.45128,-25.40291],[-57.4514,-25.4025],[-57.45083,-25.40223],[-57.45074,-25.40164],[-57.4505,-25.40157],[-57.4505,-25.40098],[-57.45025,-25.40084],[-57.44991,-25.40002],[-57.44992,-25.39793],[-57.44946,-25.39732],[-57.44947,-25.39635]]]}'),4326))),
('11021022','Rojas Cañada','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.4465,-25.37893],[-57.44092,-25.38097],[-57.44071,-25.37972],[-57.43966,-25.38009],[-57.4394,-25.37954],[-57.42938,-25.38355],[-57.42991,-25.38527],[-57.42757,-25.38595],[-57.42789,-25.38666],[-57.42839,-25.38652],[-57.42875,-25.38733],[-57.42946,-25.38707],[-57.43059,-25.38902],[-57.43107,-25.38888],[-57.4313,-25.38948],[-57.43052,-25.38975],[-57.43347,-25.39702],[-57.43422,-25.39697],[-57.43557,-25.39965],[-57.44729,-25.39617],[-57.44758,-25.3969],[-57.44947,-25.39635],[-57.44931,-25.39561],[-57.44966,-25.39517],[-57.44956,-25.39456],[-57.45018,-25.39408],[-57.44966,-25.39364],[-57.44975,-25.39283],[-57.44955,-25.39234],[-57.44932,-25.39231],[-57.44945,-25.39193],[-57.44915,-25.39163],[-57.44926,-25.39141],[-57.44902,-25.39134],[-57.44919,-25.3908],[-57.44948,-25.39054],[-57.44965,-25.38929],[-57.4493,-25.38867],[-57.4493,-25.38768],[-57.44913,-25.38771],[-57.44902,-25.38667],[-57.44907,-25.3862],[-57.44952,-25.38576],[-57.44942,-25.38513],[-57.4491,-25.38486],[-57.44908,-25.38402],[-57.44951,-25.3839],[-57.44865,-25.38366],[-57.44867,-25.38305],[-57.44817,-25.38295],[-57.44815,-25.38223],[-57.44776,-25.3819],[-57.44804,-25.38164],[-57.44826,-25.38082],[-57.44767,-25.38046],[-57.4477,-25.37961],[-57.44697,-25.37952],[-57.4465,-25.37893]]]}'),4326))),
('11021016','San Miguel','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.4492,-25.36649],[-57.44677,-25.36327],[-57.45559,-25.36201],[-57.45569,-25.36239],[-57.46022,-25.3607],[-57.45913,-25.35989],[-57.45495,-25.35835],[-57.45261,-25.35872],[-57.45258,-25.35958],[-57.45155,-25.35977],[-57.45148,-25.35944],[-57.44888,-25.36007],[-57.44477,-25.3606],[-57.44289,-25.36113],[-57.44145,-25.36184],[-57.44118,-25.36112],[-57.43698,-25.36244],[-57.43752,-25.36293],[-57.43822,-25.36495],[-57.43896,-25.36607],[-57.43938,-25.36766],[-57.4393,-25.36823],[-57.43986,-25.36911],[-57.44019,-25.36905],[-57.44008,-25.3684],[-57.44028,-25.36822],[-57.44364,-25.36758],[-57.44475,-25.36708],[-57.4492,-25.36649]]]}'),4326))),
('11021037','Kennedy','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47142,-25.40684],[-57.47182,-25.40772],[-57.47294,-25.40912],[-57.47247,-25.4094],[-57.47459,-25.41243],[-57.47248,-25.41358],[-57.47376,-25.41543],[-57.47407,-25.41557],[-57.47386,-25.41585],[-57.47393,-25.41653],[-57.47527,-25.41584],[-57.47775,-25.41968],[-57.47712,-25.42008],[-57.47856,-25.42243],[-57.47824,-25.42415],[-57.47942,-25.42645],[-57.47958,-25.42728],[-57.47961,-25.42959],[-57.47895,-25.4316],[-57.47934,-25.43286],[-57.47927,-25.43398],[-57.49709,-25.42585],[-57.49791,-25.42369],[-57.4958,-25.42271],[-57.49317,-25.41961],[-57.4911,-25.41781],[-57.48973,-25.41698],[-57.49119,-25.41151],[-57.49089,-25.41149],[-57.49024,-25.40879],[-57.48982,-25.40884],[-57.48946,-25.40758],[-57.49022,-25.40742],[-57.48925,-25.40392],[-57.48947,-25.40389],[-57.48927,-25.40125],[-57.48459,-25.40193],[-57.48456,-25.40252],[-57.48179,-25.40267],[-57.4823,-25.40194],[-57.48267,-25.39992],[-57.48162,-25.40015],[-57.47967,-25.40087],[-57.47751,-25.40217],[-57.47804,-25.40303],[-57.47464,-25.40482],[-57.47456,-25.4047],[-57.47142,-25.40684]]]}'),4326))),
('11021030','Ybyraro','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47142,-25.40684],[-57.46969,-25.40798],[-57.46919,-25.40722],[-57.46937,-25.4071],[-57.46818,-25.40574],[-57.46783,-25.40595],[-57.46521,-25.40262],[-57.46485,-25.40304],[-57.4644,-25.40248],[-57.46366,-25.40255],[-57.45575,-25.41829],[-57.45637,-25.41929],[-57.45697,-25.42131],[-57.45809,-25.42389],[-57.45894,-25.42524],[-57.45955,-25.42835],[-57.4626,-25.43462],[-57.46386,-25.43766],[-57.4652,-25.43914],[-57.47915,-25.43491],[-57.47938,-25.43316],[-57.47895,-25.4316],[-57.47961,-25.42959],[-57.47958,-25.42728],[-57.47942,-25.42645],[-57.47824,-25.42415],[-57.47856,-25.42243],[-57.47712,-25.42008],[-57.47775,-25.41968],[-57.47527,-25.41584],[-57.47393,-25.41653],[-57.47386,-25.41585],[-57.47407,-25.41557],[-57.47376,-25.41543],[-57.47248,-25.41358],[-57.47459,-25.41243],[-57.47247,-25.4094],[-57.47294,-25.40912],[-57.47182,-25.40772],[-57.47142,-25.40684]]]}'),4326))),
('11021028','Posta Ybycua','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.48539,-25.39064],[-57.47806,-25.39139],[-57.47773,-25.38909],[-57.47151,-25.38667],[-57.46366,-25.40255],[-57.4644,-25.40248],[-57.46485,-25.40304],[-57.46521,-25.40262],[-57.46783,-25.40595],[-57.46818,-25.40574],[-57.46937,-25.4071],[-57.46919,-25.40722],[-57.46969,-25.40798],[-57.47456,-25.4047],[-57.47464,-25.40482],[-57.47804,-25.40303],[-57.47751,-25.40217],[-57.47893,-25.40128],[-57.48162,-25.40015],[-57.48267,-25.39992],[-57.48287,-25.39757],[-57.48484,-25.39438],[-57.48539,-25.39064]]]}'),4326))),
('11021026','Virgen del Pilar','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.48419,-25.37023],[-57.48046,-25.36869],[-57.47641,-25.37657],[-57.48171,-25.37968],[-57.48365,-25.37993],[-57.48391,-25.37838],[-57.4838,-25.37703],[-57.48307,-25.37364],[-57.48318,-25.37267],[-57.48419,-25.37023]]]}'),4326))),
('11021029','Urugua-Y','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51102,-25.42414],[-57.51532,-25.40734],[-57.50878,-25.40835],[-57.5085,-25.40708],[-57.51163,-25.40658],[-57.51155,-25.40598],[-57.51673,-25.40516],[-57.51581,-25.40186],[-57.50605,-25.40332],[-57.50444,-25.40136],[-57.50382,-25.40176],[-57.50326,-25.40068],[-57.49939,-25.4018],[-57.49835,-25.39993],[-57.48927,-25.40125],[-57.48947,-25.40389],[-57.48925,-25.40392],[-57.49022,-25.40742],[-57.48946,-25.40758],[-57.48982,-25.40884],[-57.49024,-25.40879],[-57.49089,-25.41149],[-57.49119,-25.41151],[-57.48973,-25.41698],[-57.4911,-25.41781],[-57.49316,-25.41959],[-57.49602,-25.42287],[-57.49864,-25.42397],[-57.49898,-25.42392],[-57.50022,-25.42272],[-57.50077,-25.42295],[-57.50089,-25.42325],[-57.50145,-25.42359],[-57.5022,-25.42362],[-57.50279,-25.42339],[-57.50323,-25.42367],[-57.50462,-25.42385],[-57.50468,-25.42401],[-57.50536,-25.42379],[-57.50557,-25.42389],[-57.50563,-25.42421],[-57.50786,-25.42422],[-57.50807,-25.42466],[-57.50822,-25.42444],[-57.50838,-25.42463],[-57.50846,-25.42446],[-57.50886,-25.42443],[-57.51005,-25.42319],[-57.51069,-25.42335],[-57.51102,-25.42414]]]}'),4326))),
('11121003','Mbokajaty','Ñemby',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.56779,-25.37303],[-57.56675,-25.37307],[-57.56676,-25.37381],[-57.56384,-25.37522],[-57.56345,-25.37444],[-57.55963,-25.37637],[-57.55927,-25.37577],[-57.5551,-25.37739],[-57.55163,-25.38265],[-57.54973,-25.38491],[-57.55079,-25.38751],[-57.55254,-25.38846],[-57.55632,-25.38963],[-57.55864,-25.39081],[-57.5599,-25.3921],[-57.56056,-25.39227],[-57.56103,-25.39361],[-57.56196,-25.39323],[-57.56311,-25.39365],[-57.56368,-25.39419],[-57.56404,-25.39404],[-57.56765,-25.38865],[-57.57172,-25.3847],[-57.57198,-25.38489],[-57.57205,-25.38476],[-57.57207,-25.38423],[-57.57155,-25.38386],[-57.57133,-25.38279],[-57.56982,-25.38229],[-57.5701,-25.38147],[-57.56916,-25.38111],[-57.5692,-25.37987],[-57.56861,-25.37924],[-57.56778,-25.37907],[-57.5685,-25.3778],[-57.5683,-25.37671],[-57.56745,-25.37648],[-57.56721,-25.37601],[-57.56751,-25.37498],[-57.5672,-25.37379],[-57.56779,-25.37303]]]}'),4326))),
('11121001','Villa Anita','Ñemby',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.56674,-25.36098],[-57.56313,-25.36613],[-57.55768,-25.37337],[-57.5551,-25.37739],[-57.55927,-25.37577],[-57.55963,-25.37637],[-57.56345,-25.37444],[-57.56384,-25.37522],[-57.56676,-25.37381],[-57.56675,-25.37307],[-57.56779,-25.37303],[-57.56822,-25.37233],[-57.56813,-25.37074],[-57.56905,-25.36998],[-57.56859,-25.36942],[-57.56844,-25.36863],[-57.56865,-25.36757],[-57.56899,-25.36695],[-57.56879,-25.36653],[-57.56866,-25.36489],[-57.56766,-25.36379],[-57.567,-25.36342],[-57.56735,-25.36271],[-57.56743,-25.36153],[-57.56722,-25.36115],[-57.56674,-25.36098]]]}'),4326))),
('11031018','Residentas','Fernando de la Mora',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.55246,-25.30935],[-57.55297,-25.31101],[-57.55001,-25.31207],[-57.54533,-25.31471],[-57.54514,-25.31445],[-57.54456,-25.31481],[-57.54368,-25.31384],[-57.54316,-25.31408],[-57.54223,-25.31407],[-57.54318,-25.31822],[-57.54415,-25.31871],[-57.54715,-25.31681],[-57.54633,-25.31654],[-57.55171,-25.31641],[-57.55389,-25.31396],[-57.55415,-25.31395],[-57.5545,-25.31437],[-57.55575,-25.31351],[-57.55357,-25.30934],[-57.55246,-25.30935]]]}'),4326))),
('11131018','Achucarro','San Antonio',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53689,-25.43233],[-57.5364,-25.43796],[-57.53579,-25.44197],[-57.53451,-25.4437],[-57.53492,-25.44376],[-57.53592,-25.44512],[-57.53566,-25.44565],[-57.53568,-25.44643],[-57.53657,-25.44675],[-57.53792,-25.44772],[-57.53838,-25.44838],[-57.53919,-25.44852],[-57.53983,-25.44923],[-57.54176,-25.44968],[-57.54176,-25.45039],[-57.54227,-25.45078],[-57.54234,-25.45188],[-57.54273,-25.45231],[-57.54296,-25.45346],[-57.54387,-25.45393],[-57.54371,-25.45432],[-57.54428,-25.45448],[-57.54398,-25.45483],[-57.54466,-25.45558],[-57.54546,-25.4557],[-57.54614,-25.45539],[-57.54609,-25.45478],[-57.54635,-25.45437],[-57.54681,-25.45423],[-57.54725,-25.45363],[-57.548,-25.4534],[-57.5481,-25.45221],[-57.5485,-25.45193],[-57.54851,-25.45154],[-57.54949,-25.4518],[-57.54938,-25.45044],[-57.54904,-25.44929],[-57.55116,-25.44593],[-57.55387,-25.44253],[-57.55515,-25.44127],[-57.55387,-25.4405],[-57.5504,-25.43743],[-57.54996,-25.43761],[-57.54882,-25.43661],[-57.55207,-25.43321],[-57.54654,-25.4284],[-57.54657,-25.4275],[-57.54573,-25.4268],[-57.54473,-25.42679],[-57.54083,-25.42324],[-57.53861,-25.42151],[-57.53689,-25.43233]]]}'),4326))),
('11121015','Cañadita','Ñemby',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.52813,-25.43871],[-57.52888,-25.4403],[-57.5297,-25.44068],[-57.52997,-25.44119],[-57.53037,-25.44125],[-57.53088,-25.44166],[-57.53155,-25.44315],[-57.53255,-25.44309],[-57.5328,-25.4436],[-57.53302,-25.44346],[-57.53451,-25.4437],[-57.53579,-25.44197],[-57.5364,-25.43796],[-57.53689,-25.43233],[-57.53759,-25.42715],[-57.53899,-25.4189],[-57.54044,-25.41365],[-57.53871,-25.41347],[-57.53253,-25.41384],[-57.53216,-25.41293],[-57.52618,-25.41575],[-57.52661,-25.41794],[-57.52144,-25.41925],[-57.51889,-25.41807],[-57.51366,-25.41705],[-57.51392,-25.41594],[-57.51314,-25.41572],[-57.51102,-25.42414],[-57.51224,-25.42435],[-57.51365,-25.42541],[-57.51381,-25.42578],[-57.51501,-25.42638],[-57.516,-25.42732],[-57.51611,-25.4278],[-57.51721,-25.42842],[-57.51764,-25.42917],[-57.5184,-25.42981],[-57.51841,-25.43009],[-57.51888,-25.43045],[-57.51949,-25.4305],[-57.51958,-25.43099],[-57.52,-25.431],[-57.52066,-25.43164],[-57.52067,-25.43201],[-57.52126,-25.43273],[-57.52203,-25.43317],[-57.52312,-25.43431],[-57.52545,-25.43524],[-57.52586,-25.436],[-57.52679,-25.43629],[-57.52703,-25.437],[-57.52683,-25.4373],[-57.52688,-25.43799],[-57.52813,-25.43871]]]}'),4326))),
('11101020','Caacupemi','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.56355,-25.22785],[-57.56418,-25.22769],[-57.56412,-25.22749],[-57.56775,-25.22651],[-57.5677,-25.22636],[-57.569,-25.22601],[-57.5692,-25.22622],[-57.57122,-25.22579],[-57.57213,-25.22536],[-57.57509,-25.22466],[-57.57399,-25.22311],[-57.56573,-25.22568],[-57.5646,-25.22558],[-57.56306,-25.22474],[-57.56226,-25.22497],[-57.56236,-25.22576],[-57.56295,-25.22645],[-57.56355,-25.22785]]]}'),4326))),
('11071006','Felicidad','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.63086,-25.3386],[-57.63413,-25.33802],[-57.63318,-25.33787],[-57.63283,-25.33746],[-57.63272,-25.33679],[-57.6323,-25.3363],[-57.63067,-25.33528],[-57.62908,-25.33378],[-57.62779,-25.33306],[-57.62718,-25.33339],[-57.62685,-25.3325],[-57.62599,-25.33167],[-57.62396,-25.33951],[-57.62397,-25.3403],[-57.62474,-25.34165],[-57.62629,-25.34045],[-57.62623,-25.33948],[-57.62683,-25.33931],[-57.62698,-25.3388],[-57.62721,-25.33865],[-57.62818,-25.33882],[-57.62928,-25.33843],[-57.63086,-25.3386]]]}'),4326))),
('11071002','San Rafael','Lambaré',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.61837,-25.31784],[-57.6154,-25.32023],[-57.61475,-25.32049],[-57.61888,-25.32951],[-57.6247,-25.32964],[-57.62349,-25.3286],[-57.62317,-25.32802],[-57.6215,-25.32778],[-57.62108,-25.32732],[-57.62107,-25.32686],[-57.62142,-25.32605],[-57.62053,-25.32564],[-57.62003,-25.32507],[-57.62159,-25.32352],[-57.61929,-25.31968],[-57.6197,-25.31923],[-57.61837,-25.31784]]]}'),4326))),
('11151015','Villa Hermosa','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.61423,-25.38912],[-57.61126,-25.38698],[-57.61139,-25.38658],[-57.61192,-25.38608],[-57.60816,-25.37997],[-57.60642,-25.38263],[-57.60163,-25.38433],[-57.60012,-25.38828],[-57.59872,-25.39126],[-57.60224,-25.3925],[-57.60374,-25.3933],[-57.60578,-25.3951],[-57.61423,-25.38912]]]}'),4326))),
('11101017','San Ramon','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.56226,-25.22497],[-57.56091,-25.22179],[-57.55975,-25.22212],[-57.55959,-25.22179],[-57.54851,-25.22515],[-57.54993,-25.22794],[-57.54968,-25.2283],[-57.54974,-25.22866],[-57.55182,-25.22782],[-57.55234,-25.22896],[-57.55175,-25.22982],[-57.55213,-25.22965],[-57.55307,-25.23132],[-57.55921,-25.22813],[-57.55961,-25.2284],[-57.56075,-25.22837],[-57.56092,-25.22855],[-57.56355,-25.22785],[-57.56295,-25.22645],[-57.56236,-25.22576],[-57.56226,-25.22497]]]}'),4326))),
('11021021','Aldana Cañada','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.39924,-25.41834],[-57.40842,-25.41705],[-57.4139,-25.41655],[-57.42705,-25.41234],[-57.42701,-25.41202],[-57.42672,-25.41177],[-57.42625,-25.4117],[-57.42617,-25.4115],[-57.42637,-25.41118],[-57.4258,-25.41052],[-57.4258,-25.40955],[-57.42547,-25.40942],[-57.42556,-25.40845],[-57.42508,-25.40829],[-57.42527,-25.40688],[-57.42464,-25.4057],[-57.42455,-25.40468],[-57.42398,-25.40403],[-57.42365,-25.404],[-57.42363,-25.40361],[-57.42393,-25.40319],[-57.42372,-25.40232],[-57.42382,-25.40139],[-57.424,-25.40118],[-57.42365,-25.40094],[-57.42353,-25.39984],[-57.42298,-25.39903],[-57.42305,-25.39829],[-57.42258,-25.39822],[-57.4221,-25.39758],[-57.42187,-25.39771],[-57.42166,-25.39757],[-57.42163,-25.39585],[-57.42201,-25.39537],[-57.42219,-25.39472],[-57.42203,-25.39401],[-57.42153,-25.3934],[-57.4216,-25.39265],[-57.42132,-25.39226],[-57.4214,-25.39175],[-57.42096,-25.39077],[-57.42103,-25.39018],[-57.4208,-25.38963],[-57.42052,-25.38946],[-57.41976,-25.38956],[-57.41954,-25.38916],[-57.41871,-25.38899],[-57.41817,-25.38856],[-57.41815,-25.38777],[-57.41668,-25.38634],[-57.41648,-25.38555],[-57.41607,-25.38523],[-57.41559,-25.38398],[-57.41424,-25.38356],[-57.41433,-25.38323],[-57.4142,-25.38324],[-57.41396,-25.3825],[-57.41325,-25.38212],[-57.41285,-25.38102],[-57.41267,-25.38121],[-57.41186,-25.38094],[-57.411,-25.3802],[-57.4104,-25.3806],[-57.40939,-25.38087],[-57.40933,-25.38024],[-57.40878,-25.37981],[-57.40791,-25.3798],[-57.40718,-25.3795],[-57.40562,-25.37778],[-57.40434,-25.37734],[-57.40381,-25.37568],[-57.40414,-25.37547],[-57.40405,-25.37517],[-57.40309,-25.37511],[-57.40232,-25.37529],[-57.40192,-25.37661],[-57.40184,-25.37806],[-57.4021,-25.37826],[-57.40208,-25.37904],[-57.40258,-25.37983],[-57.40249,-25.38108],[-57.40269,-25.3811],[-57.40283,-25.38233],[-57.40347,-25.3827],[-57.40355,-25.38349],[-57.40389,-25.38365],[-57.40409,-25.38409],[-57.4039,-25.38505],[-57.40424,-25.38546],[-57.40495,-25.38525],[-57.40518,-25.38583],[-57.40561,-25.38593],[-57.4056,-25.38666],[-57.40581,-25.38682],[-57.40574,-25.38725],[-57.40588,-25.38734],[-57.40563,-25.38795],[-57.40577,-25.38809],[-57.40575,-25.3888],[-57.40551,-25.38903],[-57.4055,-25.38964],[-57.40504,-25.39045],[-57.40454,-25.39084],[-57.40452,-25.39108],[-57.40374,-25.39127],[-57.40316,-25.39207],[-57.40339,-25.39258],[-57.40339,-25.39322],[-57.40386,-25.39376],[-57.40476,-25.39422],[-57.40491,-25.39512],[-57.40467,-25.39533],[-57.40486,-25.39562],[-57.40466,-25.39604],[-57.40477,-25.39616],[-57.40453,-25.39685],[-57.40457,-25.39733],[-57.40394,-25.39788],[-57.40284,-25.39829],[-57.40284,-25.39844],[-57.40323,-25.39855],[-57.4033,-25.39909],[-57.40281,-25.39945],[-57.4023,-25.4009],[-57.40198,-25.401],[-57.40161,-25.40148],[-57.40109,-25.40158],[-57.40079,-25.40219],[-57.39972,-25.40315],[-57.39935,-25.40375],[-57.39962,-25.40418],[-57.39926,-25.40458],[-57.3993,-25.4052],[-57.39882,-25.40567],[-57.39885,-25.40589],[-57.39952,-25.40606],[-57.39927,-25.40649],[-57.39973,-25.40715],[-57.39955,-25.40745],[-57.39976,-25.4083],[-57.39962,-25.40909],[-57.39982,-25.40942],[-57.39946,-25.41039],[-57.39968,-25.41078],[-57.40022,-25.41109],[-57.39956,-25.41248],[-57.39865,-25.41329],[-57.39833,-25.4139],[-57.39874,-25.41456],[-57.39843,-25.41555],[-57.39863,-25.41728],[-57.39924,-25.41834]]]}'),4326))),
('11091004','Mora Kue','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47132,-25.21988],[-57.46839,-25.22724],[-57.46808,-25.22714],[-57.46782,-25.22797],[-57.46744,-25.22784],[-57.46717,-25.2288],[-57.46863,-25.22918],[-57.46639,-25.23475],[-57.46725,-25.23511],[-57.46577,-25.23631],[-57.46345,-25.23926],[-57.46604,-25.24121],[-57.46683,-25.24234],[-57.46719,-25.24371],[-57.46971,-25.24429],[-57.46944,-25.2451],[-57.47048,-25.24626],[-57.47313,-25.24583],[-57.47354,-25.24446],[-57.47434,-25.24464],[-57.47441,-25.24197],[-57.4757,-25.24276],[-57.47541,-25.24317],[-57.47747,-25.24463],[-57.47854,-25.2433],[-57.47824,-25.2431],[-57.4795,-25.24139],[-57.48114,-25.23792],[-57.48065,-25.23788],[-57.48128,-25.23206],[-57.48056,-25.23198],[-57.48067,-25.23084],[-57.48103,-25.23055],[-57.48255,-25.2302],[-57.48158,-25.22794],[-57.48107,-25.22815],[-57.4805,-25.22706],[-57.48032,-25.22711],[-57.47999,-25.22532],[-57.48055,-25.22441],[-57.48098,-25.22416],[-57.48062,-25.2234],[-57.48103,-25.22344],[-57.48121,-25.22191],[-57.48224,-25.21858],[-57.48089,-25.21853],[-57.48115,-25.21736],[-57.47974,-25.21728],[-57.4813,-25.21253],[-57.48086,-25.21233],[-57.48056,-25.21289],[-57.47973,-25.21286],[-57.47904,-25.21367],[-57.47827,-25.21411],[-57.47808,-25.21466],[-57.47775,-25.21447],[-57.47779,-25.21484],[-57.47716,-25.21489],[-57.4767,-25.21552],[-57.47641,-25.21549],[-57.4762,-25.21634],[-57.47662,-25.21647],[-57.47566,-25.21678],[-57.47588,-25.21705],[-57.47556,-25.21805],[-57.47562,-25.21847],[-57.47498,-25.21946],[-57.47365,-25.21959],[-57.47318,-25.22055],[-57.47132,-25.21988]]]}'),4326))),
('11101005','San Luis','Mariano Roque Alonso',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.5089,-25.2114],[-57.5092,-25.21159],[-57.50955,-25.2123],[-57.51235,-25.21597],[-57.514,-25.21722],[-57.51477,-25.21814],[-57.51537,-25.22045],[-57.51725,-25.22398],[-57.51828,-25.22822],[-57.51975,-25.23053],[-57.52081,-25.23046],[-57.52341,-25.23075],[-57.52599,-25.23012],[-57.52704,-25.23008],[-57.52693,-25.22933],[-57.52523,-25.22537],[-57.5249,-25.22338],[-57.52508,-25.22178],[-57.52013,-25.2185],[-57.51736,-25.21623],[-57.51647,-25.21472],[-57.51063,-25.21024],[-57.5089,-25.2114]]]}'),4326))),
('11021020','Toledo Cañada','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.42367,-25.40356],[-57.43482,-25.40042],[-57.43466,-25.39996],[-57.43559,-25.39969],[-57.43422,-25.39697],[-57.43347,-25.39702],[-57.43052,-25.38975],[-57.4313,-25.38948],[-57.43107,-25.38888],[-57.43059,-25.38902],[-57.42946,-25.38707],[-57.42875,-25.38733],[-57.42839,-25.38652],[-57.42789,-25.38666],[-57.42757,-25.38595],[-57.42991,-25.38527],[-57.42938,-25.38355],[-57.43086,-25.38296],[-57.43071,-25.38262],[-57.4302,-25.38236],[-57.4284,-25.37861],[-57.42808,-25.37866],[-57.42634,-25.37506],[-57.42459,-25.37541],[-57.42347,-25.3726],[-57.42235,-25.3728],[-57.42075,-25.37393],[-57.41934,-25.37643],[-57.41894,-25.3777],[-57.41861,-25.37735],[-57.41316,-25.38013],[-57.41486,-25.38156],[-57.4138,-25.3824],[-57.4142,-25.38324],[-57.41433,-25.38323],[-57.41421,-25.38353],[-57.41559,-25.38398],[-57.41607,-25.38523],[-57.41648,-25.38555],[-57.41668,-25.38634],[-57.41815,-25.38777],[-57.4182,-25.38834],[-57.41806,-25.38843],[-57.41871,-25.38899],[-57.41956,-25.38917],[-57.41976,-25.38956],[-57.42072,-25.38952],[-57.42094,-25.38991],[-57.42096,-25.39077],[-57.4214,-25.39175],[-57.42132,-25.39226],[-57.4216,-25.39265],[-57.42153,-25.3934],[-57.42203,-25.39401],[-57.42219,-25.39472],[-57.42201,-25.39537],[-57.42163,-25.39585],[-57.42166,-25.39754],[-57.42187,-25.39771],[-57.4221,-25.39758],[-57.42258,-25.39822],[-57.42305,-25.39829],[-57.42298,-25.39903],[-57.42353,-25.39984],[-57.42365,-25.40094],[-57.424,-25.40118],[-57.42382,-25.40139],[-57.42372,-25.40232],[-57.42393,-25.40321],[-57.42367,-25.40356]]]}'),4326))),
('11021007','Campos Verdes','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.40422,-25.37695],[-57.41483,-25.37127],[-57.4128,-25.36937],[-57.41222,-25.36976],[-57.40937,-25.36619],[-57.40822,-25.36443],[-57.40723,-25.3634],[-57.40534,-25.36442],[-57.40436,-25.36536],[-57.40254,-25.36612],[-57.40161,-25.36462],[-57.4014,-25.36465],[-57.40102,-25.36502],[-57.40079,-25.36566],[-57.4003,-25.36583],[-57.39994,-25.36631],[-57.40003,-25.36694],[-57.40026,-25.36705],[-57.40026,-25.3676],[-57.3995,-25.36884],[-57.39969,-25.36938],[-57.39989,-25.36946],[-57.39984,-25.36983],[-57.40014,-25.37037],[-57.40007,-25.37072],[-57.40097,-25.3711],[-57.40138,-25.37092],[-57.40136,-25.37151],[-57.40158,-25.37142],[-57.40168,-25.37177],[-57.40263,-25.37209],[-57.40303,-25.37244],[-57.4033,-25.37331],[-57.40401,-25.37374],[-57.40428,-25.37496],[-57.40405,-25.37517],[-57.40414,-25.37547],[-57.40381,-25.37568],[-57.40422,-25.37695]]]}'),4326))),
('11021006','Laurelty','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.42195,-25.37307],[-57.42097,-25.3716],[-57.4202,-25.36876],[-57.41979,-25.36793],[-57.43183,-25.36036],[-57.4357,-25.35875],[-57.43541,-25.35786],[-57.43501,-25.35732],[-57.43462,-25.35596],[-57.43474,-25.35441],[-57.43409,-25.35352],[-57.43349,-25.35333],[-57.4329,-25.35254],[-57.43236,-25.35259],[-57.43203,-25.35231],[-57.43147,-25.35254],[-57.43114,-25.3524],[-57.4304,-25.35137],[-57.42953,-25.35066],[-57.42959,-25.3497],[-57.4293,-25.34965],[-57.42916,-25.34933],[-57.42887,-25.34943],[-57.42812,-25.34923],[-57.42828,-25.34875],[-57.42806,-25.3481],[-57.42742,-25.34754],[-57.42715,-25.34694],[-57.42673,-25.34718],[-57.42659,-25.34665],[-57.42628,-25.34691],[-57.4258,-25.34663],[-57.42597,-25.34609],[-57.42581,-25.34597],[-57.42584,-25.34541],[-57.42553,-25.34504],[-57.42531,-25.34521],[-57.4251,-25.34379],[-57.42421,-25.34329],[-57.42436,-25.34319],[-57.42449,-25.34231],[-57.42498,-25.3425],[-57.42523,-25.34203],[-57.42505,-25.34164],[-57.42518,-25.34101],[-57.42472,-25.341],[-57.42442,-25.34057],[-57.42414,-25.34099],[-57.42367,-25.34084],[-57.42319,-25.34088],[-57.42299,-25.34111],[-57.42276,-25.341],[-57.42234,-25.34184],[-57.42189,-25.34181],[-57.42176,-25.34238],[-57.42212,-25.34253],[-57.42179,-25.34297],[-57.42213,-25.34316],[-57.42216,-25.34344],[-57.42253,-25.3434],[-57.42259,-25.3436],[-57.4224,-25.34389],[-57.42246,-25.34454],[-57.4218,-25.34546],[-57.42074,-25.3456],[-57.42027,-25.34619],[-57.41922,-25.34587],[-57.41885,-25.34637],[-57.4179,-25.34653],[-57.41729,-25.34742],[-57.41605,-25.34807],[-57.41562,-25.34788],[-57.41421,-25.348],[-57.41387,-25.34786],[-57.41348,-25.34851],[-57.41276,-25.34856],[-57.41245,-25.34893],[-57.41179,-25.34891],[-57.41184,-25.34923],[-57.41157,-25.34963],[-57.41114,-25.34932],[-57.41081,-25.34939],[-57.41051,-25.3498],[-57.41035,-25.34959],[-57.41055,-25.35091],[-57.41041,-25.35099],[-57.41041,-25.35075],[-57.41022,-25.35068],[-57.41,-25.35122],[-57.40954,-25.35151],[-57.40975,-25.35195],[-57.40937,-25.3521],[-57.40891,-25.35303],[-57.40889,-25.35349],[-57.40863,-25.35322],[-57.40823,-25.35337],[-57.4079,-25.35379],[-57.40799,-25.35524],[-57.40718,-25.35547],[-57.40695,-25.35537],[-57.40646,-25.35573],[-57.40637,-25.35614],[-57.40662,-25.35626],[-57.40666,-25.35663],[-57.40634,-25.35679],[-57.40605,-25.35754],[-57.40514,-25.35752],[-57.40497,-25.35792],[-57.40414,-25.35781],[-57.40334,-25.35803],[-57.40351,-25.35775],[-57.40335,-25.35764],[-57.40273,-25.35785],[-57.40276,-25.35836],[-57.40241,-25.35881],[-57.40262,-25.35902],[-57.40261,-25.35933],[-57.40234,-25.35946],[-57.40261,-25.35987],[-57.40256,-25.36033],[-57.4034,-25.36139],[-57.40282,-25.36172],[-57.40264,-25.362],[-57.40276,-25.36235],[-57.40216,-25.36278],[-57.40248,-25.363],[-57.40233,-25.36317],[-57.40242,-25.36332],[-57.4017,-25.36417],[-57.40161,-25.36462],[-57.40254,-25.36612],[-57.40436,-25.36536],[-57.40534,-25.36442],[-57.40723,-25.3634],[-57.40822,-25.36443],[-57.40937,-25.36619],[-57.41222,-25.36976],[-57.4128,-25.36937],[-57.41483,-25.37127],[-57.40422,-25.37695],[-57.4044,-25.37739],[-57.40562,-25.37778],[-57.40718,-25.3795],[-57.40798,-25.37982],[-57.40869,-25.37976],[-57.40928,-25.38019],[-57.40947,-25.38055],[-57.40939,-25.38087],[-57.41109,-25.38022],[-57.41186,-25.38094],[-57.41267,-25.38121],[-57.41285,-25.38102],[-57.41325,-25.38212],[-57.4138,-25.3824],[-57.41486,-25.38156],[-57.41316,-25.38013],[-57.41861,-25.37735],[-57.41894,-25.3777],[-57.41934,-25.37643],[-57.42075,-25.37393],[-57.42195,-25.37307]]]}'),4326))),
('11091017','Costa Sosa','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.45506,-25.3156],[-57.45432,-25.31052],[-57.45295,-25.30818],[-57.45363,-25.3079],[-57.45305,-25.30676],[-57.45146,-25.30493],[-57.45277,-25.30417],[-57.45215,-25.30283],[-57.4567,-25.30169],[-57.45925,-25.30076],[-57.46125,-25.29978],[-57.45969,-25.29461],[-57.45716,-25.28883],[-57.45246,-25.2906],[-57.45191,-25.2879],[-57.4506,-25.28406],[-57.44994,-25.28436],[-57.44896,-25.28562],[-57.44649,-25.28656],[-57.44657,-25.2876],[-57.44675,-25.28772],[-57.44735,-25.28756],[-57.4477,-25.28861],[-57.44713,-25.28868],[-57.44651,-25.28932],[-57.44647,-25.28992],[-57.44595,-25.29014],[-57.44625,-25.29057],[-57.44625,-25.29113],[-57.44677,-25.29142],[-57.44652,-25.29183],[-57.44584,-25.29211],[-57.44569,-25.29237],[-57.44587,-25.29324],[-57.44663,-25.29321],[-57.44708,-25.29363],[-57.44679,-25.29438],[-57.44758,-25.29438],[-57.44736,-25.29497],[-57.44713,-25.29508],[-57.44721,-25.29564],[-57.4468,-25.29589],[-57.44676,-25.29643],[-57.44699,-25.29684],[-57.44647,-25.29706],[-57.44683,-25.29789],[-57.44649,-25.29907],[-57.44615,-25.29941],[-57.44632,-25.29958],[-57.44617,-25.29988],[-57.44657,-25.30005],[-57.44666,-25.30055],[-57.44644,-25.30064],[-57.4462,-25.30037],[-57.4459,-25.30088],[-57.44615,-25.30114],[-57.44658,-25.3008],[-57.44703,-25.30161],[-57.44691,-25.30189],[-57.44652,-25.30208],[-57.44653,-25.30239],[-57.446,-25.30252],[-57.44604,-25.3027],[-57.44659,-25.3026],[-57.44676,-25.3028],[-57.44653,-25.303],[-57.44597,-25.30287],[-57.44607,-25.30352],[-57.44583,-25.30372],[-57.44592,-25.30394],[-57.4466,-25.30375],[-57.44684,-25.30459],[-57.44646,-25.30483],[-57.44615,-25.30447],[-57.44566,-25.30457],[-57.44562,-25.30513],[-57.44522,-25.30515],[-57.44532,-25.30546],[-57.44518,-25.30566],[-57.44464,-25.3056],[-57.44467,-25.30589],[-57.44449,-25.30605],[-57.44463,-25.30645],[-57.44404,-25.30699],[-57.44429,-25.3071],[-57.44419,-25.30762],[-57.44428,-25.30795],[-57.44454,-25.30806],[-57.44464,-25.30868],[-57.44494,-25.30858],[-57.44519,-25.30888],[-57.44496,-25.30901],[-57.44508,-25.30921],[-57.44488,-25.30952],[-57.44462,-25.30963],[-57.44479,-25.31016],[-57.44515,-25.3102],[-57.44524,-25.31047],[-57.44591,-25.31053],[-57.4462,-25.31081],[-57.44667,-25.3108],[-57.4468,-25.3112],[-57.44794,-25.31127],[-57.44792,-25.31164],[-57.44821,-25.31154],[-57.4484,-25.31173],[-57.44822,-25.3125],[-57.44903,-25.3131],[-57.44961,-25.31302],[-57.44974,-25.31273],[-57.45011,-25.31255],[-57.45057,-25.3127],[-57.45176,-25.31161],[-57.45213,-25.31166],[-57.45253,-25.31145],[-57.45321,-25.31166],[-57.45303,-25.31208],[-57.45388,-25.31308],[-57.45406,-25.31428],[-57.45443,-25.31477],[-57.45431,-25.31506],[-57.45506,-25.3156]]]}'),4326))),
('11091015','Marambure','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.45439,-25.27537],[-57.45481,-25.27704],[-57.45513,-25.27696],[-57.45589,-25.27844],[-57.45455,-25.2795],[-57.45103,-25.28061],[-57.44936,-25.28173],[-57.44622,-25.28231],[-57.44614,-25.28264],[-57.44581,-25.28273],[-57.44613,-25.28308],[-57.44552,-25.28327],[-57.44601,-25.28396],[-57.44574,-25.28465],[-57.44617,-25.28498],[-57.44585,-25.28533],[-57.44608,-25.28576],[-57.44579,-25.28646],[-57.44596,-25.2866],[-57.44626,-25.28637],[-57.44649,-25.28656],[-57.44896,-25.28562],[-57.44994,-25.28436],[-57.4506,-25.28406],[-57.45191,-25.2879],[-57.45246,-25.2906],[-57.45827,-25.28847],[-57.46011,-25.28769],[-57.46082,-25.28713],[-57.46066,-25.28628],[-57.46036,-25.28633],[-57.45978,-25.28336],[-57.45868,-25.28327],[-57.45862,-25.28279],[-57.45792,-25.28249],[-57.45819,-25.28239],[-57.45815,-25.28213],[-57.45805,-25.28191],[-57.45796,-25.28213],[-57.45765,-25.28197],[-57.45785,-25.28174],[-57.45775,-25.28155],[-57.45715,-25.28158],[-57.45696,-25.2822],[-57.4567,-25.27933],[-57.45864,-25.27841],[-57.45846,-25.27807],[-57.46038,-25.277],[-57.46547,-25.27447],[-57.46479,-25.27335],[-57.47242,-25.26956],[-57.4726,-25.26984],[-57.47504,-25.2687],[-57.47406,-25.26546],[-57.47882,-25.26371],[-57.47585,-25.26136],[-57.47536,-25.26146],[-57.47493,-25.26276],[-57.47148,-25.26327],[-57.47142,-25.26314],[-57.4696,-25.26366],[-57.46923,-25.26275],[-57.4606,-25.26396],[-57.45989,-25.26428],[-57.45971,-25.26391],[-57.45809,-25.26451],[-57.45868,-25.26587],[-57.45814,-25.26604],[-57.45781,-25.26541],[-57.45726,-25.2656],[-57.45776,-25.26693],[-57.45663,-25.26735],[-57.45692,-25.26797],[-57.45543,-25.26851],[-57.45587,-25.26981],[-57.45544,-25.26996],[-57.45556,-25.27063],[-57.45507,-25.27122],[-57.45689,-25.2746],[-57.45439,-25.27537]]]}'),4326))),
('11091027','Jukyry','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.45439,-25.27537],[-57.45331,-25.27562],[-57.4521,-25.27563],[-57.45093,-25.27553],[-57.44974,-25.27503],[-57.44531,-25.27624],[-57.44499,-25.27424],[-57.44474,-25.27398],[-57.44432,-25.27383],[-57.44168,-25.27485],[-57.44026,-25.27405],[-57.43891,-25.27278],[-57.43811,-25.27159],[-57.43576,-25.26608],[-57.43488,-25.26451],[-57.43488,-25.26431],[-57.43797,-25.26267],[-57.4277,-25.25135],[-57.42722,-25.25069],[-57.42749,-25.25018],[-57.4272,-25.24967],[-57.42566,-25.24906],[-57.42506,-25.24946],[-57.42479,-25.24941],[-57.42372,-25.25828],[-57.42387,-25.2586],[-57.4246,-25.25905],[-57.42528,-25.25867],[-57.42529,-25.25937],[-57.42662,-25.2603],[-57.4266,-25.26051],[-57.42618,-25.26071],[-57.42615,-25.26135],[-57.42554,-25.26279],[-57.42546,-25.26428],[-57.42588,-25.26472],[-57.42576,-25.2654],[-57.42621,-25.26586],[-57.42626,-25.26626],[-57.42695,-25.26681],[-57.42689,-25.26733],[-57.42727,-25.26764],[-57.42714,-25.26792],[-57.42756,-25.26823],[-57.42742,-25.26894],[-57.428,-25.26959],[-57.42848,-25.26967],[-57.4285,-25.26922],[-57.42869,-25.26916],[-57.42884,-25.26945],[-57.42869,-25.26986],[-57.42904,-25.2702],[-57.43,-25.27023],[-57.43047,-25.26996],[-57.43082,-25.27007],[-57.43099,-25.27043],[-57.43155,-25.27019],[-57.43416,-25.27085],[-57.43413,-25.27113],[-57.43356,-25.27111],[-57.43319,-25.27144],[-57.43374,-25.27206],[-57.43326,-25.27298],[-57.43354,-25.27325],[-57.43362,-25.27389],[-57.43401,-25.27452],[-57.43394,-25.2753],[-57.43433,-25.27613],[-57.43524,-25.2761],[-57.43546,-25.27565],[-57.43565,-25.27561],[-57.43582,-25.27574],[-57.43588,-25.27637],[-57.4383,-25.27717],[-57.43833,-25.27736],[-57.43795,-25.27779],[-57.43812,-25.27803],[-57.43839,-25.27801],[-57.43853,-25.27763],[-57.43886,-25.27763],[-57.44041,-25.27825],[-57.44107,-25.2787],[-57.44123,-25.27912],[-57.44168,-25.279],[-57.44228,-25.27926],[-57.44254,-25.27896],[-57.44295,-25.27912],[-57.44333,-25.27903],[-57.44344,-25.27945],[-57.44411,-25.27943],[-57.44446,-25.27991],[-57.44456,-25.28058],[-57.44368,-25.28105],[-57.44435,-25.28156],[-57.44458,-25.28221],[-57.44552,-25.28327],[-57.44613,-25.28308],[-57.44581,-25.28273],[-57.44614,-25.28264],[-57.44622,-25.28231],[-57.44936,-25.28173],[-57.45103,-25.28061],[-57.45455,-25.2795],[-57.45589,-25.27844],[-57.45513,-25.27696],[-57.45481,-25.27704],[-57.45439,-25.27537]]]}'),4326))),
('11021001','Costa Salinas','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.43048,-25.32654],[-57.4368,-25.32963],[-57.43831,-25.33025],[-57.43866,-25.33009],[-57.44209,-25.33184],[-57.44265,-25.331],[-57.44721,-25.33298],[-57.44762,-25.33076],[-57.44681,-25.32713],[-57.44704,-25.32571],[-57.44803,-25.32477],[-57.44827,-25.325],[-57.45368,-25.32011],[-57.45353,-25.31865],[-57.45293,-25.31809],[-57.45419,-25.31625],[-57.45509,-25.31563],[-57.45431,-25.31506],[-57.45443,-25.31477],[-57.45406,-25.31428],[-57.45388,-25.31308],[-57.45303,-25.31208],[-57.45325,-25.3117],[-57.45253,-25.31145],[-57.45213,-25.31166],[-57.45176,-25.31161],[-57.45057,-25.3127],[-57.45011,-25.31255],[-57.44974,-25.31273],[-57.44961,-25.31302],[-57.44903,-25.3131],[-57.44822,-25.3125],[-57.4484,-25.31173],[-57.44821,-25.31154],[-57.44792,-25.31164],[-57.44794,-25.31127],[-57.4468,-25.3112],[-57.44667,-25.3108],[-57.4462,-25.31081],[-57.44591,-25.31053],[-57.44524,-25.31047],[-57.44515,-25.3102],[-57.44479,-25.31016],[-57.44462,-25.30963],[-57.44488,-25.30952],[-57.44508,-25.30921],[-57.44496,-25.30901],[-57.4452,-25.30891],[-57.44494,-25.30858],[-57.44464,-25.30868],[-57.44451,-25.30804],[-57.44339,-25.30782],[-57.4425,-25.30794],[-57.44233,-25.3086],[-57.44203,-25.3087],[-57.44209,-25.30903],[-57.44128,-25.30921],[-57.44049,-25.31046],[-57.43986,-25.31039],[-57.43944,-25.31057],[-57.43942,-25.31076],[-57.4388,-25.31075],[-57.43884,-25.31109],[-57.43915,-25.31107],[-57.43884,-25.31172],[-57.4391,-25.3122],[-57.43796,-25.31264],[-57.43797,-25.31287],[-57.43833,-25.31306],[-57.43818,-25.31382],[-57.43786,-25.31383],[-57.43731,-25.31422],[-57.43763,-25.31453],[-57.43789,-25.31437],[-57.43823,-25.31449],[-57.43789,-25.31546],[-57.43745,-25.31577],[-57.43753,-25.31608],[-57.43802,-25.31631],[-57.43791,-25.31715],[-57.43735,-25.31733],[-57.43753,-25.31781],[-57.43708,-25.31789],[-57.43679,-25.31827],[-57.43677,-25.31846],[-57.43718,-25.31863],[-57.43684,-25.31908],[-57.43639,-25.31909],[-57.43607,-25.31932],[-57.43618,-25.31983],[-57.43584,-25.32006],[-57.43602,-25.32035],[-57.43567,-25.32047],[-57.43571,-25.32088],[-57.43521,-25.32131],[-57.43527,-25.32158],[-57.43565,-25.32176],[-57.43557,-25.32219],[-57.4354,-25.32226],[-57.4351,-25.32198],[-57.43417,-25.32215],[-57.43409,-25.32194],[-57.43359,-25.3218],[-57.43344,-25.32213],[-57.43308,-25.32207],[-57.43306,-25.32229],[-57.43265,-25.32242],[-57.43222,-25.32297],[-57.43206,-25.32298],[-57.43207,-25.32279],[-57.43176,-25.32291],[-57.43191,-25.32337],[-57.4323,-25.32361],[-57.43208,-25.32378],[-57.43155,-25.32353],[-57.43115,-25.32367],[-57.43115,-25.32386],[-57.43151,-25.32406],[-57.43107,-25.32407],[-57.43087,-25.32435],[-57.43048,-25.32446],[-57.43044,-25.32498],[-57.43016,-25.32541],[-57.43059,-25.32577],[-57.43048,-25.32654]]]}'),4326))),
('11021010','Costa Salinares','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47046,-25.3282],[-57.46639,-25.32938],[-57.46319,-25.33063],[-57.46014,-25.33104],[-57.46029,-25.33228],[-57.44629,-25.335],[-57.44559,-25.33583],[-57.4448,-25.3385],[-57.44434,-25.33908],[-57.44502,-25.33988],[-57.44563,-25.33977],[-57.44616,-25.34175],[-57.44785,-25.3437],[-57.44753,-25.34392],[-57.44862,-25.34506],[-57.44935,-25.34452],[-57.45101,-25.34387],[-57.45128,-25.34366],[-57.45124,-25.3433],[-57.45278,-25.34305],[-57.46092,-25.34291],[-57.46138,-25.34033],[-57.46138,-25.33915],[-57.4634,-25.33868],[-57.46971,-25.33496],[-57.46932,-25.33361],[-57.46978,-25.33342],[-57.47264,-25.33052],[-57.47149,-25.33041],[-57.47073,-25.32994],[-57.47056,-25.32911],[-57.47029,-25.32882],[-57.47046,-25.3282]]]}'),4326))),
('11141013','San Ramon','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.48369,-25.34459],[-57.48982,-25.34339],[-57.48822,-25.34085],[-57.48801,-25.33956],[-57.48763,-25.33864],[-57.48574,-25.33661],[-57.48414,-25.33282],[-57.4825,-25.33261],[-57.47752,-25.33425],[-57.47759,-25.33532],[-57.47731,-25.33541],[-57.47704,-25.33523],[-57.47686,-25.33538],[-57.47805,-25.33668],[-57.47798,-25.33711],[-57.47834,-25.33752],[-57.47835,-25.33817],[-57.47876,-25.33857],[-57.47944,-25.33875],[-57.47962,-25.33908],[-57.47996,-25.33897],[-57.47999,-25.33958],[-57.48107,-25.33994],[-57.4814,-25.34052],[-57.4829,-25.34188],[-57.48328,-25.34247],[-57.48369,-25.34459]]]}'),4326))),
('11021013','Aratiri','Capiatá',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47264,-25.33052],[-57.46978,-25.33342],[-57.46932,-25.33361],[-57.47073,-25.33783],[-57.47492,-25.34655],[-57.47967,-25.34533],[-57.48369,-25.34459],[-57.48328,-25.34247],[-57.4829,-25.34188],[-57.4814,-25.34052],[-57.48107,-25.33994],[-57.47999,-25.33958],[-57.47996,-25.33897],[-57.47962,-25.33908],[-57.47944,-25.33875],[-57.47876,-25.33857],[-57.47835,-25.33817],[-57.47834,-25.33752],[-57.47798,-25.33711],[-57.47805,-25.33668],[-57.47686,-25.33538],[-57.47704,-25.33523],[-57.47731,-25.33541],[-57.47759,-25.33532],[-57.47737,-25.33373],[-57.47672,-25.33369],[-57.47595,-25.33326],[-57.47521,-25.33322],[-57.47451,-25.33283],[-57.4734,-25.33166],[-57.47347,-25.33113],[-57.47264,-25.33052]]]}'),4326))),
('11141012','Ñu Pora','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.47752,-25.33425],[-57.4825,-25.33261],[-57.48949,-25.33368],[-57.49198,-25.33474],[-57.49261,-25.33149],[-57.49274,-25.33154],[-57.49383,-25.32874],[-57.4923,-25.32877],[-57.49168,-25.32734],[-57.48917,-25.32724],[-57.488,-25.32672],[-57.4859,-25.32635],[-57.48482,-25.32519],[-57.48442,-25.32503],[-57.48423,-25.32449],[-57.48372,-25.32396],[-57.48314,-25.32399],[-57.48267,-25.32448],[-57.48225,-25.32463],[-57.48005,-25.32448],[-57.47932,-25.32483],[-57.47862,-25.3246],[-57.4777,-25.32459],[-57.47706,-25.32488],[-57.47401,-25.32472],[-57.4729,-25.3246],[-57.47099,-25.32341],[-57.47043,-25.32353],[-57.46982,-25.3229],[-57.46961,-25.32363],[-57.47031,-25.32455],[-57.47008,-25.3269],[-57.47046,-25.3282],[-57.47029,-25.32882],[-57.47056,-25.32911],[-57.47073,-25.32994],[-57.47149,-25.33041],[-57.47308,-25.3307],[-57.4735,-25.33116],[-57.4734,-25.33166],[-57.47431,-25.33269],[-57.47521,-25.33322],[-57.47595,-25.33326],[-57.47672,-25.33369],[-57.47737,-25.33373],[-57.47752,-25.33425]]]}'),4326))),
('11151014','Villa Bonita','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.59079,-25.3796],[-57.60158,-25.38435],[-57.60642,-25.38263],[-57.60824,-25.37965],[-57.6074,-25.37709],[-57.60597,-25.37536],[-57.60425,-25.37154],[-57.60288,-25.36991],[-57.60233,-25.36874],[-57.60024,-25.36548],[-57.59026,-25.37168],[-57.59079,-25.3796]]]}'),4326))),
('11151013','Picada','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.59079,-25.3796],[-57.59117,-25.38506],[-57.58511,-25.38281],[-57.58502,-25.38218],[-57.58351,-25.386],[-57.59872,-25.39126],[-57.60012,-25.38828],[-57.60163,-25.38433],[-57.60084,-25.38414],[-57.5971,-25.38225],[-57.59079,-25.3796]]]}'),4326))),
('11151012','Remanso','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.58351,-25.386],[-57.58296,-25.38745],[-57.5824,-25.39224],[-57.58183,-25.39401],[-57.5814,-25.39475],[-57.59278,-25.39725],[-57.5941,-25.39825],[-57.59779,-25.40177],[-57.60578,-25.3951],[-57.60374,-25.3933],[-57.60224,-25.3925],[-57.58351,-25.386]]]}'),4326))),
('11151011','Mbokajaty','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.57198,-25.38489],[-57.57235,-25.38707],[-57.57258,-25.3871],[-57.57236,-25.39264],[-57.5814,-25.39475],[-57.58183,-25.39401],[-57.5824,-25.39224],[-57.58296,-25.38745],[-57.58502,-25.38218],[-57.58496,-25.38158],[-57.58372,-25.38113],[-57.58338,-25.38121],[-57.57383,-25.37757],[-57.57349,-25.37265],[-57.56904,-25.37076],[-57.56915,-25.36983],[-57.56905,-25.36982],[-57.56896,-25.37007],[-57.56815,-25.37067],[-57.56822,-25.37233],[-57.56719,-25.37384],[-57.56751,-25.37498],[-57.56721,-25.37583],[-57.56731,-25.37633],[-57.5683,-25.37671],[-57.5685,-25.37748],[-57.56848,-25.37791],[-57.56777,-25.37903],[-57.56789,-25.37919],[-57.56864,-25.37926],[-57.5692,-25.37987],[-57.56916,-25.38111],[-57.5701,-25.38147],[-57.56984,-25.38232],[-57.57049,-25.38239],[-57.57133,-25.38279],[-57.57155,-25.38386],[-57.57207,-25.38423],[-57.57198,-25.38489]]]}'),4326))),
('11151016','San Juan','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.59207,-25.36276],[-57.59416,-25.36493],[-57.59499,-25.36534],[-57.5956,-25.36618],[-57.597,-25.36664],[-57.59683,-25.36725],[-57.59695,-25.3676],[-57.60024,-25.36548],[-57.59577,-25.35787],[-57.59207,-25.36276]]]}'),4326))),
('11151006','8 de Diciembre','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.57919,-25.36504],[-57.58327,-25.36147],[-57.58199,-25.36043],[-57.57893,-25.35921],[-57.57877,-25.35732],[-57.57526,-25.35593],[-57.57442,-25.3576],[-57.57309,-25.3589],[-57.57595,-25.36139],[-57.57821,-25.36549],[-57.57919,-25.36504]]]}'),4326))),
('11151005','Gloria Maria','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.59207,-25.36276],[-57.59117,-25.36168],[-57.58994,-25.36091],[-57.5892,-25.35995],[-57.58699,-25.35807],[-57.57999,-25.36437],[-57.58222,-25.36649],[-57.58191,-25.36675],[-57.58207,-25.36906],[-57.58417,-25.37011],[-57.5842,-25.36935],[-57.58577,-25.36863],[-57.59207,-25.36276]]]}'),4326))),
('11151004','Rosedal','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.59577,-25.35787],[-57.59333,-25.35376],[-57.59093,-25.35505],[-57.59057,-25.35468],[-57.58699,-25.35807],[-57.5892,-25.35995],[-57.58994,-25.36091],[-57.59117,-25.36168],[-57.59207,-25.36276],[-57.59577,-25.35787]]]}'),4326))),
('11151003','Ypati','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.59333,-25.35376],[-57.59066,-25.34911],[-57.58665,-25.35304],[-57.58531,-25.3514],[-57.58211,-25.35322],[-57.57903,-25.35549],[-57.57872,-25.35751],[-57.57887,-25.35911],[-57.58199,-25.36043],[-57.58327,-25.36147],[-57.58829,-25.35698],[-57.58823,-25.35686],[-57.58882,-25.35621],[-57.59057,-25.35468],[-57.59093,-25.35505],[-57.59333,-25.35376]]]}'),4326))),
('11151010','Sol de America','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.59207,-25.36276],[-57.58577,-25.36863],[-57.5842,-25.36935],[-57.58419,-25.37049],[-57.59037,-25.37339],[-57.59026,-25.37168],[-57.59695,-25.3676],[-57.59683,-25.36725],[-57.597,-25.36664],[-57.5956,-25.36618],[-57.59499,-25.36534],[-57.59416,-25.36493],[-57.59207,-25.36276]]]}'),4326))),
('11151009','Centro','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.58417,-25.37011],[-57.58207,-25.36906],[-57.58191,-25.36675],[-57.58222,-25.36649],[-57.57999,-25.36437],[-57.57919,-25.36504],[-57.57821,-25.36549],[-57.57844,-25.36625],[-57.57872,-25.37013],[-57.57651,-25.36914],[-57.57641,-25.36935],[-57.57326,-25.368],[-57.57383,-25.37757],[-57.58338,-25.38121],[-57.58372,-25.38113],[-57.58496,-25.38158],[-57.58511,-25.38281],[-57.59117,-25.38506],[-57.59037,-25.37339],[-57.58419,-25.37049],[-57.58417,-25.37011]]]}'),4326))),
('11151008','San Jose','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.57821,-25.36549],[-57.57595,-25.36139],[-57.57463,-25.36021],[-57.57373,-25.36222],[-57.57395,-25.36247],[-57.57354,-25.36262],[-57.5735,-25.36333],[-57.573,-25.36311],[-57.57326,-25.368],[-57.57641,-25.36935],[-57.57651,-25.36914],[-57.57872,-25.37013],[-57.57844,-25.36625],[-57.57821,-25.36549]]]}'),4326))),
('11151007','Arroyo Seco','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.57463,-25.36021],[-57.57036,-25.35653],[-57.57015,-25.3558],[-57.56674,-25.36098],[-57.56722,-25.36115],[-57.56743,-25.36153],[-57.56735,-25.36271],[-57.56702,-25.36317],[-57.56702,-25.36346],[-57.56766,-25.36379],[-57.56871,-25.36507],[-57.56879,-25.36653],[-57.56899,-25.36695],[-57.56865,-25.36757],[-57.56844,-25.36863],[-57.56859,-25.36942],[-57.56915,-25.36983],[-57.56904,-25.37076],[-57.57349,-25.37265],[-57.57293,-25.36378],[-57.573,-25.36311],[-57.5735,-25.36333],[-57.57354,-25.36262],[-57.57395,-25.36247],[-57.57373,-25.36222],[-57.57463,-25.36021]]]}'),4326))),
('11141052','La Victoria','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51456,-25.39376],[-57.50953,-25.39323],[-57.50629,-25.3925],[-57.50447,-25.39175],[-57.50216,-25.39043],[-57.50031,-25.38891],[-57.49417,-25.39097],[-57.49572,-25.39271],[-57.49587,-25.39311],[-57.4939,-25.39329],[-57.49524,-25.40038],[-57.49835,-25.39993],[-57.49939,-25.4018],[-57.50326,-25.40068],[-57.50382,-25.40176],[-57.50444,-25.40136],[-57.50605,-25.40332],[-57.50734,-25.40311],[-57.51446,-25.39409],[-57.51456,-25.39376]]]}'),4326))),
('11141051','Anahi','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50031,-25.38891],[-57.49853,-25.38731],[-57.49044,-25.38997],[-57.48998,-25.38975],[-57.4894,-25.39037],[-57.48831,-25.38961],[-57.4852,-25.38936],[-57.48539,-25.39064],[-57.48484,-25.39438],[-57.48282,-25.39773],[-57.48237,-25.4017],[-57.48179,-25.40267],[-57.48456,-25.40252],[-57.48459,-25.40193],[-57.49524,-25.40038],[-57.4939,-25.39329],[-57.49587,-25.39311],[-57.49572,-25.39271],[-57.49417,-25.39097],[-57.50031,-25.38891]]]}'),4326))),
('11141050','Reducto','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49853,-25.38731],[-57.49617,-25.38455],[-57.4941,-25.38098],[-57.4931,-25.37869],[-57.49243,-25.37578],[-57.48944,-25.37658],[-57.48932,-25.3763],[-57.48386,-25.37767],[-57.48391,-25.37838],[-57.48339,-25.38153],[-57.48337,-25.38328],[-57.48423,-25.38689],[-57.4852,-25.38936],[-57.48831,-25.38961],[-57.4894,-25.39037],[-57.48998,-25.38975],[-57.49044,-25.38997],[-57.49853,-25.38731]]]}'),4326))),
('11141049','Lerida','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49243,-25.37578],[-57.49189,-25.37243],[-57.49166,-25.36944],[-57.49061,-25.36585],[-57.49027,-25.36289],[-57.48709,-25.36376],[-57.48673,-25.36207],[-57.48499,-25.36209],[-57.48607,-25.35971],[-57.48628,-25.35857],[-57.48414,-25.36181],[-57.48455,-25.36292],[-57.48464,-25.36742],[-57.48413,-25.37045],[-57.48318,-25.37267],[-57.48307,-25.37364],[-57.48386,-25.37767],[-57.48932,-25.3763],[-57.48944,-25.37658],[-57.49243,-25.37578]]]}'),4326))),
('11151002','Tres Bocas','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.58059,-25.35429],[-57.57577,-25.34796],[-57.57297,-25.35023],[-57.57015,-25.3558],[-57.57036,-25.35653],[-57.57309,-25.3589],[-57.57442,-25.3576],[-57.57526,-25.35593],[-57.57877,-25.35732],[-57.57903,-25.35549],[-57.58059,-25.35429]]]}'),4326))),
('11151001','29 de Setiembre','Villa Elisa',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.59066,-25.34911],[-57.58492,-25.33939],[-57.58267,-25.34144],[-57.58041,-25.34458],[-57.57577,-25.34796],[-57.58059,-25.35429],[-57.58531,-25.3514],[-57.58665,-25.35304],[-57.59066,-25.34911]]]}'),4326))),
('11141054','Lote Guasu','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.52814,-25.35415],[-57.52726,-25.35432],[-57.52809,-25.35831],[-57.52711,-25.35849],[-57.52724,-25.35931],[-57.52675,-25.35938],[-57.52765,-25.3629],[-57.52913,-25.37067],[-57.52942,-25.37059],[-57.52966,-25.37146],[-57.53246,-25.37062],[-57.53219,-25.36974],[-57.53636,-25.36857],[-57.53536,-25.36553],[-57.53578,-25.3654],[-57.53487,-25.36235],[-57.5332,-25.36282],[-57.53271,-25.36109],[-57.53245,-25.36117],[-57.53229,-25.36067],[-57.53131,-25.35604],[-57.52852,-25.3559],[-57.52814,-25.35415]]]}'),4326))),
('11141053','Capellania','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53798,-25.33348],[-57.52898,-25.33679],[-57.53037,-25.33874],[-57.53315,-25.34497],[-57.5355,-25.34413],[-57.53858,-25.34778],[-57.54178,-25.34564],[-57.54163,-25.34541],[-57.54315,-25.34459],[-57.54297,-25.34433],[-57.54667,-25.34237],[-57.54011,-25.33241],[-57.53798,-25.33348]]]}'),4326))),
('11141044','Villa Industrial','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51809,-25.37691],[-57.51662,-25.36877],[-57.51213,-25.36942],[-57.51201,-25.36918],[-57.50627,-25.37149],[-57.51016,-25.37476],[-57.51195,-25.37794],[-57.51541,-25.38181],[-57.51971,-25.37971],[-57.51809,-25.37691]]]}'),4326))),
('11141043','Caacupe - Miraflores','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.52283,-25.37094],[-57.52143,-25.36273],[-57.52014,-25.36318],[-57.52005,-25.36258],[-57.51914,-25.36273],[-57.51902,-25.36215],[-57.51927,-25.36211],[-57.51913,-25.36142],[-57.517,-25.36178],[-57.51668,-25.36039],[-57.51599,-25.36055],[-57.5161,-25.36111],[-57.51526,-25.36123],[-57.51741,-25.37299],[-57.52283,-25.37094]]]}'),4326))),
('11141042','Los Nogales','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51561,-25.363],[-57.50549,-25.36605],[-57.50265,-25.36726],[-57.50375,-25.36953],[-57.50627,-25.37149],[-57.51201,-25.36918],[-57.51213,-25.36942],[-57.51662,-25.36877],[-57.51561,-25.363]]]}'),4326))),
('11141041','Tayazuape','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50265,-25.36726],[-57.50114,-25.36322],[-57.50015,-25.36354],[-57.49984,-25.36269],[-57.49061,-25.36585],[-57.49163,-25.36928],[-57.49189,-25.37243],[-57.49273,-25.37715],[-57.50777,-25.37274],[-57.50375,-25.36953],[-57.50265,-25.36726]]]}'),4326))),
('11141048','Rincon','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51971,-25.37971],[-57.51541,-25.38181],[-57.51814,-25.38503],[-57.51487,-25.38664],[-57.51516,-25.38715],[-57.51477,-25.38739],[-57.51051,-25.38933],[-57.51117,-25.39041],[-57.50711,-25.39276],[-57.5105,-25.39337],[-57.51437,-25.39379],[-57.5162,-25.38927],[-57.51733,-25.38959],[-57.51749,-25.3882],[-57.51825,-25.38823],[-57.51828,-25.38851],[-57.51922,-25.38851],[-57.51907,-25.38747],[-57.51974,-25.38717],[-57.51929,-25.38611],[-57.52054,-25.38542],[-57.52129,-25.38673],[-57.52327,-25.38577],[-57.51971,-25.37971]]]}'),4326))),
('11141047','Capilla del Monte','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53192,-25.38204],[-57.52688,-25.37239],[-57.52602,-25.37246],[-57.52547,-25.37016],[-57.52283,-25.37094],[-57.51741,-25.37299],[-57.51809,-25.37691],[-57.51971,-25.37971],[-57.52039,-25.3794],[-57.51831,-25.37648],[-57.5202,-25.37564],[-57.52151,-25.37813],[-57.52422,-25.37693],[-57.52554,-25.37949],[-57.52689,-25.37888],[-57.52916,-25.38321],[-57.53192,-25.38204]]]}'),4326))),
('11141046','Virgen del Rosario','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51814,-25.38503],[-57.51323,-25.37938],[-57.51116,-25.38033],[-57.51153,-25.38103],[-57.50815,-25.38256],[-57.50779,-25.3819],[-57.49769,-25.3863],[-57.49907,-25.38787],[-57.50216,-25.39043],[-57.50447,-25.39175],[-57.50711,-25.39276],[-57.51117,-25.39041],[-57.51051,-25.38933],[-57.51477,-25.38739],[-57.51516,-25.38715],[-57.51487,-25.38664],[-57.51814,-25.38503]]]}'),4326))),
('11141045','Mita''i','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51323,-25.37938],[-57.51174,-25.37763],[-57.51016,-25.37476],[-57.50777,-25.37274],[-57.49273,-25.37715],[-57.49332,-25.37932],[-57.49428,-25.38133],[-57.49617,-25.38455],[-57.49769,-25.3863],[-57.50779,-25.3819],[-57.50815,-25.38256],[-57.51153,-25.38103],[-57.51116,-25.38033],[-57.51323,-25.37938]]]}'),4326))),
('11141036','Espiritu Santo','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.55187,-25.35695],[-57.54996,-25.35699],[-57.54549,-25.35663],[-57.54191,-25.35531],[-57.543,-25.35674],[-57.54288,-25.35931],[-57.54028,-25.36592],[-57.54544,-25.3654],[-57.55006,-25.36571],[-57.55015,-25.36544],[-57.55088,-25.36553],[-57.55097,-25.36388],[-57.55333,-25.3638],[-57.55311,-25.36752],[-57.55639,-25.36784],[-57.55682,-25.36763],[-57.5569,-25.36682],[-57.56518,-25.36319],[-57.56836,-25.35872],[-57.57031,-25.35554],[-57.5626,-25.35682],[-57.5578,-25.35625],[-57.55187,-25.35695]]]}'),4326))),
('11141035','Villa Universitaria','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51559,-25.34012],[-57.51592,-25.34003],[-57.51721,-25.34117],[-57.53468,-25.33472],[-57.53412,-25.33315],[-57.52754,-25.33376],[-57.52716,-25.32507],[-57.52816,-25.32492],[-57.52343,-25.32084],[-57.51724,-25.32939],[-57.5122,-25.33559],[-57.51034,-25.33751],[-57.50983,-25.33832],[-57.51215,-25.33894],[-57.51299,-25.33942],[-57.51431,-25.3395],[-57.51559,-25.34012]]]}'),4326))),
('11141034','Barcequillo','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51721,-25.34117],[-57.51601,-25.34178],[-57.51562,-25.3423],[-57.5208,-25.34323],[-57.52427,-25.34479],[-57.52763,-25.34721],[-57.53089,-25.34997],[-57.53385,-25.35188],[-57.5351,-25.35243],[-57.53689,-25.35279],[-57.5397,-25.3538],[-57.54191,-25.35531],[-57.54494,-25.35651],[-57.54721,-25.35682],[-57.55187,-25.35695],[-57.55103,-25.34991],[-57.54667,-25.34237],[-57.54297,-25.34433],[-57.54315,-25.34459],[-57.54163,-25.34541],[-57.54178,-25.34564],[-57.53858,-25.34778],[-57.5355,-25.34413],[-57.53315,-25.34497],[-57.53037,-25.33874],[-57.52898,-25.33679],[-57.51721,-25.34117]]]}'),4326))),
('11141033','Santa Librada','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49027,-25.36289],[-57.49006,-25.36022],[-57.49078,-25.3588],[-57.49094,-25.35781],[-57.49069,-25.35221],[-57.49169,-25.35113],[-57.49786,-25.3471],[-57.49463,-25.34804],[-57.49094,-25.34861],[-57.48851,-25.34944],[-57.48517,-25.34981],[-57.48595,-25.35132],[-57.4867,-25.35221],[-57.48698,-25.35411],[-57.48725,-25.35509],[-57.48757,-25.35547],[-57.48705,-25.35634],[-57.48756,-25.35691],[-57.48628,-25.35857],[-57.48607,-25.35971],[-57.48499,-25.36209],[-57.48673,-25.36207],[-57.48709,-25.36376],[-57.49027,-25.36289]]]}'),4326))),
('11141040','Santisima Trinidad','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51561,-25.363],[-57.5145,-25.35794],[-57.51277,-25.35864],[-57.49984,-25.36269],[-57.50015,-25.36354],[-57.50114,-25.36322],[-57.50265,-25.36726],[-57.50549,-25.36605],[-57.51561,-25.363]]]}'),4326))),
('11141039','Nuestra Señora de la Asuncion','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.52161,-25.36391],[-57.5225,-25.36376],[-57.52245,-25.36351],[-57.52603,-25.36295],[-57.52397,-25.35319],[-57.52296,-25.35312],[-57.52283,-25.3528],[-57.52043,-25.3533],[-57.52019,-25.35205],[-57.52059,-25.35198],[-57.52048,-25.35151],[-57.5201,-25.35087],[-57.51962,-25.35062],[-57.51938,-25.35122],[-57.5195,-25.35295],[-57.51922,-25.35369],[-57.51777,-25.35483],[-57.51927,-25.36211],[-57.51902,-25.36215],[-57.51914,-25.36273],[-57.52005,-25.36258],[-57.52014,-25.36318],[-57.52143,-25.36273],[-57.52161,-25.36391]]]}'),4326))),
('11141038','Santo Tomas','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.52814,-25.35415],[-57.52748,-25.35111],[-57.52571,-25.35142],[-57.52539,-25.34989],[-57.52357,-25.35034],[-57.52416,-25.35419],[-57.52603,-25.36295],[-57.52245,-25.36351],[-57.5225,-25.36376],[-57.52161,-25.36391],[-57.52283,-25.37094],[-57.52547,-25.37016],[-57.52602,-25.37246],[-57.52789,-25.37218],[-57.52966,-25.37146],[-57.52942,-25.37059],[-57.52913,-25.37067],[-57.52765,-25.3629],[-57.52675,-25.35938],[-57.52724,-25.35931],[-57.52711,-25.35849],[-57.52809,-25.35831],[-57.52726,-25.35432],[-57.52814,-25.35415]]]}'),4326))),
('11141037','Villa del Agronomo','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.53636,-25.36857],[-57.53908,-25.36788],[-57.54064,-25.36717],[-57.54027,-25.3663],[-57.54034,-25.36561],[-57.54288,-25.35931],[-57.54298,-25.35667],[-57.54191,-25.35531],[-57.5397,-25.3538],[-57.53689,-25.35279],[-57.5351,-25.35243],[-57.5331,-25.3515],[-57.52976,-25.34913],[-57.52763,-25.34721],[-57.5265,-25.34651],[-57.52852,-25.3559],[-57.53131,-25.35604],[-57.53229,-25.36067],[-57.53245,-25.36117],[-57.53271,-25.36109],[-57.5332,-25.36282],[-57.53487,-25.36235],[-57.53578,-25.3654],[-57.53536,-25.36553],[-57.53636,-25.36857]]]}'),4326))),
('11141028','Florida','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50734,-25.35673],[-57.50666,-25.35466],[-57.50846,-25.35142],[-57.50287,-25.34883],[-57.50141,-25.35116],[-57.5016,-25.35221],[-57.50086,-25.35232],[-57.50149,-25.35553],[-57.50126,-25.35557],[-57.50139,-25.35628],[-57.50113,-25.35636],[-57.50158,-25.35768],[-57.5023,-25.35749],[-57.50242,-25.35779],[-57.50734,-25.35673]]]}'),4326))),
('11141027','San Luis','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50141,-25.35116],[-57.50298,-25.34863],[-57.50206,-25.34816],[-57.50117,-25.34799],[-57.49928,-25.34709],[-57.49874,-25.34653],[-57.49257,-25.35053],[-57.49124,-25.35151],[-57.49069,-25.35221],[-57.49095,-25.35672],[-57.50136,-25.35491],[-57.50086,-25.35232],[-57.5016,-25.35221],[-57.50141,-25.35116]]]}'),4326))),
('11141026','Virgen de Fatima','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49786,-25.3471],[-57.5005,-25.34541],[-57.50294,-25.34329],[-57.50358,-25.34316],[-57.49995,-25.34147],[-57.49896,-25.34132],[-57.48896,-25.3436],[-57.48369,-25.34459],[-57.48313,-25.34559],[-57.48244,-25.34603],[-57.48144,-25.3462],[-57.48124,-25.34638],[-57.48153,-25.34715],[-57.48212,-25.34762],[-57.48211,-25.34825],[-57.48323,-25.34837],[-57.48517,-25.34981],[-57.48851,-25.34944],[-57.49094,-25.34861],[-57.49463,-25.34804],[-57.49786,-25.3471]]]}'),4326))),
('11141025','Maria Auxiliadora','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50846,-25.35142],[-57.50914,-25.35026],[-57.51063,-25.35097],[-57.51267,-25.34744],[-57.50739,-25.34495],[-57.50604,-25.3473],[-57.501,-25.34501],[-57.49874,-25.34653],[-57.49928,-25.34709],[-57.50117,-25.34799],[-57.50198,-25.34812],[-57.50298,-25.34863],[-57.50287,-25.34883],[-57.50846,-25.35142]]]}'),4326))),
('11141032','Santa Cruz','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.49821,-25.36325],[-57.4972,-25.36091],[-57.49786,-25.36065],[-57.49712,-25.35895],[-57.49542,-25.35948],[-57.49415,-25.35682],[-57.49401,-25.35617],[-57.49095,-25.35672],[-57.49078,-25.3588],[-57.49006,-25.36022],[-57.49061,-25.36585],[-57.49821,-25.36325]]]}'),4326))),
('11141031','Santa Ana','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50307,-25.36157],[-57.50265,-25.36061],[-57.501,-25.36107],[-57.50077,-25.36049],[-57.50099,-25.36044],[-57.50015,-25.35809],[-57.50158,-25.35768],[-57.50113,-25.35636],[-57.50139,-25.35628],[-57.50136,-25.35491],[-57.49401,-25.35617],[-57.49415,-25.35682],[-57.49542,-25.35948],[-57.49712,-25.35895],[-57.49786,-25.36065],[-57.4972,-25.36091],[-57.49821,-25.36325],[-57.50307,-25.36157]]]}'),4326))),
('11141030','Lucerito','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50789,-25.36012],[-57.50771,-25.35904],[-57.50781,-25.35835],[-57.50734,-25.35673],[-57.50242,-25.35779],[-57.5023,-25.35749],[-57.50015,-25.35809],[-57.50099,-25.36044],[-57.50077,-25.36049],[-57.501,-25.36107],[-57.50265,-25.36061],[-57.50307,-25.36157],[-57.50789,-25.36012]]]}'),4326))),
('11141029','La Encarnacion','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51443,-25.35795],[-57.51375,-25.35457],[-57.51059,-25.35582],[-57.50734,-25.35673],[-57.50781,-25.35835],[-57.50771,-25.35904],[-57.50789,-25.36012],[-57.51277,-25.35864],[-57.51443,-25.35795]]]}'),4326))),
('11141020','San Pedro','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50812,-25.33698],[-57.50559,-25.34119],[-57.50868,-25.34265],[-57.50914,-25.3419],[-57.51033,-25.34247],[-57.51232,-25.33901],[-57.50918,-25.33815],[-57.50812,-25.33698]]]}'),4326))),
('11141019','Inmaculada','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51232,-25.33901],[-57.51033,-25.34247],[-57.51533,-25.34485],[-57.51525,-25.3454],[-57.51629,-25.34491],[-57.51787,-25.34265],[-57.51562,-25.3423],[-57.51601,-25.34178],[-57.51721,-25.34117],[-57.51592,-25.34003],[-57.51559,-25.34012],[-57.51408,-25.33945],[-57.51299,-25.33942],[-57.51232,-25.33901]]]}'),4326))),
('11141018','San Roque','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51962,-25.35062],[-57.51979,-25.35016],[-57.5199,-25.34765],[-57.52072,-25.34583],[-57.5208,-25.34323],[-57.51785,-25.34267],[-57.51645,-25.34477],[-57.51529,-25.34548],[-57.51447,-25.34689],[-57.51789,-25.34971],[-57.51846,-25.3504],[-57.51962,-25.35062]]]}'),4326))),
('11141017','San Rafael','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.5208,-25.34323],[-57.52072,-25.34583],[-57.5199,-25.34765],[-57.51979,-25.35016],[-57.51962,-25.35062],[-57.5201,-25.35087],[-57.52048,-25.35151],[-57.52059,-25.35198],[-57.52019,-25.35205],[-57.52043,-25.3533],[-57.52283,-25.3528],[-57.52296,-25.35312],[-57.52397,-25.35319],[-57.52357,-25.35034],[-57.52539,-25.34989],[-57.52571,-25.35142],[-57.52748,-25.35111],[-57.52662,-25.34648],[-57.52427,-25.34479],[-57.5208,-25.34323]]]}'),4326))),
('11141024','San Felipe','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51962,-25.35062],[-57.51846,-25.3504],[-57.51789,-25.34971],[-57.51723,-25.34927],[-57.51726,-25.35381],[-57.51535,-25.35389],[-57.51374,-25.3545],[-57.51526,-25.36123],[-57.5161,-25.36111],[-57.51599,-25.36055],[-57.51668,-25.36039],[-57.517,-25.36178],[-57.51913,-25.36142],[-57.51777,-25.35483],[-57.51922,-25.35369],[-57.5195,-25.35295],[-57.51938,-25.35122],[-57.51962,-25.35062]]]}'),4326))),
('11141023','San Antonio - Ciudad','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51723,-25.34927],[-57.51447,-25.34689],[-57.51382,-25.34802],[-57.51267,-25.34744],[-57.51063,-25.35097],[-57.50914,-25.35026],[-57.50846,-25.35142],[-57.50666,-25.35466],[-57.50734,-25.35673],[-57.51059,-25.35582],[-57.51503,-25.35397],[-57.51726,-25.35381],[-57.51723,-25.34927]]]}'),4326))),
('11141022','Corazon de Jesus','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.51535,-25.34543],[-57.51517,-25.34517],[-57.51533,-25.34485],[-57.50914,-25.3419],[-57.50742,-25.34497],[-57.51382,-25.34802],[-57.51535,-25.34543]]]}'),4326))),
('11141021','San Blas','San Lorenzo',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.50868,-25.34265],[-57.50309,-25.33999],[-57.50175,-25.34232],[-57.50358,-25.34316],[-57.50294,-25.34329],[-57.501,-25.34501],[-57.50604,-25.3473],[-57.50868,-25.34265]]]}'),4326))),
('11091028','Nueva Asuncion','Luque',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.3507,-25.22538],[-57.34978,-25.22666],[-57.34982,-25.22751],[-57.3842,-25.25049],[-57.38444,-25.2503],[-57.38453,-25.2499],[-57.38511,-25.24984],[-57.38559,-25.25018],[-57.3863,-25.25025],[-57.38644,-25.25046],[-57.38664,-25.25032],[-57.38692,-25.25045],[-57.38663,-25.25066],[-57.38679,-25.25096],[-57.38704,-25.251],[-57.38762,-25.25059],[-57.3876,-25.2511],[-57.38662,-25.25147],[-57.38653,-25.25203],[-57.38551,-25.25249],[-57.38721,-25.25228],[-57.38777,-25.25281],[-57.38963,-25.2528],[-57.39004,-25.25346],[-57.38995,-25.25407],[-57.39048,-25.25461],[-57.39119,-25.25494],[-57.39166,-25.25577],[-57.39225,-25.25568],[-57.39234,-25.25638],[-57.39263,-25.25646],[-57.39273,-25.2561],[-57.39362,-25.2562],[-57.39344,-25.25689],[-57.39372,-25.25721],[-57.39496,-25.25698],[-57.39515,-25.2576],[-57.39546,-25.25766],[-57.39561,-25.25694],[-57.3958,-25.25699],[-57.39589,-25.25739],[-57.39621,-25.2575],[-57.39661,-25.25701],[-57.39743,-25.2572],[-57.39745,-25.25666],[-57.39857,-25.25655],[-57.39874,-25.25621],[-57.39853,-25.25578],[-57.3988,-25.25544],[-57.39949,-25.25555],[-57.40006,-25.25532],[-57.39981,-25.25449],[-57.40086,-25.25438],[-57.40131,-25.2545],[-57.40159,-25.25495],[-57.40191,-25.25454],[-57.40173,-25.25412],[-57.40199,-25.25388],[-57.40232,-25.25402],[-57.40254,-25.25478],[-57.40284,-25.255],[-57.40301,-25.25494],[-57.40291,-25.25461],[-57.40337,-25.25466],[-57.40375,-25.25578],[-57.40422,-25.25581],[-57.40452,-25.25696],[-57.40562,-25.25706],[-57.40557,-25.25764],[-57.40604,-25.25765],[-57.4065,-25.25816],[-57.40746,-25.25814],[-57.4074,-25.25843],[-57.40814,-25.25928],[-57.40855,-25.25903],[-57.40911,-25.25912],[-57.40949,-25.25895],[-57.4102,-25.25934],[-57.41034,-25.25922],[-57.41026,-25.25888],[-57.41106,-25.259],[-57.41134,-25.25843],[-57.41208,-25.2588],[-57.41198,-25.25936],[-57.41247,-25.25962],[-57.41272,-25.2602],[-57.41307,-25.25983],[-57.41364,-25.26021],[-57.41426,-25.25972],[-57.4145,-25.26007],[-57.41478,-25.26003],[-57.41487,-25.26031],[-57.41539,-25.26025],[-57.41553,-25.26057],[-57.41579,-25.26064],[-57.4163,-25.26052],[-57.41662,-25.26018],[-57.41689,-25.26043],[-57.4175,-25.26013],[-57.41849,-25.2602],[-57.41866,-25.25984],[-57.41889,-25.26012],[-57.4187,-25.26057],[-57.41932,-25.26079],[-57.41965,-25.26046],[-57.41993,-25.26078],[-57.42036,-25.26035],[-57.42074,-25.26094],[-57.42244,-25.25995],[-57.42221,-25.2597],[-57.4221,-25.25908],[-57.42225,-25.25906],[-57.42244,-25.25947],[-57.42302,-25.25929],[-57.42335,-25.25859],[-57.42372,-25.25828],[-57.42479,-25.24941],[-57.42357,-25.24903],[-57.41936,-25.24867],[-57.41926,-25.24299],[-57.41747,-25.24299],[-57.41618,-25.24265],[-57.41563,-25.24222],[-57.41526,-25.24142],[-57.41477,-25.24103],[-57.41385,-25.24077],[-57.41231,-25.24076],[-57.4112,-25.23973],[-57.40955,-25.23904],[-57.40809,-25.2374],[-57.40757,-25.23639],[-57.40507,-25.23636],[-57.40498,-25.23236],[-57.40745,-25.23221],[-57.4077,-25.23067],[-57.40602,-25.22327],[-57.40539,-25.22235],[-57.40386,-25.2212],[-57.40016,-25.21901],[-57.39659,-25.21636],[-57.3927,-25.21223],[-57.38193,-25.21955],[-57.36338,-25.21624],[-57.36274,-25.21697],[-57.36231,-25.21717],[-57.36153,-25.21709],[-57.36101,-25.21735],[-57.3605,-25.21795],[-57.35984,-25.21807],[-57.35964,-25.21757],[-57.35849,-25.21792],[-57.3581,-25.21833],[-57.35711,-25.2187],[-57.35656,-25.2196],[-57.35601,-25.21956],[-57.35508,-25.21994],[-57.35473,-25.22186],[-57.35422,-25.22224],[-57.35243,-25.22228],[-57.35238,-25.22252],[-57.35122,-25.22355],[-57.35148,-25.22421],[-57.35087,-25.22475],[-57.35109,-25.22511],[-57.3507,-25.22538]]]}'),4326)))
on conflict (id) do update set nombre = excluded.nombre, ciudad = excluded.ciudad, geom = excluded.geom;

-- reportes y puntos de ayuda guardados sin barrio: se ubican en el suyo
update public.reportes r set barrio_id = b.id
  from public.barrios_geo b
  where r.barrio_id is null and ST_Intersects(b.geom, ST_SetSRID(ST_MakePoint(r.lng, r.lat), 4326));
update public.puntos p set barrio_id = b.id
  from public.barrios_geo b
  where p.barrio_id is null and p.lat is not null and ST_Intersects(b.geom, ST_SetSRID(ST_MakePoint(p.lng, p.lat), 4326));

-- de ahora en más: si un reporte llega sin barrio (por ejemplo, desde una versión vieja del mapa), se le asigna
create or replace function public.asignar_barrio() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
begin
  if new.barrio_id is null and new.lat is not null then
    select id into new.barrio_id from public.barrios_geo
      where ST_Intersects(geom, ST_SetSRID(ST_MakePoint(new.lng, new.lat), 4326)) limit 1;
  end if;
  return new;
end $$;
drop trigger if exists reportes_asignar_barrio on public.reportes;
create trigger reportes_asignar_barrio before insert on public.reportes
  for each row execute function public.asignar_barrio();

-- informe en vivo: suma "Por ciudad"
create or replace function public.informe_calcular() returns jsonb
language sql stable security definer set search_path = public as $$
with t as (
  select device_id, created_at, luz, arbol,
         lag(luz)   over w as luz_ant,
         lag(arbol) over w as arbol_ant
  from public.reportes
  window w as (partition by device_id order by created_at)
),
u as (select distinct on (device_id) * from public.reportes order by device_id, created_at desc),
ua as (select * from u where created_at > now() - interval '24 hours'),
serie as (
  select date_trunc('hour', created_at at time zone 'America/Asuncion') as h,
         count(*) as n,
         round(100.0 * avg(luz::int), 1) as luz_pct,
         count(*) filter (where arbol > 0 and coalesce(arbol_ant, 0) = 0) as arb_n,
         count(*) filter (where arbol_ant > 0 and arbol = 0) as arb_l
  from t where created_at > now() - interval '14 days'
  group by 1
),
v as (select * from public.visitas),
vd as (select device_id, count(distinct sesion) as s,
              count(distinct (created_at at time zone 'America/Asuncion')::date) as d
       from v group by 1),
tramos as (
  select to_timestamp(floor(extract(epoch from created_at) / 300) * 300) as tramo,
         count(distinct sesion) as p
  from v where created_at > now() - interval '14 days'
  group by 1
),
uso_h as (
  select date_trunc('hour', tramo at time zone 'America/Asuncion') as h, max(p) as pico
  from tramos group by 1
)
select jsonb_build_object(
  'stats', jsonb_build_object(
     'reportes',    (select count(*) from public.reportes),
     'vecinos',     (select count(distinct device_id) from public.reportes),
     'ultima_hora', (select count(*) from public.reportes where created_at > now() - interval '1 hour'),
     'barrios',     (select count(distinct barrio_id) from public.reportes where barrio_id is not null),
     'puntos',      (select count(*) from public.puntos),
     -- total de la ciudad, igual que el informe en vivo
     'arb_conf',    (select count(*) from (select 1 from u where arbol > 0
                      group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                      having count(*) >= 2) z)),
  'desde',        (select min(created_at) from public.reportes),
  'vecinos',      (select count(distinct device_id) from public.reportes),
  'reportes',     (select count(*) from public.reportes),
  'actualizaron', (select count(*) from (select 1 from public.reportes group by device_id having count(*) > 1) x),
  'pico_hora',    (select jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n) from serie order by n desc limit 1),
  'activos24',    (select count(*) from ua),
  'luz',          (select round(100.0 * avg(luz::int), 1) from ua),
  'agua',         (select round(100.0 * avg(agua::int), 1) from ua),
  'senal',        (select round(100.0 * avg(senal::int), 1) from ua),
  -- señal por operadora (último reporte de cada vecino en 24 h)
  'operadoras', (select coalesce(jsonb_agg(jsonb_build_object('op', operadora, 'n', n, 'sin', s0, 'va', s1, 'buena', s2) order by n desc), '[]'::jsonb) from (
     select operadora, count(*) as n, count(*) filter (where senal_nivel = 0) as s0,
            count(*) filter (where senal_nivel = 1) as s1, count(*) filter (where senal_nivel = 2) as s2
     from ua where operadora is not null and operadora <> '' group by 1) z),
  -- por ciudad (Asunción + Gran Asunción), último reporte de cada vecino en 24 h
  'ciudades', (select coalesce(jsonb_agg(jsonb_build_object('c', ciudad, 'n', n, 'luz0', l0, 'agua0', a0, 'sen0', s0) order by n desc), '[]'::jsonb) from (
     select case when ua.barrio_id like '00%' then 'Asunción' else bg.ciudad end as ciudad,
            count(*) as n, count(*) filter (where not ua.luz) as l0, count(*) filter (where not ua.agua) as a0,
            count(*) filter (where ua.senal_nivel = 0) as s0
     from ua left join public.barrios_geo bg on bg.id = ua.barrio_id
     where ua.barrio_id is not null group by 1) z where ciudad is not null),
  'luz_volvio',   (select count(*) from t where luz_ant = false and luz = true),
  'recortes',     (select count(*) from t where luz_ant = true and luz = false),
  'arboles', jsonb_build_object(
     'reportados', (select count(*) from t where arbol > 0 and coalesce(arbol_ant, 0) = 0),
     'levantados', (select count(*) from t where arbol_ant > 0 and arbol = 0),
     'vigentes',   (select count(*) from u where arbol > 0),
     'cuadras',    (select count(distinct round(coalesce(arbol_lat, lat)::numeric, 3)::text || ',' || round(coalesce(arbol_lng, lng)::numeric, 3)::text) from u where arbol > 0),
     -- zonas de ~100 m con árbol reportado por 2 o más vecinos distintos (cifra conservadora)
     'confirmados', (select count(*) from (select 1 from u where arbol > 0
                      group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                      having count(*) >= 2) z),
     'conf_urg',    (select count(*) from (select 1 from u where arbol > 0
                      group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                      having count(*) >= 2 and max(arbol) >= 3) z),
     -- puntos confirmados por su nivel más urgente (suman 'confirmados')
     'conf_niv',    (select jsonb_build_object('n1', count(*) filter (where peor = 1), 'n2', count(*) filter (where peor = 2),
                                               'n3', count(*) filter (where peor = 3), 'n4', count(*) filter (where peor = 4))
                     from (select max(arbol) as peor from u where arbol > 0
                           group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
                           having count(*) >= 2) z),
     'n1', (select count(*) from u where arbol = 1),
     'n2', (select count(*) from u where arbol = 2),
     'n3', (select count(*) from u where arbol = 3),
     'n4', (select count(*) from u where arbol = 4),
     'fotos', (select count(*) from public.reportes where foto is not null)),
  'barrios', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'n', n, 'l', l, 'a', a, 's', s)), '[]'::jsonb) from (
     select barrio_id, count(*) as n, round(100.0 * avg((not luz)::int)) as l, round(100.0 * avg((not agua)::int)) as a, round(100.0 * avg((not senal)::int)) as s
     from ua where barrio_id is not null group by 1 having count(*) >= 3) z),
  -- ranking de barrios: puntos confirmados (2 o más vecinos) y cuántos son urgentes
  'barrios_arb', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'v', v, 'u', uu)), '[]'::jsonb) from (
     select barrio_id, count(*) as v, count(*) filter (where peor >= 3) as uu
     from (select min(barrio_id) as barrio_id, max(arbol) as peor from u where arbol > 0
           group by round(coalesce(arbol_lat, lat)::numeric, 3), round(coalesce(arbol_lng, lng)::numeric, 3)
           having count(*) >= 2) zc
     where barrio_id is not null group by 1) z),
  'serie', (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n, 'luz', luz_pct, 'an', arb_n, 'al', arb_l) order by h), '[]'::jsonb) from serie),
  'uso', jsonb_build_object(
     'desde',      (select min(created_at) from v),
     'personas',   (select count(*) from vd),
     'nuevas',     (select count(distinct device_id) from v where nuevo),
     'volvieron',  (select count(*) from vd where s >= 2),
     'otro_dia',   (select count(*) from vd where d >= 2),
     'visitas',    (select coalesce(sum(s), 0) from vd),
     'reportaron', (select count(*) from vd where device_id in (select device_id from public.reportes)),
     'ahora',      (select count(distinct sesion) from v where created_at > now() - interval '5 minutes'),
     'p24',        (select count(distinct device_id) from v where created_at > now() - interval '24 hours'),
     'pico',       (select jsonb_build_object('n', p, 't', to_char(tramo at time zone 'America/Asuncion', 'YYYY-MM-DD"T"HH24:MI')) from tramos order by p desc limit 1),
     'serie',      (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'p', pico) order by h), '[]'::jsonb) from uso_h))
);
$$;
revoke all on function public.informe_calcular() from public, anon, authenticated;

commit;

select public.cambios_refrescar();
select public.informe_refrescar();


-- ================= Actualización 15 · Árboles: confirmaciones "sigue ahí" / "ya lo levantaron" =================
-- PARCHE 15 · Árboles: los vecinos confirman "sigue ahí" o "ya lo levantaron" (idea de @oscarnortiz, PR #6)
-- Supabase → SQL Editor → pegar todo → Run. Se puede correr más de una vez. Requiere el parche 14.
-- Reglas (iguales en el mapa, el informe y los contadores):
--   · levantado: 2 vecinos distintos dicen que ya no está (y son más que los que dicen que sigue)
--   · confirmado: 2 reportes en la zona, o 1 reporte + 1 "sigue ahí" de otro vecino
--   · solo cuentan las confirmaciones posteriores al último reporte de esa zona
-- Antiabuso: un celular puede marcar cada árbol una vez cada 6 h, y como mucho 10 veces por minuto.

begin;

create table if not exists public.arboles_votos (
  id         bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  device_id  text not null check (char_length(device_id) between 8 and 64),
  zona       text not null check (zona ~ '^-?[0-9]{1,3}[.][0-9]{3},-?[0-9]{1,3}[.][0-9]{3}$'),
  sigue      boolean not null
);
create index if not exists arboles_votos_zona_idx on public.arboles_votos (zona, created_at);
create index if not exists arboles_votos_created_idx on public.arboles_votos (created_at);

alter table public.arboles_votos enable row level security;
drop policy if exists "arboles_votos: leer" on public.arboles_votos;
drop policy if exists "arboles_votos: insertar" on public.arboles_votos;
create policy "arboles_votos: leer" on public.arboles_votos for select to anon, authenticated using (true);
create policy "arboles_votos: insertar" on public.arboles_votos for insert to anon, authenticated with check (true);
revoke all on public.arboles_votos from anon, authenticated;
grant select (zona, sigue, device_id, created_at) on public.arboles_votos to anon, authenticated;
grant insert (device_id, zona, sigue) on public.arboles_votos to anon, authenticated;

create or replace function public.arboles_votos_antes_de_insertar() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.created_at := now();
  if exists (select 1 from public.arboles_votos
             where device_id = new.device_id and zona = new.zona and created_at > now() - interval '6 hours') then
    raise exception 'Ya marcaste este árbol hace poco' using errcode = 'P0001';
  end if;
  if (select count(*) from public.arboles_votos
      where device_id = new.device_id and created_at > now() - interval '1 minute') >= 10 then
    raise exception 'Esperá un minuto antes de seguir marcando' using errcode = 'P0001';
  end if;
  return new;
end $$;
drop trigger if exists arboles_votos_antes_de_insertar on public.arboles_votos;
create trigger arboles_votos_antes_de_insertar before insert on public.arboles_votos
  for each row execute function public.arboles_votos_antes_de_insertar();

-- informe en vivo y contadores con las mismas reglas
create or replace function public.informe_calcular() returns jsonb
language sql stable security definer set search_path = public as $$
with t as (
  select device_id, created_at, luz, arbol,
         lag(luz)   over w as luz_ant,
         lag(arbol) over w as arbol_ant
  from public.reportes
  window w as (partition by device_id order by created_at)
),
u as (select distinct on (device_id) * from public.reportes order by device_id, created_at desc),
ua as (select * from u where created_at > now() - interval '24 hours'),
-- árboles por zona de ~100 m, con las confirmaciones de otros vecinos posteriores al último reporte
zonas as (
  select round(coalesce(arbol_lat, lat)::numeric, 3)::text || ',' || round(coalesce(arbol_lng, lng)::numeric, 3)::text as zona,
         count(*) as n, max(arbol) as peor, max(created_at) as ult, min(barrio_id) as barrio_id
  from u where arbol > 0 group by 1
),
zv as (
  select z.*,
    (select count(distinct v.device_id) from public.arboles_votos v where v.zona = z.zona and v.sigue and v.created_at > z.ult) as si,
    (select count(distinct v.device_id) from public.arboles_votos v where v.zona = z.zona and not v.sigue and v.created_at > z.ult) as le
  from zonas z
),
zc as (  -- levantado: 2 vecinos lo dan por levantado · confirmado: 2 reportes, o reporte + "sigue ahí"
  select *, (le >= 2 and le > si) as lev, (not (le >= 2 and le > si) and (n >= 2 or si >= 1)) as conf from zv
),
serie as (
  select date_trunc('hour', created_at at time zone 'America/Asuncion') as h,
         count(*) as n,
         round(100.0 * avg(luz::int), 1) as luz_pct,
         count(*) filter (where arbol > 0 and coalesce(arbol_ant, 0) = 0) as arb_n,
         count(*) filter (where arbol_ant > 0 and arbol = 0) as arb_l
  from t where created_at > now() - interval '14 days'
  group by 1
),
v as (select * from public.visitas),
vd as (select device_id, count(distinct sesion) as s,
              count(distinct (created_at at time zone 'America/Asuncion')::date) as d
       from v group by 1),
tramos as (
  select to_timestamp(floor(extract(epoch from created_at) / 300) * 300) as tramo,
         count(distinct sesion) as p
  from v where created_at > now() - interval '14 days'
  group by 1
),
uso_h as (
  select date_trunc('hour', tramo at time zone 'America/Asuncion') as h, max(p) as pico
  from tramos group by 1
)
select jsonb_build_object(
  'stats', jsonb_build_object(
     'reportes',    (select count(*) from public.reportes),
     'vecinos',     (select count(distinct device_id) from public.reportes),
     'ultima_hora', (select count(*) from public.reportes where created_at > now() - interval '1 hour'),
     'barrios',     (select count(distinct barrio_id) from public.reportes where barrio_id is not null),
     'puntos',      (select count(*) from public.puntos),
     -- total de la ciudad, igual que el informe en vivo
     'arb_conf',    (select count(*) from zc where conf)),
  'desde',        (select min(created_at) from public.reportes),
  'vecinos',      (select count(distinct device_id) from public.reportes),
  'reportes',     (select count(*) from public.reportes),
  'actualizaron', (select count(*) from (select 1 from public.reportes group by device_id having count(*) > 1) x),
  'pico_hora',    (select jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n) from serie order by n desc limit 1),
  'activos24',    (select count(*) from ua),
  'luz',          (select round(100.0 * avg(luz::int), 1) from ua),
  'agua',         (select round(100.0 * avg(agua::int), 1) from ua),
  'senal',        (select round(100.0 * avg(senal::int), 1) from ua),
  -- señal por operadora (último reporte de cada vecino en 24 h)
  'operadoras', (select coalesce(jsonb_agg(jsonb_build_object('op', operadora, 'n', n, 'sin', s0, 'va', s1, 'buena', s2) order by n desc), '[]'::jsonb) from (
     select operadora, count(*) as n, count(*) filter (where senal_nivel = 0) as s0,
            count(*) filter (where senal_nivel = 1) as s1, count(*) filter (where senal_nivel = 2) as s2
     from ua where operadora is not null and operadora <> '' group by 1) z),
  -- por ciudad (Asunción + Gran Asunción), último reporte de cada vecino en 24 h
  'ciudades', (select coalesce(jsonb_agg(jsonb_build_object('c', ciudad, 'n', n, 'luz0', l0, 'agua0', a0, 'sen0', s0) order by n desc), '[]'::jsonb) from (
     select case when ua.barrio_id like '00%' then 'Asunción' else bg.ciudad end as ciudad,
            count(*) as n, count(*) filter (where not ua.luz) as l0, count(*) filter (where not ua.agua) as a0,
            count(*) filter (where ua.senal_nivel = 0) as s0
     from ua left join public.barrios_geo bg on bg.id = ua.barrio_id
     where ua.barrio_id is not null group by 1) z where ciudad is not null),
  'luz_volvio',   (select count(*) from t where luz_ant = false and luz = true),
  'recortes',     (select count(*) from t where luz_ant = true and luz = false),
  'arboles', jsonb_build_object(
     'reportados', (select count(*) from t where arbol > 0 and coalesce(arbol_ant, 0) = 0),
     'levantados', (select count(*) from t where arbol_ant > 0 and arbol = 0),
     'vigentes',   (select count(*) from u where arbol > 0),
     'cuadras',    (select count(distinct round(coalesce(arbol_lat, lat)::numeric, 3)::text || ',' || round(coalesce(arbol_lng, lng)::numeric, 3)::text) from u where arbol > 0),
     -- confirmados, urgentes, por nivel y levantados: mismas reglas que el mapa
     'confirmados', (select count(*) from zc where conf),
     'conf_urg',    (select count(*) from zc where conf and peor >= 3),
     'conf_niv',    (select jsonb_build_object('n1', count(*) filter (where peor = 1), 'n2', count(*) filter (where peor = 2),
                                               'n3', count(*) filter (where peor = 3), 'n4', count(*) filter (where peor = 4)) from zc where conf),
     'lev_votos',   (select count(*) from zc where lev),
     'n1', (select count(*) from u where arbol = 1),
     'n2', (select count(*) from u where arbol = 2),
     'n3', (select count(*) from u where arbol = 3),
     'n4', (select count(*) from u where arbol = 4),
     'fotos', (select count(*) from public.reportes where foto is not null)),
  'barrios', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'n', n, 'l', l, 'a', a, 's', s)), '[]'::jsonb) from (
     select barrio_id, count(*) as n, round(100.0 * avg((not luz)::int)) as l, round(100.0 * avg((not agua)::int)) as a, round(100.0 * avg((not senal)::int)) as s
     from ua where barrio_id is not null group by 1 having count(*) >= 3) z),
  -- ranking de barrios: puntos confirmados y cuántos son urgentes
  'barrios_arb', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'v', v, 'u', uu)), '[]'::jsonb) from (
     select barrio_id, count(*) as v, count(*) filter (where peor >= 3) as uu
     from zc where conf and barrio_id is not null group by 1) z),
  'serie', (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n, 'luz', luz_pct, 'an', arb_n, 'al', arb_l) order by h), '[]'::jsonb) from serie),
  'uso', jsonb_build_object(
     'desde',      (select min(created_at) from v),
     'personas',   (select count(*) from vd),
     'nuevas',     (select count(distinct device_id) from v where nuevo),
     'volvieron',  (select count(*) from vd where s >= 2),
     'otro_dia',   (select count(*) from vd where d >= 2),
     'visitas',    (select coalesce(sum(s), 0) from vd),
     'reportaron', (select count(*) from vd where device_id in (select device_id from public.reportes)),
     'ahora',      (select count(distinct sesion) from v where created_at > now() - interval '5 minutes'),
     'p24',        (select count(distinct device_id) from v where created_at > now() - interval '24 hours'),
     'pico',       (select jsonb_build_object('n', p, 't', to_char(tramo at time zone 'America/Asuncion', 'YYYY-MM-DD"T"HH24:MI')) from tramos order by p desc limit 1),
     'serie',      (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'p', pico) order by h), '[]'::jsonb) from uso_h))
);
$$;
revoke all on function public.informe_calcular() from public, anon, authenticated;

commit;

select public.informe_refrescar();


-- ================= Actualización 16 · Foco en la recuperación =================
-- PARCHE 16 · Foco en la recuperación
-- Supabase → SQL Editor → pegar todo → Run. Se puede correr más de una vez. Requiere el parche 15.
--   · Nueva cifra: de los vecinos que reportaron sin luz y después actualizaron su reporte, cuántos ya la recuperaron.
--     Se calcula con toda la historia, cada 5 minutos, junto con el informe (no suma consultas de los visitantes).
--   · "Servicios ahora" del informe (luz, agua, señal, ciudades, operadoras, barrios): último reporte de cada vecino en 12 h (antes 24 h).

begin;

create or replace function public.informe_calcular() returns jsonb
language sql stable security definer set search_path = public as $$
with t as (
  select device_id, created_at, luz, arbol,
         lag(luz)   over w as luz_ant,
         lag(arbol) over w as arbol_ant
  from public.reportes
  window w as (partition by device_id order by created_at)
),
u as (select distinct on (device_id) * from public.reportes order by device_id, created_at desc),
ua as (select * from u where created_at > now() - interval '12 hours'),
-- recuperación: vecinos que alguna vez reportaron sin luz y su último reporte dice que volvió
rc as (select device_id, min(created_at) filter (where not luz) as primer_corte from public.reportes group by 1),
rcu as (select u.luz, u.created_at > rc.primer_corte as actualizo from rc join u using (device_id) where rc.primer_corte is not null),
-- árboles por zona de ~100 m, con las confirmaciones de otros vecinos posteriores al último reporte
zonas as (
  select round(coalesce(arbol_lat, lat)::numeric, 3)::text || ',' || round(coalesce(arbol_lng, lng)::numeric, 3)::text as zona,
         count(*) as n, max(arbol) as peor, max(created_at) as ult, min(barrio_id) as barrio_id
  from u where arbol > 0 group by 1
),
zv as (
  select z.*,
    (select count(distinct v.device_id) from public.arboles_votos v where v.zona = z.zona and v.sigue and v.created_at > z.ult) as si,
    (select count(distinct v.device_id) from public.arboles_votos v where v.zona = z.zona and not v.sigue and v.created_at > z.ult) as le
  from zonas z
),
zc as (  -- levantado: 2 vecinos lo dan por levantado · confirmado: 2 reportes, o reporte + "sigue ahí"
  select *, (le >= 2 and le > si) as lev, (not (le >= 2 and le > si) and (n >= 2 or si >= 1)) as conf from zv
),
serie as (
  select date_trunc('hour', created_at at time zone 'America/Asuncion') as h,
         count(*) as n,
         round(100.0 * avg(luz::int), 1) as luz_pct,
         count(*) filter (where arbol > 0 and coalesce(arbol_ant, 0) = 0) as arb_n,
         count(*) filter (where arbol_ant > 0 and arbol = 0) as arb_l
  from t where created_at > now() - interval '14 days'
  group by 1
),
v as (select * from public.visitas),
vd as (select device_id, count(distinct sesion) as s,
              count(distinct (created_at at time zone 'America/Asuncion')::date) as d
       from v group by 1),
tramos as (
  select to_timestamp(floor(extract(epoch from created_at) / 300) * 300) as tramo,
         count(distinct sesion) as p
  from v where created_at > now() - interval '14 days'
  group by 1
),
uso_h as (
  select date_trunc('hour', tramo at time zone 'America/Asuncion') as h, max(p) as pico
  from tramos group by 1
)
select jsonb_build_object(
  'stats', jsonb_build_object(
     'reportes',    (select count(*) from public.reportes),
     'vecinos',     (select count(distinct device_id) from public.reportes),
     'ultima_hora', (select count(*) from public.reportes where created_at > now() - interval '1 hour'),
     'barrios',     (select count(distinct barrio_id) from public.reportes where barrio_id is not null),
     'puntos',      (select count(*) from public.puntos),
     -- total de la ciudad, igual que el informe en vivo
     'arb_conf',    (select count(*) from zc where conf),
     'recup',       (select jsonb_build_object('perdieron', count(*), 'actualizaron', count(*) filter (where actualizo), 'recuperaron', count(*) filter (where luz)) from rcu)),
  'ventana_h',    12,
  'desde',        (select min(created_at) from public.reportes),
  'vecinos',      (select count(distinct device_id) from public.reportes),
  'reportes',     (select count(*) from public.reportes),
  'actualizaron', (select count(*) from (select 1 from public.reportes group by device_id having count(*) > 1) x),
  'pico_hora',    (select jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n) from serie order by n desc limit 1),
  'activos24',    (select count(*) from ua),
  'luz',          (select round(100.0 * avg(luz::int), 1) from ua),
  'agua',         (select round(100.0 * avg(agua::int), 1) from ua),
  'senal',        (select round(100.0 * avg(senal::int), 1) from ua),
  -- señal por operadora (último reporte de cada vecino en 24 h)
  'operadoras', (select coalesce(jsonb_agg(jsonb_build_object('op', operadora, 'n', n, 'sin', s0, 'va', s1, 'buena', s2) order by n desc), '[]'::jsonb) from (
     select operadora, count(*) as n, count(*) filter (where senal_nivel = 0) as s0,
            count(*) filter (where senal_nivel = 1) as s1, count(*) filter (where senal_nivel = 2) as s2
     from ua where operadora is not null and operadora <> '' group by 1) z),
  -- por ciudad (Asunción + Gran Asunción), último reporte de cada vecino en 24 h
  'ciudades', (select coalesce(jsonb_agg(jsonb_build_object('c', ciudad, 'n', n, 'luz0', l0, 'agua0', a0, 'sen0', s0) order by n desc), '[]'::jsonb) from (
     select case when ua.barrio_id like '00%' then 'Asunción' else bg.ciudad end as ciudad,
            count(*) as n, count(*) filter (where not ua.luz) as l0, count(*) filter (where not ua.agua) as a0,
            count(*) filter (where ua.senal_nivel = 0) as s0
     from ua left join public.barrios_geo bg on bg.id = ua.barrio_id
     where ua.barrio_id is not null group by 1) z where ciudad is not null),
  'luz_volvio',   (select count(*) from t where luz_ant = false and luz = true),
  'recortes',     (select count(*) from t where luz_ant = true and luz = false),
  'arboles', jsonb_build_object(
     'reportados', (select count(*) from t where arbol > 0 and coalesce(arbol_ant, 0) = 0),
     'levantados', (select count(*) from t where arbol_ant > 0 and arbol = 0),
     'vigentes',   (select count(*) from u where arbol > 0),
     'cuadras',    (select count(distinct round(coalesce(arbol_lat, lat)::numeric, 3)::text || ',' || round(coalesce(arbol_lng, lng)::numeric, 3)::text) from u where arbol > 0),
     -- confirmados, urgentes, por nivel y levantados: mismas reglas que el mapa
     'confirmados', (select count(*) from zc where conf),
     'conf_urg',    (select count(*) from zc where conf and peor >= 3),
     'conf_niv',    (select jsonb_build_object('n1', count(*) filter (where peor = 1), 'n2', count(*) filter (where peor = 2),
                                               'n3', count(*) filter (where peor = 3), 'n4', count(*) filter (where peor = 4)) from zc where conf),
     'lev_votos',   (select count(*) from zc where lev),
     'n1', (select count(*) from u where arbol = 1),
     'n2', (select count(*) from u where arbol = 2),
     'n3', (select count(*) from u where arbol = 3),
     'n4', (select count(*) from u where arbol = 4),
     'fotos', (select count(*) from public.reportes where foto is not null)),
  'barrios', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'n', n, 'l', l, 'a', a, 's', s)), '[]'::jsonb) from (
     select barrio_id, count(*) as n, round(100.0 * avg((not luz)::int)) as l, round(100.0 * avg((not agua)::int)) as a, round(100.0 * avg((not senal)::int)) as s
     from ua where barrio_id is not null group by 1 having count(*) >= 3) z),
  -- ranking de barrios: puntos confirmados y cuántos son urgentes
  'barrios_arb', (select coalesce(jsonb_agg(jsonb_build_object('id', barrio_id, 'v', v, 'u', uu)), '[]'::jsonb) from (
     select barrio_id, count(*) as v, count(*) filter (where peor >= 3) as uu
     from zc where conf and barrio_id is not null group by 1) z),
  'serie', (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'n', n, 'luz', luz_pct, 'an', arb_n, 'al', arb_l) order by h), '[]'::jsonb) from serie),
  'uso', jsonb_build_object(
     'desde',      (select min(created_at) from v),
     'personas',   (select count(*) from vd),
     'nuevas',     (select count(distinct device_id) from v where nuevo),
     'volvieron',  (select count(*) from vd where s >= 2),
     'otro_dia',   (select count(*) from vd where d >= 2),
     'visitas',    (select coalesce(sum(s), 0) from vd),
     'reportaron', (select count(*) from vd where device_id in (select device_id from public.reportes)),
     'ahora',      (select count(distinct sesion) from v where created_at > now() - interval '5 minutes'),
     'p24',        (select count(distinct device_id) from v where created_at > now() - interval '24 hours'),
     'pico',       (select jsonb_build_object('n', p, 't', to_char(tramo at time zone 'America/Asuncion', 'YYYY-MM-DD"T"HH24:MI')) from tramos order by p desc limit 1),
     'serie',      (select coalesce(jsonb_agg(jsonb_build_object('h', to_char(h, 'YYYY-MM-DD"T"HH24:00'), 'p', pico) order by h), '[]'::jsonb) from uso_h))
);
$$;
revoke all on function public.informe_calcular() from public, anon, authenticated;

commit;

select public.informe_refrescar();
