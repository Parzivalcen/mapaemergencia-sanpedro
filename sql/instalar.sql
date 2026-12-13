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

-- El vecino que pidió ayuda puede marcarla como resuelta desde la app.
-- Solo cambia el estado, y solo si el pedido es de ese mismo dispositivo:
-- la web no puede editar ni borrar nada más.
create or replace function public.asistencia_resuelta(p_id bigint, p_device text)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.asistencias
     set estado = 'atendido'
   where id = p_id and device_id = p_device and estado = 'pendiente';
end $$;
grant execute on function public.asistencia_resuelta(bigint, text) to anon, authenticated;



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

-- Barrios y localidades de San Pedro de Ycuamandyyú (INE, Censo 2022) más la zona
-- local "Exterior". Se usan para asignar barrio a los reportes que llegan sin él y
-- para agrupar por ciudad en el informe en vivo.
insert into public.barrios_geo (id, nombre, ciudad, geom) values
('02011010','Exterior','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"Polygon","coordinates":[[[-57.110495,-24.098721],[-57.10998,-24.097774],[-57.10878,-24.094066],[-57.106979,-24.090674],[-57.105692,-24.088781],[-57.104577,-24.084758],[-57.103376,-24.081761],[-57.100546,-24.076554],[-57.099517,-24.07545],[-57.096258,-24.073557],[-57.094628,-24.072373],[-57.09257,-24.071269],[-57.090254,-24.07048],[-57.088196,-24.068982],[-57.086823,-24.06835],[-57.082964,-24.067719],[-57.077303,-24.067562],[-57.073873,-24.067562],[-57.071385,-24.068114],[-57.069413,-24.069534],[-57.06804,-24.070796],[-57.065725,-24.074267],[-57.064867,-24.075056],[-57.062294,-24.076397],[-57.058778,-24.079394],[-57.05629,-24.083259],[-57.056205,-24.084206],[-57.055347,-24.086967],[-57.054661,-24.086809],[-57.110495,-24.098721]]]}'),4326))),
('02011008','Fátima','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"MultiPolygon","coordinates":[[[[-57.08629,-24.08712],[-57.08479,-24.08849],[-57.08282,-24.09026],[-57.082,-24.091],[-57.08103,-24.09184],[-57.0802,-24.09256],[-57.07987,-24.09287],[-57.07968,-24.09303],[-57.07911,-24.09354],[-57.07905,-24.0936],[-57.07903,-24.09362],[-57.07902,-24.09363],[-57.07901,-24.09363],[-57.079,-24.09364],[-57.07899,-24.09365],[-57.07893,-24.09371],[-57.07882,-24.09381],[-57.07872,-24.0939],[-57.07858,-24.09402],[-57.07848,-24.09411],[-57.07845,-24.09414],[-57.0784,-24.09418],[-57.07838,-24.0942],[-57.07836,-24.09421],[-57.07835,-24.09422],[-57.07834,-24.09423],[-57.07816,-24.09439],[-57.078,-24.09453],[-57.07795,-24.09458],[-57.07783,-24.09468],[-57.07781,-24.0947],[-57.0778,-24.09471],[-57.07779,-24.09472],[-57.07778,-24.09473],[-57.07776,-24.09474],[-57.07775,-24.09475],[-57.07774,-24.09476],[-57.07769,-24.09481],[-57.07689,-24.09551],[-57.07701,-24.09563],[-57.07735,-24.09595],[-57.07748,-24.09608],[-57.07772,-24.0963],[-57.07777,-24.09635],[-57.07778,-24.09636],[-57.07783,-24.0964],[-57.07791,-24.09648],[-57.07805,-24.09661],[-57.07876,-24.09727],[-57.07877,-24.09728],[-57.07885,-24.09734],[-57.07897,-24.09745],[-57.07907,-24.09754],[-57.0791,-24.09756],[-57.07943,-24.09784],[-57.07977,-24.09812],[-57.07997,-24.09833],[-57.08011,-24.09847],[-57.08047,-24.09877],[-57.08101,-24.09934],[-57.08128,-24.09913],[-57.08182,-24.09876],[-57.08212,-24.09855],[-57.08286,-24.09804],[-57.08287,-24.09805],[-57.083,-24.09818],[-57.08344,-24.09866],[-57.08389,-24.09914],[-57.08401,-24.09928],[-57.08457,-24.09991],[-57.08491,-24.09958],[-57.08335,-24.09785],[-57.08525,-24.09641],[-57.08422,-24.09522],[-57.08767,-24.09369],[-57.08759,-24.09342],[-57.08748,-24.09333],[-57.08711,-24.09264],[-57.08661,-24.0917],[-57.08637,-24.09124],[-57.08624,-24.09104],[-57.08615,-24.09097],[-57.08579,-24.09064],[-57.08763,-24.08898],[-57.08629,-24.08712]]]]}'),4326))),
('02011003','Inmaculada','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"MultiPolygon","coordinates":[[[[-57.07331,-24.09454],[-57.07315,-24.09438],[-57.07274,-24.09399],[-57.07221,-24.09348],[-57.07165,-24.09307],[-57.07089,-24.09248],[-57.07065,-24.09272],[-57.0701,-24.0923],[-57.06984,-24.09209],[-57.06932,-24.09168],[-57.06901,-24.09137],[-57.06894,-24.09129],[-57.06856,-24.09093],[-57.06854,-24.09091],[-57.06826,-24.09069],[-57.06804,-24.09051],[-57.06762,-24.09018],[-57.06812,-24.08966],[-57.06859,-24.08917],[-57.06879,-24.089],[-57.06893,-24.08885],[-57.06908,-24.08869],[-57.06758,-24.08743],[-57.06745,-24.08729],[-57.06729,-24.08665],[-57.06713,-24.08672],[-57.06683,-24.08686],[-57.06641,-24.08707],[-57.06558,-24.08634],[-57.06513,-24.08683],[-57.06509,-24.08692],[-57.06467,-24.08745],[-57.0643,-24.08795],[-57.06394,-24.08845],[-57.06374,-24.08873],[-57.06361,-24.08892],[-57.0634,-24.08919],[-57.06338,-24.08926],[-57.0634,-24.08932],[-57.06383,-24.08979],[-57.06393,-24.0899],[-57.06395,-24.08991],[-57.06414,-24.09007],[-57.06439,-24.09022],[-57.06482,-24.09043],[-57.06547,-24.09078],[-57.0661,-24.09112],[-57.06649,-24.09133],[-57.06527,-24.09257],[-57.06679,-24.09379],[-57.06657,-24.09381],[-57.06887,-24.09657],[-57.06921,-24.09732],[-57.06934,-24.09721],[-57.0696,-24.09691],[-57.06987,-24.09662],[-57.06993,-24.09642],[-57.07014,-24.0962],[-57.07021,-24.09614],[-57.07051,-24.09589],[-57.07072,-24.0957],[-57.07121,-24.09608],[-57.07143,-24.09627],[-57.07149,-24.09622],[-57.07165,-24.09607],[-57.07182,-24.09591],[-57.07202,-24.09571],[-57.07213,-24.09561],[-57.0724,-24.09536],[-57.07241,-24.09535],[-57.07247,-24.09529],[-57.07253,-24.09524],[-57.07283,-24.09498],[-57.07307,-24.09477],[-57.07325,-24.09461],[-57.07331,-24.09454]]]]}'),4326))),
('02011009','María Auxiliadora','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"MultiPolygon","coordinates":[[[[-57.08762,-24.08593],[-57.08752,-24.08596],[-57.08717,-24.08625],[-57.08713,-24.08629],[-57.08711,-24.0863],[-57.08626,-24.08702],[-57.08629,-24.08712],[-57.08763,-24.08898],[-57.08579,-24.09064],[-57.08615,-24.09097],[-57.08624,-24.09104],[-57.08637,-24.09124],[-57.08661,-24.0917],[-57.08711,-24.09264],[-57.08748,-24.09333],[-57.08759,-24.09342],[-57.08767,-24.09369],[-57.09424,-24.09077],[-57.09397,-24.09039],[-57.09377,-24.09015],[-57.0936,-24.08992],[-57.09329,-24.08949],[-57.09325,-24.08945],[-57.09295,-24.08908],[-57.09271,-24.08874],[-57.09261,-24.08861],[-57.09236,-24.08828],[-57.09202,-24.08785],[-57.09187,-24.08772],[-57.09182,-24.08772],[-57.09175,-24.08771],[-57.09112,-24.08783],[-57.09042,-24.08797],[-57.08988,-24.08807],[-57.08931,-24.08816],[-57.08927,-24.08817],[-57.08924,-24.08782],[-57.0892,-24.08717],[-57.08918,-24.08669],[-57.08914,-24.08621],[-57.08908,-24.08581],[-57.08899,-24.08568],[-57.08887,-24.08561],[-57.08762,-24.08593]]]]}'),4326))),
('02011002','Nuestra Señora de la Asunción','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"MultiPolygon","coordinates":[[[[-57.06729,-24.08665],[-57.06745,-24.08729],[-57.06758,-24.08743],[-57.06908,-24.08869],[-57.06931,-24.08845],[-57.06936,-24.08841],[-57.06943,-24.08833],[-57.06947,-24.08829],[-57.06956,-24.0882],[-57.06959,-24.08816],[-57.06962,-24.08813],[-57.06974,-24.088],[-57.0701,-24.08761],[-57.0702,-24.08753],[-57.07031,-24.08742],[-57.07034,-24.0874],[-57.07048,-24.08727],[-57.07065,-24.08712],[-57.07079,-24.08696],[-57.07097,-24.08676],[-57.07107,-24.08691],[-57.07111,-24.08697],[-57.07113,-24.087],[-57.07121,-24.08711],[-57.07122,-24.08713],[-57.07128,-24.08721],[-57.07129,-24.08722],[-57.07132,-24.08726],[-57.07137,-24.08733],[-57.07146,-24.08746],[-57.07148,-24.08747],[-57.07153,-24.08752],[-57.07156,-24.08755],[-57.0716,-24.08758],[-57.07164,-24.08762],[-57.07173,-24.0877],[-57.07176,-24.08773],[-57.07178,-24.08775],[-57.07182,-24.08779],[-57.07188,-24.08785],[-57.07192,-24.08789],[-57.07195,-24.08791],[-57.07199,-24.08795],[-57.07205,-24.08801],[-57.07208,-24.08803],[-57.0721,-24.08805],[-57.07219,-24.08813],[-57.07229,-24.08823],[-57.07343,-24.08728],[-57.0741,-24.08672],[-57.0749,-24.08604],[-57.07492,-24.08603],[-57.075,-24.08596],[-57.07509,-24.08589],[-57.0752,-24.08579],[-57.07528,-24.08572],[-57.07554,-24.0855],[-57.07517,-24.08518],[-57.07511,-24.08524],[-57.07506,-24.0852],[-57.07499,-24.08512],[-57.07497,-24.08511],[-57.07494,-24.08508],[-57.07492,-24.08506],[-57.07491,-24.08505],[-57.0749,-24.08504],[-57.07489,-24.08503],[-57.07488,-24.08502],[-57.07486,-24.08501],[-57.07485,-24.085],[-57.07483,-24.08499],[-57.07482,-24.08498],[-57.0748,-24.08496],[-57.07479,-24.08495],[-57.07477,-24.08494],[-57.07475,-24.08492],[-57.07473,-24.08491],[-57.07471,-24.08489],[-57.07469,-24.08488],[-57.07467,-24.08486],[-57.07466,-24.08485],[-57.07464,-24.08484],[-57.07462,-24.08482],[-57.07461,-24.08481],[-57.07459,-24.0848],[-57.07458,-24.08479],[-57.07457,-24.08478],[-57.07456,-24.08477],[-57.07455,-24.08476],[-57.07454,-24.08475],[-57.07453,-24.08474],[-57.07452,-24.08473],[-57.07451,-24.08473],[-57.0745,-24.08472],[-57.0745,-24.08471],[-57.07449,-24.0847],[-57.07448,-24.0847],[-57.07447,-24.08469],[-57.07446,-24.08468],[-57.07445,-24.08467],[-57.07444,-24.08466],[-57.07437,-24.08461],[-57.07435,-24.08459],[-57.07431,-24.08455],[-57.07423,-24.08449],[-57.0742,-24.08446],[-57.07418,-24.08444],[-57.07413,-24.08441],[-57.07404,-24.08433],[-57.07396,-24.0842],[-57.07392,-24.08417],[-57.07397,-24.08414],[-57.07404,-24.0841],[-57.07405,-24.08409],[-57.07407,-24.08408],[-57.07424,-24.08397],[-57.07446,-24.08382],[-57.07448,-24.08381],[-57.07449,-24.08381],[-57.0745,-24.0838],[-57.07451,-24.08379],[-57.07451,-24.08379],[-57.07453,-24.08378],[-57.07454,-24.08377],[-57.07455,-24.08377],[-57.07467,-24.08369],[-57.07474,-24.08364],[-57.07473,-24.08363],[-57.07454,-24.08337],[-57.07433,-24.0831],[-57.07428,-24.08304],[-57.07414,-24.08286],[-57.07413,-24.08283],[-57.07411,-24.08281],[-57.07407,-24.08276],[-57.07378,-24.08241],[-57.07348,-24.08202],[-57.07336,-24.08187],[-57.07324,-24.08194],[-57.07289,-24.0813],[-57.07271,-24.08097],[-57.07259,-24.08075],[-57.0722,-24.08003],[-57.0715,-24.08039],[-57.06922,-24.08141],[-57.06923,-24.08142],[-57.06955,-24.08185],[-57.0699,-24.0823],[-57.07014,-24.08276],[-57.07017,-24.08285],[-57.07022,-24.08311],[-57.07025,-24.08325],[-57.07027,-24.08341],[-57.07027,-24.08344],[-57.07007,-24.08331],[-57.06985,-24.08346],[-57.06971,-24.08357],[-57.06945,-24.08378],[-57.06933,-24.08385],[-57.06926,-24.08388],[-57.06902,-24.08398],[-57.06888,-24.08404],[-57.06873,-24.08416],[-57.06859,-24.08426],[-57.06824,-24.08456],[-57.06789,-24.08484],[-57.06777,-24.08496],[-57.06776,-24.08497],[-57.0677,-24.08502],[-57.06749,-24.08513],[-57.0672,-24.0854],[-57.06683,-24.08575],[-57.06697,-24.08588],[-57.0671,-24.08603],[-57.0672,-24.08627],[-57.06729,-24.08665]]]]}'),4326))),
('02011005','San José','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"MultiPolygon","coordinates":[[[[-57.07517,-24.08518],[-57.07554,-24.0855],[-57.07528,-24.08572],[-57.0752,-24.08579],[-57.07509,-24.08589],[-57.075,-24.08596],[-57.07492,-24.08603],[-57.0749,-24.08604],[-57.0741,-24.08672],[-57.07343,-24.08728],[-57.07229,-24.08823],[-57.07248,-24.0884],[-57.07249,-24.08842],[-57.07268,-24.08859],[-57.07289,-24.08879],[-57.07296,-24.08886],[-57.07303,-24.08893],[-57.07357,-24.08942],[-57.07367,-24.08952],[-57.07369,-24.08954],[-57.07314,-24.0901],[-57.07351,-24.09043],[-57.07398,-24.09086],[-57.07458,-24.0914],[-57.07515,-24.09192],[-57.07571,-24.09242],[-57.0763,-24.09191],[-57.07737,-24.09093],[-57.07876,-24.08965],[-57.07896,-24.08947],[-57.07904,-24.08941],[-57.07905,-24.0894],[-57.07934,-24.08915],[-57.07936,-24.08913],[-57.07937,-24.08912],[-57.07939,-24.08911],[-57.07942,-24.08908],[-57.07944,-24.08906],[-57.07959,-24.08892],[-57.0796,-24.08891],[-57.07971,-24.08882],[-57.07998,-24.08857],[-57.08027,-24.08829],[-57.08035,-24.08823],[-57.08056,-24.08802],[-57.08068,-24.08792],[-57.08079,-24.08781],[-57.08092,-24.08769],[-57.08101,-24.08761],[-57.08085,-24.08749],[-57.08065,-24.08732],[-57.08043,-24.08713],[-57.08048,-24.08707],[-57.08052,-24.08703],[-57.08054,-24.08701],[-57.08093,-24.08662],[-57.08098,-24.08657],[-57.08037,-24.08616],[-57.08023,-24.08606],[-57.08005,-24.08593],[-57.07971,-24.08565],[-57.07925,-24.08611],[-57.07897,-24.08635],[-57.07874,-24.08655],[-57.07841,-24.08684],[-57.0784,-24.08685],[-57.07818,-24.08667],[-57.07802,-24.08653],[-57.07797,-24.0865],[-57.07793,-24.08646],[-57.07777,-24.08633],[-57.07772,-24.08629],[-57.07771,-24.08628],[-57.0777,-24.08627],[-57.07769,-24.08626],[-57.07768,-24.08625],[-57.07767,-24.08625],[-57.07766,-24.08624],[-57.07766,-24.08623],[-57.07765,-24.08623],[-57.07764,-24.08622],[-57.07763,-24.08621],[-57.07762,-24.0862],[-57.07761,-24.08619],[-57.0776,-24.08619],[-57.07759,-24.08618],[-57.07758,-24.08617],[-57.07757,-24.08616],[-57.07755,-24.08615],[-57.07754,-24.08614],[-57.07753,-24.08613],[-57.07752,-24.08612],[-57.07751,-24.08612],[-57.0775,-24.08611],[-57.07749,-24.0861],[-57.07748,-24.08609],[-57.07747,-24.08608],[-57.07745,-24.08607],[-57.07744,-24.08606],[-57.07736,-24.08599],[-57.07733,-24.08596],[-57.07785,-24.08553],[-57.07762,-24.08528],[-57.07739,-24.08502],[-57.07734,-24.08497],[-57.07729,-24.08491],[-57.07697,-24.08456],[-57.07674,-24.08431],[-57.07654,-24.08408],[-57.07648,-24.08402],[-57.07583,-24.0846],[-57.07565,-24.08476],[-57.0755,-24.08489],[-57.07517,-24.08518]]]]}'),4326))),
('02011004','San Miguel','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"MultiPolygon","coordinates":[[[[-57.06908,-24.08869],[-57.06893,-24.08885],[-57.06879,-24.089],[-57.06859,-24.08917],[-57.06812,-24.08966],[-57.06762,-24.09018],[-57.06804,-24.09051],[-57.06826,-24.09069],[-57.06854,-24.09091],[-57.06856,-24.09093],[-57.06894,-24.09129],[-57.06901,-24.09137],[-57.06932,-24.09168],[-57.06984,-24.09209],[-57.0701,-24.0923],[-57.07065,-24.09272],[-57.07089,-24.09248],[-57.07165,-24.09307],[-57.07221,-24.09348],[-57.07274,-24.09399],[-57.07315,-24.09438],[-57.07331,-24.09454],[-57.07338,-24.09448],[-57.07379,-24.09411],[-57.07386,-24.09405],[-57.0739,-24.09401],[-57.07393,-24.09398],[-57.07394,-24.09397],[-57.07396,-24.09395],[-57.07398,-24.09394],[-57.07399,-24.09392],[-57.074,-24.09391],[-57.07401,-24.09391],[-57.07402,-24.0939],[-57.07403,-24.09389],[-57.07403,-24.09388],[-57.07404,-24.09388],[-57.07405,-24.09387],[-57.07406,-24.09386],[-57.07407,-24.09385],[-57.07408,-24.09384],[-57.07409,-24.09383],[-57.07411,-24.09382],[-57.07412,-24.09381],[-57.07413,-24.0938],[-57.07414,-24.09379],[-57.07418,-24.09375],[-57.07459,-24.0934],[-57.07516,-24.0929],[-57.07569,-24.09244],[-57.07571,-24.09242],[-57.07515,-24.09192],[-57.07458,-24.0914],[-57.07398,-24.09086],[-57.07351,-24.09043],[-57.07314,-24.0901],[-57.07369,-24.08954],[-57.07367,-24.08952],[-57.07357,-24.08942],[-57.07303,-24.08893],[-57.07296,-24.08886],[-57.07289,-24.08879],[-57.07268,-24.08859],[-57.07249,-24.08842],[-57.07248,-24.0884],[-57.07229,-24.08823],[-57.07219,-24.08813],[-57.0721,-24.08805],[-57.07208,-24.08803],[-57.07205,-24.08801],[-57.07199,-24.08795],[-57.07195,-24.08791],[-57.07192,-24.08789],[-57.07188,-24.08785],[-57.07182,-24.08779],[-57.07178,-24.08775],[-57.07176,-24.08773],[-57.07173,-24.0877],[-57.07164,-24.08762],[-57.0716,-24.08758],[-57.07156,-24.08755],[-57.07153,-24.08752],[-57.07148,-24.08747],[-57.07146,-24.08746],[-57.07137,-24.08733],[-57.07132,-24.08726],[-57.07129,-24.08722],[-57.07128,-24.08721],[-57.07122,-24.08713],[-57.07121,-24.08711],[-57.07113,-24.087],[-57.07111,-24.08697],[-57.07107,-24.08691],[-57.07097,-24.08676],[-57.07079,-24.08696],[-57.07065,-24.08712],[-57.07048,-24.08727],[-57.07034,-24.0874],[-57.07031,-24.08742],[-57.0702,-24.08753],[-57.0701,-24.08761],[-57.06974,-24.088],[-57.06962,-24.08813],[-57.06959,-24.08816],[-57.06956,-24.0882],[-57.06947,-24.08829],[-57.06943,-24.08833],[-57.06936,-24.08841],[-57.06931,-24.08845],[-57.06908,-24.08869]]]]}'),4326))),
('02011001','San Rafael','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"MultiPolygon","coordinates":[[[[-57.08098,-24.08657],[-57.08143,-24.08612],[-57.08151,-24.08605],[-57.0817,-24.08586],[-57.08182,-24.08574],[-57.08187,-24.08569],[-57.08188,-24.08567],[-57.082,-24.08543],[-57.08207,-24.0853],[-57.08223,-24.085],[-57.08233,-24.08481],[-57.08244,-24.08459],[-57.08248,-24.08452],[-57.08255,-24.08438],[-57.08265,-24.08419],[-57.08273,-24.08403],[-57.08285,-24.08381],[-57.08303,-24.08339],[-57.08188,-24.08288],[-57.08189,-24.0828],[-57.08189,-24.08271],[-57.08189,-24.08257],[-57.08211,-24.08161],[-57.08092,-24.08089],[-57.07821,-24.08058],[-57.07822,-24.07884],[-57.07745,-24.07885],[-57.07744,-24.07832],[-57.07743,-24.07809],[-57.07742,-24.07769],[-57.07741,-24.07742],[-57.07739,-24.077],[-57.07737,-24.07637],[-57.07737,-24.07633],[-57.07634,-24.0764],[-57.07537,-24.07648],[-57.07541,-24.07741],[-57.07481,-24.07749],[-57.07479,-24.07764],[-57.07478,-24.07793],[-57.07473,-24.07829],[-57.07468,-24.07862],[-57.07468,-24.07875],[-57.0722,-24.08003],[-57.07259,-24.08075],[-57.07271,-24.08097],[-57.07289,-24.0813],[-57.07324,-24.08194],[-57.07336,-24.08187],[-57.07348,-24.08202],[-57.07378,-24.08241],[-57.07407,-24.08276],[-57.07411,-24.08281],[-57.07413,-24.08283],[-57.07414,-24.08286],[-57.07428,-24.08304],[-57.07433,-24.0831],[-57.07454,-24.08337],[-57.07473,-24.08363],[-57.07474,-24.08364],[-57.07467,-24.08369],[-57.07455,-24.08377],[-57.07454,-24.08377],[-57.07453,-24.08378],[-57.07451,-24.08379],[-57.07451,-24.08379],[-57.0745,-24.0838],[-57.07449,-24.08381],[-57.07448,-24.08381],[-57.07446,-24.08382],[-57.07424,-24.08397],[-57.07407,-24.08408],[-57.07405,-24.08409],[-57.07404,-24.0841],[-57.07397,-24.08414],[-57.07392,-24.08417],[-57.07396,-24.0842],[-57.07404,-24.08433],[-57.07413,-24.08441],[-57.07418,-24.08444],[-57.0742,-24.08446],[-57.07423,-24.08449],[-57.07431,-24.08455],[-57.07435,-24.08459],[-57.07437,-24.08461],[-57.07444,-24.08466],[-57.07445,-24.08467],[-57.07446,-24.08468],[-57.07447,-24.08469],[-57.07448,-24.0847],[-57.07449,-24.0847],[-57.0745,-24.08471],[-57.0745,-24.08472],[-57.07451,-24.08473],[-57.07452,-24.08473],[-57.07453,-24.08474],[-57.07454,-24.08475],[-57.07455,-24.08476],[-57.07456,-24.08477],[-57.07457,-24.08478],[-57.07458,-24.08479],[-57.07459,-24.0848],[-57.07461,-24.08481],[-57.07462,-24.08482],[-57.07464,-24.08484],[-57.07466,-24.08485],[-57.07467,-24.08486],[-57.07469,-24.08488],[-57.07471,-24.08489],[-57.07473,-24.08491],[-57.07475,-24.08492],[-57.07477,-24.08494],[-57.07479,-24.08495],[-57.0748,-24.08496],[-57.07482,-24.08498],[-57.07483,-24.08499],[-57.07485,-24.085],[-57.07486,-24.08501],[-57.07488,-24.08502],[-57.07489,-24.08503],[-57.0749,-24.08504],[-57.07491,-24.08505],[-57.07492,-24.08506],[-57.07494,-24.08508],[-57.07497,-24.08511],[-57.07499,-24.08512],[-57.07506,-24.0852],[-57.07511,-24.08524],[-57.07517,-24.08518],[-57.0755,-24.08489],[-57.07565,-24.08476],[-57.07583,-24.0846],[-57.07648,-24.08402],[-57.07654,-24.08408],[-57.07674,-24.08431],[-57.07697,-24.08456],[-57.07729,-24.08491],[-57.07734,-24.08497],[-57.07739,-24.08502],[-57.07762,-24.08528],[-57.07785,-24.08553],[-57.07733,-24.08596],[-57.07736,-24.08599],[-57.07744,-24.08606],[-57.07745,-24.08607],[-57.07747,-24.08608],[-57.07748,-24.08609],[-57.07749,-24.0861],[-57.0775,-24.08611],[-57.07751,-24.08612],[-57.07752,-24.08612],[-57.07753,-24.08613],[-57.07754,-24.08614],[-57.07755,-24.08615],[-57.07757,-24.08616],[-57.07758,-24.08617],[-57.07759,-24.08618],[-57.0776,-24.08619],[-57.07761,-24.08619],[-57.07762,-24.0862],[-57.07763,-24.08621],[-57.07764,-24.08622],[-57.07765,-24.08623],[-57.07766,-24.08623],[-57.07766,-24.08624],[-57.07767,-24.08625],[-57.07768,-24.08625],[-57.07769,-24.08626],[-57.0777,-24.08627],[-57.07771,-24.08628],[-57.07772,-24.08629],[-57.07777,-24.08633],[-57.07793,-24.08646],[-57.07797,-24.0865],[-57.07802,-24.08653],[-57.07818,-24.08667],[-57.0784,-24.08685],[-57.07841,-24.08684],[-57.07874,-24.08655],[-57.07897,-24.08635],[-57.07925,-24.08611],[-57.07971,-24.08565],[-57.08005,-24.08593],[-57.08023,-24.08606],[-57.08037,-24.08616],[-57.08098,-24.08657]]]]}'),4326))),
('02011006','San Roque','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"MultiPolygon","coordinates":[[[[-57.08303,-24.08339],[-57.08285,-24.08381],[-57.08273,-24.08403],[-57.08265,-24.08419],[-57.08255,-24.08438],[-57.08248,-24.08452],[-57.08244,-24.08459],[-57.08233,-24.08481],[-57.08223,-24.085],[-57.08207,-24.0853],[-57.082,-24.08543],[-57.08188,-24.08567],[-57.08187,-24.08569],[-57.08182,-24.08574],[-57.0817,-24.08586],[-57.08151,-24.08605],[-57.08143,-24.08612],[-57.08098,-24.08657],[-57.08093,-24.08662],[-57.08054,-24.08701],[-57.08052,-24.08703],[-57.08048,-24.08707],[-57.08043,-24.08713],[-57.08065,-24.08732],[-57.08085,-24.08749],[-57.08101,-24.08761],[-57.08092,-24.08769],[-57.08079,-24.08781],[-57.08068,-24.08792],[-57.08056,-24.08802],[-57.08035,-24.08823],[-57.08027,-24.08829],[-57.07998,-24.08857],[-57.07971,-24.08882],[-57.0796,-24.08891],[-57.07959,-24.08892],[-57.07944,-24.08906],[-57.07942,-24.08908],[-57.07939,-24.08911],[-57.07937,-24.08912],[-57.07936,-24.08913],[-57.07934,-24.08915],[-57.07905,-24.0894],[-57.07904,-24.08941],[-57.07896,-24.08947],[-57.07876,-24.08965],[-57.07737,-24.09093],[-57.0763,-24.09191],[-57.07571,-24.09242],[-57.07576,-24.09246],[-57.07638,-24.09302],[-57.07692,-24.09351],[-57.07735,-24.09392],[-57.07745,-24.09401],[-57.07757,-24.09412],[-57.07762,-24.09417],[-57.078,-24.09453],[-57.07816,-24.09439],[-57.07834,-24.09423],[-57.07835,-24.09422],[-57.07836,-24.09421],[-57.07838,-24.0942],[-57.0784,-24.09418],[-57.07845,-24.09414],[-57.07848,-24.09411],[-57.07858,-24.09402],[-57.07872,-24.0939],[-57.07882,-24.09381],[-57.07893,-24.09371],[-57.07899,-24.09365],[-57.079,-24.09364],[-57.07901,-24.09363],[-57.07902,-24.09363],[-57.07903,-24.09362],[-57.07905,-24.0936],[-57.07911,-24.09354],[-57.07968,-24.09303],[-57.07987,-24.09287],[-57.0802,-24.09256],[-57.08103,-24.09184],[-57.082,-24.091],[-57.08282,-24.09026],[-57.08479,-24.08849],[-57.08629,-24.08712],[-57.08626,-24.08702],[-57.08711,-24.0863],[-57.08713,-24.08629],[-57.08717,-24.08625],[-57.08752,-24.08596],[-57.08762,-24.08593],[-57.08773,-24.08574],[-57.08579,-24.08429],[-57.08421,-24.08377],[-57.08303,-24.08339]]]]}'),4326))),
('02011007','Santa Ana','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"MultiPolygon","coordinates":[[[[-57.078,-24.09453],[-57.07762,-24.09417],[-57.07757,-24.09412],[-57.07745,-24.09401],[-57.07735,-24.09392],[-57.07692,-24.09351],[-57.07638,-24.09302],[-57.07576,-24.09246],[-57.07571,-24.09242],[-57.07569,-24.09244],[-57.07516,-24.0929],[-57.07459,-24.0934],[-57.07418,-24.09375],[-57.07414,-24.09379],[-57.07413,-24.0938],[-57.07412,-24.09381],[-57.07411,-24.09382],[-57.07409,-24.09383],[-57.07408,-24.09384],[-57.07407,-24.09385],[-57.07406,-24.09386],[-57.07405,-24.09387],[-57.07404,-24.09388],[-57.07403,-24.09388],[-57.07403,-24.09389],[-57.07402,-24.0939],[-57.07401,-24.09391],[-57.074,-24.09391],[-57.07399,-24.09392],[-57.07398,-24.09394],[-57.07396,-24.09395],[-57.07394,-24.09397],[-57.07393,-24.09398],[-57.0739,-24.09401],[-57.07386,-24.09405],[-57.07379,-24.09411],[-57.07338,-24.09448],[-57.07331,-24.09454],[-57.07325,-24.09461],[-57.07307,-24.09477],[-57.07283,-24.09498],[-57.07253,-24.09524],[-57.07247,-24.09529],[-57.07241,-24.09535],[-57.0724,-24.09536],[-57.07213,-24.09561],[-57.07202,-24.09571],[-57.07182,-24.09591],[-57.07165,-24.09607],[-57.07149,-24.09622],[-57.07143,-24.09627],[-57.07121,-24.09608],[-57.07072,-24.0957],[-57.07051,-24.09589],[-57.07021,-24.09614],[-57.07014,-24.0962],[-57.06993,-24.09642],[-57.06987,-24.09662],[-57.0696,-24.09691],[-57.07028,-24.09738],[-57.0724,-24.09881],[-57.07335,-24.09918],[-57.07475,-24.0994],[-57.07651,-24.10036],[-57.07781,-24.10135],[-57.07808,-24.10111],[-57.07845,-24.10079],[-57.07902,-24.10026],[-57.07929,-24.10001],[-57.07937,-24.09994],[-57.07974,-24.0996],[-57.08013,-24.10001],[-57.08101,-24.09934],[-57.08047,-24.09877],[-57.08011,-24.09847],[-57.07997,-24.09833],[-57.07977,-24.09812],[-57.07943,-24.09784],[-57.0791,-24.09756],[-57.07907,-24.09754],[-57.07897,-24.09745],[-57.07885,-24.09734],[-57.07877,-24.09728],[-57.07876,-24.09727],[-57.07805,-24.09661],[-57.07791,-24.09648],[-57.07783,-24.0964],[-57.07778,-24.09636],[-57.07777,-24.09635],[-57.07772,-24.0963],[-57.07748,-24.09608],[-57.07735,-24.09595],[-57.07701,-24.09563],[-57.07689,-24.09551],[-57.07769,-24.09481],[-57.07774,-24.09476],[-57.07775,-24.09475],[-57.07776,-24.09474],[-57.07778,-24.09473],[-57.07779,-24.09472],[-57.0778,-24.09471],[-57.07781,-24.0947],[-57.07783,-24.09468],[-57.07795,-24.09458],[-57.078,-24.09453]]]]}'),4326))),
('02016130','Loma Pyta','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"MultiPolygon","coordinates":[[[[-57.03367,-24.08108],[-57.03092,-24.08227],[-57.02932,-24.09087],[-57.02895,-24.09288],[-57.02637,-24.10676],[-57.02695,-24.10682],[-57.03173,-24.10826],[-57.0332,-24.10819],[-57.03608,-24.10723],[-57.03823,-24.10769],[-57.03908,-24.10974],[-57.03941,-24.10921],[-57.04068,-24.1072],[-57.04149,-24.10593],[-57.04259,-24.10431],[-57.05464,-24.08677],[-57.05358,-24.08648],[-57.04623,-24.08447],[-57.04731,-24.07918],[-57.04043,-24.07883],[-57.03654,-24.07864],[-57.03367,-24.08108]]]]}'),4326))),
('02016760','Puerto San Roque','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"MultiPolygon","coordinates":[[[[-57.09424,-24.09077],[-57.08767,-24.09369],[-57.08422,-24.09522],[-57.08525,-24.09641],[-57.08335,-24.09785],[-57.08491,-24.09958],[-57.08457,-24.09991],[-57.08502,-24.1004],[-57.08513,-24.10052],[-57.08524,-24.10065],[-57.08529,-24.1007],[-57.08534,-24.10076],[-57.08548,-24.10092],[-57.08575,-24.10129],[-57.0861,-24.10178],[-57.08611,-24.10179],[-57.08614,-24.10184],[-57.08638,-24.10216],[-57.08639,-24.10218],[-57.08617,-24.10248],[-57.08587,-24.10288],[-57.08583,-24.10293],[-57.08579,-24.10298],[-57.08541,-24.1035],[-57.08509,-24.10392],[-57.08743,-24.10567],[-57.08735,-24.1059],[-57.08719,-24.10622],[-57.08697,-24.10652],[-57.08684,-24.10669],[-57.08682,-24.10672],[-57.08647,-24.10716],[-57.08388,-24.10555],[-57.0785,-24.1132],[-57.07579,-24.11703],[-57.07549,-24.11746],[-57.07509,-24.11797],[-57.07078,-24.12348],[-57.07136,-24.12384],[-57.07427,-24.12476],[-57.0751,-24.12594],[-57.07514,-24.12732],[-57.07426,-24.12919],[-57.07542,-24.1331],[-57.07634,-24.13409],[-57.0773,-24.13444],[-57.08014,-24.13345],[-57.08322,-24.13093],[-57.08344,-24.13075],[-57.08471,-24.12971],[-57.08629,-24.12932],[-57.08767,-24.12978],[-57.08836,-24.13056],[-57.08905,-24.13193],[-57.08978,-24.13235],[-57.09055,-24.13211],[-57.09105,-24.13126],[-57.09067,-24.12971],[-57.09082,-24.12703],[-57.09239,-24.12209],[-57.09246,-24.11765],[-57.09369,-24.11733],[-57.10022,-24.12176],[-57.10126,-24.12247],[-57.10296,-24.12519],[-57.10726,-24.12206],[-57.1074,-24.12196],[-57.10771,-24.12173],[-57.10791,-24.12158],[-57.1081,-24.12137],[-57.10823,-24.12127],[-57.10836,-24.12121],[-57.10862,-24.12112],[-57.10878,-24.1211],[-57.10903,-24.12108],[-57.10935,-24.12108],[-57.10948,-24.12106],[-57.10993,-24.12101],[-57.11016,-24.121],[-57.11024,-24.12096],[-57.11028,-24.12088],[-57.11031,-24.12075],[-57.11029,-24.12067],[-57.11024,-24.12053],[-57.11025,-24.12042],[-57.11027,-24.12034],[-57.11034,-24.12003],[-57.11046,-24.11972],[-57.11057,-24.11957],[-57.11074,-24.11948],[-57.11109,-24.11936],[-57.11138,-24.11926],[-57.11168,-24.11916],[-57.11189,-24.11906],[-57.1122,-24.11889],[-57.11236,-24.11883],[-57.11256,-24.11878],[-57.11272,-24.11869],[-57.11301,-24.1184],[-57.11315,-24.11823],[-57.11324,-24.11797],[-57.11348,-24.11755],[-57.11377,-24.11713],[-57.11401,-24.11674],[-57.11419,-24.11649],[-57.11431,-24.11643],[-57.11459,-24.11633],[-57.1147,-24.11627],[-57.11476,-24.11612],[-57.11474,-24.11565],[-57.1149,-24.11549],[-57.11518,-24.11507],[-57.1153,-24.11508],[-57.11258,-24.11241],[-57.11236,-24.11023],[-57.11191,-24.10559],[-57.1112,-24.09839],[-57.10635,-24.09625],[-57.09963,-24.09329],[-57.0945,-24.09103],[-57.09424,-24.09077]]]]}'),4326))),
('02016750','Santa Ana (rural)','San Pedro de Ycuamandyyú',ST_Multi(ST_SetSRID(ST_GeomFromGeoJSON('{"type":"MultiPolygon","coordinates":[[[[-57.08457,-24.09991],[-57.08401,-24.09928],[-57.08389,-24.09914],[-57.08344,-24.09866],[-57.083,-24.09818],[-57.08287,-24.09805],[-57.08286,-24.09804],[-57.08212,-24.09855],[-57.08182,-24.09876],[-57.08128,-24.09913],[-57.08101,-24.09934],[-57.08013,-24.10001],[-57.07974,-24.0996],[-57.07937,-24.09994],[-57.07929,-24.10001],[-57.07902,-24.10026],[-57.07845,-24.10079],[-57.07808,-24.10111],[-57.07781,-24.10135],[-57.07651,-24.10036],[-57.07475,-24.0994],[-57.07335,-24.09918],[-57.0724,-24.09881],[-57.07028,-24.09738],[-57.0696,-24.09691],[-57.06934,-24.09721],[-57.06921,-24.09732],[-57.06887,-24.09657],[-57.06657,-24.09381],[-57.06679,-24.09379],[-57.06527,-24.09257],[-57.06375,-24.09345],[-57.05464,-24.08677],[-57.04259,-24.10431],[-57.04149,-24.10593],[-57.04068,-24.1072],[-57.03941,-24.10921],[-57.03908,-24.10974],[-57.03877,-24.11154],[-57.03769,-24.11351],[-57.036,-24.11556],[-57.03639,-24.11746],[-57.0372,-24.11806],[-57.0435,-24.12021],[-57.04845,-24.11936],[-57.0515,-24.11909],[-57.05688,-24.12084],[-57.06298,-24.119],[-57.06518,-24.11944],[-57.06635,-24.11967],[-57.06935,-24.12259],[-57.07078,-24.12348],[-57.07509,-24.11797],[-57.07549,-24.11746],[-57.07579,-24.11703],[-57.0785,-24.1132],[-57.08388,-24.10555],[-57.08647,-24.10716],[-57.08682,-24.10672],[-57.08684,-24.10669],[-57.08697,-24.10652],[-57.08719,-24.10622],[-57.08735,-24.1059],[-57.08743,-24.10567],[-57.08509,-24.10392],[-57.08541,-24.1035],[-57.08579,-24.10298],[-57.08583,-24.10293],[-57.08587,-24.10288],[-57.08617,-24.10248],[-57.08639,-24.10218],[-57.08638,-24.10216],[-57.08614,-24.10184],[-57.08611,-24.10179],[-57.0861,-24.10178],[-57.08575,-24.10129],[-57.08548,-24.10092],[-57.08534,-24.10076],[-57.08529,-24.1007],[-57.08524,-24.10065],[-57.08513,-24.10052],[-57.08502,-24.1004],[-57.08457,-24.09991]]]]}'),4326)))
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
