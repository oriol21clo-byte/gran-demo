"""Check notification scheduling with PostgreSQL and a simulated SMTP server."""

from contextlib import closing
import smtplib
import unittest
from unittest.mock import patch
from uuid import uuid4

import psycopg2
import notify


class NotifyTest(unittest.TestCase):
    def setUp(self):
        self.key = str(uuid4())
        with closing(psycopg2.connect()) as db, db, db.cursor() as cursor:
            cursor.execute("TRUNCATE public.lead_mail_queue")
            cursor.execute(
                """
                INSERT INTO public.leads (request_id, request_digest, name, contact,
                    message, mailing_consent, consent_version)
                VALUES (%s, %s, 'Test', 'private@example.test', '', false, 'ci-test-only')
                """,
                (self.key, "x" * 64),
            )

    def status(self):
        with closing(psycopg2.connect()) as db, db.cursor() as cursor:
            cursor.execute(
                """SELECT attempts, sent_at IS NOT NULL, next_attempt_at > now()
                   FROM public.lead_mail_queue WHERE lead_id = %s""",
                (self.key,),
            )
            return cursor.fetchone()

    @patch("notify.smtplib.SMTP_SSL")
    def test_email_is_queued_retried_and_sent_without_client_data(self, smtp_cls):
        smtp = smtp_cls.return_value
        self.assertEqual(self.status(), (0, False, False))
        smtp.login.side_effect = smtplib.SMTPAuthenticationError(535, b"rejected")
        with closing(psycopg2.connect(options="-c role=mail_ci_worker")) as worker:
            self.assertFalse(notify.process_one(worker, "test-password"))
            self.assertFalse(notify.process_one(worker, "test-password"))
            self.assertEqual(self.status(), (1, False, True))
            self.assertEqual(smtp.login.call_count, 1)

            with closing(psycopg2.connect()) as db, db, db.cursor() as cursor:
                cursor.execute(
                    "UPDATE public.lead_mail_queue SET next_attempt_at = now() WHERE lead_id = %s",
                    (self.key,),
                )
            smtp.login.side_effect = None
            self.assertTrue(notify.process_one(worker, "test-password"))
            self.assertFalse(notify.process_one(worker, "test-password"))
        self.assertEqual(self.status(), (2, True, False))
        self.assertEqual(smtp_cls.call_args.args[:2], ("mail.hosting.reg.ru", 465))
        smtp.send_message.assert_called_once()
        message = smtp.send_message.call_args.args[0]
        self.assertEqual(message["To"], "info@gran-agr.ru")
        self.assertIn("https://gran-agr.ru/office/leads", message.get_content())
        self.assertIn(self.key, message.get_content())
        self.assertNotIn("private@example.test", message.get_content())
