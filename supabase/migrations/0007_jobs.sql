-- GiraJob | Fase 1a | 0007: vagas, candidaturas, selecao/contratacao, convites e presenca
-- Escritas so por funcoes SECURITY DEFINER. RLS e grants ficam na 0008.

create temp table _fn_antes as select oid from pg_proc where pronamespace = 'public'::regnamespace;

create type public.job_status as enum ('rascunho', 'publicada', 'encerrada', 'cancelada');
create type public.application_status as enum ('pendente', 'selecionada', 'recusada', 'retirada');
create type public.assignment_status as enum
  ('convocado', 'confirmado', 'recusado', 'cancelado_trabalhador', 'cancelado_contratante',
   'compareceu', 'nao_compareceu');
create type public.invite_kind as enum ('vaga', 'cadastro');

-- ---------------------------------------------------------------- vagas
create table public.jobs (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references public.organizations (id) on delete cascade,
  created_by uuid not null references public.profiles (id),
  category_id uuid not null references public.categories (id),
  city_id uuid not null references public.cities (id),
  titulo text not null check (length(trim(titulo)) between 3 and 120),
  descricao text,
  bairro text,
  data_inicio timestamptz not null,
  data_fim timestamptz not null,
  vagas_total int not null check (vagas_total between 1 and 500),
  valor_diaria_cents int not null check (valor_diaria_cents > 0 and valor_diaria_cents <= 1000000),
  status public.job_status not null default 'rascunho',
  publicada_em timestamptz,
  cancelada_em timestamptz,
  motivo_cancelamento text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint jobs_periodo check (data_fim > data_inicio)
);
create index jobs_org_idx on public.jobs (organization_id);
create index jobs_publicadas_idx on public.jobs (status, data_inicio);
create trigger jobs_updated_at before update on public.jobs
  for each row execute function public.set_updated_at();

-- Endereco exato fica separado: so a empresa e quem foi convocado enxergam.
create table public.job_locations (
  job_id uuid primary key references public.jobs (id) on delete cascade,
  endereco text not null,
  instrucoes text
);

create table public.invite_links (
  id uuid primary key default gen_random_uuid(),
  code text not null unique,
  kind public.invite_kind not null,
  job_id uuid references public.jobs (id) on delete cascade,
  created_by uuid not null references public.profiles (id) on delete cascade,
  usos int not null default 0,
  max_usos int check (max_usos is null or max_usos > 0),
  expira_em timestamptz not null,
  ativo boolean not null default true,
  created_at timestamptz not null default now(),
  constraint invite_vaga_tem_job check ((kind = 'vaga') = (job_id is not null))
);

create table public.job_applications (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null references public.jobs (id) on delete cascade,
  worker_id uuid not null references public.profiles (id) on delete cascade,
  status public.application_status not null default 'pendente',
  mensagem text check (mensagem is null or length(mensagem) <= 500),
  invite_link_id uuid references public.invite_links (id) on delete set null,
  decidido_em timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (job_id, worker_id)
);
create index job_applications_worker_idx on public.job_applications (worker_id);
create trigger job_applications_updated_at before update on public.job_applications
  for each row execute function public.set_updated_at();

create table public.job_assignments (
  id uuid primary key default gen_random_uuid(),
  job_id uuid not null references public.jobs (id) on delete cascade,
  worker_id uuid not null references public.profiles (id) on delete cascade,
  application_id uuid not null unique references public.job_applications (id) on delete cascade,
  status public.assignment_status not null default 'convocado',
  convocado_em timestamptz not null default now(),
  respondido_em timestamptz,
  cancelado_em timestamptz,
  cancelamento_tardio boolean not null default false,
  presenca_marcada_por uuid references public.profiles (id) on delete set null,
  presenca_marcada_em timestamptz,
  presenca_motivo text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (job_id, worker_id)
);
create index job_assignments_worker_idx on public.job_assignments (worker_id, status);
create trigger job_assignments_updated_at before update on public.job_assignments
  for each row execute function public.set_updated_at();

create trigger audit_jobs after insert or update or delete on public.jobs
  for each row execute function public.audit_row();
create trigger audit_job_applications after insert or update or delete on public.job_applications
  for each row execute function public.audit_row();
create trigger audit_job_assignments after insert or update or delete on public.job_assignments
  for each row execute function public.audit_row();

-- ---------------------------------------------------------------- auxiliares (usadas nas politicas)
create function public.setting_int(_chave text, _padrao int) returns int
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select coalesce((select (valor)::text::int from public.app_settings where chave = _chave), _padrao)
$$;

create function public.job_org_member(_user uuid, _job uuid) returns boolean
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select exists (
    select 1 from public.jobs j
    join public.organization_members m on m.organization_id = j.organization_id
    where j.id = _job and m.user_id = _user)
$$;

create function public.worker_has_application(_user uuid, _job uuid) returns boolean
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select exists (select 1 from public.job_applications where job_id = _job and worker_id = _user)
$$;

create function public.worker_can_see_location(_user uuid, _job uuid) returns boolean
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select exists (select 1 from public.job_assignments
                 where job_id = _job and worker_id = _user
                   and status in ('convocado', 'confirmado', 'compareceu', 'nao_compareceu'))
$$;

create function public.job_filled(_job uuid) returns int
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select count(*)::int from public.job_assignments
  where job_id = _job and status in ('convocado', 'confirmado', 'compareceu', 'nao_compareceu')
$$;

-- Historico de confiabilidade (janela configuravel). Nao exposta direto ao app.
create function public.worker_reliability(_worker uuid)
returns table (nao_compareceu int, cancelamentos_tardios int, concluidos int)
language plpgsql stable security definer set search_path = public, extensions, pg_temp as $$
declare
  v_dias int := public.setting_int('noshow_janela_dias', 90);
begin
  return query
  select
    (select count(*)::int from public.job_assignments a
      where a.worker_id = _worker and a.status = 'nao_compareceu'
        and a.presenca_marcada_em > now() - make_interval(days => v_dias)),
    (select count(*)::int from public.job_assignments a
      where a.worker_id = _worker and a.cancelamento_tardio
        and a.cancelado_em > now() - make_interval(days => v_dias)),
    (select count(*)::int from public.job_assignments a
      where a.worker_id = _worker and a.status = 'compareceu');
end $$;

-- ---------------------------------------------------------------- vagas: funcoes da empresa
create function public.assert_org_manager(_job uuid)
returns public.jobs
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_job public.jobs;
begin
  select * into v_job from public.jobs where id = _job for update;
  if not found or v_uid is null
     or not coalesce(public.org_papel(v_uid, v_job.organization_id) in ('dono', 'gestor'), false) then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  return v_job;
end $$;

create function public.create_job(
  _org uuid, _category uuid, _city uuid, _titulo text, _descricao text, _bairro text,
  _inicio timestamptz, _fim timestamptz, _vagas int, _diaria_cents int,
  _endereco text, _instrucoes text default null
) returns uuid
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_id uuid;
begin
  if v_uid is null or not coalesce(public.org_papel(v_uid, _org) in ('dono', 'gestor'), false) then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  if exists (select 1 from public.organizations where id = _org and bloqueado) then
    raise exception 'empresa bloqueada' using errcode = '42501';
  end if;
  if nullif(trim(coalesce(_endereco, '')), '') is null then
    raise exception 'endereco obrigatorio' using errcode = '22023';
  end if;
  insert into public.jobs (organization_id, created_by, category_id, city_id, titulo, descricao,
                           bairro, data_inicio, data_fim, vagas_total, valor_diaria_cents)
  values (_org, v_uid, _category, _city, _titulo, _descricao, _bairro, _inicio, _fim, _vagas,
          _diaria_cents)
  returning id into v_id;
  insert into public.job_locations (job_id, endereco, instrucoes) values (v_id, _endereco, _instrucoes);
  return v_id;
end $$;

create function public.update_job(
  _job uuid, _titulo text default null, _descricao text default null, _bairro text default null,
  _inicio timestamptz default null, _fim timestamptz default null, _vagas int default null,
  _diaria_cents int default null, _endereco text default null, _instrucoes text default null
) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_job public.jobs;
begin
  v_job := public.assert_org_manager(_job);
  if v_job.status = 'rascunho' then
    null;
  elsif v_job.status = 'publicada' then
    -- Depois de publicada, o que o trabalhador viu ao se candidatar nao muda.
    if _inicio is not null or _fim is not null or _diaria_cents is not null
       or _bairro is not null or _endereco is not null then
      raise exception 'campo nao editavel apos publicar' using errcode = '22023';
    end if;
    if _vagas is not null and _vagas < public.job_filled(_job) then
      raise exception 'vagas abaixo do numero de contratados' using errcode = '22023';
    end if;
  else
    raise exception 'vaga nao editavel' using errcode = '22023';
  end if;

  update public.jobs set
    titulo = coalesce(_titulo, titulo),
    descricao = coalesce(_descricao, descricao),
    bairro = coalesce(_bairro, bairro),
    data_inicio = coalesce(_inicio, data_inicio),
    data_fim = coalesce(_fim, data_fim),
    vagas_total = coalesce(_vagas, vagas_total),
    valor_diaria_cents = coalesce(_diaria_cents, valor_diaria_cents)
  where id = _job;

  if _endereco is not null or _instrucoes is not null then
    update public.job_locations set
      endereco = coalesce(_endereco, endereco),
      instrucoes = coalesce(_instrucoes, instrucoes)
    where job_id = _job;
  end if;
end $$;

-- Publicar. Na Fase 1b este e o ponto onde entra a cobranca (plano ou pagamento por vaga).
create function public.publish_job(_job uuid) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_job public.jobs;
  v_org public.organizations;
  v_antec int := public.setting_int('vaga_antecedencia_minima_horas', 2);
begin
  v_job := public.assert_org_manager(_job);
  if v_job.status <> 'rascunho' then
    raise exception 'vaga ja publicada ou encerrada' using errcode = '22023';
  end if;
  select * into v_org from public.organizations where id = v_job.organization_id;
  if v_org.bloqueado or v_org.status_aprovacao <> 'aprovada' then
    raise exception 'empresa nao aprovada' using errcode = '42501';
  end if;
  if v_job.data_inicio < now() + make_interval(hours => v_antec) then
    raise exception 'inicio muito proximo ou no passado' using errcode = '22023';
  end if;
  update public.jobs set status = 'publicada', publicada_em = now() where id = _job;
end $$;

create function public.cancel_job(_job uuid, _motivo text default null) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_job public.jobs;
begin
  v_job := public.assert_org_manager(_job);
  if v_job.status not in ('rascunho', 'publicada') then
    raise exception 'vaga nao pode ser cancelada' using errcode = '22023';
  end if;
  if v_job.data_inicio <= now() then
    raise exception 'vaga ja iniciada' using errcode = '22023';
  end if;
  update public.jobs set status = 'cancelada', cancelada_em = now(), motivo_cancelamento = _motivo
  where id = _job;
  -- Fase 1b: aqui nasce o credito/reembolso do contratante (regra das 24h).
  update public.job_assignments set status = 'cancelado_contratante', cancelado_em = now()
  where job_id = _job and status in ('convocado', 'confirmado');
  update public.job_applications set status = 'recusada', decidido_em = now()
  where job_id = _job and status in ('pendente', 'selecionada');
end $$;

create function public.close_job(_job uuid) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_job public.jobs;
begin
  v_job := public.assert_org_manager(_job);
  if v_job.status <> 'publicada' then
    raise exception 'vaga nao esta publicada' using errcode = '22023';
  end if;
  if v_job.data_fim > now() then
    raise exception 'vaga ainda nao terminou' using errcode = '22023';
  end if;
  update public.jobs set status = 'encerrada' where id = _job;
end $$;

-- ---------------------------------------------------------------- candidatura
create function public.apply_to_job(_job uuid, _mensagem text default null, _link_code text default null)
returns uuid
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_job public.jobs;
  v_app public.job_applications;
  v_link public.invite_links;
  v_id uuid;
begin
  if v_uid is null or not public.has_role(v_uid, 'trabalhador')
     or not exists (select 1 from public.profiles where id = v_uid and status = 'ativo') then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  -- Menor de idade ou identidade nao aprovada: nao se candidata.
  perform public.assert_worker_adult(v_uid);

  select * into v_job from public.jobs where id = _job;
  if not found or v_job.status <> 'publicada' or v_job.data_inicio <= now()
     or exists (select 1 from public.organizations where id = v_job.organization_id and bloqueado) then
    raise exception 'vaga indisponivel' using errcode = '22023';
  end if;

  if exists (select 1 from public.job_assignments where job_id = _job and worker_id = v_uid) then
    raise exception 'ja candidatado' using errcode = '23505';
  end if;

  if _link_code is not null then
    select * into v_link from public.invite_links
    where code = _link_code and kind = 'vaga' and job_id = _job and ativo and expira_em > now()
      and (max_usos is null or usos < max_usos);
  end if;

  select * into v_app from public.job_applications where job_id = _job and worker_id = v_uid;
  if found then
    if v_app.status <> 'retirada' then
      raise exception 'ja candidatado' using errcode = '23505';
    end if;
    update public.job_applications
    set status = 'pendente', mensagem = _mensagem, decidido_em = null
    where id = v_app.id;
    return v_app.id;
  end if;

  insert into public.job_applications (job_id, worker_id, mensagem, invite_link_id)
  values (_job, v_uid, _mensagem, v_link.id)
  returning id into v_id;
  if v_link.id is not null then
    update public.invite_links set usos = usos + 1 where id = v_link.id;
  end if;
  return v_id;
end $$;

create function public.withdraw_application(_app uuid) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  update public.job_applications set status = 'retirada', decidido_em = now()
  where id = _app and worker_id = auth.uid() and status = 'pendente';
  if not found then
    raise exception 'candidatura nao pode ser retirada' using errcode = '22023';
  end if;
end $$;

-- ---------------------------------------------------------------- selecao e contratacao
create function public.select_applicant(_app uuid) returns uuid
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_app public.job_applications;
  v_job public.jobs;
  v_id uuid;
begin
  select * into v_app from public.job_applications where id = _app;
  if not found or v_uid is null or not public.job_org_member(v_uid, v_app.job_id) then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  select * into v_job from public.jobs where id = v_app.job_id for update; -- serializa a lotacao
  if v_job.status <> 'publicada' or v_job.data_inicio <= now() then
    raise exception 'vaga indisponivel' using errcode = '22023';
  end if;
  if v_app.status <> 'pendente' then
    raise exception 'candidatura nao esta pendente' using errcode = '22023';
  end if;
  if public.job_filled(v_job.id) >= v_job.vagas_total then
    raise exception 'vagas preenchidas' using errcode = '22023';
  end if;
  if not public.is_worker_adult(v_app.worker_id)
     or not exists (select 1 from public.profiles where id = v_app.worker_id and status = 'ativo') then
    raise exception 'trabalhador indisponivel' using errcode = '22023';
  end if;
  -- Sem conflito de horario com outra vaga ja aceita ou aguardando resposta.
  if exists (
    select 1 from public.job_assignments a join public.jobs j on j.id = a.job_id
    where a.worker_id = v_app.worker_id and a.status in ('convocado', 'confirmado')
      and tstzrange(j.data_inicio, j.data_fim) && tstzrange(v_job.data_inicio, v_job.data_fim)) then
    raise exception 'conflito de horario' using errcode = '23P01';
  end if;

  insert into public.job_assignments (job_id, worker_id, application_id)
  values (v_job.id, v_app.worker_id, v_app.id) returning id into v_id;
  update public.job_applications set status = 'selecionada', decidido_em = now() where id = _app;
  return v_id;
end $$;

create function public.reject_applicant(_app uuid) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_job uuid;
begin
  select job_id into v_job from public.job_applications where id = _app;
  if v_job is null or auth.uid() is null or not public.job_org_member(auth.uid(), v_job) then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  update public.job_applications set status = 'recusada', decidido_em = now()
  where id = _app and status = 'pendente';
  if not found then
    raise exception 'candidatura nao esta pendente' using errcode = '22023';
  end if;
end $$;

create function public.respond_assignment(_asg uuid, _aceitar boolean) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_a public.job_assignments;
  v_job public.jobs;
begin
  select * into v_a from public.job_assignments where id = _asg for update;
  if not found or v_a.worker_id is distinct from auth.uid() then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  select * into v_job from public.jobs where id = v_a.job_id;
  if v_a.status <> 'convocado' or v_job.status <> 'publicada' or v_job.data_inicio <= now() then
    raise exception 'convocacao indisponivel' using errcode = '22023';
  end if;
  update public.job_assignments
  set status = (case when _aceitar then 'confirmado' else 'recusado' end)::public.assignment_status,
      respondido_em = now()
  where id = _asg;
end $$;

create function public.cancel_assignment_by_worker(_asg uuid) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_a public.job_assignments;
  v_job public.jobs;
  v_janela int := public.setting_int('janela_cancelamento_horas', 24);
begin
  select * into v_a from public.job_assignments where id = _asg for update;
  if not found or v_a.worker_id is distinct from auth.uid() then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  select * into v_job from public.jobs where id = v_a.job_id;
  if v_a.status not in ('convocado', 'confirmado') or v_job.data_inicio <= now() then
    raise exception 'cancelamento indisponivel' using errcode = '22023';
  end if;
  update public.job_assignments
  set status = 'cancelado_trabalhador', cancelado_em = now(),
      cancelamento_tardio = (v_job.data_inicio - now() < make_interval(hours => v_janela))
  where id = _asg;
  update public.job_applications set status = 'retirada', decidido_em = now() where id = v_a.application_id;
end $$;

create function public.remove_assignment_by_org(_asg uuid) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_a public.job_assignments;
  v_job public.jobs;
begin
  select * into v_a from public.job_assignments where id = _asg for update;
  if not found or auth.uid() is null
     or not coalesce(public.org_papel(auth.uid(),
          (select organization_id from public.jobs where id = v_a.job_id)) in ('dono', 'gestor'), false) then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  select * into v_job from public.jobs where id = v_a.job_id;
  if v_a.status not in ('convocado', 'confirmado') or v_job.data_inicio <= now() then
    raise exception 'remocao indisponivel' using errcode = '22023';
  end if;
  update public.job_assignments set status = 'cancelado_contratante', cancelado_em = now() where id = _asg;
  update public.job_applications set status = 'recusada', decidido_em = now() where id = v_a.application_id;
end $$;

-- ---------------------------------------------------------------- presenca e alerta
create function public.mark_attendance(_asg uuid, _compareceu boolean) returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_a public.job_assignments;
  v_job public.jobs;
begin
  select * into v_a from public.job_assignments where id = _asg for update;
  if not found or auth.uid() is null or not public.job_org_member(auth.uid(), v_a.job_id) then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  select * into v_job from public.jobs where id = v_a.job_id;
  if v_job.data_inicio > now() then
    raise exception 'vaga ainda nao comecou' using errcode = '22023';
  end if;
  if v_a.status <> 'confirmado' then
    raise exception 'so contratado confirmado tem presenca' using errcode = '22023';
  end if;
  update public.job_assignments
  set status = (case when _compareceu then 'compareceu' else 'nao_compareceu' end)::public.assignment_status,
      presenca_marcada_por = auth.uid(), presenca_marcada_em = now()
  where id = _asg;
end $$;

-- Equipe corrige uma marcacao indevida (contestacao). Fica no historico de auditoria.
create function public.staff_set_attendance(_asg uuid, _status public.assignment_status, _motivo text)
returns void
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  if auth.uid() is null or not public.has_permission(auth.uid(), 'moderar') then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  if _status not in ('confirmado', 'compareceu', 'nao_compareceu') then
    raise exception 'status invalido' using errcode = '22023';
  end if;
  if nullif(trim(coalesce(_motivo, '')), '') is null then
    raise exception 'motivo obrigatorio' using errcode = '22023';
  end if;
  update public.job_assignments
  set status = _status, presenca_marcada_por = auth.uid(), presenca_marcada_em = now(),
      presenca_motivo = _motivo
  where id = _asg and status in ('confirmado', 'compareceu', 'nao_compareceu');
  if not found then
    raise exception 'registro nao encontrado' using errcode = '22023';
  end if;
end $$;

create function public.my_reliability()
returns table (nao_compareceu int, cancelamentos_tardios int, concluidos int)
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select * from public.worker_reliability(auth.uid())
$$;

-- Candidatos da vaga, so para a empresa dona, com o alerta de nao comparecimento.
create function public.org_list_applicants(_job uuid)
returns table (
  application_id uuid, worker_id uuid, nome text, foto_path text, apresentacao text,
  experiencia text, categorias text[], status public.application_status, mensagem text,
  candidatou_em timestamptz, nao_compareceu int, cancelamentos_tardios int, concluidos int,
  assignment_id uuid, assignment_status public.assignment_status
)
language plpgsql stable security definer set search_path = public, extensions, pg_temp as $$
begin
  if auth.uid() is null or not public.job_org_member(auth.uid(), _job) then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  return query
  select ap.id, ap.worker_id, p.nome, wp.foto_path, wp.apresentacao, wp.experiencia,
         coalesce((select array_agg(c.nome order by c.nome)
                   from public.worker_categories wc join public.categories c on c.id = wc.category_id
                   where wc.worker_id = ap.worker_id), '{}'),
         ap.status, ap.mensagem, ap.created_at,
         r.nao_compareceu, r.cancelamentos_tardios, r.concluidos,
         asg.id, asg.status
  from public.job_applications ap
  join public.profiles p on p.id = ap.worker_id
  join public.worker_profiles wp on wp.user_id = ap.worker_id
  cross join lateral public.worker_reliability(ap.worker_id) r
  left join public.job_assignments asg on asg.application_id = ap.id
  where ap.job_id = _job
  order by r.nao_compareceu asc, ap.created_at asc;
end $$;

-- ---------------------------------------------------------------- convites e indicacao
create function public.create_invite_link(
  _kind public.invite_kind, _job uuid default null, _max_usos int default null, _dias int default 30
) returns text
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_code text;
begin
  if v_uid is null or not exists (select 1 from public.profiles where id = v_uid and status = 'ativo') then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  if _dias is null or _dias < 1 or _dias > 365 then
    raise exception 'validade invalida' using errcode = '22023';
  end if;
  if (select count(*) from public.invite_links
      where created_by = v_uid and ativo and expira_em > now()) >= 50 then
    raise exception 'limite de links ativos' using errcode = '53400';
  end if;
  if _kind = 'vaga' then
    if _job is null or not exists (select 1 from public.jobs where id = _job and status = 'publicada') then
      raise exception 'vaga indisponivel' using errcode = '22023';
    end if;
  elsif _job is not null then
    raise exception 'link de cadastro nao tem vaga' using errcode = '22023';
  end if;
  v_code := encode(extensions.gen_random_bytes(6), 'hex');
  insert into public.invite_links (code, kind, job_id, created_by, max_usos, expira_em)
  values (v_code, _kind, case when _kind = 'vaga' then _job end, v_uid, _max_usos,
          now() + make_interval(days => _dias));
  return v_code;
end $$;

-- Publica (anon): o que a pagina do link mostra. Nada de dados pessoais alem do primeiro nome.
create function public.resolve_invite_link(_code text)
returns table (kind public.invite_kind, job_id uuid, titulo text, convidado_por text)
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select l.kind, l.job_id, j.titulo, split_part(coalesce(p.nome, ''), ' ', 1)
  from public.invite_links l
  join public.profiles p on p.id = l.created_by
  left join public.jobs j on j.id = l.job_id
  where l.code = _code and l.ativo and l.expira_em > now()
    and (l.max_usos is null or l.usos < l.max_usos)
    and (l.kind = 'cadastro' or j.status = 'publicada')
$$;

-- Registra quem indicou o novo usuario (so nos primeiros 7 dias da conta, uma vez).
create function public.claim_referral(_code text) returns boolean
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_link public.invite_links;
begin
  if v_uid is null then
    raise exception 'sem permissao' using errcode = '42501';
  end if;
  select * into v_link from public.invite_links
  where code = _code and ativo and expira_em > now() and (max_usos is null or usos < max_usos);
  if not found or v_link.created_by = v_uid then
    return false;
  end if;
  update public.profiles set indicado_por = v_link.created_by
  where id = v_uid and indicado_por is null and created_at > now() - interval '7 days';
  if not found then
    return false;
  end if;
  if v_link.kind = 'cadastro' then
    update public.invite_links set usos = usos + 1 where id = v_link.id;
  end if;
  return true;
end $$;

-- ---------------------------------------------------------------- vitrine publica de vagas
-- Sem endereco exato, sem dados da empresa alem do nome. Aberta sem login conforme configuracao.
drop view public.public_worker_view;

create view public.public_jobs as
select j.id, coalesce(o.nome_fantasia, o.razao_social) as empresa, j.titulo, j.descricao,
       j.bairro, j.category_id, c.nome as categoria, j.city_id, ci.nome as cidade, ci.estado,
       j.data_inicio, j.data_fim, j.vagas_total, public.job_filled(j.id) as vagas_preenchidas,
       j.valor_diaria_cents
from public.jobs j
join public.organizations o on o.id = j.organization_id and not o.bloqueado
join public.categories c on c.id = j.category_id
join public.cities ci on ci.id = j.city_id
where j.status = 'publicada' and j.data_inicio > now()
  and (auth.uid() is not null
       or coalesce((select (valor)::text::boolean from public.app_settings
                    where chave = 'vagas_publicas_sem_login'), true));

-- ---------------------------------------------------------------- fecha a exposicao das funcoes novas
do $$
declare
  f oid;
begin
  for f in select p.oid from pg_proc p
           where p.pronamespace = 'public'::regnamespace
             and p.oid not in (select oid from _fn_antes) loop
    execute format('revoke execute on function %s from public, anon, authenticated', f::regprocedure);
  end loop;
end $$;
drop table _fn_antes;
