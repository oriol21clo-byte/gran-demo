"""Receive lead submissions and store them in PostgreSQL."""

from contextlib import closing
import hashlib
import json
import os
from pathlib import PurePath
import re
from uuid import UUID

from flask import Flask, jsonify, request
import psycopg2
from werkzeug.exceptions import HTTPException


FILE_BYTES = 20 * 1024 * 1024
CONSENT_VERSION = os.environ["GRAN_CONSENT_VERSION"]
ORIGINS = {origin.strip() for origin in os.environ["GRAN_ORIGINS"].split(",") if origin.strip()}

app = Flask(__name__)
app.config.update(
    MAX_CONTENT_LENGTH=FILE_BYTES + 1024 * 1024,
    MAX_FORM_MEMORY_SIZE=512 * 1024,
    MAX_FORM_PARTS=12,
)


class InputError(Exception):
    pass


def text_field(name, limit):
    value = request.form.get(name, "").strip()
    if len(value) > limit or "\0" in value:
        raise InputError("invalid_fields")
    return value


def read_attachment():
    upload = request.files.get("attachment")
    if not upload or not upload.filename:
        return None, None
    name = upload.filename
    if len(name) > 180 or re.search(r"[/\\\x00-\x1f\x7f]", name):
        raise InputError("invalid_file")
    data = upload.stream.read(FILE_BYTES + 1)
    if len(data) > FILE_BYTES:
        raise InputError("file_too_large")
    ext = PurePath(name).suffix.lower()
    signatures = {
        ".pdf": (b"%PDF-",),
        ".zip": (b"PK\x03\x04", b"PK\x05\x06"),
        ".ifc": (b"ISO-10303-21;",),
        ".fbx": (b"Kaydara FBX Binary  \x00", b"; FBX"),
    }
    if not data.lstrip(b"\xef\xbb\xbf \t\r\n").startswith(signatures.get(ext, ())):
        raise InputError("invalid_file")
    return name, data


def store_lead(key, fields, filename, data):
    attachment_hash = hashlib.sha256(data).hexdigest() if data is not None else None
    digest = hashlib.sha256(
        json.dumps([fields, filename, attachment_hash, CONSENT_VERSION]).encode("utf-8")
    ).hexdigest()
    with closing(psycopg2.connect(connect_timeout=3, options="-c statement_timeout=5000")) as db:
        with db, db.cursor() as cursor:
            cursor.execute(
                """
                INSERT INTO leads (request_id, request_digest, name, contact, message,
                                   mailing_consent, consent_version, attachment_name, attachment)
                VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)
                ON CONFLICT (request_id) DO NOTHING
                RETURNING request_id
                """,
                (key, digest, *fields, CONSENT_VERSION, filename, data),
            )
            created = cursor.fetchone() is not None
            if not created:
                cursor.execute(
                    "SELECT request_digest FROM leads WHERE request_id = %s", (key,)
                )
                row = cursor.fetchone()
                if not row or row[0] != digest:
                    raise InputError("request_conflict")
    return created


@app.after_request
def disable_caching(response):
    response.headers["Cache-Control"] = "no-store"
    return response


@app.errorhandler(HTTPException)
def http_error(error):
    code = {400: "invalid_fields", 413: "file_too_large"}.get(error.code, "request_failed")
    return jsonify(error=code), error.code


@app.post("/api/leads")
def submit():
    if request.headers.get("Origin") not in ORIGINS:
        return jsonify(error="origin_denied"), 403
    if request.mimetype != "multipart/form-data":
        return jsonify(error="invalid_fields"), 415
    try:
        key = UUID(request.headers.get("Idempotency-Key", ""))
    except ValueError:
        return jsonify(error="invalid_fields"), 400
    if key.version != 4:
        return jsonify(error="invalid_fields"), 400

    try:
        if request.form.get("consent") != "yes":
            raise InputError("consent_required")
        name = text_field("name", 120)
        contact = text_field("contact", 254)
        message = text_field("message", 4000)
        mail = request.form.get("mailing", "no")
        is_email = re.fullmatch(r"[^@\s]+@[^@\s.]+(?:\.[^@\s.]+)+", contact)
        is_phone = re.fullmatch(r"[+\d\s().-]+", contact) and 7 <= len(re.sub(r"\D", "", contact)) <= 15
        if not (is_email or is_phone) or mail not in {"yes", "no"}:
            raise InputError("invalid_fields")
        filename, data = read_attachment()
        created = store_lead(str(key), (name, contact, message, mail == "yes"), filename, data)
    except InputError as error:
        status = {"request_conflict": 409, "file_too_large": 413}.get(str(error), 400)
        return jsonify(error=str(error)), status
    except psycopg2.Error as error:
        app.logger.error("Lead could not be stored: %s", type(error).__name__)
        return jsonify(error="storage_unavailable"), 503
    return jsonify(id=str(key)), 201 if created else 200
