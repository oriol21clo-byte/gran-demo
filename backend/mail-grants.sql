\set ON_ERROR_STOP on
GRANT CONNECT ON DATABASE :"DBNAME" TO :"mail_role";
GRANT USAGE ON SCHEMA public TO :"mail_role";
GRANT SELECT, UPDATE (next_attempt_at, attempts, sent_at) ON public.lead_mail_queue TO :"mail_role";
