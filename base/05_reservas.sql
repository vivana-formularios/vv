-- El cliente reserva su visita con un enlace personal. No ve ni escribe datos personales: el enlace ya sabe quién es y qué casa.
create table if not exists vv_privado.enlaces (
  codigo text primary key,
  interesado bigint not null,
  inmueble bigint not null,
  visita bigint,
  cambios int not null default 0,
  creado timestamptz not null default now(),
  caduca timestamptz not null default now() + interval '15 days'
);
alter table vv_privado.enlaces enable row level security;
revoke all on vv_privado.enlaces from public, anon, authenticated;

-- Una franja escrita a mano («17-20») en dos horas. Si no se entiende, la de siempre.
create or replace function vv.franja(p text, p_def text) returns int[]
language sql immutable set search_path to '' as $$
  select array[m[1]::int, least(m[2]::int, 24)] from regexp_match(
    case when p ~ '\d{1,2}\D+\d{1,2}' then p else p_def end, '(\d{1,2})\D+(\d{1,2})') m
$$;

-- Los mismos huecos que enseña la app: diez días, una visita por hora, sin las horas ya pasadas de hoy.
create or replace function vv.huecos_libres(p_salvo bigint default null) returns table(fecha text, hora text)
language sql stable set search_path to '' as $$
  with ahora as (select now() at time zone 'Europe/Madrid' t),
  aj as (select coalesce((select r.datos from vv.registros r join vv.secciones s on s.id = r.seccion_id
         where s.app = 'inmobiliaria' and s.nombre = 'ajustes' and not r.datos ? 'borrado' order by r.id limit 1), '{}'::jsonb) d),
  dias as (select a.t, (a.t::date + k) f, case when extract(dow from a.t::date + k) in (0, 6)
             then vv.franja(aj.d->>'finde', '10-19') else vv.franja(aj.d->>'tarde', '17-20') end fr
           from ahora a, aj, generate_series(0, 9) k)
  select to_char(d.f, 'YYYY-MM-DD'), lpad(h::text, 2, '0') || ':00'
  from dias d, generate_series(d.fr[1], d.fr[2] - 1) h
  where (d.f > d.t::date or h > extract(hour from d.t))
    and not exists (select 1 from vv.registros r join vv.secciones s on s.id = r.seccion_id
      where s.app = 'inmobiliaria' and s.nombre = 'visitas' and not r.datos ? 'borrado' and r.id is distinct from p_salvo
        and r.datos->>'estado' = 'Pendiente' and r.datos->>'fecha' = to_char(d.f, 'YYYY-MM-DD')
        and r.datos->>'hora' = lpad(h::text, 2, '0') || ':00')
  order by 1, 2
$$;

create or replace function vv.ficha(p_id bigint, p_seccion text) returns jsonb
language sql stable set search_path to '' as $$
  select r.datos from vv.registros r join vv.secciones s on s.id = r.seccion_id
  where r.id = p_id and s.app = 'inmobiliaria' and s.nombre = p_seccion and not r.datos ? 'borrado'
$$;

-- Desde la app: crea el enlace de una persona para una casa, o devuelve el que ya tenía.
create or replace function public.vv_inmo_enlace(p_interesado text, p_inmueble text) returns text
language plpgsql security definer set search_path to '' as $$
declare v text;
begin
  if not vv.es_dueno() then raise exception 'sin_acceso' using errcode = '42501'; end if;
  if vv.ficha(p_interesado::bigint, 'interesados') is null or vv.ficha(p_inmueble::bigint, 'inmuebles') is null then raise exception 'registro_desconocido'; end if;
  update vv_privado.enlaces e set caduca = now() + interval '15 days'
    where e.codigo = (select x.codigo from vv_privado.enlaces x where x.interesado = p_interesado::bigint and x.inmueble = p_inmueble::bigint
      and x.caduca > now() and (x.visita is null or vv.ficha(x.visita, 'visitas')->>'estado' = 'Pendiente') order by x.creado desc limit 1)
    returning e.codigo into v;
  if v is null then
    v := left(replace(gen_random_uuid()::text, '-', ''), 20);
    insert into vv_privado.enlaces (codigo, interesado, inmueble) values (v, p_interesado::bigint, p_inmueble::bigint);
  end if;
  return v;
end $$;

-- Lo único que ve el cliente: su casa, los huecos y su visita. Ni dirección, ni nombres, ni notas.
create or replace function public.vv_reserva_ver(p_codigo text) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare e vv_privado.enlaces; c jsonb; v jsonb; v_ahora text := to_char(now() at time zone 'Europe/Madrid', 'YYYY-MM-DD HH24:MI');
begin
  select * into e from vv_privado.enlaces x where x.codigo = p_codigo;
  if e.codigo is null then return jsonb_build_object('estado', 'caducado'); end if;
  if e.visita is not null then
    v := vv.ficha(e.visita, 'visitas');
    if v->>'estado' is distinct from 'Pendiente' then v := null;
    elsif (v->>'fecha') || ' ' || (v->>'hora') <= v_ahora then return jsonb_build_object('estado', 'caducado'); end if;
  end if;
  c := vv.ficha(e.inmueble, 'inmuebles');
  if vv.ficha(e.interesado, 'interesados') is null or c is null or (v is null and (e.caduca < now() or c->>'estado' <> 'Disponible')) then return jsonb_build_object('estado', 'caducado'); end if;
  return jsonb_build_object('estado', case when v is null then 'libre' else 'reservada' end,
    'casa', jsonb_strip_nulls(jsonb_build_object('tipo', c->'tipo', 'zona', c->'zona', 'precio', c->'precio', 'hab', c->'hab', 'banos', c->'banos', 'm2', c->'m2', 'extras', c->'extras', 'portada', c->'portada')),
    'visita', case when v is not null then jsonb_build_object('fecha', v->'fecha', 'hora', v->'hora') end,
    'cambiar', v is null or e.cambios < 3,
    'huecos', coalesce((select jsonb_agg(jsonb_build_array(h.fecha, h.horas) order by h.fecha) from
      (select l.fecha, jsonb_agg(l.hora order by l.hora) horas from vv.huecos_libres(e.visita) l group by l.fecha) h), '[]'::jsonb));
end $$;

create or replace function public.vv_reserva_hacer(p_codigo text, p_fecha text, p_hora text) returns text
language plpgsql security definer set search_path to '' as $$
declare e vv_privado.enlaces; v_ver jsonb; v_id bigint; i jsonb;
begin
  perform pg_advisory_xact_lock(7732);
  select * into e from vv_privado.enlaces x where x.codigo = p_codigo for update;
  v_ver := public.vv_reserva_ver(p_codigo);
  if v_ver->>'estado' = 'caducado' then return 'caducado'; end if;
  if not (v_ver->>'cambiar')::boolean then return 'sin_cambios'; end if;
  if not exists (select 1 from vv.huecos_libres(e.visita) l where l.fecha = p_fecha and l.hora = p_hora) then return 'ocupado'; end if;
  if v_ver->>'estado' = 'reservada' then
    update vv.registros set datos = datos || jsonb_build_object('fecha', p_fecha, 'hora', p_hora, 'via', 'cliente') where id = e.visita;
    update vv_privado.enlaces set cambios = cambios + 1 where codigo = e.codigo;
    return 'ok';
  end if;
  insert into vv.registros (seccion_id, datos) select s.id, jsonb_build_object('estado', 'Pendiente', 'interesado', e.interesado::text,
      'inmueble', e.inmueble::text, 'fecha', p_fecha, 'hora', p_hora, 'via', 'cliente')
    from vv.secciones s where s.app = 'inmobiliaria' and s.nombre = 'visitas' returning id into v_id;
  update vv_privado.enlaces set visita = v_id where codigo = e.codigo;
  i := vv.ficha(e.interesado, 'interesados');
  if i->>'estado' in ('Nuevo', 'Contactado') then
    update vv.registros set datos = datos || jsonb_build_object('estado', 'Visita', 'proximo', to_char(p_fecha::date + 1, 'YYYY-MM-DD')) where id = e.interesado;
  end if;
  return 'ok';
end $$;

revoke all on function vv.franja(text, text), vv.huecos_libres(bigint), vv.ficha(bigint, text) from public, anon, authenticated;
revoke all on function public.vv_inmo_enlace(text, text), public.vv_reserva_ver(text), public.vv_reserva_hacer(text, text, text) from public, anon, authenticated;
grant execute on function public.vv_inmo_enlace(text, text) to authenticated;
grant execute on function public.vv_reserva_ver(text), public.vv_reserva_hacer(text, text, text) to anon;
