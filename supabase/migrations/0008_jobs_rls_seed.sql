-- GiraJob | Fase 1a | 0008: RLS, privilegios e configuracoes das vagas

alter table public.jobs enable row level security;
alter table public.job_locations enable row level security;
alter table public.job_applications enable row level security;
alter table public.job_assignments enable row level security;
alter table public.invite_links enable row level security;

revoke all on public.jobs, public.job_locations, public.job_applications, public.job_assignments,
  public.invite_links, public.public_jobs from public, anon, authenticated;

-- Somente leitura direta; toda escrita passa pelas funcoes.
grant select on public.jobs, public.job_locations, public.job_applications, public.job_assignments,
  public.invite_links to authenticated;
grant select on public.public_jobs to anon, authenticated;

grant all on public.jobs, public.job_locations, public.job_applications, public.job_assignments,
  public.invite_links to service_role;

-- ---------------------------------------------------------------- politicas
create policy jobs_select on public.jobs for select to authenticated
  using (public.is_org_member((select auth.uid()), organization_id)
         or public.has_permission((select auth.uid()), 'moderar')
         or public.worker_has_application((select auth.uid()), id));

create policy job_locations_select on public.job_locations for select to authenticated
  using (public.job_org_member((select auth.uid()), job_id)
         or public.has_permission((select auth.uid()), 'moderar')
         or public.worker_can_see_location((select auth.uid()), job_id));

create policy job_applications_select on public.job_applications for select to authenticated
  using (worker_id = (select auth.uid())
         or public.job_org_member((select auth.uid()), job_id)
         or public.has_permission((select auth.uid()), 'moderar'));

create policy job_assignments_select on public.job_assignments for select to authenticated
  using (worker_id = (select auth.uid())
         or public.job_org_member((select auth.uid()), job_id)
         or public.has_permission((select auth.uid()), 'moderar'));

create policy invite_links_select on public.invite_links for select to authenticated
  using (created_by = (select auth.uid())
         or public.has_permission((select auth.uid()), 'moderar'));

-- ---------------------------------------------------------------- funcoes liberadas
grant execute on function
  public.job_org_member(uuid, uuid),
  public.worker_has_application(uuid, uuid),
  public.worker_can_see_location(uuid, uuid),
  public.create_job(uuid, uuid, uuid, text, text, text, timestamptz, timestamptz, int, int, text, text),
  public.update_job(uuid, text, text, text, timestamptz, timestamptz, int, int, text, text),
  public.publish_job(uuid),
  public.cancel_job(uuid, text),
  public.close_job(uuid),
  public.apply_to_job(uuid, text, text),
  public.withdraw_application(uuid),
  public.select_applicant(uuid),
  public.reject_applicant(uuid),
  public.respond_assignment(uuid, boolean),
  public.cancel_assignment_by_worker(uuid),
  public.remove_assignment_by_org(uuid),
  public.mark_attendance(uuid, boolean),
  public.staff_set_attendance(uuid, public.assignment_status, text),
  public.my_reliability(),
  public.org_list_applicants(uuid),
  public.create_invite_link(public.invite_kind, uuid, int, int),
  public.claim_referral(text)
to authenticated;

-- A vitrine usa job_filled como dono da view; o app nao precisa chama-la.
grant execute on function public.resolve_invite_link(text) to anon, authenticated;

-- ---------------------------------------------------------------- configuracoes
insert into public.app_settings (chave, valor, descricao, publico) values
  ('vagas_publicas_sem_login', 'true'::jsonb, 'Lista de vagas visivel sem login', true),
  ('noshow_janela_dias', '90'::jsonb, 'Janela (dias) do alerta de nao comparecimento e cancelamento tardio', true),
  ('vaga_antecedencia_minima_horas', '2'::jsonb, 'Antecedencia minima (horas) entre publicar e o inicio da vaga', false)
on conflict do nothing;
