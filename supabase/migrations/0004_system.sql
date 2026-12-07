-- GiraJob | Fase 0 | 0004: LGPD (consentimentos, pedidos) e gatilhos de auditoria

create table public.consents (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  finalidade text not null,
  concedido boolean not null,
  em timestamptz not null default now()
);

create table public.data_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  tipo text not null check (tipo in ('acesso', 'correcao', 'exclusao', 'portabilidade', 'outro')),
  status text not null default 'aberto' check (status in ('aberto', 'em_andamento', 'concluido', 'negado')),
  prazo date not null default (current_date + 15),
  created_at timestamptz not null default now()
);

-- Auditoria automatica das tabelas sensiveis.
create trigger audit_user_roles after insert or update or delete on public.user_roles
  for each row execute function public.audit_row();
create trigger audit_role_permissions after insert or update or delete on public.role_permissions
  for each row execute function public.audit_row();
create trigger audit_admin_invites after insert or update or delete on public.admin_invites
  for each row execute function public.audit_row();
create trigger audit_organizations after insert or update or delete on public.organizations
  for each row execute function public.audit_row();
create trigger audit_organization_members after insert or update or delete on public.organization_members
  for each row execute function public.audit_row();
create trigger audit_worker_documents after insert or update or delete on public.worker_documents
  for each row execute function public.audit_row();
create trigger audit_app_settings after insert or update or delete on public.app_settings
  for each row execute function public.audit_row();
create trigger audit_categories after insert or update or delete on public.categories
  for each row execute function public.audit_row();
-- Perfil: registra apenas a mudanca de status (bloqueio/liberacao), sem dados pessoais no log.
create function public.audit_profile_status() returns trigger
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  insert into public.audit_log (tabela, registro_id, acao, antes, depois, por, origem)
  values ('profiles', new.id::text, 'UPDATE',
          jsonb_build_object('status', old.status),
          jsonb_build_object('status', new.status),
          auth.uid(), current_user);
  return null;
end $$;

create trigger audit_profiles_status after update on public.profiles
  for each row when (old.status is distinct from new.status)
  execute function public.audit_profile_status();
