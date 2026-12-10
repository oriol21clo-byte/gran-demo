"""Deliver notifications after committed lead submissions."""

import argparse
from contextlib import closing
from email.message import EmailMessage
from email.utils import formatdate
import logging
import os
from pathlib import Path
import smtplib
import ssl
from uuid import uuid4

import psycopg2


MAILBOX = "info@gran-agr.ru"
SMTP_HOST = "mail.hosting.reg.ru"
SMTP_PORT = 465
OFFICE_URL = "https://gran-agr.ru/office/leads"
LOGGER = logging.getLogger(__name__)


def send_notice(lead_id, password):
    message = EmailMessage()
    message["From"] = MAILBOX
    message["To"] = MAILBOX
    message["Date"] = formatdate(localtime=False)
    token = lead_id or f"test-{uuid4()}"
    message["Message-ID"] = f"<gran-lead-{token}@gran-agr.ru>"
    if lead_id:
        message["Subject"] = "Новая заявка на сайте ГРАНЬ"
        message.set_content(f"Номер заявки: {lead_id}\nОткрыть кабинет: {OFFICE_URL}\n")
    else:
        message["Subject"] = "Проверка уведомлений ГРАНЬ"
        message.set_content("Тестовое письмо с сервера ГРАНЬ. Заявка в базе не создавалась.\n")

    with closing(smtplib.SMTP_SSL(
        SMTP_HOST, SMTP_PORT, timeout=10, context=ssl.create_default_context()
    )) as smtp:
        smtp.login(MAILBOX, password)
        smtp.send_message(message)


def process_one(db, password):
    with db, db.cursor() as cursor:
        cursor.execute(
            """
            SELECT lead_id, attempts FROM public.lead_mail_queue
            WHERE sent_at IS NULL AND next_attempt_at <= now()
            ORDER BY next_attempt_at, lead_id
            LIMIT 1 FOR UPDATE SKIP LOCKED
            """
        )
        row = cursor.fetchone()
        if not row:
            return False
        lead_id, attempts = row
        try:
            send_notice(lead_id, password)
        except (OSError, smtplib.SMTPException) as error:
            delay_seconds = min(3600, 60 * 2 ** min(attempts, 6))
            cursor.execute(
                """
                UPDATE public.lead_mail_queue
                SET attempts = attempts + 1,
                    next_attempt_at = now() + %s * interval '1 second'
                WHERE lead_id = %s
                """,
                (delay_seconds, lead_id),
            )
            LOGGER.warning("Mail notification delayed: %s", type(error).__name__)
            return False

        cursor.execute(
            """
            UPDATE public.lead_mail_queue
            SET sent_at = now(), attempts = attempts + 1
            WHERE lead_id = %s
            """,
            (lead_id,),
        )
        return True


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--send-test", action="store_true", help="send a test message to the GRAN inbox")
    args = parser.parse_args()
    directory = Path(os.environ["CREDENTIALS_DIRECTORY"])
    password = (directory / "smtp-password").read_text(encoding="utf-8").rstrip("\r\n")
    if not password:
        raise RuntimeError("SMTP password is empty")
    if args.send_test:
        send_notice(None, password)
        print("SMTP accepted the test message")
        return
    batch = 10
    with closing(psycopg2.connect(connect_timeout=3, options="-c statement_timeout=5000")) as db:
        for _ in range(batch):
            if not process_one(db, password):
                break


if __name__ == "__main__":
    main()
