-- GiraJob | Fase 0 | 0001: base (extensoes, tipos, utilitarios, chaves privadas)

create extension if not exists pgcrypto with schema extensions;

-- Schema privado: nao exposto pela API. Guarda chaves usadas por funcoes de servidor.
create schema if not exists private;
revoke all on schema private from public;

create type public.app_role as enum ('admin', 'operacional', 'contratante', 'trabalhador');
create type public.signup_type as enum ('trabalhador', 'contratante', 'interno');
create type public.profile_status as enum ('ativo', 'em_analise', 'bloqueado');
create type public.org_type as enum ('pf', 'pj');
create type public.approval_status as enum ('pendente', 'aprovada', 'rejeitada');
create type public.org_member_role as enum ('dono', 'gestor', 'membro');
create type public.doc_status as enum ('pendente', 'aprovado', 'rejeitado');

-- Chave usada para cifrar CPF. ATENCAO: antes do piloto, mover para o Supabase Vault
-- e rotacionar. Nesta fase fica aqui para o fluxo funcionar e ser testado.
create table private.keys (
  name text primary key,
  key bytea not null
);
insert into private.keys (name, key)
values ('cpf', extensions.gen_random_bytes(32))
on conflict (name) do nothing;

create function public.set_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

-- Verdadeiro quando a chamada vem do servidor (service_role ou dono do banco),
-- e nao de um usuario do app. Usada em gatilhos que protegem colunas sensiveis.
create function public.is_privileged() returns boolean
language sql stable as $$
  select current_user in ('postgres', 'service_role', 'supabase_admin')
$$;

-- Validacao de CPF (digitos verificadores)
create function public.is_valid_cpf(_cpf text) returns boolean
language plpgsql immutable as $$
declare
  c text := regexp_replace(coalesce(_cpf, ''), '\D', '', 'g');
  s int;
  d1 int;
  d2 int;
  i int;
begin
  if length(c) <> 11 or c ~ '^(\d)\1{10}$' then
    return false;
  end if;
  s := 0;
  for i in 1..9 loop
    s := s + substr(c, i, 1)::int * (11 - i);
  end loop;
  d1 := (s * 10) % 11;
  if d1 = 10 then d1 := 0; end if;
  if d1 <> substr(c, 10, 1)::int then
    return false;
  end if;
  s := 0;
  for i in 1..10 loop
    s := s + substr(c, i, 1)::int * (12 - i);
  end loop;
  d2 := (s * 10) % 11;
  if d2 = 10 then d2 := 0; end if;
  return d2 = substr(c, 11, 1)::int;
end $$;

-- Validacao de CNPJ (digitos verificadores)
create function public.is_valid_cnpj(_cnpj text) returns boolean
language plpgsql immutable as $$
declare
  c text := regexp_replace(coalesce(_cnpj, ''), '\D', '', 'g');
  w1 int[] := array[5,4,3,2,9,8,7,6,5,4,3,2];
  w2 int[] := array[6,5,4,3,2,9,8,7,6,5,4,3,2];
  s int;
  r int;
  d1 int;
  d2 int;
  i int;
begin
  if length(c) <> 14 or c ~ '^(\d)\1{13}$' then
    return false;
  end if;
  s := 0;
  for i in 1..12 loop
    s := s + substr(c, i, 1)::int * w1[i];
  end loop;
  r := s % 11;
  d1 := case when r < 2 then 0 else 11 - r end;
  if d1 <> substr(c, 13, 1)::int then
    return false;
  end if;
  s := 0;
  for i in 1..13 loop
    s := s + substr(c, i, 1)::int * w2[i];
  end loop;
  r := s % 11;
  d2 := case when r < 2 then 0 else 11 - r end;
  return d2 = substr(c, 14, 1)::int;
end $$;
