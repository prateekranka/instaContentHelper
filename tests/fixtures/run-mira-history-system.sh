#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
pg_bin="$(pg_config --bindir)"
postgrest_bin="${MIRA_HISTORY_E2E_POSTGREST:-postgrest}"
command -v "$postgrest_bin" >/dev/null
mkdir -p work/evidence
run="$(mktemp -d "$PWD/work/evidence/mira-history-system.XXXXXX")"
pg_started=false
rest_pid=''
cleanup() {
  if [[ -n "$rest_pid" ]]; then
    kill "$rest_pid" 2>/dev/null || true
    wait "$rest_pid" 2>/dev/null || true
  fi
  if [[ "$pg_started" == true ]]; then "$pg_bin/pg_ctl" -w -D "$run/database" -m fast stop; fi
  if [[ -f "$run/database/PG_VERSION" ]]; then rm -rf -- "$run/database"; fi
}
trap cleanup EXIT
read -r pg_port rest_port < <(python3 - <<'PY'
import socket
with socket.socket() as pg, socket.socket() as rest:
    for sock in [pg, rest]:
        sock.bind(('127.0.0.1', 0))
    print(pg.getsockname()[1], rest.getsockname()[1])
PY
)
"$pg_bin/initdb" --no-locale -E UTF8 --auth=trust -D "$run/database" >"$run/init.log"
"$pg_bin/pg_ctl" -w -D "$run/database" -l "$run/postgres.log" -o "-h 127.0.0.1 -p $pg_port -k ''" start
pg_started=true
psql=("$pg_bin/psql" -X -v ON_ERROR_STOP=1 -h 127.0.0.1 -p "$pg_port" postgres)
"${psql[@]}" >"$run/schema.log" <<'SQL'
create role anon;
create role authenticated;
create role service_role bypassrls;
create schema auth;
create table auth.users(id uuid primary key);
create function auth.uid() returns uuid language sql as $$select null::uuid$$;
alter default privileges in schema public grant all on tables to service_role;
SQL
for migration in supabase/migrations/20260605000000_initial_content_os_schema.sql \
  supabase/migrations/20261101120000_instagram_insights.sql supabase/migrations/*mira*history*.sql; do
  "${psql[@]}" -f "$migration" >>"$run/schema.log"
done
"${psql[@]}" -c 'update public.mira_history_settings set watch_limit=1, frame_limit=2, summary_limit=1' >>"$run/schema.log"
export PGRST_JWT_SECRET="$(openssl rand -hex 32)"
export MIRA_HISTORY_E2E_ROLE="$(python3 - <<'PY'
import base64, hashlib, hmac, os
def encode(value):
    return base64.urlsafe_b64encode(value).rstrip(b'=')
head = encode(b'{"alg":"HS256","typ":"JWT"}')
body = encode(b'{"role":"service_role"}')
message = head + b'.' + body
signature = hmac.new(os.environ['PGRST_JWT_SECRET'].encode(), message, hashlib.sha256).digest()
print((message + b'.' + encode(signature)).decode())
PY
)"
PGRST_SERVER_HOST=127.0.0.1 PGRST_SERVER_PORT="$rest_port" PGRST_DB_ANON_ROLE=anon \
  PGRST_DB_URI="postgresql://127.0.0.1:$pg_port/postgres" "$postgrest_bin" >"$run/postgrest.log" 2>&1 &
rest_pid=$!
unset PGRST_JWT_SECRET
curl -fsS --retry-connrefused --retry 5 --retry-delay 1 "http://127.0.0.1:$rest_port/" -o /dev/null
export MIRA_HISTORY_E2E_REST_PORT="$rest_port"
npx --no-install e2e run --config e2e.mira-api.config.ts tests/mira-history-system.e2e.ts --output "$run/report"
python3 - "$run/report/report.json" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))['run']
tests = [case for case in report['results'] if case.get('selected')]
if len(tests) != 3 or any(case['status'] != 'passed' for case in tests):
    raise SystemExit('Expected three passing history system scenarios')
PY
