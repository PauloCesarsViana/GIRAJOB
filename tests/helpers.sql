-- Funcoes de apoio dos testes. Rodam como dono do banco; os testes trocam de papel (role).

create schema if not exists tests;
grant usage on schema tests to public;

create table tests.results (
  nome text primary key,
  ok boolean not null,
  detalhe text
);

create table tests.ctx (
  nome text primary key,
  id uuid not null
);

create function tests.u(_nome text) returns uuid
language sql stable as $$ select id from tests.ctx where nome = _nome $$;

-- Cadastro como o GoTrue faria: insere em auth.users.
create function tests.signup(_email text, _meta jsonb) returns uuid
language plpgsql as $$
declare
  v_id uuid;
begin
  insert into auth.users (email, raw_user_meta_data) values (_email, _meta) returning id into v_id;
  return v_id;
end $$;

-- Atua como usuario logado do app.
create function tests.login(_uid uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', _uid::text, true);
  perform set_config('role', 'authenticated', true);
end $$;

create function tests.as_anon() returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('role', 'anon', true);
end $$;

create function tests.as_service() returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('role', 'service_role', true);
end $$;

create function tests.logout() returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', '', true);
  execute 'reset role';
end $$;

create function tests.ok(_cond boolean, _msg text) returns void
language plpgsql as $$
begin
  if _cond is not true then
    raise exception 'FALHOU: %', _msg;
  end if;
end $$;

-- Espera que o comando falhe com mensagem contendo _pattern.
create function tests.throws(_sql text, _pattern text) returns void
language plpgsql as $$
declare
  falhou boolean := false;
begin
  begin
    execute _sql;
  exception when others then
    falhou := true;
    if sqlerrm not ilike '%' || _pattern || '%' then
      raise exception 'erro inesperado: [%] (esperado conter [%])', sqlerrm, _pattern;
    end if;
  end;
  if not falhou then
    raise exception 'esperava erro [%] mas o comando passou', _pattern;
  end if;
end $$;

-- Executa um bloco plpgsql (texto) e registra passou/falhou.
create function tests.t(_nome text, _body text) returns void
language plpgsql as $$
begin
  begin
    execute 'do ' || quote_literal(_body);
    execute 'reset role';
    insert into tests.results (nome, ok) values (_nome, true);
  exception when others then
    execute 'reset role';
    insert into tests.results (nome, ok, detalhe) values (_nome, false, sqlerrm);
  end;
  perform set_config('request.jwt.claim.sub', '', true);
end $$;

-- CPF valido a partir de 9 digitos base (para gerar CPFs distintos nos testes).
create function tests.make_cpf(_base9 text) returns text
language plpgsql as $$
declare
  s int := 0;
  d1 int;
  d2 int;
  i int;
begin
  for i in 1..9 loop s := s + substr(_base9, i, 1)::int * (11 - i); end loop;
  d1 := (s * 10) % 11; if d1 = 10 then d1 := 0; end if;
  s := 0;
  for i in 1..9 loop s := s + substr(_base9, i, 1)::int * (12 - i); end loop;
  s := s + d1 * 2;
  d2 := (s * 10) % 11; if d2 = 10 then d2 := 0; end if;
  return _base9 || d1::text || d2::text;
end $$;

grant execute on all functions in schema tests to public;
grant select, insert on tests.results to public;
grant select on tests.ctx to public;
