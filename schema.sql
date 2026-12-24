-- ============================================================================
-- MI ARTISTA VIRTUAL — Esquema de servidor (Supabase / PostgreSQL)
-- © 2026 Héctor Valencia
-- ----------------------------------------------------------------------------
-- Proyecto Supabase SEPARADO para esta app (no reutilizar el de ConsentiDogs
-- ni el de VIVE TAMAULIPAS RP). Pegar completo en Supabase > SQL Editor > Run.
-- Es re-ejecutable: usa IF NOT EXISTS y DROP POLICY IF EXISTS.
--
-- Reglas de seguridad de este esquema:
--   * RLS activado en TODAS las tablas.
--   * Cada usuario lee/escribe solo lo suyo (auth.uid()).
--   * El público (anon) solo LEE lo publicado/aprobado; nunca escribe.
--   * Créditos, plan, puntos, pagos y licencias NO los puede escribir el
--     cliente: solo el servidor (service_role / Edge Functions) tras un
--     pago verificado. Así nadie se regala créditos desde el navegador.
--   * La llave que va en la app es la publishable/anon. La service_role
--     JAMÁS va en el cliente.
-- ============================================================================

create extension if not exists pgcrypto;

-- ----------------------------------------------------------------------------
-- Utilidades
-- ----------------------------------------------------------------------------
create or replace function public.set_actualizado_en()
returns trigger
language plpgsql
as $$
begin
  new.actualizado_en := now();
  return new;
end;
$$;

-- Semana (lunes) de una fecha, para votos y ranking semanal.
create or replace function public.semana_de(f timestamptz default now())
returns date
language sql
immutable
as $$
  select (date_trunc('week', f at time zone 'America/Monterrey'))::date;
$$;

-- ============================================================================
-- 1) PERFILES  (1 fila por usuario de Supabase Auth)
--    OJO: aquí NO van plan/créditos/puntos (eso vive en creditos_usuario,
--    que el cliente no puede escribir).
-- ============================================================================
create table if not exists public.perfiles (
  id            uuid primary key references auth.users(id) on delete cascade,
  nombre        text not null default '' check (char_length(nombre) <= 80),
  avatar        text not null default '🎤' check (char_length(avatar) <= 8),
  ciudad        text not null default '' check (char_length(ciudad) <= 80),
  codigo_invite text unique check (codigo_invite is null or char_length(codigo_invite) <= 24),
  es_admin      boolean not null default false,  -- solo lo cambia el servidor
  creado_en     timestamptz not null default now(),
  actualizado_en timestamptz not null default now()
);

-- Créditos / plan / puntos: lectura del dueño, escritura SOLO servidor.
create table if not exists public.creditos_usuario (
  usuario_id    uuid primary key references public.perfiles(id) on delete cascade,
  plan          text not null default 'gratis'
                check (plan in ('gratis','basico','pro','premium','fundador')),
  cred_preview  integer not null default 1 check (cred_preview >= 0),
  cred_bases    integer not null default 0 check (cred_bases >= 0),
  cred_full     integer not null default 0 check (cred_full >= 0),
  puntos        bigint  not null default 0 check (puntos >= 0),
  sellos        integer not null default 0 check (sellos >= 0),
  plan_vence_en timestamptz,
  actualizado_en timestamptz not null default now()
);

-- Al registrarse un usuario se crean su perfil y sus créditos gratis.
create or replace function public.crear_perfil_nuevo_usuario()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.perfiles (id, nombre)
  values (new.id, coalesce(new.raw_user_meta_data ->> 'nombre', ''))
  on conflict (id) do nothing;
  insert into public.creditos_usuario (usuario_id)
  values (new.id)
  on conflict (usuario_id) do nothing;
  return new;
end;
$$;

drop trigger if exists trg_nuevo_usuario on auth.users;
create trigger trg_nuevo_usuario
  after insert on auth.users
  for each row execute function public.crear_perfil_nuevo_usuario();

-- ¿El usuario actual es admin? (para moderación de radio/reportes)
create or replace function public.es_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce((select p.es_admin from public.perfiles p where p.id = auth.uid()), false);
$$;

-- ============================================================================
-- 2) ARTISTAS virtuales de cada usuario
-- ============================================================================
create table if not exists public.artistas (
  id            uuid primary key default gen_random_uuid(),
  dueno_id      uuid not null references public.perfiles(id) on delete cascade,
  cliente_uuid  uuid,  -- id local de la app, para sincronizar sin duplicar
  nombre        text not null default '' check (char_length(nombre) <= 80),
  genero        text not null default 'Banda' check (char_length(genero) <= 40),
  personalidad  text not null default '' check (char_length(personalidad) <= 120),
  estilo        text not null default 'Neón' check (char_length(estilo) <= 40),
  color         text not null default '#ff2e88' check (color ~ '^#[0-9a-fA-F]{6}$'),
  foto_url      text check (foto_url is null or char_length(foto_url) <= 500),
  es_principal  boolean not null default true,
  creado_en     timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  unique (dueno_id, cliente_uuid)
);
create index if not exists idx_artistas_dueno on public.artistas(dueno_id);

-- ============================================================================
-- 3) CANCIONES (biblioteca; metadatos + letra; audio en Storage)
-- ============================================================================
create table if not exists public.canciones (
  id            uuid primary key default gen_random_uuid(),
  dueno_id      uuid not null references public.perfiles(id) on delete cascade,
  artista_id    uuid references public.artistas(id) on delete set null,
  cliente_uuid  uuid,
  titulo        text not null default 'Sin título' check (char_length(titulo) <= 140),
  genero        text not null default '' check (char_length(genero) <= 40),
  ocasion       text not null default '' check (char_length(ocasion) <= 60),
  letra         text not null default '' check (char_length(letra) <= 20000),
  dedicatoria   text not null default '' check (char_length(dedicatoria) <= 300),
  estado        text not null default 'borrador'
                check (estado in ('borrador','publicada','oculta','eliminada')),
  audio_path    text check (audio_path is null or char_length(audio_path) <= 500),
  portada_url   text check (portada_url is null or char_length(portada_url) <= 500),
  duracion_seg  integer check (duracion_seg is null or duracion_seg between 0 and 3600),
  huella        text check (huella is null or char_length(huella) <= 128), -- certificado
  es_duo        boolean not null default false,
  duo_con_id    uuid references public.perfiles(id) on delete set null,
  reproducciones bigint not null default 0 check (reproducciones >= 0), -- lo mueve el servidor/RPC
  creado_en     timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  publicado_en  timestamptz,
  unique (dueno_id, cliente_uuid)
);
create index if not exists idx_canciones_dueno on public.canciones(dueno_id, creado_en desc);
create index if not exists idx_canciones_publicas
  on public.canciones(estado, publicado_en desc) where estado = 'publicada';

-- ============================================================================
-- 4) PERMISOS DE VOZ (declaración de derechos; revocable)
--    El audio de la voz va al bucket PRIVADO 'voces-privadas', nunca público.
-- ============================================================================
create table if not exists public.permisos_voz (
  id              uuid primary key default gen_random_uuid(),
  dueno_id        uuid not null references public.perfiles(id) on delete cascade,
  cliente_uuid    uuid,
  alcance_privado boolean not null default true,
  alcance_publicar boolean not null default false,
  alcance_vender  boolean not null default false,
  alcance_duos    boolean not null default false,
  declaracion     text not null default '' check (char_length(declaracion) <= 2000),
  declaracion_hash text check (declaracion_hash is null or char_length(declaracion_hash) <= 128),
  audio_path      text check (audio_path is null or char_length(audio_path) <= 500),
  activo          boolean not null default true,
  revocado_en     timestamptz,
  creado_en       timestamptz not null default now(),
  actualizado_en  timestamptz not null default now(),
  unique (dueno_id, cliente_uuid),
  check (activo or revocado_en is not null)
);
create index if not exists idx_permisos_voz_dueno on public.permisos_voz(dueno_id, activo);

-- ============================================================================
-- 5) SALAS (karaoke / fiesta) y sus miembros
-- ============================================================================
create table if not exists public.salas (
  id            uuid primary key default gen_random_uuid(),
  dueno_id      uuid not null references public.perfiles(id) on delete cascade,
  cliente_uuid  uuid,
  nombre        text not null default 'Mi sala' check (char_length(nombre) <= 80),
  codigo        text not null unique check (char_length(codigo) between 4 and 16),
  es_publica    boolean not null default false,
  activa        boolean not null default true,
  creado_en     timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  unique (dueno_id, cliente_uuid)
);

create table if not exists public.sala_miembros (
  sala_id     uuid not null references public.salas(id) on delete cascade,
  usuario_id  uuid not null references public.perfiles(id) on delete cascade,
  rol         text not null default 'invitado' check (rol in ('anfitrion','invitado')),
  unido_en    timestamptz not null default now(),
  primary key (sala_id, usuario_id)
);
create index if not exists idx_sala_miembros_usuario on public.sala_miembros(usuario_id);

-- Helper anti-recursión para las políticas de salas/miembros.
create or replace function public.es_miembro_sala(p_sala uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.sala_miembros m
    where m.sala_id = p_sala and m.usuario_id = auth.uid()
  ) or exists (
    select 1 from public.salas s
    where s.id = p_sala and s.dueno_id = auth.uid()
  );
$$;

-- ============================================================================
-- 6) VOTOS (1 por usuario, canción y semana) y RANKING
-- ============================================================================
create table if not exists public.votos (
  id          uuid primary key default gen_random_uuid(),
  votante_id  uuid not null references public.perfiles(id) on delete cascade,
  cancion_id  uuid not null references public.canciones(id) on delete cascade,
  semana      date not null default public.semana_de(),
  creado_en   timestamptz not null default now(),
  unique (votante_id, cancion_id, semana)
);
create index if not exists idx_votos_semana on public.votos(semana, cancion_id);

-- Foto semanal del ranking: la escribe SOLO el servidor (cierre de semana).
create table if not exists public.ranking_semanal (
  semana      date not null,
  posicion    integer not null check (posicion > 0),
  cancion_id  uuid not null references public.canciones(id) on delete cascade,
  dueno_id    uuid not null references public.perfiles(id) on delete cascade,
  votos       integer not null default 0 check (votos >= 0),
  creado_en   timestamptz not null default now(),
  primary key (semana, posicion),
  unique (semana, cancion_id)
);

-- ============================================================================
-- 7) RADIO TAMPICO (publicaciones; público lee solo lo aprobado)
-- ============================================================================
create table if not exists public.radio_publicaciones (
  id            uuid primary key default gen_random_uuid(),
  dueno_id      uuid not null references public.perfiles(id) on delete cascade,
  cancion_id    uuid not null references public.canciones(id) on delete cascade,
  cliente_uuid  uuid,
  mensaje       text not null default '' check (char_length(mensaje) <= 280),
  estado        text not null default 'pendiente'
                check (estado in ('pendiente','aprobada','rechazada','retirada')),
  creado_en     timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  unique (dueno_id, cliente_uuid)
);
create index if not exists idx_radio_estado on public.radio_publicaciones(estado, creado_en desc);

-- ============================================================================
-- 8) LICENCIAS (venta de canciones; las crea SOLO el servidor tras el pago)
-- ============================================================================
create table if not exists public.licencias (
  id            uuid primary key default gen_random_uuid(),
  cancion_id    uuid not null references public.canciones(id) on delete restrict,
  vendedor_id   uuid not null references public.perfiles(id) on delete restrict,
  comprador_id  uuid not null references public.perfiles(id) on delete restrict,
  tipo          text not null default 'personal'
                check (tipo in ('personal','comercial','exclusiva')),
  precio_centavos integer not null check (precio_centavos >= 0),
  moneda        text not null default 'MXN' check (char_length(moneda) = 3),
  pedido_id     uuid,  -- FK se agrega abajo (pedidos se crea después)
  certificado   text check (certificado is null or char_length(certificado) <= 2000),
  creado_en     timestamptz not null default now(),
  check (vendedor_id <> comprador_id)
);
create index if not exists idx_licencias_comprador on public.licencias(comprador_id);
create index if not exists idx_licencias_vendedor on public.licencias(vendedor_id);

-- ============================================================================
-- 9) PEDIDOS y PAGOS (el cliente crea el pedido 'pendiente'; el estado
--    'pagado' solo lo pone el servidor con el webhook de la pasarela)
-- ============================================================================
create table if not exists public.pedidos (
  id            uuid primary key default gen_random_uuid(),
  comprador_id  uuid not null references public.perfiles(id) on delete restrict,
  cliente_uuid  uuid,
  concepto      text not null check (concepto in ('plan','creditos','licencia','serenata','otro')),
  detalle       jsonb not null default '{}'::jsonb,
  monto_centavos integer not null check (monto_centavos >= 0),
  moneda        text not null default 'MXN' check (char_length(moneda) = 3),
  estado        text not null default 'pendiente'
                check (estado in ('pendiente','pagado','cancelado','reembolsado','fallido')),
  creado_en     timestamptz not null default now(),
  actualizado_en timestamptz not null default now(),
  unique (comprador_id, cliente_uuid)
);
create index if not exists idx_pedidos_comprador on public.pedidos(comprador_id, creado_en desc);

alter table public.licencias
  drop constraint if exists licencias_pedido_fk;
alter table public.licencias
  add constraint licencias_pedido_fk
  foreign key (pedido_id) references public.pedidos(id) on delete set null;

create table if not exists public.pagos (
  id            uuid primary key default gen_random_uuid(),
  pedido_id     uuid not null references public.pedidos(id) on delete restrict,
  comprador_id  uuid not null references public.perfiles(id) on delete restrict,
  proveedor     text not null check (char_length(proveedor) <= 40), -- ej. 'mercadopago','stripe','play'
  referencia    text not null check (char_length(referencia) <= 200), -- id externo, NO datos de tarjeta
  monto_centavos integer not null check (monto_centavos >= 0),
  moneda        text not null default 'MXN' check (char_length(moneda) = 3),
  estado        text not null check (estado in ('aprobado','pendiente','rechazado','reembolsado')),
  creado_en     timestamptz not null default now(),
  unique (proveedor, referencia)
);
create index if not exists idx_pagos_comprador on public.pagos(comprador_id, creado_en desc);

-- ============================================================================
-- 10) MÉTRICAS (eventos de uso; el cliente solo inserta los suyos)
--     Sin datos personales: tipo de evento + detalle corto.
-- ============================================================================
create table if not exists public.metricas_eventos (
  id          bigint generated always as identity primary key,
  usuario_id  uuid references public.perfiles(id) on delete set null,
  tipo        text not null check (tipo in (
                'abrir_app','crear_cancion','publicar_cancion','escuchar',
                'votar','unirse_sala','crear_sala','compartir','ver_planes',
                'iniciar_pago','otro')),
  detalle     jsonb not null default '{}'::jsonb,
  creado_en   timestamptz not null default now()
);
create index if not exists idx_metricas_tipo_fecha on public.metricas_eventos(tipo, creado_en desc);
create index if not exists idx_metricas_usuario on public.metricas_eventos(usuario_id, creado_en desc);

-- Configuración pública de la app (interruptores; sin secretos).
create table if not exists public.config_app (
  clave         text primary key check (char_length(clave) <= 60),
  valor         jsonb not null default '{}'::jsonb,
  actualizado_en timestamptz not null default now()
);

-- ----------------------------------------------------------------------------
-- Triggers de actualizado_en
-- ----------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['perfiles','creditos_usuario','artistas','canciones',
                           'permisos_voz','salas','radio_publicaciones',
                           'pedidos','config_app']
  loop
    execute format('drop trigger if exists trg_actualizado on public.%I', t);
    execute format(
      'create trigger trg_actualizado before update on public.%I
       for each row execute function public.set_actualizado_en()', t);
  end loop;
end;
$$;

-- Un perfil no puede volverse admin a sí mismo desde el cliente.
create or replace function public.proteger_es_admin()
returns trigger
language plpgsql
as $$
begin
  if new.es_admin is distinct from old.es_admin
     and coalesce(current_setting('request.jwt.claim.role', true), '') <> 'service_role'
     and current_user not in ('postgres','supabase_admin') then
    new.es_admin := old.es_admin;
  end if;
  return new;
end;
$$;
drop trigger if exists trg_proteger_admin on public.perfiles;
create trigger trg_proteger_admin
  before update on public.perfiles
  for each row execute function public.proteger_es_admin();

-- El contador de reproducciones solo lo mueve la RPC registrar_escucha().
create or replace function public.proteger_reproducciones()
returns trigger
language plpgsql
as $$
begin
  if new.reproducciones is distinct from old.reproducciones
     and coalesce(current_setting('mav.escucha', true), '') <> '1'
     and coalesce(current_setting('request.jwt.claim.role', true), '') <> 'service_role'
     and current_user not in ('postgres','supabase_admin') then
    new.reproducciones := old.reproducciones;
  end if;
  return new;
end;
$$;
drop trigger if exists trg_proteger_repro on public.canciones;
create trigger trg_proteger_repro
  before update on public.canciones
  for each row execute function public.proteger_reproducciones();

-- ============================================================================
-- RLS + POLÍTICAS
-- ============================================================================
alter table public.perfiles            enable row level security;
alter table public.creditos_usuario    enable row level security;
alter table public.artistas            enable row level security;
alter table public.canciones           enable row level security;
alter table public.permisos_voz        enable row level security;
alter table public.salas               enable row level security;
alter table public.sala_miembros       enable row level security;
alter table public.votos               enable row level security;
alter table public.ranking_semanal     enable row level security;
alter table public.radio_publicaciones enable row level security;
alter table public.licencias           enable row level security;
alter table public.pedidos             enable row level security;
alter table public.pagos               enable row level security;
alter table public.metricas_eventos    enable row level security;
alter table public.config_app          enable row level security;

-- ---- perfiles: el dueño ve/edita el suyo; nombres públicos para ranking ----
drop policy if exists perfiles_select_propio on public.perfiles;
create policy perfiles_select_propio on public.perfiles
  for select to authenticated using (id = auth.uid() or public.es_admin());
-- Nombre/avatar públicos se exponen SOLO por las vistas *_publicas/ranking/
-- radio (columnas seguras). La tabla perfiles no es legible por terceros:
-- así no se filtran codigo_invite ni ciudad. El correo vive en auth.users.
drop policy if exists perfiles_insert_propio on public.perfiles;
create policy perfiles_insert_propio on public.perfiles
  for insert to authenticated with check (id = auth.uid() and es_admin = false);
drop policy if exists perfiles_update_propio on public.perfiles;
create policy perfiles_update_propio on public.perfiles
  for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());
-- Sin DELETE desde el cliente (borrado de cuenta = proceso del servidor).

-- ---- creditos_usuario: solo lectura del dueño; escribe el servidor ----
drop policy if exists creditos_select_propio on public.creditos_usuario;
create policy creditos_select_propio on public.creditos_usuario
  for select to authenticated using (usuario_id = auth.uid() or public.es_admin());
-- (sin políticas de insert/update/delete: nadie desde el cliente)

-- ---- artistas: solo el dueño ----
drop policy if exists artistas_todo_propio on public.artistas;
create policy artistas_todo_propio on public.artistas
  for all to authenticated
  using (dueno_id = auth.uid())
  with check (dueno_id = auth.uid());

-- ---- canciones: dueño todo; público solo publicadas ----
drop policy if exists canciones_dueno on public.canciones;
create policy canciones_dueno on public.canciones
  for all to authenticated
  using (dueno_id = auth.uid() or public.es_admin())
  with check (dueno_id = auth.uid());
drop policy if exists canciones_publicas_select on public.canciones;
create policy canciones_publicas_select on public.canciones
  for select to anon, authenticated
  using (estado = 'publicada');

-- ---- permisos_voz: solo el dueño (nunca públicos) ----
drop policy if exists permisos_voz_propio on public.permisos_voz;
create policy permisos_voz_propio on public.permisos_voz
  for all to authenticated
  using (dueno_id = auth.uid())
  with check (dueno_id = auth.uid());

-- ---- salas: dueño todo; miembros leen; públicas activas se ven ----
drop policy if exists salas_dueno on public.salas;
create policy salas_dueno on public.salas
  for all to authenticated
  using (dueno_id = auth.uid())
  with check (dueno_id = auth.uid());
drop policy if exists salas_select_miembro_o_publica on public.salas;
create policy salas_select_miembro_o_publica on public.salas
  for select to authenticated
  using (public.es_miembro_sala(id) or (es_publica and activa));

-- ---- sala_miembros: miembros se ven; unirse por RPC; salir sí mismo ----
drop policy if exists miembros_select on public.sala_miembros;
create policy miembros_select on public.sala_miembros
  for select to authenticated using (public.es_miembro_sala(sala_id));
drop policy if exists miembros_salir on public.sala_miembros;
create policy miembros_salir on public.sala_miembros
  for delete to authenticated using (usuario_id = auth.uid());
-- (sin INSERT directo: unirse_sala(codigo) valida el código)

-- ---- votos: insertar el propio en canción publicada ajena; leer conteos ----
drop policy if exists votos_select on public.votos;
create policy votos_select on public.votos
  for select to authenticated using (votante_id = auth.uid() or public.es_admin());
-- Los conteos públicos salen de la vista ranking_actual, no de esta tabla.
drop policy if exists votos_insert_propio on public.votos;
create policy votos_insert_propio on public.votos
  for insert to authenticated
  with check (
    votante_id = auth.uid()
    and semana = public.semana_de()
    and exists (select 1 from public.canciones c
                where c.id = cancion_id and c.estado = 'publicada'
                  and c.dueno_id <> auth.uid())
  );
drop policy if exists votos_delete_propio on public.votos;
create policy votos_delete_propio on public.votos
  for delete to authenticated using (votante_id = auth.uid() and semana = public.semana_de());

-- ---- ranking_semanal: lectura pública; escribe el servidor ----
drop policy if exists ranking_select_publico on public.ranking_semanal;
create policy ranking_select_publico on public.ranking_semanal
  for select to anon, authenticated using (true);

-- ---- radio: público lo aprobado; dueño crea 'pendiente' y retira ----
drop policy if exists radio_select_publico on public.radio_publicaciones;
create policy radio_select_publico on public.radio_publicaciones
  for select to anon, authenticated using (estado = 'aprobada');
drop policy if exists radio_select_propio on public.radio_publicaciones;
create policy radio_select_propio on public.radio_publicaciones
  for select to authenticated using (dueno_id = auth.uid() or public.es_admin());
drop policy if exists radio_insert_propio on public.radio_publicaciones;
create policy radio_insert_propio on public.radio_publicaciones
  for insert to authenticated
  with check (
    dueno_id = auth.uid() and estado = 'pendiente'
    and exists (select 1 from public.canciones c
                where c.id = cancion_id and c.dueno_id = auth.uid()
                  and c.estado = 'publicada')
  );
drop policy if exists radio_update_propio on public.radio_publicaciones;
create policy radio_update_propio on public.radio_publicaciones
  for update to authenticated
  using (dueno_id = auth.uid() or public.es_admin())
  with check (
    public.es_admin()
    or (dueno_id = auth.uid() and estado in ('pendiente','retirada'))
  );
drop policy if exists radio_delete_propio on public.radio_publicaciones;
create policy radio_delete_propio on public.radio_publicaciones
  for delete to authenticated using (dueno_id = auth.uid());

-- ---- licencias: solo las partes leen; crea el servidor tras el pago ----
drop policy if exists licencias_select_partes on public.licencias;
create policy licencias_select_partes on public.licencias
  for select to authenticated
  using (comprador_id = auth.uid() or vendedor_id = auth.uid() or public.es_admin());

-- ---- pedidos: comprador crea 'pendiente', cancela lo pendiente ----
drop policy if exists pedidos_select_propio on public.pedidos;
create policy pedidos_select_propio on public.pedidos
  for select to authenticated using (comprador_id = auth.uid() or public.es_admin());
drop policy if exists pedidos_insert_propio on public.pedidos;
create policy pedidos_insert_propio on public.pedidos
  for insert to authenticated
  with check (comprador_id = auth.uid() and estado = 'pendiente');
drop policy if exists pedidos_cancelar_propio on public.pedidos;
create policy pedidos_cancelar_propio on public.pedidos
  for update to authenticated
  using (comprador_id = auth.uid() and estado = 'pendiente')
  with check (comprador_id = auth.uid() and estado in ('pendiente','cancelado'));

-- ---- pagos: solo lectura del comprador; escribe el servidor/webhook ----
drop policy if exists pagos_select_propio on public.pagos;
create policy pagos_select_propio on public.pagos
  for select to authenticated using (comprador_id = auth.uid() or public.es_admin());

-- ---- métricas: insertar evento propio; leer solo admin ----
drop policy if exists metricas_insert_propio on public.metricas_eventos;
create policy metricas_insert_propio on public.metricas_eventos
  for insert to authenticated
  with check (usuario_id = auth.uid() or usuario_id is null);
drop policy if exists metricas_select_admin on public.metricas_eventos;
create policy metricas_select_admin on public.metricas_eventos
  for select to authenticated using (public.es_admin());

-- ---- config_app: lectura pública; escribe el servidor ----
drop policy if exists config_select_publico on public.config_app;
create policy config_select_publico on public.config_app
  for select to anon, authenticated using (true);

-- ============================================================================
-- GRANTS (RLS decide filas; el grant decide si la tabla es alcanzable)
-- ============================================================================
revoke all on all tables in schema public from anon;
grant select on public.canciones, public.ranking_semanal,
  public.radio_publicaciones, public.config_app to anon;

grant select, insert, update, delete on
  public.perfiles, public.artistas, public.canciones, public.permisos_voz,
  public.salas, public.sala_miembros, public.votos, public.radio_publicaciones,
  public.pedidos to authenticated;
grant select on public.creditos_usuario, public.ranking_semanal,
  public.licencias, public.pagos, public.config_app to authenticated;
grant insert, select on public.metricas_eventos to authenticated;
grant usage, select on all sequences in schema public to authenticated;

-- ============================================================================
-- VISTAS públicas (solo columnas seguras; corren como dueño de la vista para
-- poder mostrar autor/artista sin abrir la tabla perfiles a terceros. Cada
-- vista filtra estado publicado/aprobado: revisar columnas antes de agregar.)
-- ============================================================================
create or replace view public.canciones_publicas
as
select c.id, c.titulo, c.genero, c.ocasion, c.dedicatoria, c.portada_url,
       c.duracion_seg, c.reproducciones, c.publicado_en, c.dueno_id,
       p.nombre as autor_nombre, p.avatar as autor_avatar,
       a.nombre as artista_nombre
from public.canciones c
join public.perfiles p on p.id = c.dueno_id
left join public.artistas a on a.id = c.artista_id
where c.estado = 'publicada';

create or replace view public.ranking_actual
as
select c.id as cancion_id, c.titulo, c.genero, c.portada_url,
       c.dueno_id, p.nombre as autor_nombre, p.avatar as autor_avatar,
       count(v.id)::integer as votos_semana,
       public.semana_de() as semana
from public.canciones c
join public.perfiles p on p.id = c.dueno_id
left join public.votos v
  on v.cancion_id = c.id and v.semana = public.semana_de()
where c.estado = 'publicada'
group by c.id, c.titulo, c.genero, c.portada_url, c.dueno_id, p.nombre, p.avatar
order by votos_semana desc, c.publicado_en desc nulls last;

create or replace view public.radio_actual
as
select r.id, r.mensaje, r.creado_en, r.cancion_id,
       c.titulo, c.genero, c.portada_url, c.duracion_seg,
       p.nombre as autor_nombre, p.avatar as autor_avatar
from public.radio_publicaciones r
join public.canciones c on c.id = r.cancion_id and c.estado = 'publicada'
join public.perfiles p on p.id = r.dueno_id
where r.estado = 'aprobada'
order by r.creado_en desc;

grant select on public.canciones_publicas, public.ranking_actual,
  public.radio_actual to anon, authenticated;

-- ============================================================================
-- RPCs (funciones que la app llama con supabase.rpc(...))
-- ============================================================================

-- Votar: valida sesión, canción publicada y no propia; 1 voto/semana.
create or replace function public.votar(p_cancion uuid)
returns table (votos_semana integer)
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null then
    raise exception 'Necesitas iniciar sesión para votar';
  end if;
  insert into public.votos (votante_id, cancion_id)
  select auth.uid(), c.id from public.canciones c
  where c.id = p_cancion and c.estado = 'publicada' and c.dueno_id <> auth.uid()
  on conflict (votante_id, cancion_id, semana) do nothing;
  if not found then
    raise exception 'Canción no disponible para votar';
  end if;
  return query
    select count(*)::integer from public.votos v
    where v.cancion_id = p_cancion and v.semana = public.semana_de();
end;
$$;

-- Unirse a una sala con su código (no expone salas privadas).
create or replace function public.unirse_sala(p_codigo text)
returns table (sala_id uuid, nombre text)
language plpgsql
security definer
set search_path = public
as $$
declare v_sala public.salas%rowtype;
begin
  if auth.uid() is null then
    raise exception 'Necesitas iniciar sesión para unirte a una sala';
  end if;
  select * into v_sala from public.salas s
  where upper(s.codigo) = upper(trim(p_codigo)) and s.activa
  limit 1;
  if not found then
    raise exception 'Código de sala no válido';
  end if;
  insert into public.sala_miembros (sala_id, usuario_id, rol)
  values (v_sala.id, auth.uid(),
          case when v_sala.dueno_id = auth.uid() then 'anfitrion' else 'invitado' end)
  on conflict (sala_id, usuario_id) do nothing;
  return query select v_sala.id, v_sala.nombre;
end;
$$;

-- Contar una escucha de canción publicada (sin dar acceso de escritura).
create or replace function public.registrar_escucha(p_cancion uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  perform set_config('mav.escucha', '1', true);
  update public.canciones
     set reproducciones = reproducciones + 1
   where id = p_cancion and estado = 'publicada';
end;
$$;

-- Revocar un permiso de voz propio (queda registro de la revocación).
create or replace function public.revocar_permiso_voz(p_permiso uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.permisos_voz
     set activo = false, revocado_en = now()
   where id = p_permiso and dueno_id = auth.uid() and activo;
  if not found then
    raise exception 'Permiso no encontrado o ya revocado';
  end if;
end;
$$;

-- Cierre de semana -> ranking_semanal. SOLO servidor (service_role/cron):
--   select public.cerrar_semana_ranking();  -- semana pasada por defecto
create or replace function public.cerrar_semana_ranking(
  p_semana date default (public.semana_de() - 7))
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare v_n integer;
begin
  if coalesce(current_setting('request.jwt.claim.role', true), '') <> 'service_role'
     and current_user not in ('postgres','supabase_admin') then
    raise exception 'Solo el servidor puede cerrar el ranking';
  end if;
  delete from public.ranking_semanal where semana = p_semana;
  insert into public.ranking_semanal (semana, posicion, cancion_id, dueno_id, votos)
  select p_semana,
         row_number() over (order by count(v.id) desc, c.publicado_en asc nulls last),
         c.id, c.dueno_id, count(v.id)::integer
  from public.canciones c
  join public.votos v on v.cancion_id = c.id and v.semana = p_semana
  where c.estado = 'publicada'
  group by c.id, c.dueno_id, c.publicado_en
  order by count(v.id) desc
  limit 100;
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;

revoke all on function public.votar(uuid) from public, anon;
revoke all on function public.unirse_sala(text) from public, anon;
revoke all on function public.revocar_permiso_voz(uuid) from public, anon;
revoke all on function public.cerrar_semana_ranking(date) from public, anon, authenticated;
grant execute on function public.votar(uuid) to authenticated;
grant execute on function public.unirse_sala(text) to authenticated;
grant execute on function public.revocar_permiso_voz(uuid) to authenticated;
grant execute on function public.registrar_escucha(uuid) to anon, authenticated;

-- ============================================================================
-- STORAGE (archivos)
--   voces-privadas : audio de voz del usuario. PRIVADO, solo su dueño.
--   portadas       : imágenes de portada. Público de lectura.
--   audios         : audio de canciones publicadas. Público de lectura,
--                    sube solo el dueño a su carpeta <uid>/...
-- ============================================================================
insert into storage.buckets (id, name, public)
values ('voces-privadas','voces-privadas', false),
       ('portadas','portadas', true),
       ('audios','audios', true)
on conflict (id) do nothing;

drop policy if exists voces_propio on storage.objects;
create policy voces_propio on storage.objects
  for all to authenticated
  using (bucket_id = 'voces-privadas'
         and (storage.foldername(name))[1] = auth.uid()::text)
  with check (bucket_id = 'voces-privadas'
         and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists portadas_lectura_publica on storage.objects;
create policy portadas_lectura_publica on storage.objects
  for select to anon, authenticated using (bucket_id = 'portadas');
drop policy if exists portadas_escribe_dueno on storage.objects;
create policy portadas_escribe_dueno on storage.objects
  for insert to authenticated
  with check (bucket_id = 'portadas'
              and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists portadas_borra_dueno on storage.objects;
create policy portadas_borra_dueno on storage.objects
  for delete to authenticated
  using (bucket_id = 'portadas'
         and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists audios_lectura_publica on storage.objects;
create policy audios_lectura_publica on storage.objects
  for select to anon, authenticated using (bucket_id = 'audios');
drop policy if exists audios_escribe_dueno on storage.objects;
create policy audios_escribe_dueno on storage.objects
  for insert to authenticated
  with check (bucket_id = 'audios'
              and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists audios_borra_dueno on storage.objects;
create policy audios_borra_dueno on storage.objects
  for delete to authenticated
  using (bucket_id = 'audios'
         and (storage.foldername(name))[1] = auth.uid()::text);

-- ============================================================================
-- SEED MÍNIMO (sin personas, sin precios, sin datos inventados)
-- ============================================================================
insert into public.config_app (clave, valor) values
  ('sincronizacion_activa', 'true'::jsonb),
  ('radio_activa',          'false'::jsonb),
  ('votos_activos',         'false'::jsonb),
  ('version_minima_app',    '"2.3"'::jsonb)
on conflict (clave) do nothing;

-- Verificación rápida (debe listar 15 tablas con rowsecurity = true):
--   select tablename, rowsecurity from pg_tables
--   where schemaname = 'public' order by tablename;
