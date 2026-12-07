-- GiraJob | Fase 0 | 0005: RLS e privilegios
-- Regra: nenhuma tabela sem RLS. Escritas sensiveis so por funcoes de servidor.
-- Em migracoes futuras, toda tabela/funcao nova repete este padrao (ha teste que falha se esquecer).

alter table public.profiles enable row level security;
alter table public.permissions enable row level security;
alter table public.role_permissions enable row level security;
alter table public.user_roles enable row level security;
alter table public.admin_invites enable row level security;
alter table public.audit_log enable row level security;
alter table public.app_settings enable row level security;
alter table public.cities enable row level security;
alter table public.regions enable row level security;
alter table public.categories enable row level security;
alter table public.organizations enable row level security;
alter table public.organization_members enable row level security;
alter table public.worker_profiles enable row level security;
alter table public.worker_documents enable row level security;
alter table public.worker_categories enable row level security;
alter table public.worker_regions enable row level security;
alter table public.worker_certifications enable row level security;
alter table public.consents enable row level security;
alter table public.data_requests enable row level security;

-- ---------------------------------------------------------------- privilegios de tabela
revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;

grant select on public.categories, public.cities, public.regions to anon;

grant select on
  public.profiles, public.permissions, public.role_permissions, public.user_roles,
  public.admin_invites, public.audit_log, public.app_settings, public.cities, public.regions,
  public.categories, public.organizations, public.organization_members, public.worker_profiles,
  public.worker_documents, public.worker_categories, public.worker_regions,
  public.worker_certifications, public.consents, public.data_requests
to authenticated;

grant update on public.profiles, public.worker_profiles, public.organizations to authenticated;
grant insert, update on public.app_settings to authenticated;
grant insert, update, delete on public.categories, public.cities, public.regions to authenticated;
grant insert, update, delete on public.worker_documents, public.worker_certifications to authenticated;
grant insert, delete on public.worker_categories, public.worker_regions to authenticated;
grant insert on public.consents to authenticated;
grant insert, update on public.data_requests to authenticated;

grant all on all tables in schema public to service_role;
grant all on all sequences in schema public to service_role;

-- ---------------------------------------------------------------- privilegios de funcao
revoke execute on all functions in schema public from public, anon, authenticated;

grant execute on function
  public.has_role(uuid, public.app_role),
  public.has_permission(uuid, text),
  public.is_staff(uuid),
  public.is_org_member(uuid, uuid),
  public.org_papel(uuid, uuid),
  public.is_privileged(),
  public.is_valid_cpf(text),
  public.is_valid_cnpj(text),
  public.is_worker_adult(uuid),
  public.admin_create_invite(text, public.app_role, int),
  public.admin_set_role(uuid, public.app_role, boolean),
  public.admin_set_role_permission(public.app_role, text, boolean),
  public.create_organization(public.org_type, text, text, text, text, uuid),
  public.org_add_member(uuid, uuid, public.org_member_role),
  public.worker_has_identity_docs(uuid),
  public.worker_submit_identity(text),
  public.review_worker_identity(uuid, boolean, date, boolean, text),
  public.staff_view_worker_identity(uuid)
to authenticated;

grant execute on function
  public.assert_worker_adult(uuid),
  public.bootstrap_first_admin_invite(text)
to service_role;

-- ---------------------------------------------------------------- politicas

-- profiles
create policy profiles_select_own on public.profiles for select to authenticated
  using (id = (select auth.uid()));
create policy profiles_select_staff on public.profiles for select to authenticated
  using (public.has_permission((select auth.uid()), 'ver_dados_trabalhadores')
         or public.has_permission((select auth.uid()), 'gerenciar_usuarios'));
create policy profiles_update_own on public.profiles for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));
create policy profiles_update_admin on public.profiles for update to authenticated
  using (public.has_permission((select auth.uid()), 'gerenciar_usuarios')
         or public.has_permission((select auth.uid()), 'moderar'))
  with check (true);

-- papeis e permissoes (somente leitura; escrita por funcoes)
create policy user_roles_select_own on public.user_roles for select to authenticated
  using (user_id = (select auth.uid()));
create policy user_roles_select_admin on public.user_roles for select to authenticated
  using (public.has_permission((select auth.uid()), 'gerenciar_usuarios'));
create policy permissions_select_staff on public.permissions for select to authenticated
  using (public.is_staff((select auth.uid())));
create policy role_permissions_select_staff on public.role_permissions for select to authenticated
  using (public.is_staff((select auth.uid())));
create policy admin_invites_select_admin on public.admin_invites for select to authenticated
  using (public.has_permission((select auth.uid()), 'gerenciar_usuarios'));

-- auditoria: so leitura, por quem tem a permissao
create policy audit_log_select on public.audit_log for select to authenticated
  using (public.has_permission((select auth.uid()), 'ver_auditoria'));

-- configuracoes
create policy app_settings_select on public.app_settings for select to authenticated
  using (publico or public.is_staff((select auth.uid())));
create policy app_settings_insert on public.app_settings for insert to authenticated
  with check (public.has_permission((select auth.uid()), 'configurar_sistema'));
create policy app_settings_update on public.app_settings for update to authenticated
  using (public.has_permission((select auth.uid()), 'configurar_sistema'))
  with check (public.has_permission((select auth.uid()), 'configurar_sistema'));

-- catalogos: leitura publica do que esta ativo
create policy categories_select_anon on public.categories for select to anon using (ativa);
create policy categories_select_auth on public.categories for select to authenticated
  using (ativa or public.has_permission((select auth.uid()), 'configurar_sistema'));
create policy categories_write on public.categories for all to authenticated
  using (public.has_permission((select auth.uid()), 'configurar_sistema'))
  with check (public.has_permission((select auth.uid()), 'configurar_sistema'));

create policy cities_select_anon on public.cities for select to anon using (ativa);
create policy cities_select_auth on public.cities for select to authenticated
  using (ativa or public.has_permission((select auth.uid()), 'configurar_sistema'));
create policy cities_write on public.cities for all to authenticated
  using (public.has_permission((select auth.uid()), 'configurar_sistema'))
  with check (public.has_permission((select auth.uid()), 'configurar_sistema'));

create policy regions_select_anon on public.regions for select to anon using (ativa);
create policy regions_select_auth on public.regions for select to authenticated
  using (ativa or public.has_permission((select auth.uid()), 'configurar_sistema'));
create policy regions_write on public.regions for all to authenticated
  using (public.has_permission((select auth.uid()), 'configurar_sistema'))
  with check (public.has_permission((select auth.uid()), 'configurar_sistema'));

-- empresas
create policy organizations_select on public.organizations for select to authenticated
  using (public.is_org_member((select auth.uid()), id) or public.is_staff((select auth.uid())));
create policy organizations_update_member on public.organizations for update to authenticated
  using (public.org_papel((select auth.uid()), id) in ('dono', 'gestor'))
  with check (public.org_papel((select auth.uid()), id) in ('dono', 'gestor'));
create policy organizations_update_staff on public.organizations for update to authenticated
  using (public.has_permission((select auth.uid()), 'aprovar_contratantes'))
  with check (public.has_permission((select auth.uid()), 'aprovar_contratantes'));

create policy org_members_select on public.organization_members for select to authenticated
  using (user_id = (select auth.uid())
         or public.is_org_member((select auth.uid()), organization_id)
         or public.is_staff((select auth.uid())));

-- trabalhador
create policy worker_profiles_select_own on public.worker_profiles for select to authenticated
  using (user_id = (select auth.uid()));
create policy worker_profiles_select_staff on public.worker_profiles for select to authenticated
  using (public.has_permission((select auth.uid()), 'ver_dados_trabalhadores'));
create policy worker_profiles_update_own on public.worker_profiles for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

create policy worker_documents_select_own on public.worker_documents for select to authenticated
  using (worker_id = (select auth.uid()));
create policy worker_documents_select_staff on public.worker_documents for select to authenticated
  using (public.has_permission((select auth.uid()), 'validar_documentos'));
create policy worker_documents_insert_own on public.worker_documents for insert to authenticated
  with check (worker_id = (select auth.uid())
              and public.has_role((select auth.uid()), 'trabalhador'));
create policy worker_documents_update_staff on public.worker_documents for update to authenticated
  using (public.has_permission((select auth.uid()), 'validar_documentos'))
  with check (public.has_permission((select auth.uid()), 'validar_documentos'));
-- Documento de identidade nao pode ser apagado enquanto a identidade esta em analise ou aprovada.
create policy worker_documents_delete_own on public.worker_documents for delete to authenticated
  using (
    worker_id = (select auth.uid())
    and status_validacao in ('pendente', 'rejeitado')
    and (tipo not in ('cnh', 'rg_frente', 'rg_verso', 'selfie_documento')
         or exists (select 1 from public.worker_profiles wp
                    where wp.user_id = worker_id
                      and wp.identidade_status in ('nao_enviada', 'rejeitada', 'menor_de_idade')))
  );

create policy worker_categories_select on public.worker_categories for select to authenticated
  using (worker_id = (select auth.uid())
         or public.has_permission((select auth.uid()), 'ver_dados_trabalhadores'));
create policy worker_categories_insert on public.worker_categories for insert to authenticated
  with check (worker_id = (select auth.uid())
              and public.has_role((select auth.uid()), 'trabalhador'));
create policy worker_categories_delete on public.worker_categories for delete to authenticated
  using (worker_id = (select auth.uid()));

create policy worker_regions_select on public.worker_regions for select to authenticated
  using (worker_id = (select auth.uid())
         or public.has_permission((select auth.uid()), 'ver_dados_trabalhadores'));
create policy worker_regions_insert on public.worker_regions for insert to authenticated
  with check (worker_id = (select auth.uid())
              and public.has_role((select auth.uid()), 'trabalhador'));
create policy worker_regions_delete on public.worker_regions for delete to authenticated
  using (worker_id = (select auth.uid()));

create policy worker_certs_select on public.worker_certifications for select to authenticated
  using (worker_id = (select auth.uid())
         or public.has_permission((select auth.uid()), 'ver_dados_trabalhadores'));
create policy worker_certs_write on public.worker_certifications for all to authenticated
  using (worker_id = (select auth.uid()))
  with check (worker_id = (select auth.uid())
              and public.has_role((select auth.uid()), 'trabalhador'));

-- LGPD
create policy consents_select_own on public.consents for select to authenticated
  using (user_id = (select auth.uid()));
create policy consents_insert_own on public.consents for insert to authenticated
  with check (user_id = (select auth.uid()));
create policy data_requests_select_own on public.data_requests for select to authenticated
  using (user_id = (select auth.uid())
         or public.has_permission((select auth.uid()), 'gerenciar_usuarios'));
create policy data_requests_insert_own on public.data_requests for insert to authenticated
  with check (user_id = (select auth.uid()));
create policy data_requests_update_admin on public.data_requests for update to authenticated
  using (public.has_permission((select auth.uid()), 'gerenciar_usuarios'))
  with check (public.has_permission((select auth.uid()), 'gerenciar_usuarios'));
