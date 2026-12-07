#!/usr/bin/env bash
# Recria um banco de teste, aplica o mock do Supabase, as migracoes e roda os testes.
# Uso: scripts/test.sh   (precisa de um Postgres 15+ acessivel; como root usa o usuario postgres)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DB=girajob_test

if [ "$(id -u)" = "0" ]; then PSQL=(su postgres -c); else PSQL=(bash -c); fi
run() { "${PSQL[@]}" "$1"; }

# Sobe o Postgres local se estiver parado (ambiente de teste do sandbox)
if ! pg_isready -q 2>/dev/null && [ "$(id -u)" = "0" ] && command -v pg_ctlcluster >/dev/null; then
  pg_ctlcluster "$(pg_lsclusters -h | awk 'NR==1{print $1}')" main start 2>/dev/null || true
  sleep 3
fi

run "psql -q -c 'drop database if exists $DB' -c 'create database $DB'"
apply() { run "psql -q -v ON_ERROR_STOP=1 -d $DB" < "$1"; }

apply "$ROOT/tests/mock_supabase.sql"
for f in "$ROOT"/supabase/migrations/*.sql; do
  echo ">> $(basename "$f")"
  apply "$f"
done
apply "$ROOT/tests/helpers.sql"
# os arquivos de teste rodam na mesma transacao (setup em access_tests, resultado em zz_results)
cat "$ROOT/tests/access_tests.sql" "$ROOT/tests/jobs_tests.sql" "$ROOT/tests/zz_results.sql" > /tmp/girajob_all_tests.sql
apply /tmp/girajob_all_tests.sql
