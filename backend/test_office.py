"""Integration checks for the private browser inbox."""

import base64
from contextlib import closing
import os
import unittest
from unittest.mock import patch
from uuid import uuid4

import psycopg2
from werkzeug.security import generate_password_hash

os.environ["GRAN_OFFICE_USER"] = "gran"
os.environ["GRAN_OFFICE_PASSWORD_HASH"] = generate_password_hash("test-office-password")
from office import app


class OfficeTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.key = str(uuid4())
        cls.pdf = b"%PDF-1.4\nfixture\n"
        with closing(psycopg2.connect()) as db, db, db.cursor() as cursor:
            cursor.execute(
                """
                INSERT INTO leads (request_id, request_digest, name, contact, message,
                                   mailing_consent, consent_version, attachment_name, attachment)
                VALUES (%s, %s, %s, %s, %s, false, 'ci-test-only', %s, %s)
                """,
                (cls.key, "x" * 64, "<script>alert(1)</script>", "office@example.test",
                 "Тестовое сообщение", "Буклет.pdf", cls.pdf),
            )

    def setUp(self):
        self.client = app.test_client()
        key = base64.b64encode(b"gran:test-office-password").decode()
        self.auth = {"Authorization": f"Basic {key}"}
        self.download = f"/office/leads/{self.key}/attachment"
        connect = psycopg2.connect

        def connect_read_only(*args, **kwargs):
            kwargs["options"] += " -c role=office_ci_reader"
            return connect(*args, **kwargs)

        patcher = patch("office.psycopg2.connect", side_effect=connect_read_only)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_office_and_attachment_require_login(self):
        for url in ["/office/leads", self.download]:
            anonymous = self.client.get(url)
            self.assertEqual(anonymous.status_code, 401)
            self.assertIn("Basic", anonymous.headers["WWW-Authenticate"])
            self.assertNotIn(b"office@example.test", anonymous.data)
            self.assertEqual(
                self.client.get(url, headers={"Authorization": "Basic Z3Jhbjp3cm9uZw=="}).status_code,
                401,
            )

    def test_page_escapes_content_and_downloads_attachment(self):
        page = self.client.get("/office/leads", headers=self.auth)
        self.assertEqual(page.status_code, 200)
        self.assertIn(b"office@example.test", page.data)
        self.assertIn(b"&lt;script&gt;alert(1)&lt;/script&gt;", page.data)
        self.assertIn(self.download.encode(), page.data)
        self.assertIn("no-store", page.headers["Cache-Control"])

        file = self.client.get(self.download, headers=self.auth)
        self.assertEqual(file.data, self.pdf)
        self.assertTrue(file.headers["Content-Disposition"].startswith("attachment;"))
        self.assertEqual(file.mimetype, "application/octet-stream")
        self.assertIn("no-store", file.headers["Cache-Control"])
        self.assertEqual(
            self.client.get(f"/office/leads/{uuid4()}/attachment", headers=self.auth).status_code,
            404,
        )
        self.assertEqual(self.client.post("/office/leads", headers=self.auth).status_code, 405)


    def test_search_attachment_filter_and_selection(self):
        for query in ["?q=office%40example.test", "?files=yes&q=office%40example.test",
                      f"?lead={self.key}"]:
            page = self.client.get("/office/leads" + query, headers=self.auth)
            self.assertEqual(page.status_code, 200)
            self.assertIn(self.download.encode(), page.data)
            self.assertIn(b"office@example.test", page.data)
        no_file = self.client.get("/office/leads?files=no&q=office%40example.test", headers=self.auth)
        self.assertNotIn(self.download.encode(), no_file.data)
        no_match = self.client.get("/office/leads?q=%27%20OR%201%3D1%20--", headers=self.auth)
        self.assertNotIn(self.download.encode(), no_match.data)
        self.assertEqual(self.client.get("/office/leads?lead=bad", headers=self.auth).status_code, 400)
        self.assertEqual(self.client.get("/office/leads?files=bad", headers=self.auth).status_code, 400)
        self.assertEqual(self.client.get(f"/office/leads?lead={uuid4()}", headers=self.auth).status_code, 404)


    def test_oversized_credentials_are_rejected_before_hashing(self):
        encoded = base64.b64encode(("gran:" + "x" * 2048).encode()).decode()
        with patch("office.check_password_hash") as check:
            response = self.client.get("/office/leads", headers={"Authorization": "Basic " + encoded})
        self.assertEqual(response.status_code, 401)
        check.assert_not_called()
