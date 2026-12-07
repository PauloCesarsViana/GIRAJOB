-- GiraJob | Fase 1a | 0009: encerramento automatico de vagas vencidas

-- Encerra vagas publicadas que ja terminaram, recusa candidaturas pendentes e
-- convocacoes sem resposta. Roda pelo pg_cron (servico), nunca pelo app.
create function public.close_expired_jobs() returns int
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare
  v_ids uuid[];
begin
  select coalesce(array_agg(id), '{}') into v_ids
  from public.jobs where status = 'publicada' and data_fim < now();

  update public.job_assignments set status = 'recusado'
  where job_id = any (v_ids) and status = 'convocado';
  update public.job_applications set status = 'recusada', decidido_em = now()
  where job_id = any (v_ids) and status = 'pendente';
  update public.jobs set status = 'encerrada' where id = any (v_ids);

  return coalesce(array_length(v_ids, 1), 0);
end $$;

revoke execute on function public.close_expired_jobs() from public, anon, authenticated;
grant execute on function public.close_expired_jobs() to service_role;

-- Agenda de hora em hora quando o pg_cron existe (Supabase: ativar em Database > Extensions).
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    perform cron.schedule('girajob-encerrar-vagas', '5 * * * *', 'select public.close_expired_jobs()');
  end if;
end $$;
