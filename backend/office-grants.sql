\set ON_ERROR_STOP on
BEGIN;
GRANT CONNECT ON DATABASE :"DBNAME" TO :"office_role";
GRANT USAGE ON SCHEMA public TO :"office_role";
GRANT SELECT (request_id, created_at, name, contact, message, mailing_consent,
              consent_version, attachment_name, attachment) ON leads TO :"office_role";
COMMIT;
