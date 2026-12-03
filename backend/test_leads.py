"""Exercise the lead endpoint against the PostgreSQL CI service."""

from contextlib import closing
from io import BytesIO
import os
import unittest
from unittest.mock import patch
from uuid import uuid4

import psycopg2
from leads import app


class LeadTest(unittest.TestCase):
    def setUp(self):
        self.client = app.test_client()
        self.key = str(uuid4())
        self.headers = {"Origin": "https://gran-agr.ru", "Idempotency-Key": self.key}
        self.fields = {
            "name": "Тест",
            "contact": "lead@example.test",
            "message": "Тестовая заявка",
            "consent": "yes",
            "mailing": "no",
        }

    def submit(self, **fields):
        return self.client.post(
            "/api/leads", data={**self.fields, **fields},
            content_type="multipart/form-data", headers=self.headers,
        )

    def saved(self):
        with closing(psycopg2.connect()) as db, db.cursor() as cursor:
            cursor.execute(
                """
                SELECT contact, mailing_consent, consent_version, created_at,
                       attachment_name, attachment
                FROM leads WHERE request_id = %s
                """,
                (self.key,),
            )
            return cursor.fetchall()

    def test_private_attachment_and_retry_are_saved_once(self):
        pdf = b"%PDF-1.7\n" + b"a" * (128 * 1024)
        first = self.submit(attachment=(BytesIO(pdf), "Буклет.pdf"), mailing="yes")
        again = self.submit(attachment=(BytesIO(pdf), "Буклет.pdf"), mailing="yes")
        self.assertEqual((first.status_code, again.status_code), (201, 200))
        self.assertEqual(first.json, {"id": self.key})
        self.assertEqual(again.json, first.json)
        self.assertEqual(first.headers["Cache-Control"], "no-store")
        (contact, mailing, version, created, name, data), = self.saved()
        self.assertEqual((contact, mailing, version), (
            self.fields["contact"], True, os.environ["GRAN_CONSENT_VERSION"],
        ))
        self.assertIsNotNone(created.tzinfo)
        self.assertEqual((name, bytes(data)), ("Буклет.pdf", pdf))
        self.assertEqual(self.client.get("/api/leads").status_code, 405)
        self.assertEqual(self.submit(message="Попытка изменить заявку").status_code, 409)
        self.assertEqual(len(self.saved()), 1)

    def test_rejects_bad_requests_without_writing(self):
        self.assertEqual(self.submit(consent="no").json, {"error": "consent_required"})
        self.assertEqual(self.submit(contact="нет").status_code, 400)
        self.assertEqual(self.submit(attachment=(BytesIO(b"<html>"), "test.pdf")).status_code, 400)
        self.assertEqual(self.submit(
            attachment=(BytesIO(b"%PDF-" + b"x" * (20 * 1024 * 1024)), "test.pdf"),
        ).status_code, 413)
        self.headers["Origin"] = "https://other.example"
        self.assertEqual(self.submit().status_code, 403)
        self.assertEqual(self.saved(), [])

    def test_db_outage_reports_failure_and_retry_succeeds(self):
        with patch("leads.psycopg2.connect", side_effect=psycopg2.OperationalError):
            failure = self.submit()
        self.assertEqual(failure.status_code, 503)
        self.assertNotIn("id", failure.json)
        self.assertEqual(self.submit().status_code, 201)
        self.assertEqual(len(self.saved()), 1)
