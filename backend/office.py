"""Read-only browser access to GRAN leads."""

from contextlib import closing
from io import BytesIO
import os
import secrets
from uuid import UUID
from zoneinfo import ZoneInfo

from flask import Flask, Response, abort, render_template, request, send_file
import psycopg2
from psycopg2.extras import RealDictCursor
from werkzeug.security import check_password_hash


OFFICE_USER = os.environ["GRAN_OFFICE_USER"]
OFFICE_HASH = os.environ["GRAN_OFFICE_PASSWORD_HASH"]
if not OFFICE_USER or not OFFICE_HASH.startswith("scrypt:"):
    raise RuntimeError("Configure the office username and a scrypt password hash")

PAGE_SIZE = 25
MOSCOW = ZoneInfo("Europe/Moscow")
app = Flask(__name__, static_folder=None)


@app.before_request
def require_office_login():
    auth = request.authorization
    if (auth and auth.type == "basic"
            and auth.username is not None and auth.password is not None
            and len(auth.username) <= 128 and len(auth.password) <= 128):
        username_ok = secrets.compare_digest(auth.username.encode(), OFFICE_USER.encode())
        password_ok = check_password_hash(OFFICE_HASH, auth.password)
        if username_ok and password_ok:
            return None
    return Response(
        "Войдите, чтобы просмотреть заявки.",
        401,
        {"WWW-Authenticate": 'Basic realm="GRAN Office", charset="UTF-8"'},
        mimetype="text/plain",
    )


@app.after_request
def keep_private(response):
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Robots-Tag"] = "noindex, nofollow"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["Content-Security-Policy"] = (
        "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; "
        "form-action 'self'; frame-ancestors 'none'"
    )
    return response


@app.errorhandler(psycopg2.Error)
def database_unavailable(error):
    app.logger.error("Office query failed: %s", type(error).__name__)
    return Response("База временно недоступна. Обновите страницу позже.", 503, mimetype="text/plain")


def read_rows(sql, params):
    with closing(psycopg2.connect(
        connect_timeout=3, options="-c default_transaction_read_only=on -c statement_timeout=5000"
    )) as db, db.cursor(cursor_factory=RealDictCursor) as cursor:
        cursor.execute(sql, params)
        return cursor.fetchall()


@app.get("/office/leads")
def inbox():
    before = request.args.get("before")
    query = request.args.get("q", "").strip()
    files = request.args.get("files", "all")
    selected = request.args.get("lead")
    if len(query) > 120 or files not in {"all", "yes", "no"}:
        abort(400)
    params = []
    conditions = []
    if query:
        conditions.append("""
            position(lower(%s) in lower(name || ' ' || contact || ' ' || message || ' ' || request_id::text)) > 0
        """)
        params.append(query)
    if files == "yes":
        conditions.append("attachment_name IS NOT NULL")
    elif files == "no":
        conditions.append("attachment_name IS NULL")
    if before:
        try:
            params.append(str(UUID(before)))
        except ValueError:
            abort(400)
        conditions.append("""
            (created_at, request_id) < (
                SELECT created_at, request_id FROM leads WHERE request_id = %s
            )
        """)
    predicate = " WHERE " + " AND ".join(conditions) if conditions else ""
    params.append(PAGE_SIZE + 1)
    fields = """
        request_id, created_at, name, contact, message,
        mailing_consent, consent_version, attachment_name
    """
    rows = read_rows(
        "SELECT " + fields + " FROM leads" + predicate +
        " ORDER BY created_at DESC, request_id DESC LIMIT %s", params,
    )
    leads = rows[:PAGE_SIZE]
    active = leads[0] if leads else None
    if selected:
        try:
            selected_id = str(UUID(selected))
        except ValueError:
            abort(400)
        matches = read_rows("SELECT " + fields + " FROM leads WHERE request_id = %s", (selected_id,))
        if not matches:
            abort(404)
        active = matches[0]

    return render_template(
        "office.html", leads=leads, active=active, query=query, files=files,
        before=before, next_before=leads[-1]["request_id"] if len(rows) > PAGE_SIZE else None,
        moscow=MOSCOW,
    )


@app.get("/office/leads/<uuid:lead_id>/attachment")
def attachment(lead_id):
    rows = read_rows(
        "SELECT attachment_name, attachment FROM leads WHERE request_id = %s AND attachment IS NOT NULL",
        (str(lead_id),),
    )
    if not rows:
        abort(404)
    row = rows[0]
    return send_file(
        BytesIO(row["attachment"]),
        download_name=row["attachment_name"],
        mimetype="application/octet-stream",
        as_attachment=True,
        conditional=False,
        etag=False,
    )
