#!/usr/bin/env bash
# Stage and validate a complete database dump before publishing a snapshot.
set -euo pipefail
umask 077

: "${PGDATABASE:?Set PGDATABASE to the working lead database}"
: "${RESTIC_REPOSITORY:?Set RESTIC_REPOSITORY}"
: "${CREDENTIALS_DIRECTORY:?Use the systemd backup credentials}"

export RESTIC_PASSWORD_FILE="$CREDENTIALS_DIRECTORY/restic-password"
test -s "$RESTIC_PASSWORD_FILE"
if [[ "$RESTIC_REPOSITORY" == s3:* ]]; then
    AWS_ACCESS_KEY_ID=$(<"$CREDENTIALS_DIRECTORY/s3-access-key")
    AWS_SECRET_ACCESS_KEY=$(<"$CREDENTIALS_DIRECTORY/s3-secret-key")
    test -n "$AWS_ACCESS_KEY_ID"
    test -n "$AWS_SECRET_ACCESS_KEY"
    export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
fi

temp=$(mktemp -d "${RUNTIME_DIRECTORY:-/tmp}/gran-backup.XXXXXX")
trap 'rm -rf -- "$temp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

dump="$temp/gran_leads.dump"
pg_dump --format=custom --lock-wait-timeout=10s --file="$dump"
test -s "$dump"
pg_restore --list "$dump" >/dev/null
restic backup --tag gran-leads --stdin --stdin-filename gran_leads.dump < "$dump"
