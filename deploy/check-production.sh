#!/usr/bin/env bash
set -u -o pipefail
failed=0

check_status() {
    local want=$1
    shift
    local code
    code=$(curl -s --max-time 8 -o /dev/null -w '%{http_code}' "$@") || code=000
    if [[ "$code" != "$want" ]]; then
        printf 'Unexpected HTTP status %s, wanted %s: %s\n' "$code" "$want" "${*: -1}" >&2
        failed=1
    fi
}

check_status 200 --resolve gran-agr.ru:443:127.0.0.1 https://gran-agr.ru/
check_status 405 http://127.0.0.1:8090/api/leads
check_status 401 http://127.0.0.1:8092/office/leads
if ! pg_isready -q; then
    echo 'PostgreSQL is not accepting connections' >&2
    failed=1
fi
for timer in gran-notify.timer gran-backup.timer; do
    if ! systemctl is-active --quiet "$timer"; then
        printf 'Inactive timer: %s\n' "$timer" >&2
        failed=1
    fi
done
for unit in gran-notify.service gran-backup.service; do
    if systemctl is-failed --quiet "$unit"; then
        printf 'Failed job: %s\n' "$unit" >&2
        failed=1
    fi
done
free=$(df -Pk / | awk 'NR == 2 {print $4}')
if [[ ! "$free" =~ ^[0-9]+$ ]] || (( free < 5 * 1024 * 1024 )); then
    echo 'Less than five GiB available on the VPS' >&2
    failed=1
fi
retries=$(psql -XAtq -v ON_ERROR_STOP=1 -c \
    'SELECT count(*) FROM public.lead_mail_queue WHERE sent_at IS NULL AND attempts >= 3') || retries=error
if [[ "$retries" != 0 ]]; then
    echo 'Notification queue check failed or has recurring delivery failures' >&2
    failed=1
fi
exit "$failed"
