#!/usr/bin/env bash
# Connect tested working services to the existing GRAN HTTPS site.
set -euo pipefail
umask 077
src=$(cd -- "$(dirname -- "$0")/.." && pwd)
web=/var/www/gran/releases/3ecbb98206a6
app=/opt/gran/lead-api
config=/etc/nginx/sites-available/gran-domain
route=/etc/nginx/snippets/gran-public-routes.conf
limits=/etc/nginx/conf.d/gran-public-limits.conf
test "$(id -u)" = 0
test -z "$(git -C "$src" status --porcelain)"
test -f "$config"
test ! -e "$route"
test ! -e "$limits"
grep -Fxq 'GRAN_CONSENT_VERSION=technical-stage' /etc/gran/leads.env
systemctl is-active --quiet gran-leads
systemctl is-active --quiet gran-office
systemctl is-active --quiet gran-notify.timer
systemctl is-active --quiet gran-backup.timer
systemctl start gran-backup.service

tmp=$(mktemp -d /run/gran-domain.XXXXXX)
backup=$(mktemp -d /opt/gran/domain-backup.XXXXXX)
touched=0
committed=0
cleanup() {
    result=$?
    set +e
    if [ "$touched" = 1 ] && [ "$committed" = 0 ]; then
        cp -p "$backup/nginx" "$config"
        cp -p "$backup/leads.env" /etc/gran/leads.env
        install -m 644 "$backup/office.py" "$app/office.py"
        install -m 644 "$backup/office.html" "$app/templates/office.html"
        install -m 644 "$backup/index.html" "$web/.restore-domain"
        mv -f "$web/.restore-domain" "$web/index.html"
        rm -f "$route" "$limits"
        systemctl restart gran-leads gran-office
        nginx -t && systemctl reload nginx
        echo "Проверка не прошла. Предыдущая конфигурация восстановлена. Копия: $backup" >&2
    fi
    rm -rf -- "$tmp"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Prompt over the SSH terminal, without putting passwords in command history.
"/opt/gran/lead-venv/bin/python" "$src/deploy/stage-credentials.py" "$tmp/auth"
python3 "$src/deploy/build-vps-homepage.py" > "$tmp/index.html"
grep -Fq "fetch('/api/leads'" "$tmp/index.html"
grep -Fq 'info@gran-agr.ru' "$tmp/index.html"
test "$(grep -Fc "address: 'NDA'" "$tmp/index.html")" = 4
if grep -Eq 'agr@example.ru|example_agr|000-00-00' "$tmp/index.html"; then exit 1; fi

cp -p "$config" "$tmp/nginx"
python3 "$src/deploy/connect-domain.py" "$tmp/nginx"
cp -p "$config" "$backup/nginx"
cp -p /etc/gran/leads.env "$backup/leads.env"
cp -p "$app/office.py" "$backup/office.py"
cp -p "$app/templates/office.html" "$backup/office.html"
cp -p "$web/index.html" "$backup/index.html"

touched=1
install -m 644 "$src/backend/office.py" "$app/office.py"
install -m 644 "$src/backend/templates/office.html" "$app/templates/office.html"
python3 - <<'PY'
from pathlib import Path

p = Path("/etc/gran/leads.env")
lines = p.read_text().splitlines()
matches = [i for i, line in enumerate(lines) if line.startswith("GRAN_ORIGINS=")]
if len(matches) != 1:
    raise SystemExit("Ожидалась одна строка GRAN_ORIGINS")
lines[matches[0]] = "GRAN_ORIGINS=https://gran-agr.ru,https://www.gran-agr.ru"
p.write_text("\n".join(lines) + "\n")
PY
install -m 644 "$src/deploy/gran-public-routes.conf" "$route"
install -m 644 "$src/deploy/gran-public-limits.conf" "$limits"
install -m 644 "$tmp/nginx" "$config"
nginx -t
systemctl restart gran-leads gran-office
systemctl reload nginx
sleep 2

local_curl() {
    curl -sS --max-time 30 --resolve gran-agr.ru:443:127.0.0.1 "$@"
}
office=https://gran-agr.ru/office/leads
download="$office/79cbf503-ef03-4a25-bdb0-13540acae240/attachment"
for url in "$office" "$download"; do
    test "$(local_curl -o /dev/null -w '%{http_code}' "$url")" = 401
done
test "$(local_curl -u gran:deliberately-wrong -o /dev/null -w '%{http_code}' "$office")" = 401
local_curl -f --config "$tmp/auth" "$office" > "$tmp/inbox"
grep -Fq 'Входящие' "$tmp/inbox"
echo 'PASS: кабинет и файл требуют пароль; правильный пароль открывает CRM'

test "$(local_curl -o /dev/null -w '%{http_code}' -X POST \
    -H 'Origin: https://untrusted.example' https://gran-agr.ru/api/leads)" = 403
key=$(python3 -c 'from uuid import uuid4; print(uuid4())')
submit() {
    local_curl -f -o "$tmp/receipt" -w '%{http_code}' \
        -H 'Origin: https://gran-agr.ru' -H "Idempotency-Key: $key" \
        -F 'contact=domain-test@example.test' -F 'name=Проверка формы на домене' -F 'consent=yes' \
        -F "attachment=@$src/files/GRAN_NPM.pdf;filename=Проверка.pdf" https://gran-agr.ru/api/leads
}
test "$(submit)" = 201
test "$(submit)" = 200
local_curl -f --config "$tmp/auth" "$office/$key/attachment" -o "$tmp/download"
cmp -s "$src/files/GRAN_NPM.pdf" "$tmp/download"
systemctl start gran-notify.service
sent=$(runuser -u postgres -- psql -XAtq -v ON_ERROR_STOP=1 -d gran_leads \
    -c "SELECT count(*) FROM lead_mail_queue WHERE lead_id = '$key' AND sent_at IS NOT NULL")
test "$sent" = 1
echo 'PASS: HTTPS-форма сохранила заявку без дубля, PDF совпадает, SMTP принял уведомление'

install -m 644 "$tmp/index.html" "$web/.domain-index-new"
mv -f "$web/.domain-index-new" "$web/index.html"
local_curl -f https://gran-agr.ru/ > "$tmp/page"
cmp -s "$web/index.html" "$tmp/page"
systemctl start gran-backup.service
systemctl start gran-health.service
committed=1
printf 'Готово. Форма и кабинет подключены. Проверочная заявка: %s\nКопия для отката: %s\n' "$key" "$backup"
