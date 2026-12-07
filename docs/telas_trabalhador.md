# GiraJob | Telas do trabalhador (PWA) — especificação para o Lovable

Regra de ouro: o app **nunca escreve direto nas tabelas**. Toda ação é uma chamada `supabase.rpc('nome', {...})`; a leitura usa as tabelas e visões liberadas. Os erros do banco chegam em `error.message`; use a tabela de mensagens no fim.

## Mapa de telas

| # | Tela | Lê | Ação (rpc) |
|---|---|---|---|
| 1 | Vitrine de vagas (sem login) | view `public_jobs` (filtros: cidade, categoria, data) | — |
| 2 | Detalhe da vaga | `public_jobs` por `id` | botão "Candidatar" leva ao login se preciso |
| 3 | Link recebido (`/c/:codigo`) | `resolve_invite_link(_code)` → mostra "X convidou você" | guarda o código; após cadastro/login: `claim_referral` ou `apply_to_job(..., _link_code)` |
| 4 | Cadastro | — | `supabase.auth.signUp` com metadados `tipo_cadastro='trabalhador'`, `nome`, `telefone`, `whatsapp`, `data_nascimento` |
| 5 | Verificação de identidade | `worker_profiles.identidade_status`, `identidade_motivo`, `worker_documents` | upload ao Storage + insert em `worker_documents` (`rg_frente`, `rg_verso` ou `cnh`, e `selfie_documento`), depois `worker_submit_identity(_cpf)` |
| 6 | Meu perfil | `profiles`, `worker_profiles`, `worker_categories`, `worker_regions` | update do próprio perfil; insert/delete de categorias e regiões |
| 7 | Candidatar | — | `apply_to_job(_job, _mensagem, _link_code)` |
| 8 | Minhas candidaturas | `job_applications` (+ `public_jobs`/`jobs` da vaga) | `withdraw_application(_app)` |
| 9 | Minhas convocações | `job_assignments` + `jobs` + `job_locations` (endereço só aparece depois de convocado) | `respond_assignment(_asg, _aceitar)`, `cancel_assignment_by_worker(_asg)` |
| 10 | Meu histórico | `my_reliability()` | — |
| 11 | Convidar amigos | — | `create_invite_link('cadastro')` ou `('vaga', _job)`; compartilhar `https://app/c/<codigo>` |

## Regras de tela

- **Menor de idade:** conferir a idade antes de chamar o cadastro e mostrar "O GiraJob é para maiores de 18 anos". O erro do gatilho do banco chega como falha genérica.
- **Botão Candidatar:** habilitado só com `identidade_status = 'aprovada'`. Nos outros estados mostrar o passo da tela 5 (`nao_enviada`, `em_analise`, `rejeitada` com o motivo, `menor_de_idade`).
- **Endereço exato:** nunca aparece na vitrine; só na convocação (tela 9).
- **Alerta de falta:** o trabalhador vê o próprio histórico (tela 10) para saber que as empresas o enxergam.
- **Texto da taxa** do trabalhador: entra na tela 7 quando o financeiro for definido (texto do fundador).

## Mensagens de erro do banco → texto para o usuário

| `error.message` contém | Mostrar |
|---|---|
| `maioridade nao validada` | Conclua a verificação de identidade para se candidatar. |
| `ja candidatado` | Você já se candidatou a esta vaga. |
| `vaga indisponivel` | Esta vaga não está mais disponível. |
| `vagas preenchidas` | Todas as vagas já foram preenchidas. |
| `conflito de horario` | Você já tem outra vaga nesse horário. |
| `convocacao indisponivel` | Esta convocação não pode mais ser respondida. |
| `cancelamento indisponivel` | Não é mais possível cancelar. |
| `sem permissao` | Você não tem permissão para isso. |
| `limite de links ativos` | Você atingiu o limite de links de convite. |
