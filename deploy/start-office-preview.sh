#!/usr/bin/env bash
# Run interactively as root. The preview uses only the test database.
set -euo pipefail

source_dir=$(cd -- "$(dirname -- "$0")/.." && pwd)
preview=/opt/gran/office-preview
venv=/opt/gran/leads-preview/venv
role=gran_office_preview
unit=gran-office-preview

test -x "$venv/bin/gunicorn"
install -d -m 755 "$preview/templates"
install -m 644 "$source_dir/backend/office.py" "$preview/office.py"
install -m 644 "$source_dir/backend/templates/office.html" "$preview/templates/office.html"
install -d -m 755 /etc/gran
"$venv/bin/python" - <<'PY'
from getpass import getpass
import os
from werkzeug.security import generate_password_hash

password = getpass("Придумайте пароль для предпросмотра кабинета (от 14 символов): ")
if not 14 <= len(password) <= 128 or password != getpass("Повторите пароль: "):
    raise SystemExit("Пароли не совпали или длина не подходит. Повторите запуск.")
password_hash = generate_password_hash(password)
path = "/etc/gran/office-preview.env"
with os.fdopen(os.open(path, os.O_CREAT | os.O_TRUNC | os.O_WRONLY | os.O_NOFOLLOW, 0o600), "w") as env:
    os.fchmod(env.fileno(), 0o600)
    env.write("PGHOST=/var/run/postgresql\nPGUSER=gran_office_preview\nPGDATABASE=gran_preview\n")
    env.write("GRAN_OFFICE_USER=gran\nGRAN_OFFICE_PASSWORD_HASH=" + password_hash + "\n")
PY

if ! id "$role" >/dev/null 2>&1; then
    useradd --system --no-create-home --shell /usr/sbin/nologin "$role"
fi
if ! runuser -u postgres -- psql -Atqc "SELECT 1 FROM pg_roles WHERE rolname = 'gran_office_preview'" | grep -qx 1; then
    runuser -u postgres -- createuser "$role"
fi
runuser -u postgres -- psql -v office_role="$role" -d gran_preview -f "$source_dir/backend/office-grants.sql"
runuser -u postgres -- "$venv/bin/python" - "$source_dir/files/GRAN_NPM.pdf" <<'PY'
from contextlib import closing
from pathlib import Path
import sys

import psycopg2

with closing(psycopg2.connect(dbname="gran_preview")) as db, db, db.cursor() as cursor:
    cursor.execute(
        """
        INSERT INTO leads (request_id, request_digest, name, contact, message,
                           mailing_consent, consent_version, attachment_name, attachment)
        VALUES (%s, %s, %s, %s, %s, false, 'preview-only', %s, %s)
        ON CONFLICT (request_id) DO NOTHING
        """,
        ("b2a6d41c-037a-483b-bd88-468ca4016a2d", "0" * 64, "Тестовое вложение", "office@example.test",
         "Пробная заявка для проверки скачивания PDF.", "Пример ГРАНЬ.pdf", Path(sys.argv[1]).read_bytes()),
    )
PY

if systemctl is-active --quiet "$unit"; then
    systemctl stop "$unit"
fi
systemd-run --quiet --collect --unit="$unit" \
    --property=User="$role" --property=NoNewPrivileges=yes --property=RuntimeMaxSec=2h \
    --property=EnvironmentFile=/etc/gran/office-preview.env \
    "$venv/bin/gunicorn" --chdir "$preview" --bind 127.0.0.1:8093 --workers 2 office:app
status=$(curl -sS --max-time 5 --retry 5 --retry-connrefused --retry-delay 1 \
    -o /dev/null -w '%{http_code}' http://127.0.0.1:8093/office/leads)
test "$status" = 401
printf '%s\n' 'Кабинет предпросмотра запущен. Логин: gran'
