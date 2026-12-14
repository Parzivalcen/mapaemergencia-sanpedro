-- ============================================================
--  BORRAR LOS DATOS DE PRUEBA
-- ============================================================
-- Cómo se usa: Supabase → SQL Editor → pegar todo → Run.
-- Corre como "postgres". La página no puede borrar nada: la clave
-- pública solo tiene insert y un select acotado, a propósito.
--
-- Qué borra:
--   reportes            luz / agua / señal / árbol de cada vecino
--   asistencias         pedidos de ayuda
--   arboles_votos       confirmaciones "sigue ahí / ya lo levantaron"
--   puntos_votos, puntos  locales de ayuda
--   visitas             contador anónimo de visitas
--
-- Antes de borrar deja una copia en las tablas *_respaldo.
-- Es idempotente: si lo corrés dos veces no rompe nada, y la copia
-- se crea una sola vez (la primera).
--
-- ⚠️ NO correr esto si ya hay reportes de vecinos reales.
--    Para arrancar limpio, correrlo UNA vez y avisar a los vecinos
--    que tienen que volver a reportar.
-- ============================================================

begin;

-- ------------------------------------------------------------
-- 1) Copia de seguridad (por si algo salió mal)
-- ------------------------------------------------------------
create table if not exists public.reportes_respaldo    as select * from public.reportes;
create table if not exists public.asistencias_respaldo as select * from public.asistencias;
create table if not exists public.visitas_respaldo     as select * from public.visitas;
create table if not exists public.arboles_votos_respaldo as select * from public.arboles_votos;

-- ------------------------------------------------------------
-- 2) Borrado (restart identity vuelve los id a 1)
-- ------------------------------------------------------------
truncate public.reportes      restart identity;
truncate public.asistencias   restart identity;
truncate public.arboles_votos restart identity;
truncate public.visitas       restart identity;
-- puntos_votos apunta a puntos: van juntos en la misma sentencia
truncate public.puntos_votos, public.puntos restart identity;

-- ------------------------------------------------------------
-- 3) Vaciar las cifras ya calculadas y guardadas en caché
--    (si no, el informe sigue mostrando los números viejos)
-- ------------------------------------------------------------
delete from public.informe_cache;
delete from public.cambios_cache;
delete from public.panel_cache;

-- 4) Recalcular ahora mismo. Hay cron cada 5 y cada 2 minutos,
--    así que esto solo adelanta lo que ya va a pasar solo.
select public.informe_refrescar();
select public.cambios_refrescar();

-- ------------------------------------------------------------
-- 5) Control: todo tiene que dar 0
-- ------------------------------------------------------------
select 'reportes'      as tabla, count(*) as filas from public.reportes
union all select 'asistencias',   count(*) from public.asistencias
union all select 'arboles_votos', count(*) from public.arboles_votos
union all select 'puntos',        count(*) from public.puntos
union all select 'puntos_votos',  count(*) from public.puntos_votos
union all select 'visitas',       count(*) from public.visitas;

commit;


-- ============================================================
--  VOLVER ATRÁS (si borraste y no debías)
-- ============================================================
-- Las copias quedan en las tablas *_respaldo. Para restaurar,
-- descomentá y correr solo este bloque:
--
-- begin;
-- insert into public.reportes select * from public.reportes_respaldo;
-- insert into public.asistencias select * from public.asistencias_respaldo;
-- insert into public.visitas select * from public.visitas_respaldo;
-- insert into public.arboles_votos select * from public.arboles_votos_respaldo;
-- delete from public.informe_cache;
-- delete from public.cambios_cache;
-- delete from public.panel_cache;
-- select public.informe_refrescar();
-- select public.cambios_refrescar();
-- commit;
--
-- Ojo: las columnas id son "generated always as identity", así que
-- el insert de arriba necesita OVERRIDING SYSTEM VALUE:
--   insert into public.reportes overriding system value
--     select * from public.reportes_respaldo;
--
-- Cuando ya no las necesites, tirá las copias:
--   drop table public.reportes_respaldo, public.asistencias_respaldo,
--              public.visitas_respaldo, public.arboles_votos_respaldo;


-- ============================================================
--  ALTERNATIVA: borrar solo algunos reportes
-- ============================================================
-- Si querés conservar los de vecinos reales y sacar solo tus pruebas,
-- mirá primero qué hay y después borrá por id:
--
--   select id, created_at, barrio_id, luz, agua, senal_nivel, arbol
--     from public.reportes order by id;
--
--   delete from public.reportes where id in (2,3,4,5,6,7,8,9);
--
--   delete from public.informe_cache;
--   select public.informe_refrescar();
