-- GiraJob | Fase 1a | testes de vagas, candidaturas, contratacao, presenca e convites
-- Roda na mesma transacao do access_tests.sql (usa seus usuarios: admin, op, w1, w2, wminor, c1, c2).

-- ------------------------------------------------------------ apoio
create function tests.make_adult_worker(_email text, _cpf9 text) returns uuid
language plpgsql as $$
declare
  v uuid;
begin
  v := tests.signup(_email, jsonb_build_object('tipo_cadastro', 'trabalhador',
         'data_nascimento', '1990-01-01', 'nome', initcap(split_part(_email, '@', 1)) || ' Teste'));
  perform tests.login(v);
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values
    (v, 'rg_frente', v || '/f.png'), (v, 'rg_verso', v || '/v.png'), (v, 'selfie_documento', v || '/s.png');
  perform public.worker_submit_identity(tests.make_cpf(_cpf9));
  perform tests.logout();
  perform tests.login(tests.u('op'));
  perform public.review_worker_identity(v, true, (current_date - interval '30 years')::date, true);
  perform tests.logout();
  return v;
end $$;

-- Cria vaga como a empresa e publica (se pedido). Chamar sem estar logado.
create function tests.mkjob(_user uuid, _org uuid, _vagas int, _start interval,
                            _dur interval default '6 hours', _pub boolean default true) returns uuid
language plpgsql as $$
declare
  v uuid;
begin
  perform tests.login(_user);
  v := public.create_job(_org, (select id from public.categories where nome like 'Garcom%'),
         (select id from public.cities limit 1), 'Vaga de teste', 'Descricao', 'Centro',
         now() + _start, now() + _start + _dur, _vagas, 12000, 'Rua A, 100', 'Falar com a gerente');
  if _pub then perform public.publish_job(v); end if;
  perform tests.logout();
  return v;
end $$;

-- Candidata, seleciona e (opcional) aceita. Retorna o id da convocacao.
create function tests.hire(_job uuid, _worker uuid, _manager uuid, _accept boolean default true) returns uuid
language plpgsql as $$
declare
  v_app uuid;
  v_asg uuid;
begin
  perform tests.login(_worker);
  v_app := public.apply_to_job(_job);
  perform tests.logout();
  perform tests.login(_manager);
  v_asg := public.select_applicant(v_app);
  perform tests.logout();
  if _accept then
    perform tests.login(_worker);
    perform public.respond_assignment(v_asg, true);
    perform tests.logout();
  end if;
  return v_asg;
end $$;

grant execute on all functions in schema tests to public;

do $$
declare
  v_w3 uuid;
  v_w4 uuid;
begin
  v_w3 := tests.make_adult_worker('w3@t.test', '123123123');
  v_w4 := tests.make_adult_worker('w4@t.test', '321321321');
  insert into tests.ctx values ('w3', v_w3), ('w4', v_w4);
  insert into tests.ctx
  select 'org1', organization_id from public.organization_members where user_id = tests.u('c1');
  insert into tests.ctx
  select 'org2', organization_id from public.organization_members where user_id = tests.u('c2');
end $$;

-- ------------------------------------------------------------ vagas
select tests.t('vagas: so dono/gestor da propria empresa cria; rascunho fica privado', $q$
declare
  v uuid;
  n int;
begin
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$select public.create_job(%L, (select id from public.categories limit 1), (select id from public.cities limit 1), 'Vaga', 'x', 'y', now() + interval '3 days', now() + interval '3 days 6 hours', 2, 10000, 'Rua', null)$$, tests.u('org1')), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('c2'));
  perform tests.throws(format($$select public.create_job(%L, (select id from public.categories limit 1), (select id from public.cities limit 1), 'Vaga', 'x', 'y', now() + interval '3 days', now() + interval '3 days 6 hours', 2, 10000, 'Rua', null)$$, tests.u('org1')), 'sem permissao');
  perform tests.logout();
  v := tests.mkjob(tests.u('c1'), tests.u('org1'), 2, interval '3 days', interval '6 hours', false);
  perform tests.login(tests.u('c1'));
  select count(*) into n from public.jobs where id = v;
  perform tests.ok(n = 1, 'empresa ve o rascunho');
  perform tests.logout();
  perform tests.login(tests.u('c2'));
  select count(*) into n from public.jobs where id = v;
  perform tests.ok(n = 0, 'outra empresa nao ve');
  perform tests.throws(format($$select public.publish_job(%L)$$, v), 'sem permissao');
  perform tests.logout();
  perform tests.as_anon();
  select count(*) into n from public.public_jobs where id = v;
  perform tests.ok(n = 0, 'rascunho nao aparece na vitrine');
  perform tests.logout();
end $q$);

select tests.t('vagas: dados invalidos e inicio no passado sao recusados', $q$
declare
  v uuid;
begin
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$select public.create_job(%L, (select id from public.categories limit 1), (select id from public.cities limit 1), 'Vaga', 'x', 'y', now() + interval '3 days', now() + interval '3 days 6 hours', 0, 10000, 'Rua', null)$$, tests.u('org1')), 'violates check');
  perform tests.throws(format($$select public.create_job(%L, (select id from public.categories limit 1), (select id from public.cities limit 1), 'Vaga', 'x', 'y', now() + interval '3 days', now() + interval '3 days 6 hours', 2, 0, 'Rua', null)$$, tests.u('org1')), 'violates check');
  perform tests.throws(format($$select public.create_job(%L, (select id from public.categories limit 1), (select id from public.cities limit 1), 'Vaga', 'x', 'y', now() + interval '3 days 6 hours', now() + interval '3 days', 2, 10000, 'Rua', null)$$, tests.u('org1')), 'violates check');
  perform tests.throws(format($$select public.create_job(%L, (select id from public.categories limit 1), (select id from public.cities limit 1), 'Vaga', 'x', 'y', now() + interval '3 days', now() + interval '3 days 6 hours', 2, 10000, '  ', null)$$, tests.u('org1')), 'endereco obrigatorio');
  v := public.create_job(tests.u('org1'), (select id from public.categories limit 1), (select id from public.cities limit 1),
         'Vaga passada', 'x', 'y', now() - interval '1 day', now() - interval '1 day' + interval '6 hours', 1, 10000, 'Rua', null);
  perform tests.throws(format($$select public.publish_job(%L)$$, v), 'inicio muito proximo');
  perform tests.logout();
end $q$);

select tests.t('vagas: apos publicar, data, valor e local nao mudam; vagas nao caem abaixo dos contratados', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 2, interval '17 days');
begin
  perform tests.hire(v, tests.u('w1'), tests.u('c1'));
  perform tests.hire(v, tests.u('w3'), tests.u('c1'));
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$select public.update_job(%L, _diaria_cents => 99999)$$, v), 'campo nao editavel');
  perform tests.throws(format($$select public.update_job(%L, _endereco => 'Outro lugar')$$, v), 'campo nao editavel');
  perform tests.throws(format($$select public.update_job(%L, _inicio => now() + interval '30 days')$$, v), 'campo nao editavel');
  perform tests.throws(format($$select public.update_job(%L, _vagas => 1)$$, v), 'vagas abaixo');
  perform public.update_job(v, _titulo => 'Titulo novo', _vagas => 3, _instrucoes => 'Entrada pelos fundos');
  perform tests.logout();
  perform tests.ok((select titulo from public.jobs where id = v) = 'Titulo novo', 'titulo mudou');
  perform tests.ok((select vagas_total from public.jobs where id = v) = 3, 'vagas aumentaram');
  perform tests.login(tests.u('c2'));
  perform tests.throws(format($$select public.update_job(%L, _titulo => 'Hack')$$, v), 'sem permissao');
  perform tests.logout();
end $q$);

select tests.t('publicar exige empresa aprovada e nao bloqueada', $q$
declare
  v uuid := tests.mkjob(tests.u('c2'), tests.u('org2'), 1, interval '19 days', interval '6 hours', false);
  vp uuid := tests.mkjob(tests.u('c2'), tests.u('org2'), 1, interval '20 days');
  n int;
begin
  update public.organizations set bloqueado = true where id = tests.u('org2');
  perform tests.login(tests.u('c2'));
  perform tests.throws(format($$select public.publish_job(%L)$$, v), 'empresa nao aprovada');
  perform tests.throws(format($$select public.create_job(%L, (select id from public.categories limit 1), (select id from public.cities limit 1), 'V', 'x', 'y', now() + interval '3 days', now() + interval '3 days 6 hours', 1, 10000, 'Rua', null)$$, tests.u('org2')), 'empresa bloqueada');
  perform tests.logout();
  perform tests.as_anon();
  select count(*) into n from public.public_jobs where id = vp;
  perform tests.ok(n = 0, 'vaga de empresa bloqueada some da vitrine');
  perform tests.logout();
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$select public.apply_to_job(%L)$$, vp), 'vaga indisponivel');
  perform tests.logout();
  update public.organizations set bloqueado = false, status_aprovacao = 'pendente' where id = tests.u('org2');
  perform tests.login(tests.u('c2'));
  perform tests.throws(format($$select public.publish_job(%L)$$, v), 'empresa nao aprovada');
  perform tests.logout();
  update public.organizations set status_aprovacao = 'aprovada' where id = tests.u('org2');
  perform tests.login(tests.u('c2'));
  perform public.publish_job(v);
  perform tests.logout();
end $q$);

-- ------------------------------------------------------------ vitrine
select tests.t('vitrine publica: sem endereco, aberta ou fechada pela configuracao', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 3, interval '21 days');
  n int;
begin
  perform tests.ok(not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'public_jobs'
      and (column_name ilike '%endereco%' or column_name ilike '%instrucoes%' or column_name ilike '%documento%'
           or column_name ilike '%created_by%' or column_name ilike '%organization%')), 'colunas seguras');
  perform tests.as_anon();
  select count(*) into n from public.public_jobs where id = v;
  perform tests.ok(n = 1, 'anonimo ve a vaga publicada');
  perform tests.throws($$select * from public.jobs$$, 'permission denied');
  perform tests.throws($$select * from public.job_locations$$, 'permission denied');
  perform tests.throws($$select * from public.job_applications$$, 'permission denied');
  perform tests.logout();
  update public.app_settings set valor = 'false'::jsonb where chave = 'vagas_publicas_sem_login';
  perform tests.as_anon();
  select count(*) into n from public.public_jobs;
  perform tests.ok(n = 0, 'com a configuracao fechada, anonimo nao ve nada');
  perform tests.logout();
  perform tests.login(tests.u('w1'));
  select count(*) into n from public.public_jobs where id = v;
  perform tests.ok(n = 1, 'logado continua vendo');
  perform tests.logout();
  update public.app_settings set valor = 'true'::jsonb where chave = 'vagas_publicas_sem_login';
end $q$);

-- ------------------------------------------------------------ candidatura
select tests.t('candidatura: so trabalhador maior de idade com identidade aprovada', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 3, interval '10 days');
  v_app uuid;
begin
  perform tests.login(tests.u('wminor'));
  perform tests.throws(format($$select public.apply_to_job(%L)$$, v), 'maioridade nao validada');
  perform tests.logout();
  perform tests.login(tests.u('w2'));
  perform tests.throws(format($$select public.apply_to_job(%L)$$, v), 'maioridade nao validada');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$select public.apply_to_job(%L)$$, v), 'sem permissao');
  perform tests.logout();
  perform tests.as_anon();
  perform tests.throws(format($$select public.apply_to_job(%L)$$, v), 'permission denied');
  perform tests.logout();
  perform tests.login(tests.u('w1'));
  v_app := public.apply_to_job(v, 'Tenho experiencia');
  perform tests.throws(format($$select public.apply_to_job(%L)$$, v), 'ja candidatado');
  perform tests.logout();
  perform tests.ok((select count(*) from public.job_applications where job_id = v) = 1, 'so a candidatura valida existe');
end $q$);

select tests.t('candidatura: identidade que deixa de ser aprovada trava a selecao', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 3, interval '22 days');
  v_app uuid;
begin
  perform tests.login(tests.u('w4'));
  v_app := public.apply_to_job(v);
  perform tests.logout();
  update public.worker_profiles set identidade_status = 'rejeitada' where user_id = tests.u('w4');
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$select public.select_applicant(%L)$$, v_app), 'trabalhador indisponivel');
  perform tests.logout();
  update public.worker_profiles set identidade_status = 'aprovada' where user_id = tests.u('w4');
end $q$);

select tests.t('candidatura: vaga passada, cancelada ou rascunho nao recebe; conta bloqueada nao candidata', $q$
declare
  v_draft uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '23 days', interval '6 hours', false);
  v_canc uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '24 days');
  v_ok uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '25 days');
begin
  perform tests.login(tests.u('c1'));
  perform public.cancel_job(v_canc, 'desistencia');
  perform tests.logout();
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$select public.apply_to_job(%L)$$, v_draft), 'vaga indisponivel');
  perform tests.throws(format($$select public.apply_to_job(%L)$$, v_canc), 'vaga indisponivel');
  perform tests.logout();
  update public.profiles set status = 'bloqueado' where id = tests.u('w4');
  perform tests.login(tests.u('w4'));
  perform tests.throws(format($$select public.apply_to_job(%L)$$, v_ok), 'sem permissao');
  perform tests.logout();
  update public.profiles set status = 'ativo' where id = tests.u('w4');
end $q$);

select tests.t('candidatura: retirar e se candidatar de novo; ninguem mexe na candidatura alheia', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 3, interval '26 days');
  v_app uuid;
begin
  perform tests.login(tests.u('w3'));
  v_app := public.apply_to_job(v);
  perform tests.logout();
  perform tests.login(tests.u('w4'));
  perform tests.throws(format($$select public.withdraw_application(%L)$$, v_app), 'nao pode ser retirada');
  perform tests.throws(format($$update public.job_applications set status = 'selecionada' where id = %L$$, v_app), 'permission denied');
  perform tests.logout();
  perform tests.login(tests.u('w3'));
  perform public.withdraw_application(v_app);
  perform tests.ok(public.apply_to_job(v) = v_app, 'recandidatura reaproveita o registro');
  perform tests.logout();
  perform tests.ok((select status from public.job_applications where id = v_app) = 'pendente', 'voltou a pendente');
end $q$);

select tests.t('candidaturas: cada um ve so o seu; empresa ve as das suas vagas', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 3, interval '27 days');
  n int;
begin
  perform tests.login(tests.u('w1')); perform public.apply_to_job(v); perform tests.logout();
  perform tests.login(tests.u('w3')); perform public.apply_to_job(v); perform tests.logout();
  perform tests.login(tests.u('w1'));
  select count(*) into n from public.job_applications where job_id = v;
  perform tests.ok(n = 1, 'trabalhador ve so a propria');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  select count(*) into n from public.job_applications where job_id = v;
  perform tests.ok(n = 2, 'empresa dona ve as duas');
  perform tests.logout();
  perform tests.login(tests.u('c2'));
  select count(*) into n from public.job_applications where job_id = v;
  perform tests.ok(n = 0, 'outra empresa nao ve');
  perform tests.throws(format($$select * from public.org_list_applicants(%L)$$, v), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$select * from public.org_list_applicants(%L)$$, v), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('op'));
  select count(*) into n from public.job_applications where job_id = v;
  perform tests.ok(n = 2, 'moderacao ve');
  perform tests.logout();
end $q$);

select tests.t('lista de candidatos: nome e historico, sem dado pessoal sensivel', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 3, interval '28 days');
  r record;
  n int := 0;
begin
  perform tests.login(tests.u('w1')); perform public.apply_to_job(v); perform tests.logout();
  perform tests.ok(not exists (
    select 1 from pg_proc p, unnest(p.proargnames) a
    where p.proname = 'org_list_applicants'
      and (a ilike '%cpf%' or a ilike '%nasc%' or a ilike '%telefone%' or a ilike '%email%' or a ilike '%whats%' or a ilike '%doc%')), 'sem colunas sensiveis');
  perform tests.login(tests.u('c1'));
  for r in select * from public.org_list_applicants(v) loop
    n := n + 1;
    perform tests.ok(r.nome is not null and r.nao_compareceu = 0, 'candidato com historico zerado');
  end loop;
  perform tests.ok(n = 1, 'uma linha');
  perform tests.logout();
end $q$);

-- ------------------------------------------------------------ selecao e contratacao
select tests.t('selecao: so a empresa dona, respeitando lotacao e status', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '11 days');
  a1 uuid; a3 uuid; asg uuid;
begin
  perform tests.login(tests.u('w1')); a1 := public.apply_to_job(v); perform tests.logout();
  perform tests.login(tests.u('w3')); a3 := public.apply_to_job(v); perform tests.logout();
  perform tests.login(tests.u('c2'));
  perform tests.throws(format($$select public.select_applicant(%L)$$, a1), 'sem permissao');
  perform tests.throws(format($$select public.reject_applicant(%L)$$, a1), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$select public.select_applicant(%L)$$, a1), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  asg := public.select_applicant(a1);
  perform tests.throws(format($$select public.select_applicant(%L)$$, a3), 'vagas preenchidas');
  perform tests.throws(format($$select public.select_applicant(%L)$$, a1), 'nao esta pendente');
  perform public.reject_applicant(a3);
  perform tests.throws(format($$select public.reject_applicant(%L)$$, a3), 'nao esta pendente');
  perform tests.logout();
  perform tests.ok((select status from public.job_assignments where id = asg) = 'convocado', 'convocado');
  perform tests.ok((select status from public.job_applications where id = a1) = 'selecionada', 'candidatura selecionada');
  perform tests.ok((select vagas_preenchidas from public.public_jobs where id = v) = 1, 'vitrine mostra 1 preenchida');
end $q$);

select tests.t('selecao: a lotacao nao estoura com selecoes seguidas', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 2, interval '12 days');
  a1 uuid; a3 uuid; a4 uuid;
begin
  perform tests.login(tests.u('w1')); a1 := public.apply_to_job(v); perform tests.logout();
  perform tests.login(tests.u('w3')); a3 := public.apply_to_job(v); perform tests.logout();
  perform tests.login(tests.u('w4')); a4 := public.apply_to_job(v); perform tests.logout();
  perform tests.login(tests.u('c1'));
  perform public.select_applicant(a1);
  perform public.select_applicant(a3);
  perform tests.throws(format($$select public.select_applicant(%L)$$, a4), 'vagas preenchidas');
  perform tests.logout();
  perform tests.ok(public.job_filled(v) = 2, 'duas vagas preenchidas');
end $q$);

select tests.t('convocacao: so o convocado responde; recusar libera a vaga', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '13 days');
  asg uuid; a3 uuid;
begin
  asg := tests.hire(v, tests.u('w1'), tests.u('c1'), false);
  perform tests.login(tests.u('w3'));
  perform tests.throws(format($$select public.respond_assignment(%L, true)$$, asg), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$select public.respond_assignment(%L, true)$$, asg), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('w1'));
  perform public.respond_assignment(asg, false);
  perform tests.throws(format($$select public.respond_assignment(%L, true)$$, asg), 'convocacao indisponivel');
  perform tests.logout();
  perform tests.ok(public.job_filled(v) = 0, 'vaga liberada');
  perform tests.hire(v, tests.u('w3'), tests.u('c1'));
  perform tests.ok(public.job_filled(v) = 1, 'outro ocupa a vaga');
end $q$);

select tests.t('conflito de horario: mesmo trabalhador nao fica em duas vagas sobrepostas', $q$
declare
  va uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '14 days', interval '6 hours');
  vb uuid := tests.mkjob(tests.u('c2'), tests.u('org2'), 1, interval '14 days 2 hours', interval '6 hours');
  vc uuid := tests.mkjob(tests.u('c2'), tests.u('org2'), 1, interval '14 days 8 hours', interval '2 hours');
  asg uuid; b uuid;
begin
  asg := tests.hire(va, tests.u('w1'), tests.u('c1'), false);
  perform tests.login(tests.u('w1')); b := public.apply_to_job(vb); perform tests.logout();
  perform tests.login(tests.u('c2'));
  perform tests.throws(format($$select public.select_applicant(%L)$$, b), 'conflito de horario');
  perform tests.logout();
  perform tests.login(tests.u('w1')); perform public.respond_assignment(asg, false); perform tests.logout();
  perform tests.login(tests.u('c2')); perform public.select_applicant(b); perform tests.logout();
  -- vaga colada (comeca depois que a outra termina) nao conflita
  perform tests.hire(vc, tests.u('w1'), tests.u('c2'), false);
end $q$);

select tests.t('endereco exato: so empresa, equipe e quem foi convocado', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 2, interval '15 days');
  a1 uuid; asg uuid;
begin
  perform tests.login(tests.u('w1')); a1 := public.apply_to_job(v); perform tests.logout();
  perform tests.login(tests.u('w1'));
  perform tests.ok((select count(*) from public.job_locations where job_id = v) = 0, 'candidato pendente nao ve');
  perform tests.logout();
  perform tests.login(tests.u('c1')); asg := public.select_applicant(a1); perform tests.logout();
  perform tests.login(tests.u('w1'));
  perform tests.ok((select count(*) from public.job_locations where job_id = v) = 1, 'convocado ve');
  perform tests.logout();
  perform tests.login(tests.u('w3'));
  perform tests.ok((select count(*) from public.job_locations where job_id = v) = 0, 'outro trabalhador nao ve');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  perform tests.ok((select count(*) from public.job_locations where job_id = v) = 1, 'empresa dona ve');
  perform tests.logout();
  perform tests.login(tests.u('c2'));
  perform tests.ok((select count(*) from public.job_locations where job_id = v) = 0, 'outra empresa nao ve');
  perform tests.logout();
  perform tests.login(tests.u('op'));
  perform tests.ok((select count(*) from public.job_locations where job_id = v) = 1, 'moderacao ve');
  perform tests.logout();
  perform tests.login(tests.u('w1')); perform public.cancel_assignment_by_worker(asg); perform tests.logout();
  perform tests.login(tests.u('w1'));
  perform tests.ok((select count(*) from public.job_locations where job_id = v) = 0, 'perde o acesso ao cancelar');
  perform tests.logout();
end $q$);

-- ------------------------------------------------------------ cancelamentos
select tests.t('cancelamento do trabalhador: marca tardio dentro da janela e nao deixa voltar', $q$
declare
  v_tarde uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '10 hours');
  v_cedo uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '29 days');
  a_tarde uuid; a_cedo uuid;
begin
  a_tarde := tests.hire(v_tarde, tests.u('w1'), tests.u('c1'));
  a_cedo := tests.hire(v_cedo, tests.u('w3'), tests.u('c1'));
  perform tests.login(tests.u('w3'));
  perform tests.throws(format($$select public.cancel_assignment_by_worker(%L)$$, a_tarde), 'sem permissao');
  perform public.cancel_assignment_by_worker(a_cedo);
  perform tests.logout();
  perform tests.login(tests.u('w1'));
  perform public.cancel_assignment_by_worker(a_tarde);
  perform tests.throws(format($$select public.cancel_assignment_by_worker(%L)$$, a_tarde), 'cancelamento indisponivel');
  perform tests.throws(format($$select public.apply_to_job(%L)$$, v_tarde), 'ja candidatado');
  perform tests.ok((select cancelamentos_tardios from public.my_reliability()) = 1, 'alerta de cancelamento tardio do proprio trabalhador');
  perform tests.logout();
  perform tests.ok((select cancelamento_tardio from public.job_assignments where id = a_tarde), 'tardio marcado');
  perform tests.ok(not (select cancelamento_tardio from public.job_assignments where id = a_cedo), 'antecipado nao e tardio');
  perform tests.ok(public.job_filled(v_tarde) = 0 and public.job_filled(v_cedo) = 0, 'vagas liberadas');
end $q$);

select tests.t('cancelar vaga: cancela contratacoes e recusa pendentes; so dono/gestor, antes do inicio', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 3, interval '16 days');
  a1 uuid; a3 uuid; app4 uuid;
begin
  a1 := tests.hire(v, tests.u('w1'), tests.u('c1'));
  a3 := tests.hire(v, tests.u('w3'), tests.u('c1'), false);
  perform tests.login(tests.u('w4')); app4 := public.apply_to_job(v); perform tests.logout();
  perform tests.login(tests.u('c2'));
  perform tests.throws(format($$select public.cancel_job(%L)$$, v), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  perform public.cancel_job(v, 'evento cancelado');
  perform tests.throws(format($$select public.cancel_job(%L)$$, v), 'nao pode ser cancelada');
  perform tests.logout();
  perform tests.ok((select status from public.jobs where id = v) = 'cancelada', 'vaga cancelada');
  perform tests.ok((select count(*) from public.job_assignments where job_id = v and status = 'cancelado_contratante') = 2, 'contratacoes canceladas');
  perform tests.ok((select status from public.job_applications where id = app4) = 'recusada', 'pendente recusada');
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$select public.apply_to_job(%L)$$, v), 'vaga indisponivel');
  perform tests.logout();
end $q$);

select tests.t('empresa remove contratado antes do inicio', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '30 days');
  asg uuid;
begin
  asg := tests.hire(v, tests.u('w1'), tests.u('c1'));
  perform tests.login(tests.u('c2'));
  perform tests.throws(format($$select public.remove_assignment_by_org(%L)$$, asg), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  perform public.remove_assignment_by_org(asg);
  perform tests.logout();
  perform tests.ok(public.job_filled(v) = 0, 'vaga liberada');
  perform tests.ok((select status from public.job_assignments where id = asg) = 'cancelado_contratante', 'status');
end $q$);

-- ------------------------------------------------------------ presenca e alerta
select tests.t('presenca: so depois do inicio, so quem contratou; nao comparecimento vira alerta para outras empresas', $q$
declare
  v_fut uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '31 days');
  a_fut uuid;
  v_pas uuid;
  a_pas uuid;
  v_o2 uuid := tests.mkjob(tests.u('c2'), tests.u('org2'), 2, interval '32 days');
  app_o2 uuid;
  r record;
begin
  -- vaga ja iniciada (inserida direto como dono, pois nao da para publicar no passado)
  insert into public.jobs (organization_id, created_by, category_id, city_id, titulo, data_inicio, data_fim,
                           vagas_total, valor_diaria_cents, status, publicada_em)
  values (tests.u('org1'), tests.u('c1'), (select id from public.categories limit 1), (select id from public.cities limit 1),
          'Vaga em andamento', now() - interval '6 hours', now() - interval '1 hour', 1, 10000, 'publicada', now() - interval '2 days')
  returning id into v_pas;
  insert into public.job_applications (job_id, worker_id, status) values (v_pas, tests.u('w3'), 'selecionada')
  returning id into a_pas;
  insert into public.job_assignments (job_id, worker_id, application_id, status)
  values (v_pas, tests.u('w3'), a_pas, 'confirmado') returning id into a_pas;

  a_fut := tests.hire(v_fut, tests.u('w1'), tests.u('c1'));
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$select public.mark_attendance(%L, false)$$, a_fut), 'ainda nao comecou');
  perform tests.logout();
  perform tests.login(tests.u('c2'));
  perform tests.throws(format($$select public.mark_attendance(%L, false)$$, a_pas), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('w3'));
  perform tests.throws(format($$select public.mark_attendance(%L, true)$$, a_pas), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  perform public.mark_attendance(a_pas, false);
  perform tests.throws(format($$select public.mark_attendance(%L, true)$$, a_pas), 'so contratado confirmado');
  perform tests.logout();

  perform tests.login(tests.u('w3'));
  perform tests.ok((select nao_compareceu from public.my_reliability()) = 1, 'trabalhador ve o proprio historico');
  app_o2 := public.apply_to_job(v_o2);
  perform tests.logout();
  perform tests.login(tests.u('c2'));
  select * into r from public.org_list_applicants(v_o2) where worker_id = tests.u('w3');
  perform tests.ok(r.nao_compareceu = 1, 'outra empresa ve o alerta de nao comparecimento');
  perform tests.logout();

  -- equipe corrige com motivo; fica na auditoria
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$select public.staff_set_attendance(%L, 'compareceu', 'x')$$, a_pas), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('op'));
  perform tests.throws(format($$select public.staff_set_attendance(%L, 'compareceu', '')$$, a_pas), 'motivo obrigatorio');
  perform tests.throws(format($$select public.staff_set_attendance(%L, 'convocado', 'x')$$, a_pas), 'status invalido');
  perform public.staff_set_attendance(a_pas, 'compareceu', 'Contestacao comprovada pelo trabalhador');
  perform tests.logout();
  perform tests.login(tests.u('c2'));
  select * into r from public.org_list_applicants(v_o2) where worker_id = tests.u('w3');
  perform tests.ok(r.nao_compareceu = 0 and r.concluidos = 1, 'alerta some apos correcao');
  perform tests.logout();
  perform tests.ok(exists (select 1 from public.audit_log where tabela = 'job_assignments'
                           and registro_id = a_pas::text and depois ->> 'presenca_motivo' is not null
                           and por = tests.u('op')), 'correcao auditada');
end $q$);

select tests.t('encerrar vaga: so depois do fim', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '33 days');
  v_pas uuid;
begin
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$select public.close_job(%L)$$, v), 'ainda nao terminou');
  perform tests.throws(format($$select public.cancel_job(%L)$$, (select id from public.jobs where titulo = 'Vaga em andamento' limit 1)), 'vaga ja iniciada');
  perform public.close_job((select id from public.jobs where titulo = 'Vaga em andamento' limit 1));
  perform tests.logout();
  perform tests.ok((select status from public.jobs where titulo = 'Vaga em andamento' limit 1) = 'encerrada', 'encerrada');
end $q$);

-- ------------------------------------------------------------ links e indicacao
select tests.t('link de vaga: resolve sem dados pessoais, conta usos e respeita limite e validade', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 5, interval '34 days');
  v2 uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 5, interval '35 days');
  v_draft uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 5, interval '36 days', interval '6 hours', false);
  v_code text; v_code1 text; r record; n int; app uuid;
begin
  perform tests.login(tests.u('w1'));
  v_code := public.create_invite_link('vaga', v);
  v_code1 := public.create_invite_link('vaga', v2, 1);
  perform tests.throws(format($$select public.create_invite_link('vaga', %L)$$, v_draft), 'vaga indisponivel');
  perform tests.throws($$select public.create_invite_link('vaga')$$, 'vaga indisponivel');
  perform tests.throws(format($$select public.create_invite_link('cadastro', %L)$$, v), 'nao tem vaga');
  perform tests.logout();

  perform tests.as_anon();
  select * into r from public.resolve_invite_link(v_code);
  perform tests.ok(r.kind = 'vaga' and r.job_id = v and r.titulo = 'Vaga de teste', 'anonimo resolve o link');
  perform tests.ok(r.convidado_por = 'Novo', 'so o primeiro nome de quem convidou');
  select count(*) into n from public.resolve_invite_link('codigo-errado');
  perform tests.ok(n = 0, 'codigo errado nao resolve');
  perform tests.throws($$select * from public.invite_links$$, 'permission denied');
  perform tests.logout();

  perform tests.login(tests.u('w3'));
  app := public.apply_to_job(v, null, v_code);
  perform tests.ok((select count(*) from public.invite_links) = 0, 'w3 nao ve links dos outros');
  perform tests.logout();
  perform tests.ok((select invite_link_id from public.job_applications where id = app) = (select id from public.invite_links where code = v_code), 'origem registrada');
  perform tests.ok((select usos from public.invite_links where code = v_code) = 1, 'uso contado');

  -- link de uso unico: o primeiro conta, o segundo se candidata mas nao conta
  perform tests.login(tests.u('w3')); perform public.apply_to_job(v2, null, v_code1); perform tests.logout();
  perform tests.login(tests.u('w4')); app := public.apply_to_job(v2, null, v_code1); perform tests.logout();
  perform tests.ok((select usos from public.invite_links where code = v_code1) = 1, 'limite respeitado');
  perform tests.ok((select invite_link_id from public.job_applications where id = app) is null, 'uso alem do limite nao e atribuido');
  perform tests.as_anon();
  select count(*) into n from public.resolve_invite_link(v_code1);
  perform tests.ok(n = 0, 'link esgotado nao resolve');
  perform tests.logout();

  update public.invite_links set expira_em = now() - interval '1 minute' where code = v_code;
  perform tests.as_anon();
  select count(*) into n from public.resolve_invite_link(v_code);
  perform tests.ok(n = 0, 'link vencido nao resolve');
  perform tests.logout();
end $q$);

select tests.t('link usado em outra vaga e ignorado na candidatura', $q$
declare
  va uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 5, interval '37 days');
  vb uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 5, interval '38 days');
  v_code text; app uuid;
begin
  perform tests.login(tests.u('w1')); v_code := public.create_invite_link('vaga', va); perform tests.logout();
  perform tests.login(tests.u('w3')); app := public.apply_to_job(vb, null, v_code); perform tests.logout();
  perform tests.ok((select invite_link_id from public.job_applications where id = app) is null, 'sem atribuicao indevida');
  perform tests.ok((select usos from public.invite_links where code = v_code) = 0, 'uso nao contado');
end $q$);

select tests.t('indicacao: so uma vez, so conta nova, nunca a propria', $q$
declare
  v_code text; v_code2 text;
  nw uuid := tests.signup('novo@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"1995-05-05","nome":"Novo Usuario"}');
begin
  perform tests.login(tests.u('w1'));
  v_code := public.create_invite_link('cadastro');
  perform tests.ok(public.claim_referral(v_code) = false, 'nao indica a si mesmo');
  perform tests.logout();
  perform tests.login(tests.u('w3')); v_code2 := public.create_invite_link('cadastro'); perform tests.logout();

  perform tests.login(nw);
  perform tests.ok(public.claim_referral('codigo-errado') = false, 'codigo invalido');
  perform tests.ok(public.claim_referral(v_code) = true, 'primeira indicacao vale');
  perform tests.ok(public.claim_referral(v_code2) = false, 'segunda indicacao nao vale');
  perform tests.throws(format($$update public.profiles set indicado_por = %L where id = %L$$, tests.u('w3'), nw), 'campo protegido');
  perform tests.logout();
  perform tests.ok((select indicado_por from public.profiles where id = nw) = tests.u('w1'), 'indicador registrado');
  perform tests.ok((select usos from public.invite_links where code = v_code) = 1, 'uso contado');

  -- conta antiga nao pode ganhar indicador depois
  update public.profiles set created_at = now() - interval '10 days' where id = tests.u('w2');
  perform tests.login(tests.u('w2'));
  perform tests.ok(public.claim_referral(v_code) = false, 'conta antiga nao e indicada');
  perform tests.logout();
  perform tests.as_anon();
  perform tests.throws(format($$select public.claim_referral(%L)$$, v_code), 'permission denied');
  perform tests.logout();
end $q$);

select tests.t('links: limite de links ativos por usuario', $q$
declare
  i int;
begin
  perform tests.login(tests.u('c2'));
  for i in 1..50 loop perform public.create_invite_link('cadastro'); end loop;
  perform tests.throws($$select public.create_invite_link('cadastro')$$, 'limite de links ativos');
  perform tests.logout();
end $q$);

-- ------------------------------------------------------------ estrutura
select tests.t('estrutura 1a: sem escrita direta nas tabelas de vagas', $q$
declare
  v uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '40 days');
  asg uuid := tests.hire(v, tests.u('w1'), tests.u('c1'));
begin
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$insert into public.jobs (organization_id, created_by, category_id, city_id, titulo, data_inicio, data_fim, vagas_total, valor_diaria_cents) values (%L, %L, (select id from public.categories limit 1), (select id from public.cities limit 1), 'Hack', now(), now() + interval '1 hour', 1, 100)$$, tests.u('org1'), tests.u('c1')), 'permission denied');
  perform tests.throws(format($$update public.jobs set valor_diaria_cents = 1 where id = %L$$, v), 'permission denied');
  perform tests.throws(format($$update public.job_assignments set status = 'compareceu' where id = %L$$, asg), 'permission denied');
  perform tests.throws(format($$delete from public.job_applications where job_id = %L$$, v), 'permission denied');
  perform tests.logout();
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$update public.job_assignments set status = 'compareceu' where id = %L$$, asg), 'permission denied');
  perform tests.throws(format($$insert into public.job_locations (job_id, endereco) values (%L, 'x')$$, v), 'permission denied');
  perform tests.logout();
end $q$);

select tests.t('estrutura 1a: funcoes internas nao sao chamaveis pelo app', $q$
begin
  perform tests.ok(not has_function_privilege('authenticated', 'public.assert_org_manager(uuid)', 'execute'), 'assert_org_manager');
  perform tests.ok(not has_function_privilege('authenticated', 'public.worker_reliability(uuid)', 'execute'), 'worker_reliability');
  perform tests.ok(not has_function_privilege('authenticated', 'public.job_filled(uuid)', 'execute'), 'job_filled');
  perform tests.ok(not has_function_privilege('authenticated', 'public.setting_int(text,int)', 'execute'), 'setting_int');
  perform tests.ok(has_function_privilege('authenticated', 'public.apply_to_job(uuid,text,text)', 'execute'), 'apply liberada');
  perform tests.ok(not has_function_privilege('anon', 'public.apply_to_job(uuid,text,text)', 'execute'), 'apply nao liberada a anonimo');
  perform tests.ok(has_function_privilege('anon', 'public.resolve_invite_link(text)', 'execute'), 'resolve liberada a anonimo');
end $q$);

select tests.t('auditoria 1a: vagas, candidaturas e contratacoes ficam registradas', $q$
begin
  perform tests.ok(exists (select 1 from public.audit_log where tabela = 'jobs' and acao = 'INSERT'), 'vaga criada');
  perform tests.ok(exists (select 1 from public.audit_log where tabela = 'jobs' and acao = 'UPDATE' and depois ->> 'status' = 'cancelada'), 'vaga cancelada');
  perform tests.ok(exists (select 1 from public.audit_log where tabela = 'job_applications' and acao = 'INSERT'), 'candidatura');
  perform tests.ok(exists (select 1 from public.audit_log where tabela = 'job_assignments' and acao = 'UPDATE' and depois ->> 'status' = 'nao_compareceu'), 'nao comparecimento');
end $q$);

select tests.t('encerramento automatico: vagas vencidas fecham; futuras e app nao participam', $q$
declare
  v_old uuid; v_new uuid := tests.mkjob(tests.u('c1'), tests.u('org1'), 1, interval '45 days');
  a uuid; n int;
begin
  insert into public.jobs (organization_id, created_by, category_id, city_id, titulo, data_inicio, data_fim,
                           vagas_total, valor_diaria_cents, status, publicada_em)
  values (tests.u('org1'), tests.u('c1'), (select id from public.categories limit 1), (select id from public.cities limit 1),
          'Vaga vencida', now() - interval '5 hours', now() - interval '1 hour', 2, 10000, 'publicada', now() - interval '3 days')
  returning id into v_old;
  insert into public.job_applications (job_id, worker_id) values (v_old, tests.u('w4')) returning id into a;
  insert into public.job_applications (job_id, worker_id, status) values (v_old, tests.u('w3'), 'selecionada');
  insert into public.job_assignments (job_id, worker_id, application_id, status)
  select v_old, tests.u('w3'), id, 'convocado' from public.job_applications where job_id = v_old and worker_id = tests.u('w3');

  perform tests.login(tests.u('c1'));
  perform tests.throws($$select public.close_expired_jobs()$$, 'permission denied');
  perform tests.logout();
  perform tests.as_service();
  n := public.close_expired_jobs();
  perform tests.logout();
  perform tests.ok(n >= 1, 'encerrou ao menos uma');
  perform tests.ok((select status from public.jobs where id = v_old) = 'encerrada', 'vencida encerrada');
  perform tests.ok((select status from public.jobs where id = v_new) = 'publicada', 'futura intacta');
  perform tests.ok((select status from public.job_applications where id = a) = 'recusada', 'pendente recusada');
  perform tests.ok((select status from public.job_assignments where job_id = v_old) = 'recusado', 'convocacao sem resposta encerrada');
end $q$);
