#!/usr/bin/env bash
# Run as root on the GRAN VPS. All listeners and data created here are for preview.
set -euo pipefail

source_dir=/opt/gran/leads-review-9559de3
preview=/opt/gran/leads-preview
role=gran_preview
unit=gran-leads-preview
expected=9559de34e408ce38ad34a3728b20ea7204e59b16

test "$(git -C "$source_dir" rev-parse HEAD)" = "$expected"
test -z "$(git -C "$source_dir" status --porcelain)"
if ! python3 -c 'import ensurepip' 2>/dev/null; then
    apt-get install -y python3-venv
fi
if ! id "$role" >/dev/null 2>&1; then
    useradd --system --no-create-home --shell /usr/sbin/nologin "$role"
fi
if ! runuser -u postgres -- psql -Atqc "SELECT 1 FROM pg_roles WHERE rolname = 'gran_preview'" | grep -qx 1; then
    runuser -u postgres -- createuser "$role"
fi
if ! runuser -u postgres -- psql -Atqc "SELECT 1 FROM pg_database WHERE datname = 'gran_preview'" | grep -qx 1; then
    runuser -u postgres -- createdb "$role"
fi
runuser -u postgres -- psql -v ON_ERROR_STOP=1 -d "$role" -f "$source_dir/backend/schema.sql"
runuser -u postgres -- psql -v ON_ERROR_STOP=1 -d "$role" <<'SQL'
REVOKE CONNECT ON DATABASE gran_preview FROM PUBLIC;
GRANT CONNECT ON DATABASE gran_preview TO gran_preview;
GRANT USAGE ON SCHEMA public TO gran_preview;
GRANT INSERT, SELECT (request_id, request_digest) ON leads TO gran_preview;
SQL

install -d -m 755 "$preview/site"
git -C "$source_dir" archive "$expected" assets files models.html privacy.html consent.html mailing.html \
    | tar -xf - -C "$preview/site"
python3 "$source_dir/deploy/build-vps-homepage.py" > "$preview/site/index.html"
install -m 644 "$source_dir/backend/leads.py" "$preview/leads.py"
python3 -m venv "$preview/venv"
"$preview/venv/bin/pip" install --disable-pip-version-check -r "$source_dir/backend/requirements.txt"

cat > "$preview/preview.py" <<'PY'
from pathlib import Path

from flask import send_from_directory
from leads import app

site = Path(__file__).resolve().parent / "site"


@app.get("/")
def homepage():
    return send_from_directory(site, "index.html")


@app.get("/<path:filename>")
def static_page(filename):
    return send_from_directory(site, filename)
PY

if systemctl is-active --quiet "$unit"; then
    systemctl stop "$unit"
fi
systemd-run --quiet --collect --unit="$unit" \
    --property=User="$role" --property=NoNewPrivileges=yes --property=RuntimeMaxSec=2h \
    --setenv=PGHOST=/var/run/postgresql --setenv=PGUSER="$role" --setenv=PGDATABASE="$role" \
    --setenv=GRAN_ORIGINS=http://127.0.0.1:8889 --setenv=GRAN_CONSENT_VERSION=preview-only \
    "$preview/venv/bin/gunicorn" --chdir "$preview" --bind 127.0.0.1:8091 --workers 2 preview:app

curl -fsS --max-time 5 --retry 5 --retry-connrefused --retry-delay 1 \
    -o /dev/null http://127.0.0.1:8091/
key=$(python3 -c 'from uuid import uuid4; print(uuid4())')
curl -fsS --max-time 10 -H 'Origin: http://127.0.0.1:8889' -H "Idempotency-Key: $key" \
    -F 'contact=preview@example.test' -F 'name=Preview' -F 'consent=yes' \
    http://127.0.0.1:8091/api/leads >/dev/null
stored=$(runuser -u postgres -- psql -Atq -v ON_ERROR_STOP=1 -d "$role" \
    -c "SELECT count(*) FROM leads WHERE request_id = '$key' AND consent_version = 'preview-only'")
test "$stored" = 1
printf 'Preview test saved: %s\n' "$key"
