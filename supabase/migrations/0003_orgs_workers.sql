-- GiraJob | Fase 0 | 0003: catalogos, empresas (contratantes) e trabalhadores

-- ---------------------------------------------------------------- catalogos

create table public.cities (
  id uuid primary key default gen_random_uuid(),
  estado char(2) not null,
  nome text not null,
  ativa boolean not null default true,
  created_at timestamptz not null default now(),
  unique (estado, nome)
);

create table public.regions (
  id uuid primary key default gen_random_uuid(),
  city_id uuid not null references public.cities (id) on delete cascade,
  nome text not null,
  ativa boolean not null default true,
  created_at timestamptz not null default now(),
  unique (city_id, nome)
);

create table public.categories (
  id uuid primary key default gen_random_uuid(),
  nome text not null unique,
  ativa boolean not null default true,
  exige_documento boolean not null default false,
  tipo_documento text,
  created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- empresas

create table public.organizations (
  id uuid primary key default gen_random_uuid(),
  tipo public.org_type not null,
  documento text not null unique, -- CPF ou CNPJ, so digitos
  razao_social text not null,
  nome_fantasia text,
  segmento text,
  cep text,
  endereco text,
  cidade_id uuid references public.cities (id),
  status_aprovacao public.approval_status not null default 'pendente',
  bloqueado boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.organization_members (
  organization_id uuid not null references public.organizations (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  papel public.org_member_role not null default 'membro',
  created_at timestamptz not null default now(),
  primary key (organization_id, user_id)
);

create trigger organizations_updated_at before update on public.organizations
  for each row execute function public.set_updated_at();

create function public.is_org_member(_user uuid, _org uuid) returns boolean
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select exists (
    select 1 from public.organization_members where user_id = _user and organization_id = _org
  )
$$;

create function public.org_papel(_user uuid, _org uuid) returns public.org_member_role
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select papel from public.organization_members where user_id = _user and organization_id = _org
$$;

create function public.protect_org_columns() returns trigger
language plpgsql as $$
begin
  if public.is_privileged() then
    return new;
  end if;
  if new.id is distinct from old.id
     or new.documento is distinct from old.documento
     or new.tipo is distinct from old.tipo then
    raise exception 'campo protegido' using errcode = '42501';
  end if;
  if (new.status_aprovacao is distinct from old.status_aprovacao
      or new.bloqueado is distinct from old.bloqueado)
     and not public.has_permission(auth.uid(), 'aprovar_contratantes') then
    raise exception 'campo protegido' using errcode = '42501';
  end if;
  return new;
end $$;

create trigger organizations_protect before update on public.organizations
  for each row execute function public.protect_org_columns();

-- Cria a empresa do contratante logado e o vincula como dono. Uma empresa por usuario no MVP.
create function public.create_organization(
  _tipo public.org_type,
  _documento text,
  _razao_social text,
  _nome_fantasia text default null,
  _segmento text default null,
  _cidade_id uuid default null
) returns uuid
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_doc text := regexp_replace(coalesce(_documento, ''), '\D', '', 'g');
  v_id uuid;
  v_aprov public.approval_status;
begin
  if v_uid is null or not public.has_role(v_uid, 'contratante') then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  if exists (select 1 from public.organization_members where user_id = v_uid) then
    raise exception 'usuario ja possui empresa' using errcode = '23000';
  end if;
  if _tipo = 'pf' and not public.is_valid_cpf(v_doc) then
    raise exception 'documento invalido' using errcode = '22023';
  end if;
  if _tipo = 'pj' and not public.is_valid_cnpj(v_doc) then
    raise exception 'documento invalido' using errcode = '22023';
  end if;
  if nullif(trim(_razao_social), '') is null then
    raise exception 'razao social obrigatoria' using errcode = '22023';
  end if;

  v_aprov := case
    when coalesce((select (valor)::text::boolean from public.app_settings
                   where chave = 'aprovacao_contratante_obrigatoria'), false)
    then 'pendente' else 'aprovada' end;

  insert into public.organizations (tipo, documento, razao_social, nome_fantasia, segmento,
                                    cidade_id, status_aprovacao)
  values (_tipo, v_doc, trim(_razao_social), _nome_fantasia, _segmento, _cidade_id, v_aprov)
  returning id into v_id;

  insert into public.organization_members (organization_id, user_id, papel)
  values (v_id, v_uid, 'dono');
  return v_id;
exception when unique_violation then
  raise exception 'documento ja cadastrado' using errcode = '23505';
end $$;

create function public.org_add_member(_org uuid, _user uuid, _papel public.org_member_role)
returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null or not coalesce(public.org_papel(v_uid, _org) in ('dono', 'gestor'), false) then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  if _papel = 'dono' then
    raise exception 'papel invalido' using errcode = '22023';
  end if;
  if not public.has_role(_user, 'contratante') then
    raise exception 'usuario nao e contratante' using errcode = '22023';
  end if;
  insert into public.organization_members (organization_id, user_id, papel)
  values (_org, _user, _papel)
  on conflict (organization_id, user_id) do update set papel = excluded.papel;
end $$;

-- ---------------------------------------------------------------- trabalhador

-- Verificacao de identidade sem provedor externo: a data de nascimento vem no cadastro
-- (menor de idade nem consegue se cadastrar); o trabalhador envia o documento sozinho e a
-- selfie segurando o documento, informa o CPF, e a equipe confere antes da maioridade valer.
create type public.identity_status as enum
  ('nao_enviada', 'em_analise', 'aprovada', 'rejeitada', 'menor_de_idade');

create table public.worker_profiles (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  cpf_hash text unique,
  cpf_cifrado bytea,
  data_nascimento date,
  data_nascimento_declarada date,
  maioridade_validada_em timestamptz,
  identidade_status public.identity_status not null default 'nao_enviada',
  identidade_motivo text,
  identidade_revisada_por uuid references public.profiles (id) on delete set null,
  identidade_revisada_em timestamptz,
  foto_path text,
  apresentacao text,
  experiencia text,
  disponibilidade text,
  selfie_verificada boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create trigger worker_profiles_updated_at before update on public.worker_profiles
  for each row execute function public.set_updated_at();

create function public.protect_worker_columns() returns trigger
language plpgsql as $$
begin
  if public.is_privileged() then
    return new;
  end if;
  if new.user_id is distinct from old.user_id
     or new.cpf_hash is distinct from old.cpf_hash
     or new.cpf_cifrado is distinct from old.cpf_cifrado
     or new.data_nascimento is distinct from old.data_nascimento
     or new.data_nascimento_declarada is distinct from old.data_nascimento_declarada
     or new.maioridade_validada_em is distinct from old.maioridade_validada_em
     or new.identidade_status is distinct from old.identidade_status
     or new.identidade_motivo is distinct from old.identidade_motivo
     or new.identidade_revisada_por is distinct from old.identidade_revisada_por
     or new.identidade_revisada_em is distinct from old.identidade_revisada_em
     or new.selfie_verificada is distinct from old.selfie_verificada then
    raise exception 'campo protegido' using errcode = '42501';
  end if;
  return new;
end $$;

create trigger worker_profiles_protect before update on public.worker_profiles
  for each row execute function public.protect_worker_columns();

-- Cria a ficha do trabalhador junto com o cadastro.
create function public.create_worker_profile() returns trigger
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  if new.tipo_cadastro = 'trabalhador' then
    insert into public.worker_profiles (user_id) values (new.id);
  end if;
  return new;
end $$;

create trigger profiles_create_worker after insert on public.profiles
  for each row execute function public.create_worker_profile();

-- Exigidos: (1) o documento sozinho, RG frente e verso ou CNH, e
-- (2) a selfie segurando o documento. Documento rejeitado nao conta.
create function public.worker_has_identity_docs(_user uuid) returns boolean
language plpgsql stable security definer set search_path = public, extensions, pg_temp as $$
begin
  return (
           exists (
             select 1 from public.worker_documents
             where worker_id = _user and tipo = 'cnh' and status_validacao <> 'rejeitado')
        or (exists (
             select 1 from public.worker_documents
             where worker_id = _user and tipo = 'rg_frente' and status_validacao <> 'rejeitado')
            and exists (
             select 1 from public.worker_documents
             where worker_id = _user and tipo = 'rg_verso' and status_validacao <> 'rejeitado'))
         )
     and exists (
             select 1 from public.worker_documents
             where worker_id = _user and tipo = 'selfie_documento' and status_validacao <> 'rejeitado');
end $$;

-- O trabalhador informa o CPF (a data de nascimento ja veio no cadastro) depois de enviar
-- o documento e a selfie com documento. A maioridade so passa a valer depois que a
-- equipe confere os documentos.
create function public.worker_submit_identity(_cpf text)
returns public.identity_status
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_cpf text := regexp_replace(coalesce(_cpf, ''), '\D', '', 'g');
  v_cur public.identity_status;
  v_dn date;
  v_key bytea;
  v_min int;
  v_status public.identity_status;
begin
  if v_uid is null or not public.has_role(v_uid, 'trabalhador') then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  select identidade_status, data_nascimento_declarada into v_cur, v_dn
  from public.worker_profiles where user_id = v_uid;
  if not found then
    raise exception 'trabalhador inexistente' using errcode = '22023';
  end if;
  if v_dn is null then
    raise exception 'data de nascimento ausente no cadastro' using errcode = '22023';
  end if;
  if v_cur not in ('nao_enviada', 'rejeitada') then
    raise exception 'identidade ja enviada' using errcode = '42501';
  end if;
  if not public.is_valid_cpf(v_cpf) then
    raise exception 'cpf invalido' using errcode = '22023';
  end if;

  select coalesce((select (valor)::text::int from public.app_settings where chave = 'idade_minima'), 18)
    into v_min;

  if date_part('year', age(current_date, v_dn)) >= v_min then
    if not public.worker_has_identity_docs(v_uid) then
      raise exception 'documento de identidade obrigatorio' using errcode = '22023';
    end if;
    v_status := 'em_analise';
  else
    v_status := 'menor_de_idade';
  end if;

  select key into v_key from private.keys where name = 'cpf';
  update public.worker_profiles
  set cpf_hash = encode(extensions.hmac(convert_to(v_cpf, 'UTF8'), v_key, 'sha256'), 'hex'),
      cpf_cifrado = extensions.pgp_sym_encrypt(v_cpf, encode(v_key, 'hex')),
      data_nascimento = v_dn,
      maioridade_validada_em = null,
      identidade_status = v_status,
      identidade_motivo = case when v_status = 'menor_de_idade'
                               then 'data de nascimento do cadastro indica menor de idade' end
  where user_id = v_uid;
  return v_status;
exception when unique_violation then
  raise exception 'cpf ja cadastrado' using errcode = '23505';
end $$;

-- A equipe confere o documento e decide. A data do DOCUMENTO prevalece sobre a informada.
-- Aprovar exige: documento enviado, CPF conferido e data de nascimento lida do documento.
create function public.review_worker_identity(
  _worker uuid,
  _aprovar boolean,
  _data_nascimento_documento date default null,
  _cpf_confere boolean default false,
  _motivo text default null
) returns public.identity_status
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_cur public.identity_status;
  v_min int;
  v_adult boolean;
  v_status public.identity_status;
begin
  if v_uid is null or not public.has_permission(v_uid, 'validar_documentos') then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  select identidade_status into v_cur from public.worker_profiles where user_id = _worker for update;
  if not found or v_cur not in ('em_analise', 'menor_de_idade') then
    raise exception 'nao ha identidade para revisar' using errcode = '22023';
  end if;

  if _aprovar then
    if not public.worker_has_identity_docs(_worker) then
      raise exception 'documento de identidade obrigatorio' using errcode = '22023';
    end if;
    if not coalesce(_cpf_confere, false) then
      raise exception 'confira o CPF no documento' using errcode = '22023';
    end if;
    if _data_nascimento_documento is null
       or _data_nascimento_documento > current_date
       or _data_nascimento_documento < (current_date - interval '120 years')::date then
      raise exception 'data de nascimento do documento invalida' using errcode = '22023';
    end if;
    select coalesce((select (valor)::text::int from public.app_settings where chave = 'idade_minima'), 18)
      into v_min;
    v_adult := date_part('year', age(current_date, _data_nascimento_documento)) >= v_min;
    v_status := case when v_adult then 'aprovada' else 'menor_de_idade' end;

    update public.worker_profiles
    set data_nascimento = _data_nascimento_documento,
        maioridade_validada_em = case when v_adult then now() end,
        identidade_status = v_status,
        identidade_motivo = case when v_adult then null
                                 else 'data de nascimento do documento indica menor de idade' end,
        selfie_verificada = v_adult,
        identidade_revisada_por = v_uid,
        identidade_revisada_em = now()
    where user_id = _worker;

    if v_adult then
      update public.worker_documents
      set status_validacao = 'aprovado', validado_por = v_uid, validado_em = now()
      where worker_id = _worker and tipo in ('cnh', 'rg_frente', 'rg_verso', 'selfie_documento')
        and status_validacao <> 'rejeitado';
    end if;
  else
    if nullif(trim(_motivo), '') is null then
      raise exception 'motivo obrigatorio' using errcode = '22023';
    end if;
    v_status := 'rejeitada';
    update public.worker_profiles
    set maioridade_validada_em = null,
        selfie_verificada = false,
        identidade_status = 'rejeitada',
        identidade_motivo = trim(_motivo),
        identidade_revisada_por = v_uid,
        identidade_revisada_em = now()
    where user_id = _worker;
    update public.worker_documents
    set status_validacao = 'rejeitado', validado_por = v_uid, validado_em = now()
    where worker_id = _worker and tipo in ('cnh', 'rg_frente', 'rg_verso', 'selfie_documento');
  end if;
  return v_status;
end $$;

-- Tela de conferencia da equipe: mostra o CPF informado para comparar com o documento.
-- Cada consulta fica registrada na auditoria.
create function public.staff_view_worker_identity(_worker uuid)
returns table (
  nome text,
  cpf text,
  data_nascimento_declarada date,
  identidade_status public.identity_status,
  documentos jsonb
)
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_key bytea;
begin
  if v_uid is null or not public.has_permission(v_uid, 'validar_documentos') then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  select key into v_key from private.keys where name = 'cpf';
  insert into public.audit_log (tabela, registro_id, acao, por, origem)
  values ('worker_profiles', _worker::text, 'READ_IDENTITY', v_uid, current_user);
  return query
  select p.nome,
         case when wp.cpf_cifrado is null then null
              else extensions.pgp_sym_decrypt(wp.cpf_cifrado, encode(v_key, 'hex')) end,
         wp.data_nascimento_declarada,
         wp.identidade_status,
         coalesce((select jsonb_agg(jsonb_build_object(
                     'id', d.id, 'tipo', d.tipo, 'arquivo_path', d.arquivo_path,
                     'status', d.status_validacao) order by d.created_at)
                   from public.worker_documents d
                   where d.worker_id = _worker and d.tipo in ('cnh', 'rg_frente', 'rg_verso', 'selfie_documento')),
                  '[]'::jsonb)
  from public.worker_profiles wp
  join public.profiles p on p.id = wp.user_id
  where wp.user_id = _worker;
end $$;

-- Auditoria da identidade: registra so status e motivo, sem dados pessoais.
create function public.audit_identity_status() returns trigger
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  insert into public.audit_log (tabela, registro_id, acao, antes, depois, por, origem)
  values ('worker_profiles', new.user_id::text, 'IDENTITY_STATUS',
          jsonb_build_object('status', old.identidade_status),
          jsonb_build_object('status', new.identidade_status, 'motivo', new.identidade_motivo),
          auth.uid(), current_user);
  return null;
end $$;

create trigger audit_worker_identity after update on public.worker_profiles
  for each row when (old.identidade_status is distinct from new.identidade_status)
  execute function public.audit_identity_status();

-- Maioridade so vale com identidade APROVADA pela equipe.
create function public.is_worker_adult(_user uuid) returns boolean
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select coalesce(
    (select identidade_status = 'aprovada' and maioridade_validada_em is not null
     from public.worker_profiles where user_id = _user),
    false)
$$;

-- Usada pela funcao de candidatura (Fase 1a): recusa menores de idade.
create function public.assert_worker_adult(_user uuid) returns void
language plpgsql stable security definer set search_path = public, extensions, pg_temp as $$
begin
  if not public.is_worker_adult(_user) then
    raise exception 'maioridade nao validada' using errcode = '42501';
  end if;
end $$;

create table public.worker_documents (
  id uuid primary key default gen_random_uuid(),
  worker_id uuid not null references public.profiles (id) on delete cascade,
  tipo text not null,
  arquivo_path text not null,
  status_validacao public.doc_status not null default 'pendente',
  validado_por uuid references public.profiles (id) on delete set null,
  validado_em timestamptz,
  created_at timestamptz not null default now()
);

create function public.protect_document_columns() returns trigger
language plpgsql as $$
begin
  if public.is_privileged() then
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.status_validacao <> 'pendente' or new.validado_por is not null then
      raise exception 'campo protegido' using errcode = '42501';
    end if;
    return new;
  end if;
  if new.worker_id is distinct from old.worker_id
     or new.arquivo_path is distinct from old.arquivo_path then
    raise exception 'campo protegido' using errcode = '42501';
  end if;
  if new.status_validacao is distinct from old.status_validacao then
    if not public.has_permission(auth.uid(), 'validar_documentos') then
      raise exception 'campo protegido' using errcode = '42501';
    end if;
    new.validado_por := auth.uid();
    new.validado_em := now();
  end if;
  return new;
end $$;

create trigger worker_documents_protect before insert or update on public.worker_documents
  for each row execute function public.protect_document_columns();

create table public.worker_categories (
  worker_id uuid not null references public.profiles (id) on delete cascade,
  category_id uuid not null references public.categories (id) on delete restrict,
  primary key (worker_id, category_id)
);

create table public.worker_regions (
  worker_id uuid not null references public.profiles (id) on delete cascade,
  region_id uuid not null references public.regions (id) on delete restrict,
  primary key (worker_id, region_id)
);

create table public.worker_certifications (
  id uuid primary key default gen_random_uuid(),
  worker_id uuid not null references public.profiles (id) on delete cascade,
  nome text not null,
  emissor text,
  validade date,
  created_at timestamptz not null default now()
);

-- Unico dado do trabalhador que um contratante enxerga antes da contratacao.
-- Sem CPF, endereco, telefone, e-mail, data de nascimento ou documentos.
-- Na Fase 1a sera restrita a candidatos das vagas da propria empresa.
create view public.public_worker_view as
select
  p.id as user_id,
  p.nome,
  wp.foto_path,
  wp.apresentacao,
  wp.experiencia,
  coalesce(
    (select array_agg(c.nome order by c.nome)
     from public.worker_categories wc
     join public.categories c on c.id = wc.category_id
     where wc.worker_id = p.id),
    '{}') as categorias
from public.profiles p
join public.worker_profiles wp on wp.user_id = p.id
where p.status = 'ativo'
  and (public.is_staff(auth.uid())
       or public.has_role(auth.uid(), 'contratante')
       or p.id = auth.uid());
