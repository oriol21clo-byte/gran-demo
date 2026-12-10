#!/usr/bin/env bash
# Prepare working services, without adding any public Nginx route.
set -euo pipefail
umask 077

src=$(cd -- "$(dirname -- "$0")/.." && pwd)
app=/opt/gran/lead-api
venv=/opt/gran/lead-venv
conf=/etc/gran
db=gran_leads
origin=http://127.0.0.1:8891
test "$(id -u)" = 0
test -d /opt/gran/source/.git
test -f /var/www/gran/releases/3ecbb98206a6/index.html
test -z "$(git -C "$src" status --porcelain)"
test -r /dev/tty

# Refuse to overwrite an already published intake or another launch mode.
if grep -RqsE 'gran-(leads|office)-location|127\.0\.0\.1:809[02]' \
    /etc/nginx/sites-enabled /etc/nginx/conf.d; then
    echo 'Найдена публичная настройка API или кабинета. Установка остановлена.' >&2
    exit 1
fi
if [ -e "$conf/leads.env" ]; then
    grep -Fxq "GRAN_ORIGINS=$origin" "$conf/leads.env"
    grep -Fxq 'GRAN_CONSENT_VERSION=technical-stage' "$conf/leads.env"
fi

install -d -m 755 "$app/templates"
install -d -m 700 "$conf"
tmp=$(mktemp -d /run/gran-stage.XXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if ! command -v restic >/dev/null || ! python3 -c 'import ensurepip' 2>/dev/null; then
    apt-get update -qq
    apt-get install -y restic python3-venv
fi
python3 -m venv "$venv"
"$venv/bin/pip" install --disable-pip-version-check -r "$src/backend/requirements.txt"

# umask 077 protects credentials but also makes a freshly created venv root-only.
# Runtime dependencies contain no credentials and must be readable by service users.
chmod -R a+rX "$venv"
for service_user in gran_leads gran_office gran_notify; do
    if id "$service_user" >/dev/null 2>&1; then
        runuser -u "$service_user" -- "$venv/bin/python" -c 'import flask, psycopg2, gunicorn'
    fi
done


for role in gran_leads gran_office gran_notify gran_backup; do
    if ! id "$role" >/dev/null 2>&1; then
        useradd --system --no-create-home --shell /usr/sbin/nologin "$role"
    fi
    if ! runuser -u postgres -- psql -Atqc "SELECT 1 FROM pg_roles WHERE rolname = '$role'" | grep -qx 1; then
        runuser -u postgres -- createuser "$role"
    fi
done

if ! runuser -u postgres -- psql -Atqc "SELECT 1 FROM pg_database WHERE datname = '$db'" | grep -qx 1; then
    runuser -u postgres -- createdb "$db"
fi
pg() { runuser -u postgres -- psql -Xq -v ON_ERROR_STOP=1 -d "$db" "$@"; }
pg -f "$src/backend/schema.sql"
pg -c "REVOKE CONNECT ON DATABASE gran_leads FROM PUBLIC"
pg -c "GRANT CONNECT ON DATABASE gran_leads TO gran_leads"
pg -c "GRANT USAGE ON SCHEMA public TO gran_leads"
pg -c "GRANT INSERT, SELECT (request_id, request_digest) ON leads TO gran_leads"
pg -v office_role=gran_office -f "$src/backend/office-grants.sql"
pg -f "$src/backend/mail-queue.sql"
pg -v mail_role=gran_notify -f "$src/backend/mail-grants.sql"
pg -v backup_role=gran_backup -f "$src/backend/backup-grants.sql"

if [ ! -e "$conf/leads.env" ]; then
    cat > "$conf/leads.env" <<ENV
PGHOST=/var/run/postgresql
PGUSER=gran_leads
PGDATABASE=gran_leads
GRAN_ORIGINS=$origin
GRAN_CONSENT_VERSION=technical-stage
ENV
fi

"$venv/bin/python" "$src/deploy/stage-credentials.py" "$tmp/office-curl"
install -m 644 "$src/backend/"{leads,office,notify}.py "$app/"
install -m 644 "$src/backend/templates/office.html" "$app/templates/"
install -m 644 "$src/deploy/"{backup-leads,check-production}.sh "$app/"
install -m 644 "$src/deploy/"gran-{leads,office,notify,backup,health,health-alert}.service /etc/systemd/system/
install -m 644 "$src/deploy/"gran-{notify,backup,health}.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable gran-leads.service gran-office.service
systemctl restart gran-leads.service gran-office.service

# Initialize Restic without giving the local-backup process network access.
install -d -m 700 -o gran_backup -g gran_backup /var/lib/gran-backup
if [ ! -f /var/lib/gran-backup/repo/config ]; then
    systemd-run --quiet --wait --pipe --collect --property=User=gran_backup \
        --property=PrivateNetwork=yes --property=RestrictAddressFamilies=AF_UNIX \
        --property=CacheDirectory=gran-backup \
        --property=LoadCredential=restic-password:/etc/gran/backup-password \
        --setenv=RESTIC_CACHE_DIR=/var/cache/gran-backup \
        --setenv=RESTIC_REPOSITORY=/var/lib/gran-backup/repo \
        /bin/bash -c 'export RESTIC_PASSWORD_FILE="$CREDENTIALS_DIRECTORY/restic-password"; exec /usr/bin/restic init'
fi

for endpoint in http://127.0.0.1:8090/api/leads http://127.0.0.1:8092/office/leads; do
    for _ in $(seq 12); do
        status=$(curl -s --max-time 3 -o /dev/null -w '%{http_code}' "$endpoint" || :)
        if [ "$status" != 000 ]; then break; fi
        sleep 1
    done
    if [[ "$endpoint" == */api/leads ]]; then test "$status" = 405; else test "$status" = 401; fi
done

key=79cbf503-ef03-4a25-bdb0-13540acae240
pdf="$src/files/GRAN_NPM.pdf"
status=$(curl -fsS --max-time 20 -o "$tmp/receipt" -w '%{http_code}' \
    -H "Origin: $origin" -H "Idempotency-Key: $key" -F 'consent=yes' \
    -F 'name=Техническая проверка рабочего сервера' -F 'contact=stage@example.test' \
    -F "attachment=@$pdf;filename=Тестовый буклет.pdf" http://127.0.0.1:8090/api/leads)
test "$status" = 201 || test "$status" = 200
grep -Fq "$key" "$tmp/receipt"
test "$(pg -Atc "SELECT count(*) FROM leads WHERE request_id = '$key'")" = 1
echo 'PASS: рабочая база приняла одну синтетическую заявку'

office=http://127.0.0.1:8092/office/leads
curl -fsS --max-time 10 --config "$tmp/office-curl" "$office" > "$tmp/inbox"
grep -Fq 'stage@example.test' "$tmp/inbox"
curl -fsS --max-time 10 --config "$tmp/office-curl" "$office/$key/attachment" -o "$tmp/file"
cmp -s "$pdf" "$tmp/file"
echo 'PASS: рабочий кабинет открывается по паролю, PDF совпадает'

systemctl start gran-notify.service
test "$(pg -Atc "SELECT count(*) FROM lead_mail_queue WHERE lead_id = '$key' AND sent_at IS NOT NULL")" = 1
echo 'PASS: SMTP принял уведомление из рабочей очереди'

systemctl start gran-backup.service
echo 'PASS: первая зашифрованная копия создана на VPS'
systemctl enable --now gran-notify.timer gran-backup.timer
systemctl start gran-health.service
systemctl enable --now gran-health.timer
echo 'PASS: проверка служб, места на диске и очереди уведомлений работает'
echo 'Готово: службы и таймеры запущены, публичный Nginx не менялся'
