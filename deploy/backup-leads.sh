#!/usr/bin/env bash
# Stage and validate a complete database dump before publishing a snapshot.
set -euo pipefail
umask 077

: "${PGDATABASE:?Set PGDATABASE to the working lead database}"
: "${RESTIC_REPOSITORY:?Set RESTIC_REPOSITORY}"
: "${CREDENTIALS_DIRECTORY:?Use the systemd backup credentials}"

export RESTIC_PASSWORD_FILE="$CREDENTIALS_DIRECTORY/restic-password"
test -s "$RESTIC_PASSWORD_FILE"
if [[ "$RESTIC_REPOSITORY" != /* ]]; then
    echo 'Only an absolute local repository path is allowed' >&2
    exit 1
fi

work_dir="${BACKUP_WORK_DIR:-/tmp}"
free_kib=$(df -Pk "$work_dir" | awk 'NR == 2 {print $4}')
database_bytes=$(psql -AtX -v ON_ERROR_STOP=1 -c 'SELECT pg_database_size(current_database())')
if [[ ! "$free_kib" =~ ^[0-9]+$ || ! "$database_bytes" =~ ^[0-9]+$ ]]; then
    echo 'Could not verify available backup disk space' >&2
    exit 1
fi
if (( free_kib * 1024 < 2 * database_bytes + 2 * 1024 * 1024 * 1024 )); then
    echo 'Not enough local disk space for a backup and two GiB of headroom' >&2
    exit 1
fi

temp=$(mktemp -d "$work_dir/gran-backup.XXXXXX")
trap 'rm -rf -- "$temp"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

dump="$temp/gran_leads.dump"
pg_dump --format=custom --lock-wait-timeout=10s > "$dump"
test -s "$dump"
pg_restore --list < "$dump" >/dev/null
restic backup --tag gran-leads --stdin --stdin-filename gran_leads.dump < "$dump"

# Retain daily recovery points for one week and weekly points for four weeks.
# Restrict cleanup to this host and this database dump, after a successful backup.
restic forget --tag gran-leads --host "$(hostname)" --path /gran_leads.dump \
    --group-by host,paths --keep-daily 7 --keep-weekly 4 --prune
