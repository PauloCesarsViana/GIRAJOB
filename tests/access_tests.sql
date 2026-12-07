-- GiraJob | Fase 0 | testes de acesso, seguranca e idade
-- Cada teste e um bloco plpgsql registrado em tests.results. Falha = linha com ok = false.

begin;

-- ------------------------------------------------------------ preparacao
do $$
declare
  tok text;
  v_admin uuid;
  v_op uuid;
begin
  -- primeiro admin pelo convite de bootstrap
  tok := public.bootstrap_first_admin_invite('admin@girajob.test');
  v_admin := tests.signup('admin@girajob.test',
    jsonb_build_object('tipo_cadastro', 'interno', 'invite_token', tok, 'nome', 'Admin'));
  insert into tests.ctx values ('admin', v_admin);

  -- operacional por convite do admin
  perform tests.login(v_admin);
  tok := public.admin_create_invite('op@girajob.test', 'operacional');
  perform tests.logout();
  v_op := tests.signup('op@girajob.test',
    jsonb_build_object('tipo_cadastro', 'interno', 'invite_token', tok, 'nome', 'Operacional'));
  insert into tests.ctx values ('op', v_op);

  insert into tests.ctx values
    ('w1', tests.signup('w1@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"1990-01-01","nome":"Worker Um"}')),
    ('w2', tests.signup('w2@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"1990-01-01","nome":"Worker Dois"}')),
    ('wminor', tests.signup('wminor@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"1990-01-01","nome":"Menor"}')),
    ('c1', tests.signup('c1@t.test', '{"tipo_cadastro":"contratante","nome":"Contratante Um"}')),
    ('c2', tests.signup('c2@t.test', '{"tipo_cadastro":"contratante","nome":"Contratante Dois"}'));

  -- w1: envia RG frente e verso, informa CPF e nascimento; o operacional confere e aprova
  perform tests.login(tests.u('w1'));
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values
    (tests.u('w1'), 'rg_frente', 'w1/rg_frente.png'),
    (tests.u('w1'), 'rg_verso', 'w1/rg_verso.png'),
    (tests.u('w1'), 'selfie_documento', 'w1/selfie.png');
  perform public.worker_submit_identity(tests.make_cpf('111222333'));
  perform tests.logout();
  perform tests.login(v_op);
  perform public.review_worker_identity(tests.u('w1'), true, (current_date - interval '25 years')::date, true);
  perform tests.logout();

  -- wminor: informa data de adulto no cadastro, mas o documento mostra 16 anos
  perform tests.login(tests.u('wminor'));
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values
    (tests.u('wminor'), 'cnh', 'wminor/cnh.png'),
    (tests.u('wminor'), 'selfie_documento', 'wminor/selfie.png');
  perform public.worker_submit_identity(tests.make_cpf('444555666'));
  perform tests.logout();
  perform tests.login(v_op);
  perform public.review_worker_identity(tests.u('wminor'), true, (current_date - interval '16 years')::date, true);
  perform tests.logout();
end $$;

-- ------------------------------------------------------------ cadastro e papeis
select tests.t('cadastro de trabalhador cria perfil, papel e ficha', $q$
begin
  perform tests.ok((select count(*) from public.user_roles where user_id = tests.u('w1') and role = 'trabalhador') = 1, 'papel trabalhador');
  perform tests.ok((select count(*) from public.profiles where id = tests.u('w1') and tipo_cadastro = 'trabalhador') = 1, 'perfil');
  perform tests.ok((select count(*) from public.worker_profiles where user_id = tests.u('w1')) = 1, 'ficha do trabalhador');
  perform tests.ok(not exists (select 1 from public.user_roles where user_id = tests.u('w1') and role in ('admin', 'operacional')), 'sem papel interno');
end $q$);

select tests.t('cadastro publico NAO aceita tipo admin', $q$
begin
  perform tests.throws($$select tests.signup('x1@t.test', '{"tipo_cadastro":"admin"}'::jsonb)$$, 'tipo_cadastro invalido');
  perform tests.throws($$select tests.signup('x2@t.test', '{}'::jsonb)$$, 'tipo_cadastro invalido');
  perform tests.ok(not exists (select 1 from auth.users where email in ('x1@t.test', 'x2@t.test')), 'usuario nao foi criado');
end $q$);

select tests.t('cadastro interno exige convite valido', $q$
begin
  perform tests.throws($$select tests.signup('x3@t.test', '{"tipo_cadastro":"interno"}'::jsonb)$$, 'convite obrigatorio');
  perform tests.throws($$select tests.signup('x4@t.test', '{"tipo_cadastro":"interno","invite_token":"abc"}'::jsonb)$$, 'convite invalido');
end $q$);

select tests.t('convite: reuso, e-mail diferente e expirado sao recusados', $q$
declare
  tok text;
  tok2 text;
begin
  perform tests.login(tests.u('admin'));
  tok := public.admin_create_invite('novo@t.test', 'operacional');
  tok2 := public.admin_create_invite('expira@t.test', 'operacional');
  perform tests.logout();
  -- e-mail diferente do convidado
  perform tests.throws(format($$select tests.signup('outro@t.test', jsonb_build_object('tipo_cadastro','interno','invite_token','%s'))$$, tok), 'convite invalido');
  -- uso correto
  perform tests.signup('novo@t.test', jsonb_build_object('tipo_cadastro', 'interno', 'invite_token', tok));
  perform tests.ok(public.has_role((select id from auth.users where email = 'novo@t.test'), 'operacional'), 'recebeu operacional');
  -- reuso do mesmo token (mesmo apos apagar o usuario, o convite ja foi consumido)
  delete from auth.users where email = 'novo@t.test';
  perform tests.throws(format($$select tests.signup('novo@t.test', jsonb_build_object('tipo_cadastro','interno','invite_token','%s'))$$, tok), 'convite invalido');
  -- expirado
  update public.admin_invites set expira_em = now() - interval '1 hour' where email = 'expira@t.test';
  perform tests.throws(format($$select tests.signup('expira@t.test', jsonb_build_object('tipo_cadastro','interno','invite_token','%s'))$$, tok2), 'convite invalido');
end $q$);

select tests.t('bootstrap do primeiro admin so funciona uma vez', $q$
begin
  perform tests.throws($$select public.bootstrap_first_admin_invite('outro@t.test')$$, 'ja existe admin');
  perform tests.as_service();
  perform tests.ok(has_function_privilege('service_role', 'public.bootstrap_first_admin_invite(text)', 'execute'), 'service pode');
  perform tests.logout();
  perform tests.ok(not has_function_privilege('authenticated', 'public.bootstrap_first_admin_invite(text)', 'execute'), 'usuario nao pode');
end $q$);

-- ------------------------------------------------------------ escrita direta e protecao de colunas
select tests.t('usuario nao escreve em user_roles nem se promove', $q$
begin
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$insert into public.user_roles (user_id, role) values ('%s', 'admin')$$, tests.u('w1')), 'permission denied');
  perform tests.throws(format($$update public.user_roles set role = 'admin' where user_id = '%s'$$, tests.u('w1')), 'permission denied');
  perform tests.throws(format($$delete from public.user_roles where user_id = '%s'$$, tests.u('w1')), 'permission denied');
  perform tests.logout();
  perform tests.ok(not public.has_role(tests.u('w1'), 'admin'), 'continua sem admin');
end $q$);

select tests.t('usuario altera o proprio nome mas nao tipo_cadastro nem status', $q$
declare
  n int;
begin
  perform tests.login(tests.u('w1'));
  update public.profiles set nome = 'Novo Nome' where id = tests.u('w1');
  get diagnostics n = row_count;
  perform tests.ok(n = 1, 'nome atualizado');
  perform tests.throws(format($$update public.profiles set tipo_cadastro = 'interno' where id = '%s'$$, tests.u('w1')), 'campo protegido');
  perform tests.throws(format($$update public.profiles set status = 'ativo', email = 'x@y.z' where id = '%s'$$, tests.u('w1')), 'campo protegido');
  perform tests.logout();
end $q$);

select tests.t('trabalhador nao altera o proprio status de bloqueio', $q$
begin
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$update public.profiles set status = 'em_analise' where id = '%s'$$, tests.u('w1')), 'campo protegido');
  perform tests.logout();
end $q$);

-- ------------------------------------------------------------ funcoes administrativas
select tests.t('admin_set_role: so admin, so papeis internos, nunca remove o ultimo admin', $q$
declare
  tok text;
  v_admin2 uuid;
begin
  -- trabalhador e operacional nao podem
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$select public.admin_set_role('%s', 'operacional', true)$$, tests.u('op')), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('op'));
  perform tests.throws(format($$select public.admin_set_role('%s', 'admin', true)$$, tests.u('op')), 'sem permissao');
  perform tests.throws($$select public.admin_create_invite('a@t.test', 'admin')$$, 'sem permissao');
  perform tests.logout();
  -- admin: nao concede papel de cliente, nem para quem nao e interno
  perform tests.login(tests.u('admin'));
  perform tests.throws(format($$select public.admin_set_role('%s', 'trabalhador', true)$$, tests.u('op')), 'papel invalido');
  perform tests.throws(format($$select public.admin_set_role('%s', 'admin', true)$$, tests.u('w1')), 'nao e interno');
  -- ultimo admin
  perform tests.throws(format($$select public.admin_set_role('%s', 'admin', false)$$, tests.u('admin')), 'ultimo admin');
  -- com dois admins, remover um funciona
  tok := public.admin_create_invite('admin2@t.test', 'admin');
  perform tests.logout();
  v_admin2 := tests.signup('admin2@t.test', jsonb_build_object('tipo_cadastro', 'interno', 'invite_token', tok));
  perform tests.login(tests.u('admin'));
  perform public.admin_set_role(v_admin2, 'admin', false);
  perform tests.logout();
  perform tests.ok(not public.has_role(v_admin2, 'admin'), 'admin2 perdeu o papel');
end $q$);

select tests.t('operacional nao altera permissoes; admin altera so o operacional', $q$
begin
  perform tests.login(tests.u('op'));
  perform tests.throws($$select public.admin_set_role_permission('operacional', 'ver_financeiro', true)$$, 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('admin'));
  perform tests.throws($$select public.admin_set_role_permission('trabalhador', 'ver_financeiro', true)$$, 'apenas o papel operacional');
  perform public.admin_set_role_permission('operacional', 'ver_financeiro', true);
  perform tests.ok(public.has_permission(tests.u('op'), 'ver_financeiro'), 'concedida');
  perform public.admin_set_role_permission('operacional', 'ver_financeiro', false);
  perform tests.ok(not public.has_permission(tests.u('op'), 'ver_financeiro'), 'removida');
  perform tests.logout();
end $q$);

select tests.t('usuario bloqueado perde permissoes', $q$
begin
  perform tests.login(tests.u('admin'));
  update public.profiles set status = 'bloqueado' where id = tests.u('op');
  perform tests.logout();
  perform tests.ok(not public.is_staff(tests.u('op')), 'op deixou de ser staff');
  perform tests.ok(not public.has_permission(tests.u('op'), 'ver_dados_trabalhadores'), 'sem permissao');
  perform tests.login(tests.u('admin'));
  update public.profiles set status = 'ativo' where id = tests.u('op');
  perform tests.logout();
  perform tests.ok(public.is_staff(tests.u('op')), 'op restaurado');
end $q$);

-- ------------------------------------------------------------ empresas
select tests.t('empresa: criacao valida documento, uma por usuario, so contratante', $q$
declare
  v_org uuid;
begin
  perform tests.login(tests.u('w1'));
  perform tests.throws($$select public.create_organization('pj', '11222333000181', 'X')$$, 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  perform tests.throws($$select public.create_organization('pj', '11111111111111', 'Empresa')$$, 'documento invalido');
  v_org := public.create_organization('pj', '11.222.333/0001-81', 'Empresa Um Ltda', 'Empresa Um', 'Bar');
  perform tests.ok(v_org is not null, 'criada');
  perform tests.throws($$select public.create_organization('pj', '45723174000110', 'Outra')$$, 'ja possui empresa');
  perform tests.logout();
  perform tests.login(tests.u('c2'));
  perform tests.throws($$select public.create_organization('pj', '11222333000181', 'Duplicada')$$, 'ja cadastrado');
  perform public.create_organization('pf', tests.make_cpf('987654321'), 'Pessoa Dois');
  perform tests.logout();
end $q$);

select tests.t('empresa: contratante so ve a propria; staff ve todas; trabalhador nenhuma', $q$
declare
  n int;
begin
  perform tests.login(tests.u('c1'));
  select count(*) into n from public.organizations;
  perform tests.ok(n = 1, 'c1 ve 1 empresa, viu ' || n);
  perform tests.ok((select documento from public.organizations) = '11222333000181', 'e a dele');
  select count(*) into n from public.organization_members;
  perform tests.ok(n = 1, 'c1 ve so os proprios membros');
  perform tests.logout();
  perform tests.login(tests.u('c2'));
  perform tests.ok((select count(*) from public.organizations where documento = '11222333000181') = 0, 'c2 nao ve a empresa de c1');
  perform tests.logout();
  perform tests.login(tests.u('op'));
  select count(*) into n from public.organizations;
  perform tests.ok(n = 2, 'op ve todas');
  perform tests.logout();
  perform tests.login(tests.u('w1'));
  select count(*) into n from public.organizations;
  perform tests.ok(n = 0, 'trabalhador nao ve empresas');
  perform tests.logout();
end $q$);

select tests.t('empresa: contratante nao altera aprovacao, bloqueio nem documento; edita dados comuns', $q$
declare
  n int;
begin
  perform tests.login(tests.u('c1'));
  update public.organizations set nome_fantasia = 'Novo Nome';
  get diagnostics n = row_count;
  perform tests.ok(n = 1, 'editou nome fantasia');
  perform tests.throws($$update public.organizations set status_aprovacao = 'rejeitada'$$, 'campo protegido');
  perform tests.throws($$update public.organizations set bloqueado = true$$, 'campo protegido');
  perform tests.throws($$update public.organizations set documento = '45723174000110'$$, 'campo protegido');
  perform tests.logout();
  perform tests.login(tests.u('c2'));
  update public.organizations set nome_fantasia = 'Invasao' where documento = '11222333000181';
  get diagnostics n = row_count;
  perform tests.ok(n = 0, 'c2 nao altera empresa de c1');
  perform tests.logout();
end $q$);

select tests.t('empresa: operacional aprova e bloqueia', $q$
declare
  n int;
begin
  perform tests.login(tests.u('op'));
  update public.organizations set bloqueado = true where documento = '11222333000181';
  get diagnostics n = row_count;
  perform tests.ok(n = 1, 'bloqueou');
  update public.organizations set bloqueado = false where documento = '11222333000181';
  perform tests.logout();
end $q$);

select tests.t('equipe da empresa: so dono ou gestor adiciona; membro precisa ser contratante', $q$
declare
  v_org uuid;
begin
  select organization_id into v_org from public.organization_members where user_id = tests.u('c1');
  perform tests.login(tests.u('c2'));
  perform tests.throws(format($$select public.org_add_member('%s', '%s', 'membro')$$, v_org, tests.u('c2')), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$select public.org_add_member('%s', '%s', 'membro')$$, v_org, tests.u('w1')), 'nao e contratante');
  perform tests.throws(format($$select public.org_add_member('%s', '%s', 'dono')$$, v_org, tests.u('c2')), 'papel invalido');
  perform tests.logout();
end $q$);

-- ------------------------------------------------------------ trabalhador, CPF e idade
select tests.t('identidade: envio exige documento E selfie com documento, CPF valido e CPF novo', $q$
declare
  wx uuid;
begin
  wx := tests.signup('wx1@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"1990-01-01"}');
  perform tests.login(wx);
  -- nada enviado
  perform tests.throws(format($$select public.worker_submit_identity('%s')$$, tests.make_cpf('777888999')), 'documento de identidade obrigatorio');
  -- so a frente do RG nao basta
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wx, 'rg_frente', 'wx/f.png');
  perform tests.throws(format($$select public.worker_submit_identity('%s')$$, tests.make_cpf('777888999')), 'documento de identidade obrigatorio');
  -- RG completo, mas sem a selfie com documento
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wx, 'rg_verso', 'wx/v.png');
  perform tests.throws(format($$select public.worker_submit_identity('%s')$$, tests.make_cpf('777888999')), 'documento de identidade obrigatorio');
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wx, 'selfie_documento', 'wx/selfie.png');
  -- CPF invalido e CPF ja usado por outro trabalhador
  perform tests.throws($$select public.worker_submit_identity('11111111111')$$, 'cpf invalido');
  perform tests.throws(format($$select public.worker_submit_identity('%s')$$, tests.make_cpf('111222333')), 'cpf ja cadastrado');
  perform tests.logout();
  perform tests.ok((select identidade_status from public.worker_profiles where user_id = wx) = 'nao_enviada', 'segue nao enviada');
  -- so trabalhador envia identidade
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$select public.worker_submit_identity('%s')$$, tests.make_cpf('777888999')), 'sem permissao');
  perform tests.logout();
end $q$);

select tests.t('identidade: CNH mais selfie com documento bastam; selfie sozinha nao', $q$
declare
  wc uuid;
  ws uuid;
begin
  wc := tests.signup('wcnh@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"1990-01-01"}');
  perform tests.login(wc);
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wc, 'cnh', 'wc/cnh.png');
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wc, 'selfie_documento', 'wc/selfie.png');
  perform tests.ok(public.worker_submit_identity(tests.make_cpf('555666777')) = 'em_analise', 'foi para analise');
  perform tests.logout();
  ws := tests.signup('wsel@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"1990-01-01"}');
  perform tests.login(ws);
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (ws, 'selfie_documento', 'ws/selfie.png');
  perform tests.throws(format($$select public.worker_submit_identity('%s')$$, tests.make_cpf('565656565')), 'documento de identidade obrigatorio');
  perform tests.logout();
end $q$);

select tests.t('identidade: aprovada pela equipe vale; nao pode reenviar nem editar', $q$
begin
  perform tests.ok((select identidade_status from public.worker_profiles where user_id = tests.u('w1')) = 'aprovada', 'w1 aprovada');
  perform tests.ok(public.is_worker_adult(tests.u('w1')), 'w1 adulto');
  perform tests.ok((select selfie_verificada from public.worker_profiles where user_id = tests.u('w1')), 'selfie verificada');
  perform tests.ok((select count(*) from public.worker_documents where worker_id = tests.u('w1') and tipo in ('rg_frente', 'rg_verso', 'selfie_documento') and status_validacao = 'aprovado') = 3, 'documento (2 faces) e selfie aprovados');
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$select public.worker_submit_identity('%s')$$, tests.make_cpf('999888777')), 'identidade ja enviada');
  perform tests.logout();
end $q$);

select tests.t('cadastro BLOQUEIA quem nao e maior de idade (nenhuma conta e criada)', $q$
declare
  n_antes bigint;
begin
  select count(*) into n_antes from auth.users;
  perform tests.throws(format($$select tests.signup('menor1@t.test', jsonb_build_object('tipo_cadastro','trabalhador','data_nascimento','%s'))$$, (current_date - interval '16 years')::date), 'menor de idade');
  -- falta 1 dia para fazer 18
  perform tests.throws(format($$select tests.signup('menor2@t.test', jsonb_build_object('tipo_cadastro','trabalhador','data_nascimento','%s'))$$, (current_date - interval '18 years')::date + 1), 'menor de idade');
  perform tests.throws($$select tests.signup('menor3@t.test', '{"tipo_cadastro":"trabalhador"}'::jsonb)$$, 'data de nascimento obrigatoria');
  perform tests.throws($$select tests.signup('menor4@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"abc"}'::jsonb)$$, 'data de nascimento invalida');
  perform tests.throws(format($$select tests.signup('menor5@t.test', jsonb_build_object('tipo_cadastro','trabalhador','data_nascimento','%s'))$$, current_date + 1), 'data de nascimento invalida');
  perform tests.throws($$select tests.signup('menor6@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"1800-01-01"}'::jsonb)$$, 'data de nascimento invalida');
  perform tests.ok((select count(*) from auth.users) = n_antes, 'nenhuma conta criada');
  perform tests.ok(not exists (select 1 from public.profiles where email like 'menor%'), 'nenhum perfil');
  -- faz 18 anos hoje: pode se cadastrar
  perform tests.signup('maior18@t.test', jsonb_build_object('tipo_cadastro','trabalhador','data_nascimento',(current_date - interval '18 years')::date));
  perform tests.ok((select data_nascimento_declarada from public.worker_profiles where user_id = (select id from auth.users where email = 'maior18@t.test')) = (current_date - interval '18 years')::date, 'data guardada na ficha');
  -- contratante e interno nao dependem de data de nascimento
  perform tests.signup('contr-sem-data@t.test', '{"tipo_cadastro":"contratante"}'::jsonb);
end $q$);

select tests.t('idade: documento que mostra menor de idade bloqueia a candidatura', $q$
begin
  perform tests.ok((select identidade_status from public.worker_profiles where user_id = tests.u('wminor')) = 'menor_de_idade', 'status menor');
  perform tests.ok(not public.is_worker_adult(tests.u('wminor')), 'nao e adulto');
  perform tests.ok(not (select selfie_verificada from public.worker_profiles where user_id = tests.u('wminor')), 'selfie nao validada');
  perform tests.login(tests.u('wminor'));
  perform tests.throws(format($$select public.worker_submit_identity('%s')$$, tests.make_cpf('121212121')), 'identidade ja enviada');
  perform tests.logout();
end $q$);

select tests.t('idade: enviada e nao conferida ainda NAO vale como adulto', $q$
declare
  wp uuid;
begin
  wp := tests.signup('wpend@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"1990-01-01"}');
  perform tests.login(wp);
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wp, 'cnh', 'wp/cnh.png');
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wp, 'selfie_documento', 'wp/cnh.png.selfie.png');
  perform public.worker_submit_identity(tests.make_cpf('131313131'));
  perform tests.logout();
  perform tests.ok(not public.is_worker_adult(wp), 'em analise nao e adulto');
  perform tests.as_service();
  perform tests.throws(format($$select public.assert_worker_adult('%s')$$, wp), 'maioridade nao validada');
  perform tests.logout();
end $q$);

select tests.t('idade: a data do DOCUMENTO prevalece sobre a informada', $q$
declare
  wd uuid;
begin
  wd := tests.signup('wdoc@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"1990-01-01"}');
  perform tests.login(wd);
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wd, 'cnh', 'wd/cnh.png');
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wd, 'selfie_documento', 'wd/cnh.png.selfie.png');
  perform public.worker_submit_identity(tests.make_cpf('141414141'));
  perform tests.logout();
  -- no documento a pessoa tem 16 anos
  perform tests.login(tests.u('op'));
  perform tests.ok(public.review_worker_identity(wd, true, (current_date - interval '16 years')::date, true) = 'menor_de_idade', 'virou menor');
  perform tests.logout();
  perform tests.ok(not public.is_worker_adult(wd), 'nao e adulto');
  perform tests.ok((select data_nascimento <> data_nascimento_declarada from public.worker_profiles where user_id = wd), 'guarda a data do documento e a informada');
  perform tests.ok(not exists (select 1 from public.worker_documents where worker_id = wd and status_validacao = 'aprovado'), 'documentos nao aprovados');
  -- erro de digitacao da equipe pode ser corrigido por nova revisao
  perform tests.login(tests.u('op'));
  perform tests.ok(public.review_worker_identity(wd, true, (current_date - interval '30 years')::date, true) = 'aprovada', 'corrigida');
  perform tests.logout();
  perform tests.ok(public.is_worker_adult(wd), 'agora e adulto');
end $q$);

select tests.t('revisao: so quem valida documentos; exige CPF conferido e data do documento', $q$
declare
  wr uuid;
begin
  wr := tests.signup('wrev@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"1990-01-01"}');
  perform tests.login(wr);
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wr, 'cnh', 'wr/cnh.png');
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wr, 'selfie_documento', 'wr/cnh.png.selfie.png');
  perform public.worker_submit_identity(tests.make_cpf('151515151'));
  -- o proprio trabalhador nao se aprova
  perform tests.throws(format($$select public.review_worker_identity('%s', true, (current_date - interval '30 years')::date, true)$$, wr), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$select public.review_worker_identity('%s', true, (current_date - interval '30 years')::date, true)$$, wr), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('op'));
  perform tests.throws(format($$select public.review_worker_identity('%s', true, (current_date - interval '30 years')::date, false)$$, wr), 'confira o CPF');
  perform tests.throws(format($$select public.review_worker_identity('%s', true, null, true)$$, wr), 'data de nascimento do documento invalida');
  perform tests.throws(format($$select public.review_worker_identity('%s', false, null, false, '  ')$$, wr), 'motivo obrigatorio');
  perform tests.throws(format($$select public.review_worker_identity('%s', true, (current_date - interval '30 years')::date, true)$$, tests.u('w2')), 'nao ha identidade para revisar');
  perform tests.logout();
  perform tests.ok(not public.is_worker_adult(wr), 'continua nao validado');
end $q$);

select tests.t('revisao: rejeitar exige motivo e permite reenviar com documentos novos', $q$
declare
  wj uuid;
  n int;
begin
  wj := tests.signup('wrej@t.test', '{"tipo_cadastro":"trabalhador","data_nascimento":"1990-01-01"}');
  perform tests.login(wj);
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wj, 'cnh', 'wj/cnh1.png');
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wj, 'selfie_documento', 'wj/selfie1.png');
  perform public.worker_submit_identity(tests.make_cpf('161616161'));
  -- em analise: nao apaga os documentos
  delete from public.worker_documents where worker_id = wj;
  get diagnostics n = row_count;
  perform tests.ok(n = 0, 'documentos em analise nao sao apagados');
  perform tests.logout();
  perform tests.login(tests.u('op'));
  perform tests.ok(public.review_worker_identity(wj, false, null, false, 'Foto ilegivel') = 'rejeitada', 'rejeitada');
  perform tests.logout();
  perform tests.ok((select identidade_motivo from public.worker_profiles where user_id = wj) = 'Foto ilegivel', 'motivo gravado');
  perform tests.ok(not public.is_worker_adult(wj), 'nao e adulto');
  -- reenvio
  perform tests.login(wj);
  delete from public.worker_documents where worker_id = wj and status_validacao = 'rejeitado';
  get diagnostics n = row_count;
  perform tests.ok(n = 2, 'apaga os rejeitados');
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wj, 'cnh', 'wj/cnh2.png');
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (wj, 'selfie_documento', 'wj/selfie2.png');
  perform tests.ok(public.worker_submit_identity(tests.make_cpf('161616161')) = 'em_analise', 'reenviada');
  perform tests.logout();
end $q$);

select tests.t('revisao: CPF so aparece para quem valida, e cada consulta e auditada', $q$
declare
  r record;
  n_antes int;
begin
  select count(*) into n_antes from public.audit_log where acao = 'READ_IDENTITY';
  perform tests.login(tests.u('op'));
  select * into r from public.staff_view_worker_identity(tests.u('w1'));
  perform tests.ok(r.cpf = tests.make_cpf('111222333'), 'CPF conferido pelo operacional');
  perform tests.ok(jsonb_array_length(r.documentos) = 3, 'lista os 3 documentos');
  perform tests.logout();
  perform tests.ok((select count(*) from public.audit_log where acao = 'READ_IDENTITY' and por = tests.u('op')) = n_antes + 1, 'consulta registrada');
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$select * from public.staff_view_worker_identity('%s')$$, tests.u('w1')), 'sem permissao');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  perform tests.throws(format($$select * from public.staff_view_worker_identity('%s')$$, tests.u('w1')), 'sem permissao');
  perform tests.logout();
end $q$);

select tests.t('candidatura: assert_worker_adult aceita so identidade aprovada', $q$
begin
  perform tests.as_service();
  perform public.assert_worker_adult(tests.u('w1'));
  perform tests.throws(format($$select public.assert_worker_adult('%s')$$, tests.u('wminor')), 'maioridade nao validada');
  perform tests.throws(format($$select public.assert_worker_adult('%s')$$, tests.u('w2')), 'maioridade nao validada');
  perform tests.logout();
end $q$);

select tests.t('idade: quem faz 18 hoje se cadastra e e aprovado pela data do documento', $q$
declare
  u18 uuid;
begin
  u18 := tests.signup('w18@t.test', jsonb_build_object('tipo_cadastro','trabalhador','data_nascimento',(current_date - interval '18 years')::date));
  perform tests.login(u18);
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (u18, 'cnh', 'u18/cnh.png');
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (u18, 'selfie_documento', 'u18/selfie.png');
  perform tests.ok(public.worker_submit_identity(tests.make_cpf('222333444')) = 'em_analise', 'vai para analise');
  perform tests.logout();
  perform tests.login(tests.u('op'));
  -- se o documento mostrar que faltam dias para os 18, nao aprova como adulto
  perform tests.ok(public.review_worker_identity(u18, true, (current_date - interval '18 years')::date + 1, true) = 'menor_de_idade', 'documento: falta 1 dia');
  perform tests.ok(public.review_worker_identity(u18, true, (current_date - interval '18 years')::date, true) = 'aprovada', 'documento confirma 18 anos');
  perform tests.logout();
  perform tests.ok(public.is_worker_adult(u18), 'u18 adulto');
end $q$);

select tests.t('trabalhador nao altera CPF, nascimento nem maioridade da propria ficha', $q$
declare
  n int;
begin
  perform tests.login(tests.u('wminor'));
  perform tests.throws(format($$update public.worker_profiles set maioridade_validada_em = now() where user_id = '%s'$$, tests.u('wminor')), 'campo protegido');
  perform tests.throws(format($$update public.worker_profiles set data_nascimento = date '1991-02-02' where user_id = '%s'$$, tests.u('wminor')), 'campo protegido');
  perform tests.throws(format($$update public.worker_profiles set selfie_verificada = true where user_id = '%s'$$, tests.u('wminor')), 'campo protegido');
  perform tests.throws(format($$update public.worker_profiles set identidade_status = 'aprovada' where user_id = '%s'$$, tests.u('wminor')), 'campo protegido');
  perform tests.throws(format($$update public.worker_profiles set data_nascimento_declarada = date '1991-02-02' where user_id = '%s'$$, tests.u('wminor')), 'campo protegido');
  perform tests.throws(format($$update public.worker_profiles set identidade_motivo = null where user_id = '%s'$$, tests.u('wminor')), 'campo protegido');
  update public.worker_profiles set apresentacao = 'Ola' where user_id = tests.u('wminor');
  get diagnostics n = row_count;
  perform tests.ok(n = 1, 'edita apresentacao');
  perform tests.logout();
  perform tests.ok(not public.is_worker_adult(tests.u('wminor')), 'continua menor');
end $q$);

select tests.t('privacidade: CPF cifrado e fora do alcance de contratante e de outro trabalhador', $q$
declare
  n int;
begin
  perform tests.ok((select cpf_cifrado is not null and cpf_hash is not null from public.worker_profiles where user_id = tests.u('w1')), 'gravado');
  perform tests.ok((select position(tests.make_cpf('111222333')::bytea in cpf_cifrado) = 0 from public.worker_profiles where user_id = tests.u('w1')), 'nao esta em texto puro');
  perform tests.login(tests.u('c1'));
  select count(*) into n from public.worker_profiles;
  perform tests.ok(n = 0, 'contratante nao le worker_profiles, viu ' || n);
  perform tests.logout();
  perform tests.login(tests.u('w2'));
  select count(*) into n from public.worker_profiles;
  perform tests.ok(n = 1, 'w2 ve so a propria ficha');
  perform tests.ok((select count(*) from public.worker_profiles where user_id = tests.u('w1')) = 0, 'nao ve a de w1');
  perform tests.logout();
end $q$);

select tests.t('documentos: privados, status controlado por quem valida', $q$
declare
  n int;
  v_doc uuid;
begin
  perform tests.login(tests.u('w1'));
  perform tests.throws(format($$insert into public.worker_documents (worker_id, tipo, arquivo_path, status_validacao) values ('%s', 'rg', 'p/rg.png', 'aprovado')$$, tests.u('w1')), 'campo protegido');
  perform tests.throws(format($$insert into public.worker_documents (worker_id, tipo, arquivo_path) values ('%s', 'rg', 'p/rg.png')$$, tests.u('w2')), 'row-level security');
  insert into public.worker_documents (worker_id, tipo, arquivo_path) values (tests.u('w1'), 'rg', 'p/rg.png') returning id into v_doc;
  update public.worker_documents set status_validacao = 'aprovado' where id = v_doc;
  get diagnostics n = row_count;
  perform tests.ok(n = 0, 'trabalhador nao aprova o proprio documento');
  perform tests.logout();
  perform tests.login(tests.u('w2'));
  select count(*) into n from public.worker_documents;
  perform tests.ok(n = 0, 'outro trabalhador nao ve');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  select count(*) into n from public.worker_documents;
  perform tests.ok(n = 0, 'contratante nao ve');
  perform tests.logout();
  perform tests.login(tests.u('op'));
  update public.worker_documents set status_validacao = 'aprovado' where id = v_doc;
  get diagnostics n = row_count;
  perform tests.ok(n = 1, 'operacional valida');
  perform tests.ok((select validado_por from public.worker_documents where id = v_doc) = tests.u('op'), 'validador registrado');
  perform tests.logout();
end $q$);

select tests.t('categorias do trabalhador: so as proprias', $q$
declare
  n int;
  v_cat uuid;
begin
  select id into v_cat from public.categories where nome like 'Garcom%';
  perform tests.login(tests.u('w1'));
  insert into public.worker_categories (worker_id, category_id) values (tests.u('w1'), v_cat);
  perform tests.throws(format($$insert into public.worker_categories (worker_id, category_id) values ('%s', '%s')$$, tests.u('w2'), v_cat), 'row-level security');
  perform tests.logout();
  perform tests.login(tests.u('w2'));
  select count(*) into n from public.worker_categories;
  perform tests.ok(n = 0, 'w2 nao ve categorias de w1');
  perform tests.logout();
end $q$);

-- ------------------------------------------------------------ auditoria
select tests.t('auditoria: registra concessao de papel, convite e empresa', $q$
begin
  perform tests.ok(exists (select 1 from public.audit_log where tabela = 'user_roles' and acao = 'INSERT'), 'papel');
  perform tests.ok(exists (select 1 from public.audit_log where tabela = 'admin_invites'), 'convite');
  perform tests.ok(exists (select 1 from public.audit_log where tabela = 'organizations' and acao = 'INSERT'), 'empresa');
  perform tests.ok(exists (select 1 from public.audit_log where tabela = 'user_roles' and acao = 'DELETE' and por = tests.u('admin')), 'remocao com autor');
  perform tests.ok(exists (select 1 from public.audit_log where tabela = 'profiles' and depois ->> 'status' = 'bloqueado' and por = tests.u('admin')), 'bloqueio com autor');
  perform tests.ok(not exists (select 1 from public.audit_log where tabela = 'profiles' and depois ? 'email'), 'log de perfil sem dados pessoais');
end $q$);

select tests.t('auditoria: identidade registra status e revisor, sem CPF', $q$
begin
  perform tests.ok(exists (select 1 from public.audit_log where acao = 'IDENTITY_STATUS' and depois ->> 'status' = 'aprovada' and por = tests.u('op')), 'aprovacao com revisor');
  perform tests.ok(exists (select 1 from public.audit_log where acao = 'IDENTITY_STATUS' and depois ->> 'status' = 'rejeitada' and depois ->> 'motivo' = 'Foto ilegivel'), 'rejeicao com motivo');
  perform tests.ok(not exists (select 1 from public.audit_log where tabela = 'worker_profiles' and (depois::text ilike '%cpf%' or antes::text ilike '%cpf%')), 'sem CPF no log');
end $q$);

select tests.t('auditoria: so quem tem permissao le; ninguem altera ou apaga', $q$
declare
  n int;
begin
  perform tests.login(tests.u('admin'));
  select count(*) into n from public.audit_log;
  perform tests.ok(n > 0, 'admin le');
  perform tests.throws($$update public.audit_log set acao = 'X'$$, 'permission denied');
  perform tests.throws($$delete from public.audit_log$$, 'permission denied');
  perform tests.logout();
  perform tests.login(tests.u('op'));
  select count(*) into n from public.audit_log;
  perform tests.ok(n = 0, 'operacional nao le');
  perform tests.logout();
  perform tests.login(tests.u('c1'));
  select count(*) into n from public.audit_log;
  perform tests.ok(n = 0, 'contratante nao le');
  perform tests.logout();
  -- nem o dono do banco consegue alterar
  perform tests.throws($$update public.audit_log set acao = 'X'$$, 'imutavel');
  perform tests.throws($$delete from public.audit_log$$, 'imutavel');
  perform tests.throws($$truncate public.audit_log$$, 'imutavel');
end $q$);

-- ------------------------------------------------------------ configuracoes e catalogos
select tests.t('configuracoes: so quem tem permissao edita; publicas visiveis a todos', $q$
declare
  n int;
  v_pub int := (select count(*) from public.app_settings where publico);
begin
  perform tests.login(tests.u('w1'));
  select count(*) into n from public.app_settings;
  perform tests.ok(n = v_pub, 'trabalhador ve so as publicas, viu ' || n);
  update public.app_settings set valor = '99'::jsonb where chave = 'idade_minima';
  get diagnostics n = row_count;
  perform tests.ok(n = 0, 'trabalhador nao edita');
  perform tests.logout();
  perform tests.login(tests.u('op'));
  update public.app_settings set valor = '99'::jsonb where chave = 'idade_minima';
  get diagnostics n = row_count;
  perform tests.ok(n = 0, 'operacional nao edita');
  perform tests.logout();
  perform tests.login(tests.u('admin'));
  update public.app_settings set valor = '21'::jsonb where chave = 'idade_minima';
  get diagnostics n = row_count;
  perform tests.ok(n = 1, 'admin edita');
  update public.app_settings set valor = '18'::jsonb where chave = 'idade_minima';
  perform tests.logout();
  perform tests.ok(exists (select 1 from public.audit_log where tabela = 'app_settings' and por = tests.u('admin')), 'alteracao auditada');
end $q$);

select tests.t('catalogos: leitura publica do ativo; escrita so com permissao', $q$
declare
  n int;
begin
  perform tests.as_anon();
  select count(*) into n from public.categories;
  perform tests.ok(n >= 10, 'anonimo ve categorias ativas');
  select count(*) into n from public.cities;
  perform tests.ok(n >= 1, 'anonimo ve cidades ativas');
  perform tests.throws($$select * from public.profiles$$, 'permission denied');
  perform tests.throws($$select * from public.worker_profiles$$, 'permission denied');
  perform tests.throws($$select * from public.organizations$$, 'permission denied');
  perform tests.throws($$insert into public.categories (nome) values ('Hack')$$, 'permission denied');
  perform tests.logout();
  perform tests.login(tests.u('w1'));
  perform tests.throws($$insert into public.categories (nome) values ('Hack')$$, 'row-level security');
  perform tests.logout();
  perform tests.login(tests.u('admin'));
  insert into public.categories (nome, ativa) values ('Nova categoria', false);
  perform tests.logout();
  perform tests.as_anon();
  perform tests.ok((select count(*) from public.categories where nome = 'Nova categoria') = 0, 'inativa fica oculta');
  perform tests.logout();
end $q$);

-- ------------------------------------------------------------ LGPD
select tests.t('LGPD: consentimentos e pedidos so do proprio usuario', $q$
declare
  n int;
begin
  perform tests.login(tests.u('w1'));
  insert into public.consents (user_id, finalidade, concedido) values (tests.u('w1'), 'whatsapp', true);
  perform tests.throws(format($$insert into public.consents (user_id, finalidade, concedido) values ('%s', 'whatsapp', true)$$, tests.u('w2')), 'row-level security');
  insert into public.data_requests (user_id, tipo) values (tests.u('w1'), 'acesso');
  perform tests.throws($$update public.consents set concedido = false$$, 'permission denied');
  perform tests.logout();
  perform tests.login(tests.u('w2'));
  select count(*) into n from public.consents;
  perform tests.ok(n = 0, 'w2 nao ve consentimentos de w1');
  select count(*) into n from public.data_requests;
  perform tests.ok(n = 0, 'w2 nao ve pedidos de w1');
  perform tests.logout();
  perform tests.login(tests.u('admin'));
  select count(*) into n from public.data_requests;
  perform tests.ok(n = 1, 'admin ve pedidos de titulares');
  perform tests.logout();
end $q$);

-- ------------------------------------------------------------ protecoes estruturais
select tests.t('estrutura: toda tabela do schema public tem RLS ligado', $q$
declare
  faltam text;
begin
  select string_agg(tablename, ', ') into faltam
  from pg_tables where schemaname = 'public' and not rowsecurity;
  perform tests.ok(faltam is null, 'tabelas sem RLS: ' || coalesce(faltam, ''));
end $q$);

select tests.t('estrutura: anonimo nao executa funcoes sensiveis', $q$
declare
  f text;
  expostas text := '';
begin
  for f in
    select p.oid::regprocedure::text
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
  loop
    if has_function_privilege('anon', f, 'execute') then
      expostas := expostas || f || ' ';
    end if;
  end loop;
  perform tests.ok(expostas = 'resolve_invite_link(text) ' or expostas = 'public.resolve_invite_link(text) ', 'funcoes executaveis por anon: ' || expostas);
  perform tests.ok(has_function_privilege('authenticated', 'public.worker_submit_identity(text)', 'execute'), 'trabalhador envia a propria identidade');
  perform tests.ok(has_function_privilege('authenticated', 'public.review_worker_identity(uuid,boolean,date,boolean,text)', 'execute'), 'revisao e checada dentro da funcao');
  perform tests.ok(not has_function_privilege('authenticated', 'public.assert_worker_adult(uuid)', 'execute'), 'authenticated nao chama assert direto');
  perform tests.ok(not has_function_privilege('authenticated', 'public.handle_new_user()', 'execute'), 'gatilho nao exposto');
  perform tests.ok(not has_function_privilege('authenticated', 'public.audit_row()', 'execute'), 'auditoria nao exposta');
end $q$);

select tests.t('estrutura: schema private inacessivel ao app', $q$
begin
  perform tests.login(tests.u('admin'));
  perform tests.throws($$select * from private.keys$$, 'permission denied');
  perform tests.logout();
  perform tests.as_anon();
  perform tests.throws($$select * from private.keys$$, 'permission denied');
  perform tests.logout();
end $q$);

