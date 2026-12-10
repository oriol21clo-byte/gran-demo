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


def send_notice(lead_id, password, *, rehearsal=False):
    message = EmailMessage()
    message["From"] = MAILBOX
    message["To"] = MAILBOX
    message["Date"] = formatdate(localtime=False)
    token = lead_id or f"test-{uuid4()}"
    message["Message-ID"] = f"<gran-lead-{token}@gran-agr.ru>"
    if rehearsal:
        message["Subject"] = "ГРАНЬ — техническая проверка заявки"
        message.set_content(f"Тестовая заявка {lead_id}. Данные изолированы от рабочего сайта.\n")
    elif lead_id:
        message["Subject"] = "Новая заявка на сайте ГРАНЬ"
        message.set_content(f"Номер заявки: {lead_id}\nОткрыть кабинет: {OFFICE_URL}\n")
    else:
        message["Subject"] = "Проверка уведомлений ГРАНЬ"
        message.set_content("Тестовое письмо с сервера ГРАНЬ. Заявка в базе не создавалась.\n")

    deliver(message, password)


def deliver(message, password):
    with closing(smtplib.SMTP_SSL(
        SMTP_HOST, SMTP_PORT, timeout=10, context=ssl.create_default_context()
    )) as smtp:
        smtp.login(MAILBOX, password)
        smtp.send_message(message)


def send_health_alert(password):
    message = EmailMessage()
    message["From"] = MAILBOX
    message["To"] = MAILBOX
    message["Date"] = formatdate(localtime=False)
    message["Subject"] = "ГРАНЬ — сбой технической проверки"
    message.set_content(
        "Проверка сайта, базы, свободного места или служебных задач завершилась с ошибкой.\n"
        "На VPS: journalctl -u gran-health.service -n 30 --no-pager\n"
    )
    deliver(message, password)


def process_one(db, password, *, rehearsal=False):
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
            send_notice(lead_id, password, rehearsal=rehearsal)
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
    parser.add_argument("--rehearsal", action="store_true", help="label mail from a temporary rehearsal database")
    parser.add_argument("--health-alert", action="store_true", help="send an operational health alert")
    args = parser.parse_args()
    if args.rehearsal and not os.environ.get("PGDATABASE", "").startswith("gran_rehearsal_"):
        parser.error("--rehearsal requires an isolated rehearsal database")
    directory = Path(os.environ["CREDENTIALS_DIRECTORY"])
    password = (directory / "smtp-password").read_text(encoding="utf-8").rstrip("\r\n")
    if not password:
        raise RuntimeError("SMTP password is empty")
    if args.health_alert:
        send_health_alert(password)
        return
    if args.send_test:
        send_notice(None, password)
        print("SMTP accepted the test message")
        return
    batch = 10
    with closing(psycopg2.connect(connect_timeout=3, options="-c statement_timeout=5000")) as db:
        for _ in range(batch):
            if not process_one(db, password, rehearsal=args.rehearsal):
                break


if __name__ == "__main__":
    main()
