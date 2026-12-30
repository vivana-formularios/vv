-- App inmobiliaria: secciones y funciones que usa la web.
insert into vv.secciones (app, nombre, tipo, orden)
select 'inmobiliaria', n, 'registros', o
from (values ('interesados',1),('inmuebles',2),('visitas',3),('propietarios',4),('dinero',5),('ajustes',6),('correcciones',7)) as t(n,o)
where not exists (select 1 from vv.secciones s where s.app = 'inmobiliaria' and s.nombre = t.n);

insert into vv_privado.ajustes (clave, valor, nota) values
  ('inmo_formulario_activo', 'no', 'Poner «si» solo con aviso de privacidad y copias de seguridad listos.'),
  ('inmo_aviso_privacidad', null, 'Texto legal que ve quien rellena el formulario. Sin él, el formulario no se abre.')
on conflict (clave) do nothing;

-- Todo lo de la app en una llamada. Lo borrado hace más de 30 días se elimina de verdad.
create or replace function public.vv_inmo_cargar() returns jsonb
language plpgsql volatile security invoker set search_path to '' as $$
begin
  if not vv.es_dueno() then raise exception 'sin_acceso' using errcode = '42501'; end if;
  delete from vv.registros r using vv.secciones s
   where s.id = r.seccion_id and s.app = 'inmobiliaria'
     and case when r.datos->>'borrado' ~ '^\d{4}-\d{2}-\d{2}$'
              then (r.datos->>'borrado')::date < current_date - 30 else false end;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', r.id::text, 's', s.nombre, 'd', r.datos) order by r.id)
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
    update vv.registros set datos = p_datos where id = p_id::bigint and seccion_id = v_sec returning id into v_id;
    if v_id is null then raise exception 'registro_desconocido'; end if;
  end if;
  return v_id::text;
end $$;

-- Lo único que ve la página pública: casas marcadas como publicadas, con campos contados.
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
        and r.datos->>'estado' = 'Disponible' and not r.datos ? 'borrado'), '[]'::jsonb))
$$;

-- Entrada desde el formulario. Solo campos conocidos, recortados, y con tope por hora.
create or replace function public.vv_inmo_entrada(p jsonb) returns text
language plpgsql volatile security definer set search_path to '' as $$
declare v_sec bigint; v_nombre text; v_d jsonb := '{}'::jsonb; v_k text; v_claves text[];
begin
  if not (public.vv_inmo_publico()->>'activo')::boolean then return 'cerrado'; end if;
  if coalesce(p->>'web', '') <> '' then return 'ok'; end if; -- campo trampa para robots
  if coalesce(p->>'acepta', '') <> 'Sí' then return 'falta_aviso'; end if;
  if coalesce(trim(p->>'nombre'), '') = '' or length(regexp_replace(coalesce(p->>'telefono', ''), '\D', '', 'g')) not between 9 and 15 then
    return 'faltan_datos';
  end if;
  v_nombre := case when p->>'modo' = 'vender' then 'propietarios' else 'interesados' end;
  select id into v_sec from vv.secciones where app = 'inmobiliaria' and nombre = v_nombre;
  perform pg_advisory_xact_lock(7731);
  if (select count(*) from vv.registros r join vv.secciones s on s.id = r.seccion_id
      where s.app = 'inmobiliaria' and r.datos->>'via' = 'formulario' and r.creado > now() - interval '1 hour') >= 60 then
    return 'espera';
  end if;
  v_claves := case when v_nombre = 'propietarios'
    then array['nombre','telefono','zona','tipo','m2','hab','importe','plazo','anunciada','exclusiva','notas']
    else array['nombre','telefono','zonas','tipo','presupuesto','hab','financiacion','plazo','inmueble','notas'] end;
  foreach v_k in array v_claves loop
    if nullif(trim(p->>v_k), '') is not null then
      v_d := v_d || jsonb_build_object(v_k, left(trim(p->>v_k), case when v_k = 'notas' then 1000 else 120 end));
    end if;
  end loop;
  v_d := v_d || jsonb_build_object('estado', 'Nuevo', 'canal', 'Web', 'via', 'formulario', 'origen', 'Propio',
    'avisos', case when p->>'avisos' = 'Sí' then 'Sí' else 'No' end,
    'aviso_aceptado', to_char(now() at time zone 'Europe/Madrid', 'YYYY-MM-DD HH24:MI'),
    'fecha', to_char(now() at time zone 'Europe/Madrid', 'YYYY-MM-DD'));
  insert into vv.registros (seccion_id, datos) values (v_sec, v_d);
  return 'ok';
end $$;

revoke all on function public.vv_inmo_cargar(), public.vv_inmo_guardar(text, text, jsonb),
  public.vv_inmo_publico(), public.vv_inmo_entrada(jsonb) from public, anon, authenticated;
grant execute on function public.vv_inmo_cargar(), public.vv_inmo_guardar(text, text, jsonb) to authenticated;
grant execute on function public.vv_inmo_publico(), public.vv_inmo_entrada(jsonb) to anon, authenticated;
