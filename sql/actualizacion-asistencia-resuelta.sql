-- =====================================================================
--  ACTUALIZACIÓN: cerrar un pedido de asistencia desde la app
-- =====================================================================
-- Correr una sola vez, en el SQL Editor de Supabase, DESPUÉS de instalar.sql.
-- Agrega una función que permite marcar como resuelto un pedido de asistencia.
-- Solo cambia el estado, y solo si el pedido pertenece al mismo dispositivo que
-- lo pide: desde la web no se puede editar ni borrar nada más.
--
-- Si más adelante reinstalás desde cero con el instalar.sql actualizado,
-- esto ya viene incluido y no hace falta correrlo.

create or replace function public.asistencia_resuelta(p_id bigint, p_device text)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.asistencias
     set estado = 'atendido'
   where id = p_id and device_id = p_device and estado = 'pendiente';
end $$;

grant execute on function public.asistencia_resuelta(bigint, text) to anon, authenticated;
