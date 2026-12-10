"""Prompt for VPS-only credentials before starting the closed working stack."""

from getpass import getpass
from pathlib import Path
from tempfile import NamedTemporaryFile
import os
import smtplib
import ssl
import sys

from werkzeug.security import check_password_hash, generate_password_hash


CONF = Path("/etc/gran")
MAILBOX = "info@gran-agr.ru"


def private_write(path, value):
    with NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as file:
        tmp = Path(file.name)
        file.write(value)
    try:
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


def new_password(label, minimum):
    while True:
        password = getpass(label)
        if not minimum <= len(password) <= 128 or any(ord(ch) < 32 or ord(ch) == 127 for ch in password):
            print(f"Получено {len(password)} символов. Нужно от {minimum} до 128 без управляющих символов. Повторите ввод.", flush=True)
            continue
        if password != getpass("Повтори пароль: "):
            print("Пароли не совпали. Повторите оба ввода.", flush=True)
            continue
        return password


def smtp_login(password):
    with smtplib.SMTP_SSL("mail.hosting.reg.ru", 465, timeout=10, context=ssl.create_default_context()) as smtp:
        smtp.login(MAILBOX, password)


def main(auth_file):
    office_file = CONF / "office.env"
    if office_file.exists():
        config = dict(line.split("=", 1) for line in office_file.read_text().splitlines() if "=" in line)
        if config.get("GRAN_OFFICE_USER") != "gran" or config.get("PGDATABASE") != "gran_leads":
            raise SystemExit("Найдена другая конфигурация кабинета. Проверьте её перед запуском.")
        office_password = getpass("Текущий пароль рабочего кабинета: ")
        if not check_password_hash(config["GRAN_OFFICE_PASSWORD_HASH"], office_password):
            raise SystemExit("Пароль кабинета не подошёл.")
    else:
        office_password = new_password("Придумай пароль рабочего кабинета (от 14 символов): ", 14)
        password_hash = generate_password_hash(office_password)
        private_write(office_file, (
            "PGHOST=/var/run/postgresql\nPGUSER=gran_office\nPGDATABASE=gran_leads\n"
            f"GRAN_OFFICE_USER=gran\nGRAN_OFFICE_PASSWORD_HASH={password_hash}\n"
        ))

    smtp_file = CONF / "mail-password"
    smtp_password = smtp_file.read_text().rstrip("\r\n") if smtp_file.exists() else ""
    if smtp_password:
        try:
            smtp_login(smtp_password)
        except smtplib.SMTPAuthenticationError:
            smtp_password = ""
    if not smtp_password:
        smtp_password = getpass("Пароль ящика info@gran-agr.ru: ")
        smtp_login(smtp_password)
        private_write(smtp_file, smtp_password + "\n")
    print("SMTP: авторизация подтверждена")

    backup_file = CONF / "backup-password"
    if not backup_file.exists():
        password = new_password("Придумай пароль шифрования локальной копии (от 16 символов): ", 16)
        private_write(backup_file, password + "\n")

    # Curl config uses a private root-only file. Escape values interpreted by curl.
    auth_value = office_password.replace("\\", "\\\\").replace('"', '\\"')
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in auth_value):
        raise SystemExit("Пароль кабинета содержит управляющий символ.")
    private_write(auth_file, 'user = "gran:' + auth_value + '"\n')


if __name__ == "__main__":
    try:
        main(Path(sys.argv[1]))
    except (OSError, smtplib.SMTPException) as error:
        raise SystemExit(f"Настройка остановлена: {type(error).__name__}") from None
