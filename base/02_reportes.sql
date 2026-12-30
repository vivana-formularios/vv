-- Reportes: la captura no viaja al abrir la app, y cambiar el estado no la borra.
create or replace function public.vv_inmo_cargar() returns jsonb
language plpgsql volatile security invoker set search_path to '' as $$
begin
  if not vv.es_dueno() then raise exception 'sin_acceso' using errcode = '42501'; end if;
  delete from vv.registros r using vv.secciones s
   where s.id = r.seccion_id and s.app = 'inmobiliaria'
     and case when r.datos->>'borrado' ~ '^\d{4}-\d{2}-\d{2}$'
              then (r.datos->>'borrado')::date < current_date - 30 else false end;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', r.id::text, 's', s.nombre,
      'd', case when s.nombre = 'correcciones' then r.datos - 'captura' else r.datos end) order by r.id)
    from vv.registros r join vv.secciones s on s.id = r.seccion_id
    where s.app = 'inmobiliaria'), '[]'::jsonb);
end $$;

create or replace function public.vv_inmo_guardar(p_seccion text, p_id text, p_datos jsonb) returns text
language plpgsql volatile security invoker set search_path to '' as $$
declare v_id bigint; v_sec bigint;
begin
  if not vv.es_dueno() then raise exception 'sin_acceso' using errcode = '42501'; end if;
  select id into v_sec from vv.secciones where app = 'inmobiliaria' and nombre = p_seccion;
  if v_sec is null then raise exception 'seccion_desconocida'; end if;
  if p_id is null then
    insert into vv.registros (seccion_id, datos) values (v_sec, p_datos) returning id into v_id;
  else
    update vv.registros r set datos = p_datos ||
        case when p_seccion = 'correcciones' and r.datos ? 'captura'
             then jsonb_build_object('captura', r.datos->'captura') else '{}'::jsonb end
      where r.id = p_id::bigint and r.seccion_id = v_sec returning r.id into v_id;
    if v_id is null then raise exception 'registro_desconocido'; end if;
  end if;
  return v_id::text;
end $$;

-- La página pública nunca enseña las casas de ejemplo.
create or replace function public.vv_inmo_publico() returns jsonb
language sql stable security definer set search_path to '' as $$
  select jsonb_build_object(
    'activo', coalesce((select valor = 'si' from vv_privado.ajustes where clave = 'inmo_formulario_activo'), false)
              and exists (select 1 from vv_privado.ajustes where clave = 'inmo_aviso_privacidad' and nullif(trim(valor), '') is not null),
    'aviso', (select valor from vv_privado.ajustes where clave = 'inmo_aviso_privacidad'),
    'whatsapp', (select r.datos->>'whatsapp' from vv.registros r join vv.secciones s on s.id = r.seccion_id
                 where s.app = 'inmobiliaria' and s.nombre = 'ajustes' limit 1),
    'casas', coalesce((
      select jsonb_agg(jsonb_build_object('id', r.id::text, 'd', jsonb_build_object(
        'codigo', r.datos->'codigo', 'tipo', r.datos->'tipo', 'zona', r.datos->'zona', 'precio', r.datos->'precio',
        'hab', r.datos->'hab', 'banos', r.datos->'banos', 'm2', r.datos->'m2', 'extras', r.datos->'extras',
        'video', r.datos->'video', 'portada', r.datos->'portada', 'estado', r.datos->'estado')) order by r.id desc)
      from vv.registros r join vv.secciones s on s.id = r.seccion_id
      where s.app = 'inmobiliaria' and s.nombre = 'inmuebles' and r.datos->>'publicada' = 'Sí'
        and r.datos->>'estado' = 'Disponible' and not r.datos ? 'borrado' and not r.datos ? 'ejemplo'), '[]'::jsonb))
$$;
