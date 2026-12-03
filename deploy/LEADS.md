# Приём заявок на VPS

Форма отправляет POST /api/leads на свой домен. Успешный ответ означает, что
PostgreSQL завершил транзакцию. Повтор того же запроса возвращает прежний
номер. Вложения размером до 20 МБ хранятся вместе с заявкой в PostgreSQL.
У публичного API нет чтения заявок или выдачи вложений.

## Установка

Из проверенного коммита установите backend/leads.py от root в
/opt/gran/lead-api/leads.py. Создайте виртуальное окружение
/opt/gran/lead-venv (пакет python3-venv) и установите зависимости из
backend/requirements.txt. Служба читает эти файлы под системным
пользователем и группой gran_leads. Создайте эту учётную запись без shell
и домашнего каталога.

Создайте отдельную базу gran_leads и роль LOGIN gran_leads, без прав
суперпользователя. Примените backend/schema.sql к базе от postgres.
Для доступа к локальному сокету используйте уже настроенную на Ubuntu
peer-аутентификацию и совпадающие имена роли и системной учётной записи.
Выдайте только права, необходимые API, в базе gran_leads:

    REVOKE CONNECT ON DATABASE gran_leads FROM PUBLIC;
    GRANT CONNECT ON DATABASE gran_leads TO gran_leads;
    GRANT USAGE ON SCHEMA public TO gran_leads;
    GRANT INSERT, SELECT (request_id, request_digest) ON leads TO gran_leads;

Создайте /etc/gran/leads.env с правами 0600, поставьте утверждённое
обозначение редакции согласия вместо REPLACE:

    PGHOST=/var/run/postgresql
    PGUSER=gran_leads
    PGDATABASE=gran_leads
    GRAN_ORIGINS=https://gran-agr.ru,https://www.gran-agr.ru
    GRAN_CONSENT_VERSION=REPLACE

Установите deploy/gran-leads.service в /etc/systemd/system, выполните
systemctl daemon-reload и запустите службу. Проверьте systemctl status.
Gunicorn слушает только 127.0.0.1:8090. Установите deploy/gran-leads-limits.conf
в /etc/nginx/conf.d, а deploy/gran-leads-location.conf в /etc/nginx/snippets.
Подключите location-файл внутри блока HTTPS, проверьте nginx -t и
перезагрузите конфигурацию. Сохраните копию прежнего index.html и соберите
новую страницу через deploy/build-vps-homepage.py. Переключайте публичный
index.html только после проверки API и согласования версии.

## Проверка и откат

Для предпросмотра используйте отдельную тестовую базу, отдельную конфигурацию
службы с базой предпросмотра, портом Gunicorn и origin предпросмотра.
Подключайте API к закрытому предпросмотру через SSH. Используйте вымышленные
контакты. Проверьте, что заявка с тестовым PDF появляется в базе, что второй
запрос с тем же номером не создаёт вторую запись и что форма сохраняет
введённые поля при недоступном API.

Для проверки записи войдите в PostgreSQL как администратор базы и выберите
request_id, created_at, mailing_consent, consent_version,
attachment_name и octet_length(attachment) из leads по номеру тестовой
заявки. Не нужен доступ к файлу через публичный URL.

При откате отключите location API в Nginx, восстановите предыдущий index.html
и остановите службу. Уже принятые заявки оставьте в базе. Согласие на
рассылку только записывается, письма эта версия не отправляет.

До приёма заявок обновите сведения об операторе и тексты согласий, задайте
реальный срок хранения и настройте внешние резервные копии с проверкой
восстановления. Заявки и вложения входят в одну резервную копию PostgreSQL.
