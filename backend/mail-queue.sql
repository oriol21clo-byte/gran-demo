\set ON_ERROR_STOP on
BEGIN;

CREATE TABLE IF NOT EXISTS public.lead_mail_queue (
    lead_id uuid PRIMARY KEY REFERENCES public.leads(request_id) ON DELETE CASCADE,
    next_attempt_at timestamptz NOT NULL DEFAULT now(),
    attempts integer NOT NULL DEFAULT 0,
    sent_at timestamptz
);

CREATE INDEX IF NOT EXISTS lead_mail_pending_idx
    ON public.lead_mail_queue (next_attempt_at, lead_id) WHERE sent_at IS NULL;

CREATE OR REPLACE FUNCTION public.enqueue_lead_mail() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog
AS $$
BEGIN
    INSERT INTO public.lead_mail_queue (lead_id) VALUES (NEW.request_id);
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS enqueue_lead_mail ON public.leads;
CREATE TRIGGER enqueue_lead_mail AFTER INSERT ON public.leads
    FOR EACH ROW EXECUTE FUNCTION public.enqueue_lead_mail();
REVOKE ALL ON FUNCTION public.enqueue_lead_mail() FROM PUBLIC;

COMMIT;
