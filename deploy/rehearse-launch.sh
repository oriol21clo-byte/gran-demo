#!/usr/bin/env bash
# Interactive smoke test. Do not connect it to the public Nginx site.
set -euo pipefail
umask 077

src=$(cd -- "$(dirname -- "$0")/.." && pwd)
venv=/opt/gran/leads-preview/venv
test "$(id -u)" = 0
test -x "$venv/bin/gunicorn"
test -r /dev/tty
suffix=$(python3 -c 'from uuid import uuid4; print(uuid4().hex[:12])')
db="gran_rehearsal_$suffix"
restore="gran_rehearsal_restore_$suffix"
lead_role=gran_reh_lead
office_role=gran_reh_office
mail_role=gran_reh_mail
tmp=$(mktemp -d /run/gran-rehearsal.XXXXXX)
lead_unit="gran-rehearsal-$suffix-lead"
office_unit="gran-rehearsal-$suffix-office"
has_db=0
has_restore=0

cleanup() {
    local result=$?
    set +e
    systemctl stop "$lead_unit" "$office_unit" >/dev/null 2>&1
    if [ "$has_restore" = 1 ]; then runuser -u postgres -- dropdb "$restore"; fi
    if [ "$has_db" = 1 ]; then runuser -u postgres -- dropdb "$db"; fi
    rm -rf -- "$tmp"
    exit "$result"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

for role in "$lead_role" "$office_role" "$mail_role"; do
    if ! id "$role" >/dev/null 2>&1; then
        useradd --system --no-create-home --shell /usr/sbin/nologin "$role"
    fi
    if ! runuser -u postgres -- psql -Atqc "SELECT 1 FROM pg_roles WHERE rolname = '$role'" | grep -qx 1; then
        runuser -u postgres -- createuser "$role"
    fi
done

runuser -u postgres -- createdb "$db"
has_db=1
runuser -u postgres -- psql -q -v ON_ERROR_STOP=1 -d "$db" <<SQL
REVOKE CONNECT ON DATABASE $db FROM PUBLIC;
GRANT CONNECT ON DATABASE $db TO $lead_role;
GRANT USAGE ON SCHEMA public TO $lead_role;
SQL
pg() { runuser -u postgres -- psql -q -v ON_ERROR_STOP=1 -d "$db" "$@"; }
pg -f "$src/backend/schema.sql"
pg -c "GRANT INSERT, SELECT (request_id, request_digest) ON leads TO $lead_role"
pg -v office_role="$office_role" -f "$src/backend/office-grants.sql"
pg -f "$src/backend/mail-queue.sql"
pg -v mail_role="$mail_role" -f "$src/backend/mail-grants.sql"

chmod 711 "$tmp"
install -d -m 700 -o "$lead_role" "$tmp/lead"
install -d -m 700 -o "$office_role" "$tmp/office"
install -d -m 700 -o "$mail_role" "$tmp/credential"
# Use a known public PDF fixture, and generate short-lived office credentials.
pdf="$src/files/GRAN_NPM.pdf"
sha=$(sha256sum "$pdf")
sha=$(printf '%s' "$sha" | cut -d ' ' -f 1)
password=$(python3 -c 'from secrets import token_hex; print(token_hex(24))')
hash=$(printf '%s' "$password" | "$venv/bin/python" -c 'import sys; from werkzeug.security import generate_password_hash; print(generate_password_hash(sys.stdin.read()))')
printf 'user = "gran:%s"\n' "$password" > "$tmp/auth"
unset password

common=(--quiet --collect --property=NoNewPrivileges=yes --property=RuntimeMaxSec=10min
        --setenv=PGHOST=/var/run/postgresql --setenv=PGDATABASE="$db")
systemd-run "${common[@]}" --unit="$lead_unit" --property=User="$lead_role" \
    --setenv=PGUSER="$lead_role" --setenv=GRAN_ORIGINS=http://localhost \
    --setenv=GRAN_CONSENT_VERSION=rehearsal-only "$venv/bin/gunicorn" \
    --chdir "$src/backend" --bind "unix:$tmp/lead/http.sock" leads:app
systemd-run "${common[@]}" --unit="$office_unit" --property=User="$office_role" \
    --setenv=PGUSER="$office_role" --setenv=GRAN_OFFICE_USER=gran \
    --setenv=GRAN_OFFICE_PASSWORD_HASH="$hash" "$venv/bin/gunicorn" \
    --chdir "$src/backend" --bind "unix:$tmp/office/http.sock" office:app
unset hash

for service in lead office; do
    for _ in $(seq 20); do
        if [ -S "$tmp/$service/http.sock" ]; then break; fi
        sleep 0.5
    done
    test -S "$tmp/$service/http.sock"
done

key=$(python3 -c 'from uuid import uuid4; print(uuid4())')
submit() {
    curl -fsS --max-time 20 --unix-socket "$tmp/lead/http.sock" \
        -o "$tmp/response" -w '%{http_code}' -H 'Origin: http://localhost' \
        -H "Idempotency-Key: $key" -F 'contact=rehearsal@example.test' \
        -F 'name=Проверка' -F 'consent=yes' \
        -F "attachment=@$pdf;filename=Пример.pdf" http://localhost/api/leads
}
test "$(submit)" = 201
grep -Fq "$key" "$tmp/response"
test "$(submit)" = 200
test "$(pg -Atc "SELECT count(*) FROM leads WHERE request_id = '$key'")" = 1
echo 'PASS: заявка с PDF сохранена, повтор не создал дубль'

office_url=http://localhost/office/leads
attachment_url="$office_url/$key/attachment"
for url in "$office_url" "$attachment_url"; do
    test "$(curl -sS --max-time 10 --unix-socket "$tmp/office/http.sock" \
        -o /dev/null -w '%{http_code}' "$url")" = 401
done
curl -fsS --max-time 10 --config "$tmp/auth" --unix-socket "$tmp/office/http.sock" "$office_url" > "$tmp/inbox"
grep -Fq 'rehearsal@example.test' "$tmp/inbox"
curl -fsS --max-time 10 --config "$tmp/auth" --unix-socket "$tmp/office/http.sock" \
    "$attachment_url" -o "$tmp/download"
cmp -s "$pdf" "$tmp/download"
echo 'PASS: кабинет защищён, PDF скачивается без изменений'

printf 'Пароль ящика info@gran-agr.ru для тестового письма: ' >/dev/tty
IFS= read -rs smtp_password </dev/tty
printf '\n' >/dev/tty
test -n "$smtp_password"
printf '%s' "$smtp_password" > "$tmp/credential/smtp-password"
chown "$mail_role" "$tmp/credential/smtp-password"
unset smtp_password
runuser -u "$mail_role" -- env PGHOST=/var/run/postgresql PGUSER="$mail_role" PGDATABASE="$db" \
    CREDENTIALS_DIRECTORY="$tmp/credential" "$venv/bin/python" "$src/backend/notify.py" --rehearsal
rm -f "$tmp/credential/smtp-password"
test "$(pg -Atc "SELECT count(*) FROM lead_mail_queue WHERE lead_id = '$key' AND sent_at IS NOT NULL")" = 1
echo 'PASS: SMTP принял уведомление из очереди'

runuser -u postgres -- pg_dump --format=custom --no-owner --no-acl "$db" > "$tmp/backup.dump"
runuser -u postgres -- createdb "$restore"
has_restore=1
runuser -u postgres -- pg_restore --exit-on-error --no-owner --no-acl --dbname="$restore" < "$tmp/backup.dump"
restored_sha=$(runuser -u postgres -- psql -Atq -v ON_ERROR_STOP=1 -d "$restore" \
    -c "SELECT encode(sha256(attachment), 'hex') FROM leads WHERE request_id = '$key'")
test "$restored_sha" = "$sha"
echo 'PASS: из резервной копии восстановились заявка и тот же PDF'
echo "Готово. Проверь письмо «ГРАНЬ — техническая проверка заявки», номер: $key"
