-- GiraJob | Fase 0 | 0002: identidade, papeis, permissoes, convites, auditoria, configuracoes

-- ---------------------------------------------------------------- tabelas

create table public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  nome text,
  telefone text,
  whatsapp text,
  email text,
  tipo_cadastro public.signup_type not null,
  status public.profile_status not null default 'ativo',
  indicado_por uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.permissions (
  codigo text primary key,
  descricao text not null
);

create table public.role_permissions (
  role public.app_role not null,
  permission text not null references public.permissions (codigo) on delete cascade,
  primary key (role, permission)
);

create table public.user_roles (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  role public.app_role not null,
  concedido_por uuid references auth.users (id) on delete set null,
  concedido_em timestamptz not null default now(),
  unique (user_id, role)
);

create table public.admin_invites (
  id uuid primary key default gen_random_uuid(),
  email text not null,
  role public.app_role not null check (role in ('admin', 'operacional')),
  token_hash text not null unique,
  convidado_por uuid references auth.users (id) on delete set null,
  expira_em timestamptz not null,
  usado_em timestamptz,
  usado_por uuid references auth.users (id) on delete set null,
  created_at timestamptz not null default now()
);

create table public.audit_log (
  id bigint generated always as identity primary key,
  tabela text not null,
  registro_id text,
  acao text not null,
  antes jsonb,
  depois jsonb,
  por uuid,
  origem text,
  em timestamptz not null default now()
);

create table public.app_settings (
  chave text primary key,
  valor jsonb not null,
  descricao text,
  publico boolean not null default false,
  atualizado_por uuid,
  updated_at timestamptz not null default now()
);

create trigger profiles_updated_at before update on public.profiles
  for each row execute function public.set_updated_at();
create trigger app_settings_updated_at before update on public.app_settings
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------- funcoes de acesso

create function public.has_role(_user uuid, _role public.app_role) returns boolean
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select exists (select 1 from public.user_roles where user_id = _user and role = _role)
$$;

-- Usuario bloqueado perde todas as permissoes.
create function public.has_permission(_user uuid, _perm text) returns boolean
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select exists (
    select 1
    from public.user_roles ur
    join public.role_permissions rp on rp.role = ur.role
    join public.profiles p on p.id = ur.user_id
    where ur.user_id = _user
      and rp.permission = _perm
      and p.status <> 'bloqueado'
  )
$$;

create function public.is_staff(_user uuid) returns boolean
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select exists (
    select 1
    from public.user_roles ur
    join public.profiles p on p.id = ur.user_id
    where ur.user_id = _user
      and ur.role in ('admin', 'operacional')
      and p.status <> 'bloqueado'
  )
$$;

-- ---------------------------------------------------------------- auditoria

create function public.audit_row() returns trigger
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  j jsonb;
begin
  j := to_jsonb(case when tg_op = 'DELETE' then old else new end);
  insert into public.audit_log (tabela, registro_id, acao, antes, depois, por, origem)
  values (
    tg_table_name,
    coalesce(j ->> 'id', j ->> 'user_id', j ->> 'chave', j ->> 'codigo',
             (j ->> 'role') || ':' || (j ->> 'permission')),
    tg_op,
    case when tg_op in ('UPDATE', 'DELETE') then to_jsonb(old) end,
    case when tg_op in ('INSERT', 'UPDATE') then to_jsonb(new) end,
    auth.uid(),
    current_user
  );
  return null;
end $$;

create function public.audit_log_immutable() returns trigger
language plpgsql as $$
begin
  raise exception 'audit_log e imutavel' using errcode = '42501';
end $$;

create trigger audit_log_no_update before update or delete on public.audit_log
  for each row execute function public.audit_log_immutable();
create trigger audit_log_no_truncate before truncate on public.audit_log
  for each statement execute function public.audit_log_immutable();

-- ---------------------------------------------------------------- cadastro (gatilho do Auth)

-- Roda quando o Supabase Auth cria um usuario. O tipo de cadastro vem dos metadados
-- (controlados pelo cliente), entao SO 'trabalhador' e 'contratante' sao aceitos
-- livremente. 'interno' (admin/operacional) exige convite valido, verificado aqui.
create function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  meta jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  t text := meta ->> 'tipo_cadastro';
  tok text := meta ->> 'invite_token';
  inv public.admin_invites%rowtype;
  v_role public.app_role;
  v_ind uuid;
  v_dn date;
  v_min int;
begin
  if t is null or t not in ('trabalhador', 'contratante', 'interno') then
    raise exception 'tipo_cadastro invalido' using errcode = '22023';
  end if;

  if t = 'interno' then
    if tok is null then
      raise exception 'convite obrigatorio para cadastro interno' using errcode = '42501';
    end if;
    select * into inv
    from public.admin_invites
    where token_hash = encode(extensions.digest(tok, 'sha256'), 'hex')
    for update;
    if not found
       or inv.usado_em is not null
       or inv.expira_em < now()
       or lower(inv.email) <> lower(coalesce(new.email, '')) then
      raise exception 'convite invalido' using errcode = '42501';
    end if;
    update public.admin_invites
      set usado_em = now(), usado_por = new.id
      where id = inv.id;
    v_role := inv.role;
  else
    v_role := t::public.app_role;
  end if;

  -- Trabalhador: o cadastro exige data de nascimento e BLOQUEIA quem nao e maior de idade.
  -- A conta nem chega a ser criada. (O app deve checar a idade antes, para mostrar uma
  -- mensagem clara: o erro do gatilho chega ao cliente como falha generica de cadastro.)
  if t = 'trabalhador' then
    begin
      v_dn := (meta ->> 'data_nascimento')::date;
    exception when others then
      raise exception 'data de nascimento invalida' using errcode = '22023';
    end;
    if v_dn is null then
      raise exception 'data de nascimento obrigatoria' using errcode = '22023';
    end if;
    if v_dn > current_date or v_dn < (current_date - interval '120 years')::date then
      raise exception 'data de nascimento invalida' using errcode = '22023';
    end if;
    select coalesce((select (valor)::text::int from public.app_settings where chave = 'idade_minima'), 18)
      into v_min;
    if date_part('year', age(current_date, v_dn)) < v_min then
      raise exception 'menor de idade: cadastro nao permitido' using errcode = '42501';
    end if;
  end if;

  begin
    v_ind := nullif(meta ->> 'indicado_por', '')::uuid;
  exception when others then
    v_ind := null;
  end;
  if v_ind is not null and not exists (select 1 from public.profiles where id = v_ind) then
    v_ind := null;
  end if;

  insert into public.profiles (id, nome, telefone, whatsapp, email, tipo_cadastro, indicado_por)
  values (
    new.id,
    nullif(meta ->> 'nome', ''),
    nullif(meta ->> 'telefone', ''),
    nullif(meta ->> 'whatsapp', ''),
    new.email,
    t::public.signup_type,
    v_ind
  );

  insert into public.user_roles (user_id, role, concedido_por)
  values (new.id, v_role, case when t = 'interno' then inv.convidado_por end);

  if t = 'trabalhador' then
    update public.worker_profiles set data_nascimento_declarada = v_dn where user_id = new.id;
  end if;

  return new;
end $$;

create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------- protecao de colunas do perfil

create function public.protect_profile_columns() returns trigger
language plpgsql as $$
begin
  if public.is_privileged() then
    return new;
  end if;
  if new.id is distinct from old.id
     or new.email is distinct from old.email
     or new.tipo_cadastro is distinct from old.tipo_cadastro
     or new.indicado_por is distinct from old.indicado_por then
    raise exception 'campo protegido' using errcode = '42501';
  end if;
  if new.status is distinct from old.status
     and not (public.has_permission(auth.uid(), 'gerenciar_usuarios')
              or public.has_permission(auth.uid(), 'moderar')) then
    raise exception 'campo protegido' using errcode = '42501';
  end if;
  return new;
end $$;

create trigger profiles_protect before update on public.profiles
  for each row execute function public.protect_profile_columns();

-- ---------------------------------------------------------------- funcoes administrativas

create function public.admin_create_invite(_email text, _role public.app_role, _valid_hours int default 72)
returns text
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_token text;
begin
  if v_uid is null or not public.has_permission(v_uid, 'gerenciar_usuarios') then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  if _role not in ('admin', 'operacional') then
    raise exception 'papel invalido para convite' using errcode = '22023';
  end if;
  if _role = 'admin' and not public.has_role(v_uid, 'admin') then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  if _email is null or _email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'email invalido' using errcode = '22023';
  end if;
  v_token := encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.admin_invites (email, role, token_hash, convidado_por, expira_em)
  values (lower(_email), _role, encode(extensions.digest(v_token, 'sha256'), 'hex'), v_uid,
          now() + make_interval(hours => _valid_hours));
  return v_token;
end $$;

-- Concede ou remove papel interno. Trabalhador e contratante so nascem no cadastro.
create function public.admin_set_role(_target uuid, _role public.app_role, _grant boolean)
returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null
     or not public.has_role(v_uid, 'admin')
     or not public.has_permission(v_uid, 'gerenciar_usuarios') then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  if _role not in ('admin', 'operacional') then
    raise exception 'papel invalido' using errcode = '22023';
  end if;
  if not exists (select 1 from public.profiles where id = _target and tipo_cadastro = 'interno') then
    raise exception 'usuario nao e interno' using errcode = '22023';
  end if;

  if _grant then
    insert into public.user_roles (user_id, role, concedido_por)
    values (_target, _role, v_uid)
    on conflict (user_id, role) do nothing;
  else
    if _role = 'admin' and (
      select count(*)
      from public.user_roles ur
      join public.profiles p on p.id = ur.user_id
      where ur.role = 'admin' and p.status = 'ativo'
    ) <= 1 then
      raise exception 'nao e possivel remover o ultimo admin' using errcode = '42501';
    end if;
    delete from public.user_roles where user_id = _target and role = _role;
  end if;
end $$;

-- O papel admin sempre tem todas as permissoes; so o operacional e ajustavel.
create function public.admin_set_role_permission(_role public.app_role, _perm text, _grant boolean)
returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null or not public.has_permission(v_uid, 'gerenciar_permissoes') then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  if _role <> 'operacional' then
    raise exception 'apenas o papel operacional e ajustavel' using errcode = '22023';
  end if;
  if not exists (select 1 from public.permissions where codigo = _perm) then
    raise exception 'permissao inexistente' using errcode = '22023';
  end if;
  if _grant then
    insert into public.role_permissions (role, permission) values (_role, _perm)
    on conflict do nothing;
  else
    delete from public.role_permissions where role = _role and permission = _perm;
  end if;
end $$;

-- Primeiro admin: rodar UMA vez no SQL Editor (dono do banco). Devolve o token do convite;
-- o fundador cadastra-se com tipo_cadastro = 'interno' e esse token.
create function public.bootstrap_first_admin_invite(_email text) returns text
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_token text;
begin
  if exists (select 1 from public.user_roles where role = 'admin') then
    raise exception 'ja existe admin' using errcode = '42501';
  end if;
  v_token := encode(extensions.gen_random_bytes(24), 'hex');
  insert into public.admin_invites (email, role, token_hash, expira_em)
  values (lower(_email), 'admin', encode(extensions.digest(v_token, 'sha256'), 'hex'),
          now() + interval '72 hours');
  return v_token;
end $$;
