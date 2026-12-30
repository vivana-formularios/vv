-- Dos personas con acceso. Los reportes de una son peticiones (esperan visto bueno) y los de la otra, órdenes.
-- El papel lo decide la base por la cuenta con la que se entra, nunca la pantalla. Los correos no van aquí.
create table if not exists vv_privado.usuarios (
  correo text primary key check (correo = lower(trim(correo)) and correo <> ''),
  nombre text not null,
  papel text not null check (papel in ('orden', 'peticion')),
  creado timestamptz not null default now()
);
alter table vv_privado.usuarios enable row level security;
revoke all on vv_privado.usuarios from public, anon, authenticated;

-- Las personas (correo, nombre y papel) se dan de alta directamente en la base, antes de cambiar vv.es_dueno().

create or replace function vv.es_dueno() returns boolean
language sql stable security definer set search_path to '' as $$
  select exists (select 1 from vv_privado.usuarios u where u.correo = lower(auth.jwt() ->> 'email'))
$$;

create or replace function public.vv_inmo_yo() returns jsonb
language sql stable security definer set search_path to '' as $$
  select jsonb_build_object('nombre', u.nombre, 'papel', u.papel)
  from vv_privado.usuarios u where u.correo = lower(auth.jwt() ->> 'email')
$$;
revoke all on function public.vv_inmo_yo() from public, anon, authenticated;
grant execute on function public.vv_inmo_yo() to authenticated;

-- Firma cada reporte y cuida los estados. Sin cuenta en la petición (Claude), no interviene.
create or replace function vv.firmar_reporte() returns trigger
language plpgsql security definer set search_path to '' as $$
declare v_nombre text; v_papel text; v_estado text;
begin
  if nullif(auth.jwt() ->> 'email', '') is null then return new; end if;
  if not exists (select 1 from vv.secciones s where s.app = 'inmobiliaria' and s.nombre = 'correcciones'
      and s.id in (new.seccion_id, case when tg_op = 'UPDATE' then old.seccion_id end)) then return new; end if;
  select u.nombre, u.papel into v_nombre, v_papel from vv_privado.usuarios u where u.correo = lower(auth.jwt() ->> 'email');
  if v_papel is null then raise exception 'sin_acceso' using errcode = '42501'; end if;
  if tg_op = 'INSERT' then
    new.datos := (new.datos - 'respuesta' - 'arreglado' - 'resuelto' - 'aprobado') || jsonb_build_object('autor', v_nombre, 'papel', v_papel,
      'estado', case v_papel when 'orden' then 'Pendiente' else 'Por aprobar' end);
    return new;
  end if;
  if v_papel = 'orden' then
    new.datos := (new.datos - 'autor' - 'papel') || jsonb_strip_nulls(jsonb_build_object('autor', old.datos->'autor', 'papel', old.datos->'papel'));
    return new;
  end if;
  -- Quien pide solo puede borrar, reabrir o dar por visto lo suyo; lo reabierto vuelve a esperar visto bueno.
  if old.datos->>'papel' is distinct from 'peticion' or new.seccion_id <> old.seccion_id then
    raise exception 'solo_quien_lo_mando' using errcode = '42501';
  end if;
  v_estado := new.datos->>'estado';
  if v_estado is null or v_estado not in ('Por aprobar', 'Pendiente', 'Revisado', 'Resuelto', 'Descartado') then v_estado := old.datos->>'estado'; end if;
  if v_estado in ('Pendiente', 'Revisado') and old.datos->>'estado' not in ('Pendiente', 'Revisado') then v_estado := 'Por aprobar'; end if;
  new.datos := (old.datos - 'borrado') || jsonb_build_object('estado', v_estado)
    || case when new.datos ? 'borrado' then jsonb_build_object('borrado', new.datos->'borrado') else '{}'::jsonb end;
  return new;
end $$;
revoke all on function vv.firmar_reporte() from public, anon, authenticated;
drop trigger if exists t_firmar_reporte on vv.registros;
create trigger t_firmar_reporte before insert or update on vv.registros for each row execute function vv.firmar_reporte();

-- Lo que Claude puede hacer ya: órdenes y peticiones con visto bueno.
create or replace function vv.reportes_pendientes() returns jsonb
language sql stable security invoker set search_path to '' as $$
  select coalesce(jsonb_agg((r.datos - 'captura' - 'minis') || jsonb_build_object('id', r.id, 'creado', r.creado,
    'imagenes', case jsonb_typeof(r.datos->'captura') when 'array' then jsonb_array_length(r.datos->'captura') when 'string' then 1 else 0 end) order by r.creado), '[]'::jsonb)
  from vv.registros r join vv.secciones s on s.id = r.seccion_id
  where s.app = 'inmobiliaria' and s.nombre = 'correcciones' and not r.datos ? 'borrado'
    and r.datos->>'estado' in ('Pendiente', 'Revisado');
$$;

-- Lo que NO se hace todavía: se enseña en el chat a quien da las órdenes y se espera su visto bueno.
create or replace function vv.peticiones_por_aprobar() returns jsonb
language sql stable security invoker set search_path to '' as $$
  select coalesce(jsonb_agg((r.datos - 'captura' - 'minis') || jsonb_build_object('id', r.id, 'creado', r.creado,
    'imagenes', case jsonb_typeof(r.datos->'captura') when 'array' then jsonb_array_length(r.datos->'captura') when 'string' then 1 else 0 end) order by r.creado), '[]'::jsonb)
  from vv.registros r join vv.secciones s on s.id = r.seccion_id
  where s.app = 'inmobiliaria' and s.nombre = 'correcciones' and not r.datos ? 'borrado'
    and r.datos->>'estado' = 'Por aprobar';
$$;

-- La respuesta. Si es que no, hay que decir por qué: quien lo pidió lo lee en el reporte.
create or replace function vv.decidir_peticion(p_id bigint, p_si boolean, p_nota text default null) returns boolean
language plpgsql volatile security invoker set search_path to '' as $$
begin
  if p_si is null then raise exception 'falta la decisión'; end if;
  if not p_si and nullif(trim(p_nota), '') is null then raise exception 'falta el motivo'; end if;
  update vv.registros r set datos = r.datos || case when p_si
      then jsonb_strip_nulls(jsonb_build_object('estado', 'Pendiente', 'aprobado', to_char(now() at time zone 'Europe/Madrid', 'YYYY-MM-DD'), 'nota', nullif(trim(p_nota), '')))
      else jsonb_build_object('estado', 'Descartado', 'respuesta', p_nota) end
    from vv.secciones s where s.id = r.seccion_id and s.app = 'inmobiliaria' and s.nombre = 'correcciones'
      and r.id = p_id and r.datos->>'estado' = 'Por aprobar' and not r.datos ? 'borrado';
  return found;
end $$;

-- No se puede cerrar lo que aún no tiene visto bueno.
create or replace function vv.cerrar_reporte(p_id bigint, p_respuesta text, p_version text) returns boolean
language plpgsql volatile security invoker set search_path to '' as $$
begin
  if nullif(trim(p_respuesta), '') is null or p_version !~ '^V\d+\.\d{2}$' then raise exception 'faltan la respuesta o la versión'; end if;
  update vv.registros r set datos = r.datos || jsonb_build_object('estado', 'Resuelto', 'respuesta', p_respuesta,
      'arreglado', p_version, 'resuelto', to_char(now() at time zone 'Europe/Madrid', 'YYYY-MM-DD'))
    from vv.secciones s where s.id = r.seccion_id and s.app = 'inmobiliaria' and s.nombre = 'correcciones' and r.id = p_id
      and r.datos->>'estado' in ('Pendiente', 'Revisado');
  return found;
end $$;
revoke all on function vv.reportes_pendientes(), vv.peticiones_por_aprobar(), vv.decidir_peticion(bigint, boolean, text), vv.cerrar_reporte(bigint, text, text) from public, anon, authenticated;
