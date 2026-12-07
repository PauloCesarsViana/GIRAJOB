# GiraJob | Fase 0 (fundação) e Fase 1a (vagas)

Banco de dados, acesso, verificação de idade e segurança do GiraJob em migrações SQL para o Supabase, com testes automatizados.
Não há telas nesta etapa: o banco vem primeiro, as telas (Lovable) consomem essa base.

## O que está nesta entrega

| Migração | Conteúdo |
|---|---|
| `0001_base.sql` | Extensão pgcrypto, tipos, validação de CPF e CNPJ, chave privada do CPF |
| `0002_identity.sql` | Perfis, papéis, permissões, convites de admin, auditoria, configurações, gatilho de cadastro, funções administrativas |
| `0003_orgs_workers.sql` | Cidades, regiões, categorias, empresas e equipe, ficha do trabalhador, CPF cifrado, validação de maioridade, documentos, perfil público |
| `0004_system.sql` | Consentimentos e pedidos de titulares (LGPD), gatilhos de auditoria |
| `0005_rls_grants.sql` | RLS em todas as tabelas, privilégios mínimos, políticas |
| `0006_seed.sql` | Permissões, configurações (18 anos, 24h, 30 dias), 15 categorias, Belo Horizonte |
| `0007_jobs.sql` | **Fase 1a:** vagas, local exato separado, candidaturas, contratações, presença, links de convite, indicação, vitrine pública |
| `0008_jobs_rls_seed.sql` | RLS, privilégios e configurações da Fase 1a |
| `0009_close_expired_jobs.sql` | Encerramento automático de vagas vencidas (pg_cron, de hora em hora) |

## Regras garantidas pelo banco

- Cadastro público só cria **trabalhador** ou **contratante**. Admin e operacional só entram por **convite com token de uso único e prazo**, verificado no próprio gatilho de cadastro.
- O app nunca escreve em `user_roles`, `role_permissions` nem no `audit_log`. Mudanças passam por funções (`admin_set_role`, `admin_create_invite`...), que registram quem fez.
- O último admin não pode ser removido.
- Usuário bloqueado perde todas as permissões.
- **Menor de idade não se cadastra.** O cadastro de trabalhador exige `data_nascimento` nos metadados; quem tem menos que `idade_minima` (18) é recusado pelo gatilho e **nenhuma conta é criada**. O app deve conferir a idade antes de chamar o cadastro, para mostrar uma mensagem clara (o erro do banco chega ao cliente como falha genérica de cadastro).
- **Idade sem provedor externo.** O trabalhador envia o **documento sozinho** (RG frente e verso, ou CNH) e a **selfie segurando o documento**, e informa o CPF (`worker_submit_identity`; a data de nascimento vem do cadastro). O operacional compara documento, selfie e CPF (`staff_view_worker_identity`, `review_worker_identity`). **A data lida no documento prevalece**: se mostrar menos de 18, a conta fica sem candidatura. Só identidade `aprovada` vale como maioridade e marca `selfie_verificada`; `assert_worker_adult` recusa o resto e será chamada pela candidatura (Fase 1a).
- CPF fica cifrado. A equipe só o vê pela tela de conferência, e cada consulta é registrada na auditoria. O trabalhador não altera status, datas nem CPF depois do envio. Documento de identidade em análise ou aprovado não pode ser apagado.
- Contratante só enxerga a própria empresa. Trabalhador só vê a própria ficha, os próprios documentos e o perfil público (sem CPF, nascimento, contato, endereço ou documentos).
- `audit_log` é imutável, até para o dono do banco.
- Um teste falha se alguma tabela nova ficar sem RLS ou se `anon` puder executar função sensível.

## Regras da Fase 1a (vagas)

- **Vaga:** só dono/gestor da empresa cria, edita, publica e cancela (`create_job`, `update_job`, `publish_job`, `cancel_job`, `close_job`). Depois de publicada, data, valor, bairro e endereço não mudam, e as vagas não caem abaixo dos contratados. Publicar exige empresa aprovada e não bloqueada e início com antecedência mínima (`vaga_antecedencia_minima_horas`). **A cobrança entra neste ponto na Fase 1b.**
- **Endereço exato** fica em `job_locations`: só a empresa, a moderação e quem foi convocado enxergam.
- **Vitrine** (`public_jobs`): sem endereço nem dados da empresa além do nome. Aberta sem login enquanto `vagas_publicas_sem_login` for verdadeira.
- **Candidatura** (`apply_to_job`): só trabalhador ativo com maioridade validada (`assert_worker_adult`). Menor ou identidade não aprovada é recusado. Uma por vaga; pode retirar e voltar.
- **Seleção** (`select_applicant`): só a empresa dona, com lotação travada, sem conflito de horário do trabalhador e conferindo a maioridade de novo. O trabalhador aceita ou recusa (`respond_assignment`); recusar libera a vaga.
- **Cancelamentos:** do trabalhador (`cancel_assignment_by_worker`, marca *cancelamento tardio* dentro da janela de `janela_cancelamento_horas`), da empresa (`remove_assignment_by_org`, `cancel_job`). O crédito/reembolso nasce na Fase 1b.
- **Não comparecimento:** a empresa marca presença depois do início (`mark_attendance`). O histórico dos últimos `noshow_janela_dias` (90) aparece como alerta na lista de candidatos de qualquer empresa (`org_list_applicants`). A moderação corrige com motivo (`staff_set_attendance`), registrado na auditoria.
- **Lista de candidatos** só para a empresa da vaga e sem CPF, nascimento, contato ou documentos. A antiga visão aberta de trabalhadores (`public_worker_view`) foi removida.
- **Links de convite** (`create_invite_link`, `resolve_invite_link`, `claim_referral`): de vaga (qualquer usuário ativo compartilha) e de cadastro. Têm validade e limite de uso, e a candidatura guarda o link de origem. A página do link mostra só o título e o primeiro nome de quem convidou. A indicação vale uma vez, só nos 7 primeiros dias da conta e nunca para si mesmo. Cada usuário tem até 50 links ativos.

## Como rodar os testes

Precisa de um Postgres 15+ local.

```bash
scripts/test.sh
```

Recria o banco `girajob_test`, simula o mínimo do Supabase (`tests/mock_supabase.sql`), aplica as migrações e roda 70 testes (`tests/access_tests.sql` e `tests/jobs_tests.sql`, na mesma transação). Resultado esperado: `70 passaram, 0 falharam`.

## Como aplicar no Supabase

1. Crie o projeto no Supabase (ambiente de **teste** primeiro).
2. Instale a CLI do Supabase, rode `supabase init` e copie `supabase/migrations/*.sql` para a pasta de migrações do projeto. Depois `supabase db push`. Alternativa sem CLI: cole os arquivos em ordem no SQL Editor.
3. **Primeiro admin**: no SQL Editor, rode `select public.bootstrap_first_admin_invite('seu@email.com');`. Guarde o token (ele vale 72h e aparece só uma vez).
4. (Cadastro do fundador) No app, cadastre-se com o e-mail informado e os metadados `{"tipo_cadastro": "interno", "invite_token": "<token>"}`. Daí em diante, crie convites pelo painel (`admin_create_invite`).
5. Nas telas de cadastro, envie nos metadados apenas `tipo_cadastro` = `trabalhador` ou `contratante`, mais nome, telefone e whatsapp. **Trabalhador também envia `data_nascimento` (AAAA-MM-DD).** Qualquer outro valor é recusado pelo banco.
6. Tipos de documento de identidade em `worker_documents.tipo`: `rg_frente`, `rg_verso`, `cnh`, `selfie_documento`.

## Pendências desta fase (nada aqui bloqueia a Fase 1a)

1. **Chave do CPF:** hoje em `private.keys`. Antes do piloto, mover para o Supabase Vault e rotacionar.
2. **Fila de conferência:** definir o prazo de resposta da equipe e quem confere os documentos. Um provedor de consulta de CPF pode entrar depois sem mudar o modelo.
3. **Storage:** criar os buckets privados (documentos, fotos, comprovantes) e as políticas de acesso. As tabelas já guardam só o caminho do arquivo.
4. **Configuração do Auth:** exigir confirmação de e-mail e telefone, limite de tentativas e política de senha.
5. **Aprovação de contratantes:** `aprovacao_contratante_obrigatoria` está desligada; ligue em `app_settings` se quiser aprovar manualmente.
6. **Auditoria e LGPD:** o log de empresas guarda o documento (CPF/CNPJ). Definir prazo de retenção do `audit_log`.
7. **Perfil público:** resolvido na Fase 1a (a empresa só vê candidatos das próprias vagas).
8. Toda tabela ou função nova deve repetir o padrão da migração 0005 (RLS ligado, `revoke` de `public`, `grant` mínimo). Os testes de estrutura avisam se for esquecido.

## Pendências da Fase 1a

1. **Mensagens de erro:** o app deve traduzir os erros do banco (`maioridade nao validada`, `vagas preenchidas`, `conflito de horario`, `ja candidatado`...) para textos claros.
2. **Encerramento automático:** feito (`close_expired_jobs`, agendado de hora em hora). No Supabase, ative a extensão `pg_cron` antes de aplicar a migração 0009 para o agendamento ser criado.
3. **Notificações:** convocação, cancelamento e lembrete ainda não geram aviso (Fase 3).
4. **Decisões em aberto** que mudam regras: a janela de 24h conta antes do início da vaga (interpretação atual); lista de vagas pública sem login (padrão ligado); prazo do alerta de não comparecimento (90 dias).

## Próximo passo: Fase 1b (financeiro)

Bloqueada pelas decisões do fundador: premissa do repasse (GiraJob recebe do contratante e repassa ao trabalhador), gateway e tratamento fiscal/contratual.
