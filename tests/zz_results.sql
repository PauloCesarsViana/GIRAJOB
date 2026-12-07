-- ------------------------------------------------------------ resultado
select nome, case when ok then 'OK' else 'FALHA' end as resultado, detalhe
from tests.results order by ok, nome;

select count(*) filter (where ok) as passaram, count(*) filter (where not ok) as falharam from tests.results;

do $$
begin
  if exists (select 1 from tests.results where not ok) then
    raise exception 'HA TESTES FALHANDO';
  end if;
end $$;

rollback;
