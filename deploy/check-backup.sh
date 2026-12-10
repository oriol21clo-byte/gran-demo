#!/usr/bin/env bash
# CI integration test with PostgreSQL and a local encrypted restic repository.
set -euo pipefail
umask 077
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export CREDENTIALS_DIRECTORY="$tmp"
export RESTIC_REPOSITORY="$tmp/repo"
export RESTIC_PASSWORD_FILE="$tmp/restic-password"
printf 'ci-only-backup-password\n' > "$RESTIC_PASSWORD_FILE"
restic init

psql -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO leads (request_id, request_digest, name, contact, message, mailing_consent,
                   consent_version, attachment_name, attachment)
VALUES ('402ea3ad-8997-4ac9-ba9e-2c23906ed4ea', repeat('a', 64), 'Backup test',
        'backup@example.test', '', false, 'ci-backup', 'sample.pdf', decode('255044462d312e36', 'hex'));
CREATE ROLE backup_ci_reader NOLOGIN;
SQL
psql -v backup_role=backup_ci_reader -f backend/backup-grants.sql
PGOPTIONS="-c role=backup_ci_reader" bash deploy/backup-leads.sh
restic dump --tag gran-leads latest /gran_leads.dump > "$tmp/restore.dump"
createdb gran_ci_recovered
pg_restore --exit-on-error --no-owner --no-acl --dbname=gran_ci_recovered < "$tmp/restore.dump"
saved=$(psql -Atq -v ON_ERROR_STOP=1 -d gran_ci_recovered -c \
    "SELECT contact || ':' || encode(attachment, 'hex') FROM leads WHERE request_id = '402ea3ad-8997-4ac9-ba9e-2c23906ed4ea'")
test "$saved" = 'backup@example.test:255044462d312e36'
