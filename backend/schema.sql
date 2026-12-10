BEGIN;

CREATE TABLE IF NOT EXISTS leads (
    request_id uuid PRIMARY KEY,
    request_digest char(64) NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    name text NOT NULL CHECK (char_length(name) <= 120),
    contact text NOT NULL CHECK (char_length(contact) BETWEEN 1 AND 254),
    message text NOT NULL CHECK (char_length(message) <= 4000),
    mailing_consent boolean NOT NULL,
    consent_version text NOT NULL,
    attachment_name text,
    attachment bytea,
    CHECK ((attachment_name IS NULL) = (attachment IS NULL)),
    CHECK (char_length(attachment_name) BETWEEN 1 AND 180),
    CHECK (octet_length(attachment) BETWEEN 1 AND 20971520)
);

CREATE INDEX IF NOT EXISTS leads_created_at_idx ON leads (created_at);

COMMIT;
