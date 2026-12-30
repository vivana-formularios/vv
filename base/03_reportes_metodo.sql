-- S-001: reportes como en EXG, sobre las fichas de la sección «correcciones».
-- Las imágenes van dentro de la ficha, en datos.captura (lista), así reporte e imagen se guardan a la vez
-- y solo las ve quien es dueño. La lista de la app no las descarga: se piden al abrir un reporte.
create or replace function public.vv_inmo_reporte_imagenes(p_id text) returns jsonb
language plpgsql stable security invoker set search_path to '' as $$
begin
  if not (select vv.es_dueno()) then raise exception 'sin_acceso' using errcode = '42501'; end if;
  return (select case jsonb_typeof(r.datos->'captura') when 'array' then r.datos->'captura'
                 when 'string' then jsonb_build_array(r.datos->'captura') else '[]'::jsonb end
          from vv.registros r join vv.secciones s on s.id = r.seccion_id
          where s.app = 'inmobiliaria' and s.nombre = 'correcciones' and r.id = p_id::bigint);
end $$;
revoke all on function public.vv_inmo_reporte_imagenes(text) from public, anon, authenticated;
grant execute on function public.vv_inmo_reporte_imagenes(text) to authenticated;

-- Lo que lee Claude: todos los abiertos, con el texto entero y sin las imágenes.
create or replace function vv.reportes_pendientes() returns jsonb
language sql stable security invoker set search_path to '' as $$
  select coalesce(jsonb_agg((r.datos - 'captura' - 'minis') || jsonb_build_object('id', r.id, 'creado', r.creado,
    'imagenes', case jsonb_typeof(r.datos->'captura') when 'array' then jsonb_array_length(r.datos->'captura') when 'string' then 1 else 0 end) order by r.creado), '[]'::jsonb)
  from vv.registros r join vv.secciones s on s.id = r.seccion_id
  where s.app = 'inmobiliaria' and s.nombre = 'correcciones' and not r.datos ? 'borrado'
    and r.datos->>'estado' in ('Pendiente', 'Revisado');
$$;

-- Cerrar un reporte: exige la respuesta y la versión que lo arregla. diana lo ve en el detalle.
create or replace function vv.cerrar_reporte(p_id bigint, p_respuesta text, p_version text) returns boolean
language plpgsql volatile security invoker set search_path to '' as $$
begin
  if nullif(trim(p_respuesta), '') is null or p_version !~ '^V\d+\.\d{2}$' then raise exception 'faltan la respuesta o la versión'; end if;
  update vv.registros r set datos = r.datos || jsonb_build_object('estado', 'Resuelto', 'respuesta', p_respuesta,
      'arreglado', p_version, 'resuelto', to_char(now() at time zone 'Europe/Madrid', 'YYYY-MM-DD'))
    from vv.secciones s where s.id = r.seccion_id and s.app = 'inmobiliaria' and s.nombre = 'correcciones' and r.id = p_id;
  return found;
end $$;
revoke all on function vv.reportes_pendientes(), vv.cerrar_reporte(bigint, text, text) from public, anon, authenticated;
