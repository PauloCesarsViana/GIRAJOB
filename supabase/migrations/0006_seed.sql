-- GiraJob | Fase 0 | 0006: dados iniciais (permissoes, configuracoes, categorias, cidade piloto)
-- Tudo aqui e configuravel depois pelo painel admin.

insert into public.permissions (codigo, descricao) values
  ('ver_auditoria', 'Consultar o registro de auditoria'),
  ('gerenciar_usuarios', 'Convidar usuarios internos, conceder papeis, bloquear contas'),
  ('gerenciar_permissoes', 'Ajustar as permissoes do papel operacional'),
  ('aprovar_contratantes', 'Aprovar, rejeitar e bloquear empresas'),
  ('validar_documentos', 'Validar documentos de trabalhadores'),
  ('ver_dados_trabalhadores', 'Ver dados cadastrais de trabalhadores para atendimento'),
  ('configurar_sistema', 'Editar configuracoes, categorias e cidades'),
  ('moderar', 'Moderar avaliacoes, denuncias e bloquear contas'),
  ('ver_financeiro', 'Consultar cobrancas, pagamentos e relatorios financeiros'),
  ('gerenciar_financeiro', 'Validar pagamentos, estornos e isencoes'),
  ('gerenciar_campanhas', 'Criar e encerrar campanhas')
on conflict do nothing;

-- Admin: todas as permissoes.
insert into public.role_permissions (role, permission)
select 'admin', codigo from public.permissions
on conflict do nothing;

-- Operacional: atendimento e moderacao, sem financeiro nem permissoes.
insert into public.role_permissions (role, permission) values
  ('operacional', 'ver_dados_trabalhadores'),
  ('operacional', 'validar_documentos'),
  ('operacional', 'aprovar_contratantes'),
  ('operacional', 'moderar')
on conflict do nothing;

insert into public.app_settings (chave, valor, descricao, publico) values
  ('idade_minima', '18'::jsonb, 'Idade minima para se candidatar', true),
  ('janela_cancelamento_horas', '24'::jsonb, 'Horas de antecedencia para cancelar vaga paga com credito ou reembolso', true),
  ('validade_credito_dias', '30'::jsonb, 'Validade do credito do contratante, em dias', true),
  ('aprovacao_contratante_obrigatoria', 'false'::jsonb, 'Exige aprovacao do admin para ativar empresa nova', false)
on conflict do nothing;

insert into public.categories (nome, exige_documento, tipo_documento) values
  ('Garcom / Garconete', false, null),
  ('Bartender / Barman', false, null),
  ('Auxiliar de bar', false, null),
  ('Cozinheiro', false, null),
  ('Auxiliar de cozinha', false, null),
  ('Operador de caixa', false, null),
  ('Seguranca', true, 'Registro profissional'),
  ('Controlador de acesso', true, 'Registro profissional'),
  ('Recepcionista', false, null),
  ('Promotor', false, null),
  ('Montador / Desmontador', false, null),
  ('Limpeza e servicos gerais', false, null),
  ('Entregador', false, null),
  ('Coordenador / Supervisor', false, null),
  ('Producao de eventos', false, null)
on conflict do nothing;

-- Cidade do piloto (exemplo do fundador). Ajustar no painel.
insert into public.cities (estado, nome, ativa) values ('MG', 'Belo Horizonte', true)
on conflict do nothing;
