-- ============================================================================
-- 001_initial.sql — Junior Genius Competition Database Schema & RLS
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ----------------------------------------------------------------------------
-- Helper: updated_at trigger
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$;

-- ----------------------------------------------------------------------------
-- 1. Admins (linked to Supabase Auth users)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.admins (
    id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    email TEXT NOT NULL UNIQUE,
    full_name TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Security-definer helper so RLS policies never recurse on admins
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.admins WHERE id = auth.uid()
    );
$$;

-- ----------------------------------------------------------------------------
-- 2. Grade Levels
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.grade_levels (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    label TEXT NOT NULL UNIQUE,
    sort_order INTEGER NOT NULL,
    is_active BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_grade_levels_active_sort
    ON public.grade_levels (is_active, sort_order);

-- ----------------------------------------------------------------------------
-- 3. Competitions
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.competitions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL,
    description TEXT,
    registration_opens_at TIMESTAMPTZ NOT NULL,
    registration_closes_at TIMESTAMPTZ NOT NULL,
    event_date DATE NOT NULL,
    venue TEXT,
    fee_amount NUMERIC(10, 2) NOT NULL DEFAULT 0 CHECK (fee_amount >= 0),
    fee_note TEXT,
    flyer_url TEXT,
    min_age INTEGER CHECK (min_age IS NULL OR min_age >= 0),
    max_age INTEGER CHECK (max_age IS NULL OR max_age >= 0),
    min_grade_id UUID REFERENCES public.grade_levels(id) ON DELETE SET NULL,
    max_grade_id UUID REFERENCES public.grade_levels(id) ON DELETE SET NULL,
    eligible_grades TEXT[],
    eligibility_note TEXT,
    is_active BOOLEAN NOT NULL DEFAULT false,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT chk_registration_window CHECK (registration_closes_at > registration_opens_at),
    CONSTRAINT chk_age_range CHECK (min_age IS NULL OR max_age IS NULL OR min_age <= max_age)
);

CREATE INDEX IF NOT EXISTS idx_competitions_active_created
    ON public.competitions (is_active, created_at DESC);

DROP TRIGGER IF EXISTS trg_competitions_updated_at ON public.competitions;
CREATE TRIGGER trg_competitions_updated_at
    BEFORE UPDATE ON public.competitions
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ----------------------------------------------------------------------------
-- 4. Atomic Registration Number Counters & Function
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.reg_counters (
    year INTEGER PRIMARY KEY,
    last_seq INTEGER NOT NULL DEFAULT 0
);

CREATE OR REPLACE FUNCTION public.next_reg_number(p_year INTEGER)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_seq INTEGER;
BEGIN
    INSERT INTO public.reg_counters (year, last_seq)
    VALUES (p_year, 1)
    ON CONFLICT (year) DO UPDATE
        SET last_seq = public.reg_counters.last_seq + 1
    RETURNING last_seq INTO v_seq;

    RETURN 'JG' || p_year::TEXT || '-' || lpad(v_seq::TEXT, 4, '0');
END;
$$;

REVOKE ALL ON FUNCTION public.next_reg_number(INTEGER) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.next_reg_number(INTEGER) TO service_role;

-- ----------------------------------------------------------------------------
-- 5. Registrations
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.registrations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    reg_number TEXT NOT NULL UNIQUE,
    competition_id UUID NOT NULL REFERENCES public.competitions(id) ON DELETE RESTRICT,
    contestant_name TEXT NOT NULL,
    dob DATE NOT NULL,
    gender TEXT CHECK (gender IS NULL OR gender IN ('Male', 'Female')),
    grade_id UUID REFERENCES public.grade_levels(id) ON DELETE SET NULL,
    grade_label TEXT,
    school_name TEXT,
    guardian_name TEXT NOT NULL,
    guardian_phone TEXT NOT NULL,
    guardian_email TEXT,
    address TEXT,
    status TEXT NOT NULL DEFAULT 'pending_review'
        CHECK (status IN ('pending_review', 'approved', 'rejected')),
    review_notes TEXT,
    reviewed_by UUID REFERENCES public.admins(id) ON DELETE SET NULL,
    reviewed_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_registrations_comp_status
    ON public.registrations (competition_id, status);
CREATE INDEX IF NOT EXISTS idx_registrations_phone
    ON public.registrations (guardian_phone);
CREATE INDEX IF NOT EXISTS idx_registrations_created
    ON public.registrations (created_at DESC);

-- Prevent accidental duplicate non-rejected registrations for the same child
CREATE UNIQUE INDEX IF NOT EXISTS idx_registrations_unique_child
    ON public.registrations (competition_id, lower(trim(contestant_name)), dob, guardian_phone)
    WHERE status <> 'rejected';

DROP TRIGGER IF EXISTS trg_registrations_updated_at ON public.registrations;
CREATE TRIGGER trg_registrations_updated_at
    BEFORE UPDATE ON public.registrations
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ----------------------------------------------------------------------------
-- 6. SMS Settings (single row, Edge Functions only)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.sms_settings (
    id INTEGER PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    provider TEXT NOT NULL DEFAULT 'mnotify',
    sender_id TEXT NOT NULL DEFAULT '',
    api_key TEXT NOT NULL DEFAULT '',
    is_active BOOLEAN NOT NULL DEFAULT false,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_by UUID REFERENCES public.admins(id) ON DELETE SET NULL
);

DROP TRIGGER IF EXISTS trg_sms_settings_updated_at ON public.sms_settings;
CREATE TRIGGER trg_sms_settings_updated_at
    BEFORE UPDATE ON public.sms_settings
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ----------------------------------------------------------------------------
-- 7. SMS Templates
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.sms_templates (
    key TEXT PRIMARY KEY,
    body TEXT NOT NULL,
    is_enabled BOOLEAN NOT NULL DEFAULT true,
    description TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

DROP TRIGGER IF EXISTS trg_sms_templates_updated_at ON public.sms_templates;
CREATE TRIGGER trg_sms_templates_updated_at
    BEFORE UPDATE ON public.sms_templates
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ----------------------------------------------------------------------------
-- 8. SMS Logs
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.sms_logs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    registration_id UUID REFERENCES public.registrations(id) ON DELETE SET NULL,
    competition_id UUID REFERENCES public.competitions(id) ON DELETE SET NULL,
    type TEXT NOT NULL CHECK (type IN ('confirmation', 'approval', 'rejection', 'reminder', 'test')),
    phone TEXT NOT NULL,
    message TEXT NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('sent', 'failed')),
    provider TEXT NOT NULL DEFAULT 'mnotify',
    provider_response JSONB,
    error_message TEXT,
    created_by UUID REFERENCES public.admins(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_sms_logs_created
    ON public.sms_logs (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_sms_logs_type_status
    ON public.sms_logs (type, status);

-- ============================================================================
-- Row Level Security (RLS)
-- ============================================================================
ALTER TABLE public.admins ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.grade_levels ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.competitions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.reg_counters ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.registrations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sms_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sms_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sms_logs ENABLE ROW LEVEL SECURITY;

-- admins: users can only read their own admin record
DROP POLICY IF EXISTS "Admins read own row" ON public.admins;
CREATE POLICY "Admins read own row"
    ON public.admins FOR SELECT
    TO authenticated
    USING (auth.uid() = id);

-- grade_levels: public reads active grades; admins manage all
DROP POLICY IF EXISTS "Public read active grades" ON public.grade_levels;
CREATE POLICY "Public read active grades"
    ON public.grade_levels FOR SELECT
    TO anon, authenticated
    USING (is_active = true OR public.is_admin());

DROP POLICY IF EXISTS "Admins manage grade levels" ON public.grade_levels;
CREATE POLICY "Admins manage grade levels"
    ON public.grade_levels FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

-- competitions: public reads active competitions; admins manage all
DROP POLICY IF EXISTS "Public read active competitions" ON public.competitions;
CREATE POLICY "Public read active competitions"
    ON public.competitions FOR SELECT
    TO anon, authenticated
    USING (is_active = true OR public.is_admin());

DROP POLICY IF EXISTS "Admins manage competitions" ON public.competitions;
CREATE POLICY "Admins manage competitions"
    ON public.competitions FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

-- registrations: NO direct anon access; admins can read/update
DROP POLICY IF EXISTS "Admins read registrations" ON public.registrations;
CREATE POLICY "Admins read registrations"
    ON public.registrations FOR SELECT
    TO authenticated
    USING (public.is_admin());

DROP POLICY IF EXISTS "Admins update registrations" ON public.registrations;
CREATE POLICY "Admins update registrations"
    ON public.registrations FOR UPDATE
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

-- sms_settings: NO direct client policies (accessed strictly via service_role in Edge Functions)
-- reg_counters: NO direct client policies (accessed strictly via next_reg_number / service_role)

-- sms_templates: admins read and update/upsert
DROP POLICY IF EXISTS "Admins manage sms templates" ON public.sms_templates;
CREATE POLICY "Admins manage sms templates"
    ON public.sms_templates FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

-- sms_logs: admins read logs (inserts performed by service_role in Edge Functions)
DROP POLICY IF EXISTS "Admins read sms logs" ON public.sms_logs;
CREATE POLICY "Admins read sms logs"
    ON public.sms_logs FOR SELECT
    TO authenticated
    USING (public.is_admin());

-- ============================================================================
-- Role Privileges (GRANT / REVOKE) for anon, authenticated, and service_role
-- ============================================================================
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.is_admin() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_admin() TO anon, authenticated, service_role;

REVOKE ALL ON TABLE public.admins FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.admins TO authenticated;
GRANT ALL ON TABLE public.admins TO service_role;

REVOKE ALL ON TABLE public.grade_levels FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.grade_levels TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.grade_levels TO authenticated;
GRANT ALL ON TABLE public.grade_levels TO service_role;

REVOKE ALL ON TABLE public.competitions FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.competitions TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.competitions TO authenticated;
GRANT ALL ON TABLE public.competitions TO service_role;

REVOKE ALL ON TABLE public.registrations FROM PUBLIC, anon, authenticated;
GRANT SELECT, UPDATE ON TABLE public.registrations TO authenticated;
GRANT ALL ON TABLE public.registrations TO service_role;

REVOKE ALL ON TABLE public.reg_counters FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.reg_counters TO service_role;

REVOKE ALL ON TABLE public.sms_settings FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.sms_settings TO service_role;

REVOKE ALL ON TABLE public.sms_templates FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.sms_templates TO authenticated;
GRANT ALL ON TABLE public.sms_templates TO service_role;

REVOKE ALL ON TABLE public.sms_logs FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.sms_logs TO authenticated;
GRANT ALL ON TABLE public.sms_logs TO service_role;

-- ============================================================================
-- Seed Initial Reference Data
-- ============================================================================
INSERT INTO public.grade_levels (label, sort_order, is_active) VALUES
    ('Primary 1', 1, true),
    ('Primary 2', 2, true),
    ('Primary 3', 3, true),
    ('Primary 4', 4, true),
    ('Primary 5', 5, true),
    ('Primary 6', 6, true),
    ('JHS 1', 7, true),
    ('JHS 2', 8, true),
    ('JHS 3', 9, true)
ON CONFLICT (label) DO NOTHING;

INSERT INTO public.sms_settings (id, provider, sender_id, api_key, is_active)
VALUES (1, 'mnotify', '', '', false)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.sms_templates (key, body, is_enabled, description) VALUES
    (
        'confirmation',
        'Dear {guardian_name}, {contestant_name} has been registered for {competition_name}. Reg No: {reg_number}. Status: Pending Review.',
        true,
        'Sent immediately when a registration is submitted'
    ),
    (
        'approval',
        'Congratulations {guardian_name}! {contestant_name} ({reg_number}) is approved. Download and print your registration form for stage day.',
        true,
        'Sent when an admin confirms payment and approves a registration'
    ),
    (
        'rejection',
        'Dear {guardian_name}, registration {reg_number} for {contestant_name} was not approved for {competition_name}.',
        true,
        'Sent when an admin rejects a registration (optional reason appended if selected)'
    )
ON CONFLICT (key) DO NOTHING;

-- ============================================================================
-- Storage Bucket & Policies for Competition Flyers
-- ============================================================================
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'competition-flyers',
    'competition-flyers',
    true,
    5242880,
    ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
ON CONFLICT (id) DO UPDATE SET
    public = true,
    file_size_limit = 5242880,
    allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif'];

DO $$
BEGIN
    DROP POLICY IF EXISTS "Public read competition flyers" ON storage.objects;
    CREATE POLICY "Public read competition flyers"
        ON storage.objects FOR SELECT
        TO anon, authenticated
        USING (bucket_id = 'competition-flyers');

    DROP POLICY IF EXISTS "Admins manage competition flyers" ON storage.objects;
    CREATE POLICY "Admins manage competition flyers"
        ON storage.objects FOR ALL
        TO authenticated
        USING (bucket_id = 'competition-flyers' AND public.is_admin())
        WITH CHECK (bucket_id = 'competition-flyers' AND public.is_admin());
EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'Skipped storage.objects policy creation due to table ownership; configure policies in Supabase Storage UI.';
END $$;

-- ============================================================================
-- 002_eligibility_and_sms_fix.sql
-- Safe idempotent migration for existing deployments:
--   1. Adds manual eligibility columns (eligible_grades, eligibility_note)
--      and registrations.grade_label (plus nullable registrations.grade_id).
--   2. Enables HTTP networking extensions (http / pg_net) and adds secure DB
--      RPCs for SMS settings, test SMS, broadcast SMS, public registration,
--      verification lookup, and registration review so all features work
--      directly from Postgres as well as via Edge Functions.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Schema Upgrades (Eligibility & Grade Labels)
-- ----------------------------------------------------------------------------
ALTER TABLE public.competitions
    ADD COLUMN IF NOT EXISTS eligible_grades TEXT[];

ALTER TABLE public.competitions
    ADD COLUMN IF NOT EXISTS eligibility_note TEXT;

ALTER TABLE public.registrations
    ADD COLUMN IF NOT EXISTS grade_label TEXT;

ALTER TABLE public.registrations
    ALTER COLUMN grade_id DROP NOT NULL;

-- Ensure singleton SMS settings row exists
INSERT INTO public.sms_settings (id, provider, sender_id, api_key, is_active)
VALUES (1, 'mnotify', '', '', false)
ON CONFLICT (id) DO NOTHING;

-- ----------------------------------------------------------------------------
-- 2. Enable Postgres HTTP Extensions (non-fatal if restricted)
-- ----------------------------------------------------------------------------
DO $$
BEGIN
    CREATE EXTENSION IF NOT EXISTS http WITH SCHEMA extensions;
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'Could not enable extensions.http: %', SQLERRM;
END $$;

DO $$
BEGIN
    CREATE EXTENSION IF NOT EXISTS pg_net WITH SCHEMA extensions;
EXCEPTION WHEN OTHERS THEN
    RAISE NOTICE 'Could not enable extensions.pg_net: %', SQLERRM;
END $$;

-- ----------------------------------------------------------------------------
-- 3. Internal SQL Helpers (SMS, Phone, Formatting, URL Encoding)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.url_encode(p_input TEXT)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
    v_bytes BYTEA;
    v_byte INTEGER;
    v_out TEXT := '';
    i INTEGER;
BEGIN
    IF p_input IS NULL OR p_input = '' THEN
        RETURN '';
    END IF;
    v_bytes := convert_to(p_input, 'UTF8');
    FOR i IN 0 .. octet_length(v_bytes) - 1 LOOP
        v_byte := get_byte(v_bytes, i);
        IF (v_byte BETWEEN 48 AND 57)
           OR (v_byte BETWEEN 65 AND 90)
           OR (v_byte BETWEEN 97 AND 122)
           OR v_byte IN (45, 46, 95, 126) THEN
            v_out := v_out || chr(v_byte);
        ELSE
            v_out := v_out || '%' || upper(lpad(to_hex(v_byte), 2, '0'));
        END IF;
    END LOOP;
    RETURN v_out;
END;
$$;

CREATE OR REPLACE FUNCTION public.normalize_ghana_phone(p_input TEXT)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
    v_d TEXT;
BEGIN
    v_d := regexp_replace(COALESCE(p_input, ''), '\D', '', 'g');
    IF v_d ~ '^233\d{9}$' THEN
        RETURN v_d;
    END IF;
    IF v_d ~ '^0\d{9}$' THEN
        RETURN '233' || substr(v_d, 2);
    END IF;
    IF v_d ~ '^\d{9}$' THEN
        RETURN '233' || v_d;
    END IF;
    RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.mask_api_key(p_key TEXT)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
BEGIN
    IF COALESCE(p_key, '') = '' THEN
        RETURN '';
    END IF;
    IF length(p_key) <= 6 THEN
        RETURN '••••••';
    END IF;
    RETURN left(p_key, 3) || '••••••' || right(p_key, 4);
END;
$$;

CREATE OR REPLACE FUNCTION public.guardian_first_name(p_name TEXT)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
    v_clean TEXT := btrim(regexp_replace(COALESCE(p_name, ''), '[[:space:]]+', ' ', 'g'));
    v_part TEXT;
BEGIN
    IF v_clean = '' THEN
        RETURN '';
    END IF;
    v_part := split_part(v_clean, ' ', 1);
    WHILE length(v_clean) > length(v_part)
      AND lower(regexp_replace(v_part, '[^a-zA-Z]', '', 'g')) = ANY (
          ARRAY['mr', 'mrs', 'miss', 'ms', 'dr', 'prof', 'rev', 'sir', 'madam', 'pastor', 'mx']
      )
    LOOP
        v_clean := btrim(substr(v_clean, length(v_part) + 1));
        v_part := split_part(v_clean, ' ', 1);
    END LOOP;
    RETURN v_part;
END;
$$;

CREATE OR REPLACE FUNCTION public.render_sms_template(p_template TEXT, p_vars JSONB)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
    v_out TEXT := COALESCE(p_template, '');
    v_vars JSONB := COALESCE(p_vars, '{}'::jsonb);
    v_k TEXT;
    v_v TEXT;
BEGIN
    IF NOT (v_vars ? 'guardian_first_name') AND (v_vars ? 'guardian_name') THEN
        v_vars := jsonb_set(
            v_vars,
            '{guardian_first_name}',
            to_jsonb(public.guardian_first_name(v_vars->>'guardian_name'))
        );
    END IF;

    FOR v_k, v_v IN SELECT key, value FROM jsonb_each_text(v_vars) LOOP
        v_out := replace(v_out, '{' || v_k || '}', COALESCE(v_v, ''));
    END LOOP;
    RETURN v_out;
END;
$$;

CREATE OR REPLACE FUNCTION public.send_sms_via_db(
    p_phone TEXT,
    p_message TEXT,
    p_type TEXT,
    p_registration_id UUID DEFAULT NULL,
    p_competition_id UUID DEFAULT NULL,
    p_created_by UUID DEFAULT NULL,
    p_force BOOLEAN DEFAULT false
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_settings RECORD;
    v_payload JSONB;
    v_endpoint TEXT;
    v_has_sync_http BOOLEAN := false;
    v_http_schema TEXT := NULL;
    v_has_pg_net BOOLEAN := false;
    v_http_status INTEGER;
    v_http_body TEXT;
    v_resp_json JSONB;
    v_ok BOOLEAN := false;
    v_err_msg TEXT;
    v_req_id BIGINT;
    v_log_id UUID;
    v_provider TEXT;
BEGIN
    SELECT provider, sender_id, api_key, is_active
    INTO v_settings
    FROM public.sms_settings
    WHERE id = 1;

    v_provider := COALESCE(NULLIF(trim(v_settings.provider), ''), 'mnotify');

    IF NOT FOUND OR (NOT p_force AND NOT COALESCE(v_settings.is_active, false)) THEN
        RETURN jsonb_build_object(
            'ok', false,
            'skipped', true,
            'error', 'SMS sending is currently disabled.'
        );
    END IF;

    IF COALESCE(trim(v_settings.api_key), '') = '' THEN
        v_err_msg := 'SMS API key is not configured.';
        INSERT INTO public.sms_logs (
            registration_id, competition_id, type, phone, message, status,
            provider, provider_response, error_message, created_by
        ) VALUES (
            p_registration_id, p_competition_id, p_type, p_phone, p_message, 'failed',
            v_provider, NULL, v_err_msg, p_created_by
        ) RETURNING id INTO v_log_id;
        RETURN jsonb_build_object('ok', false, 'error', v_err_msg, 'log_id', v_log_id);
    END IF;

    IF COALESCE(trim(v_settings.sender_id), '') = '' THEN
        v_err_msg := 'SMS Sender ID is not configured.';
        INSERT INTO public.sms_logs (
            registration_id, competition_id, type, phone, message, status,
            provider, provider_response, error_message, created_by
        ) VALUES (
            p_registration_id, p_competition_id, p_type, p_phone, p_message, 'failed',
            v_provider, NULL, v_err_msg, p_created_by
        ) RETURNING id INTO v_log_id;
        RETURN jsonb_build_object('ok', false, 'error', v_err_msg, 'log_id', v_log_id);
    END IF;

    v_payload := jsonb_build_object(
        'recipient', jsonb_build_array(p_phone),
        'sender', trim(v_settings.sender_id),
        'message', p_message,
        'is_schedule', false,
        'schedule_date', ''
    );

    SELECT n.nspname INTO v_http_schema
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname IN ('extensions', 'public')
      AND p.proname = 'http_post'
      AND p.pronargs = 3
    ORDER BY (n.nspname = 'extensions') DESC
    LIMIT 1;
    v_has_sync_http := v_http_schema IS NOT NULL;

    SELECT EXISTS (
        SELECT 1
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'net' AND p.proname = 'http_post'
    ) INTO v_has_pg_net;

    IF v_has_sync_http THEN
        BEGIN
            v_endpoint := 'https://api.mnotify.com/api/sms/quick?key=' || public.url_encode(trim(v_settings.api_key));

            BEGIN
                EXECUTE format('SELECT %I.http_set_curlopt($1, $2)', v_http_schema)
                USING 'CURLOPT_TIMEOUT_MS', '12000';
            EXCEPTION WHEN OTHERS THEN
                NULL;
            END;

            EXECUTE format('SELECT status, content FROM %I.http_post($1::varchar, $2::varchar, $3::varchar)', v_http_schema)
            INTO v_http_status, v_http_body
            USING v_endpoint, v_payload::TEXT, 'application/json';

            BEGIN
                v_resp_json := v_http_body::jsonb;
            EXCEPTION WHEN OTHERS THEN
                v_resp_json := jsonb_build_object('rawStatus', v_http_status, 'rawBody', v_http_body);
            END;

            v_ok := COALESCE(v_http_status, 0) BETWEEN 200 AND 299
                AND (
                    lower(COALESCE(v_resp_json->>'status', '')) = 'success'
                    OR COALESCE(v_resp_json->>'code', '') = '2000'
                );

            v_err_msg := CASE
                WHEN v_ok THEN NULL
                ELSE COALESCE(
                    NULLIF(v_resp_json->>'message', ''),
                    NULLIF(v_resp_json->>'error', ''),
                    'Provider returned HTTP ' || COALESCE(v_http_status::TEXT, 'unknown')
                )
            END;

            INSERT INTO public.sms_logs (
                registration_id, competition_id, type, phone, message, status,
                provider, provider_response, error_message, created_by
            ) VALUES (
                p_registration_id, p_competition_id, p_type, p_phone, p_message,
                CASE WHEN v_ok THEN 'sent' ELSE 'failed' END,
                v_provider, v_resp_json, v_err_msg, p_created_by
            ) RETURNING id INTO v_log_id;

            RETURN jsonb_build_object(
                'ok', v_ok,
                'mode', 'http_sync',
                'error', v_err_msg,
                'log_id', v_log_id
            );
        EXCEPTION WHEN OTHERS THEN
            v_err_msg := SQLERRM;
            INSERT INTO public.sms_logs (
                registration_id, competition_id, type, phone, message, status,
                provider, provider_response, error_message, created_by
            ) VALUES (
                p_registration_id, p_competition_id, p_type, p_phone, p_message, 'failed',
                v_provider, NULL, v_err_msg, p_created_by
            ) RETURNING id INTO v_log_id;
            RETURN jsonb_build_object('ok', false, 'mode', 'http_sync', 'error', v_err_msg, 'log_id', v_log_id);
        END;
    ELSIF v_has_pg_net THEN
        BEGIN
            EXECUTE 'SELECT net.http_post(url := $1, body := $2, params := $3, headers := $4, timeout_milliseconds := $5)'
            INTO v_req_id
            USING
                'https://api.mnotify.com/api/sms/quick',
                v_payload,
                jsonb_build_object('key', trim(v_settings.api_key)),
                '{"Content-Type":"application/json"}'::jsonb,
                12000;

            INSERT INTO public.sms_logs (
                registration_id, competition_id, type, phone, message, status,
                provider, provider_response, error_message, created_by
            ) VALUES (
                p_registration_id, p_competition_id, p_type, p_phone, p_message, 'sent',
                v_provider,
                jsonb_build_object('mode', 'pg_net_async', 'pg_net_request_id', v_req_id, 'synced', false),
                NULL,
                p_created_by
            ) RETURNING id INTO v_log_id;

            RETURN jsonb_build_object(
                'ok', true,
                'mode', 'pg_net_async',
                'request_id', v_req_id,
                'log_id', v_log_id
            );
        EXCEPTION WHEN OTHERS THEN
            v_err_msg := SQLERRM;
            INSERT INTO public.sms_logs (
                registration_id, competition_id, type, phone, message, status,
                provider, provider_response, error_message, created_by
            ) VALUES (
                p_registration_id, p_competition_id, p_type, p_phone, p_message, 'failed',
                v_provider, NULL, v_err_msg, p_created_by
            ) RETURNING id INTO v_log_id;
            RETURN jsonb_build_object('ok', false, 'mode', 'pg_net_async', 'error', v_err_msg, 'log_id', v_log_id);
        END;
    ELSE
        v_err_msg := 'SMS HTTP extension is not enabled in database (enable "http" or "pg_net" in Supabase Database Extensions, or deploy Edge Functions).';
        INSERT INTO public.sms_logs (
            registration_id, competition_id, type, phone, message, status,
            provider, provider_response, error_message, created_by
        ) VALUES (
            p_registration_id, p_competition_id, p_type, p_phone, p_message, 'failed',
            v_provider, NULL, v_err_msg, p_created_by
        ) RETURNING id INTO v_log_id;
        RETURN jsonb_build_object(
            'ok', false,
            'no_http_extension', true,
            'error', v_err_msg,
            'log_id', v_log_id
        );
    END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.url_encode(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.mask_api_key(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.guardian_first_name(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.guardian_first_name(TEXT) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.render_sms_template(TEXT, JSONB) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.send_sms_via_db(TEXT, TEXT, TEXT, UUID, UUID, UUID, BOOLEAN) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.send_sms_via_db(TEXT, TEXT, TEXT, UUID, UUID, UUID, BOOLEAN) TO service_role;

REVOKE ALL ON FUNCTION public.normalize_ghana_phone(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.normalize_ghana_phone(TEXT) TO anon, authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 4. Admin SMS Settings & Delivery RPCs
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_get_sms_settings()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_row RECORD;
    v_key TEXT := '';
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    SELECT provider, sender_id, api_key, is_active, updated_at
    INTO v_row
    FROM public.sms_settings
    WHERE id = 1;

    v_key := COALESCE(v_row.api_key, '');

    RETURN jsonb_build_object(
        'settings', jsonb_build_object(
            'provider', COALESCE(NULLIF(v_row.provider, ''), 'mnotify'),
            'sender_id', COALESCE(v_row.sender_id, ''),
            'is_active', COALESCE(v_row.is_active, false),
            'api_key_set', v_key <> '',
            'api_key_masked', public.mask_api_key(v_key),
            'updated_at', v_row.updated_at
        )
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_update_sms_settings(
    p_provider TEXT DEFAULT 'mnotify',
    p_sender_id TEXT DEFAULT '',
    p_api_key TEXT DEFAULT NULL,
    p_is_active BOOLEAN DEFAULT false
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_provider TEXT := COALESCE(NULLIF(trim(p_provider), ''), 'mnotify');
    v_sender TEXT := COALESCE(trim(p_sender_id), '');
    v_existing_key TEXT := '';
    v_next_key TEXT;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    IF v_provider <> 'mnotify' THEN
        RAISE EXCEPTION 'Unsupported SMS provider.' USING ERRCODE = '22023';
    END IF;

    IF length(v_sender) > 11 THEN
        RAISE EXCEPTION 'Sender ID must be 11 characters or fewer.' USING ERRCODE = '22023';
    END IF;

    SELECT COALESCE(api_key, '') INTO v_existing_key
    FROM public.sms_settings
    WHERE id = 1;

    v_next_key := CASE
        WHEN p_api_key IS NOT NULL AND trim(p_api_key) <> '' THEN trim(p_api_key)
        ELSE v_existing_key
    END;

    IF COALESCE(p_is_active, false) AND (v_next_key = '' OR v_sender = '') THEN
        RAISE EXCEPTION 'Sender ID and API key are required before activating SMS sending.' USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.sms_settings (id, provider, sender_id, api_key, is_active, updated_by)
    VALUES (1, v_provider, v_sender, v_next_key, COALESCE(p_is_active, false), auth.uid())
    ON CONFLICT (id) DO UPDATE SET
        provider = EXCLUDED.provider,
        sender_id = EXCLUDED.sender_id,
        api_key = EXCLUDED.api_key,
        is_active = EXCLUDED.is_active,
        updated_by = auth.uid();

    RETURN jsonb_build_object('ok', true);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_sync_sms_logs()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_has_net_resp BOOLEAN;
    v_row RECORD;
    v_http RECORD;
    v_resp_json JSONB;
    v_ok BOOLEAN;
    v_err TEXT;
    v_updated INTEGER := 0;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    v_has_net_resp := to_regclass('net._http_response') IS NOT NULL;
    IF NOT v_has_net_resp THEN
        RETURN jsonb_build_object('ok', true, 'synced', 0);
    END IF;

    FOR v_row IN
        SELECT id, (provider_response->>'pg_net_request_id')::BIGINT AS req_id
        FROM public.sms_logs
        WHERE provider_response->>'mode' = 'pg_net_async'
          AND COALESCE(provider_response->>'synced', 'false') <> 'true'
          AND (provider_response->>'pg_net_request_id') ~ '^\d+$'
        ORDER BY created_at DESC
        LIMIT 50
    LOOP
        EXECUTE 'SELECT status_code, content, timed_out, error_msg FROM net._http_response WHERE id = $1'
        INTO v_http
        USING v_row.req_id;

        IF NOT FOUND THEN
            CONTINUE;
        END IF;

        IF COALESCE(v_http.timed_out, false) OR v_http.error_msg IS NOT NULL THEN
            v_ok := false;
            v_resp_json := jsonb_build_object('status_code', v_http.status_code, 'timed_out', v_http.timed_out, 'error_msg', v_http.error_msg);
            v_err := COALESCE(v_http.error_msg, 'SMS request timed out.');
        ELSE
            BEGIN
                v_resp_json := v_http.content::jsonb;
            EXCEPTION WHEN OTHERS THEN
                v_resp_json := jsonb_build_object('rawStatus', v_http.status_code, 'rawBody', v_http.content);
            END;

            v_ok := COALESCE(v_http.status_code, 0) BETWEEN 200 AND 299
                AND (
                    lower(COALESCE(v_resp_json->>'status', '')) = 'success'
                    OR COALESCE(v_resp_json->>'code', '') = '2000'
                );

            v_err := CASE
                WHEN v_ok THEN NULL
                ELSE COALESCE(
                    NULLIF(v_resp_json->>'message', ''),
                    NULLIF(v_resp_json->>'error', ''),
                    'Provider returned HTTP ' || COALESCE(v_http.status_code::TEXT, 'unknown')
                )
            END;
        END IF;

        UPDATE public.sms_logs
        SET
            status = CASE WHEN v_ok THEN 'sent' ELSE 'failed' END,
            provider_response = jsonb_build_object(
                'mode', 'pg_net_async',
                'pg_net_request_id', v_row.req_id,
                'synced', true,
                'http_status', v_http.status_code,
                'response', v_resp_json
            ),
            error_message = v_err
        WHERE id = v_row.id;

        v_updated := v_updated + 1;
    END LOOP;

    RETURN jsonb_build_object('ok', true, 'synced', v_updated);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_test_sms(p_phone TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_phone TEXT;
    v_res JSONB;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    v_phone := public.normalize_ghana_phone(p_phone);
    IF v_phone IS NULL THEN
        RAISE EXCEPTION 'Please enter a valid Ghana phone number.' USING ERRCODE = '22023';
    END IF;

    v_res := public.send_sms_via_db(
        v_phone,
        'Junior Genius Competition: This is a test SMS from your admin settings.',
        'test',
        NULL,
        NULL,
        auth.uid(),
        true
    );

    RETURN v_res;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_broadcast_sms(
    p_competition_id UUID,
    p_audience TEXT,
    p_message TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_comp RECORD;
    v_rec RECORD;
    v_msg_tpl TEXT := trim(COALESCE(p_message, ''));
    v_personalized TEXT;
    v_sms JSONB;
    v_total INTEGER := 0;
    v_sent INTEGER := 0;
    v_failed INTEGER := 0;
    v_last_err TEXT := NULL;
    v_no_http BOOLEAN := false;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    IF p_competition_id IS NULL OR v_msg_tpl = '' THEN
        RAISE EXCEPTION 'Competition and message are required.' USING ERRCODE = '22023';
    END IF;

    IF length(v_msg_tpl) > 480 THEN
        RAISE EXCEPTION 'Message must be 480 characters or fewer.' USING ERRCODE = '22023';
    END IF;

    IF p_audience NOT IN ('approved', 'pending', 'approved_pending', 'qualified', 'all') THEN
        RAISE EXCEPTION 'Invalid audience filter.' USING ERRCODE = '22023';
    END IF;

    SELECT id, name, event_date, venue
    INTO v_comp
    FROM public.competitions
    WHERE id = p_competition_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Competition not found.' USING ERRCODE = 'P0002';
    END IF;

    FOR v_rec IN
        SELECT id, reg_number, contestant_name, guardian_name, guardian_phone
        FROM public.registrations
        WHERE competition_id = p_competition_id
          AND (
              (p_audience = 'approved' AND status = 'approved')
              OR (p_audience = 'pending' AND status = 'pending_review')
              OR (p_audience = 'approved_pending' AND status IN ('approved', 'pending_review'))
              OR (p_audience = 'qualified' AND qualification_status = 'qualified')
              OR (p_audience = 'all')
          )
    LOOP
        v_total := v_total + 1;
        v_personalized := public.render_sms_template(v_msg_tpl, jsonb_build_object(
            'guardian_name', v_rec.guardian_name,
            'guardian_first_name', public.guardian_first_name(v_rec.guardian_name),
            'contestant_name', v_rec.contestant_name,
            'reg_number', v_rec.reg_number,
            'competition_name', v_comp.name,
            'event_date', to_char(v_comp.event_date, 'FMDD Mon YYYY'),
            'venue', COALESCE(NULLIF(v_comp.venue, ''), 'TBA')
        ));

        v_sms := public.send_sms_via_db(
            v_rec.guardian_phone,
            v_personalized,
            'reminder',
            v_rec.id,
            v_comp.id,
            auth.uid(),
            false
        );

        IF COALESCE((v_sms->>'ok')::BOOLEAN, false) THEN
            v_sent := v_sent + 1;
        ELSE
            v_failed := v_failed + 1;
            v_last_err := v_sms->>'error';
            IF COALESCE((v_sms->>'no_http_extension')::BOOLEAN, false) THEN
                v_no_http := true;
            END IF;
        END IF;
    END LOOP;

    IF v_total = 0 THEN
        RAISE EXCEPTION 'No matching recipients found for this audience.' USING ERRCODE = '22023';
    END IF;

    RETURN jsonb_build_object(
        'ok', true,
        'sent', v_sent,
        'failed', v_failed,
        'total', v_total,
        'no_http_extension', v_no_http,
        'error', v_last_err
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_review_registrations(
    p_registration_ids UUID[],
    p_action TEXT,
    p_send_sms BOOLEAN DEFAULT true,
    p_include_reason BOOLEAN DEFAULT false,
    p_reason TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_status TEXT;
    v_tpl_key TEXT;
    v_raw_tpl TEXT;
    v_rec RECORD;
    v_msg TEXT;
    v_sms JSONB;
    v_reason TEXT := NULLIF(trim(COALESCE(p_reason, '')), '');
    v_updated INTEGER := 0;
    v_sent INTEGER := 0;
    v_failed INTEGER := 0;
    v_sms_error TEXT := NULL;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    IF p_registration_ids IS NULL OR COALESCE(array_length(p_registration_ids, 1), 0) = 0 OR array_length(p_registration_ids, 1) > 500 THEN
        RAISE EXCEPTION 'Provide between 1 and 500 registration IDs.' USING ERRCODE = '22023';
    END IF;

    IF p_action NOT IN ('approve', 'reject') THEN
        RAISE EXCEPTION 'Action must be approve or reject.' USING ERRCODE = '22023';
    END IF;

    v_status := CASE WHEN p_action = 'approve' THEN 'approved' ELSE 'rejected' END;
    v_tpl_key := CASE WHEN p_action = 'approve' THEN 'approval' ELSE 'rejection' END;

    IF COALESCE(p_send_sms, false) THEN
        SELECT body INTO v_raw_tpl
        FROM public.sms_templates
        WHERE key = v_tpl_key;

        IF COALESCE(trim(v_raw_tpl), '') = '' THEN
            v_raw_tpl := CASE
                WHEN p_action = 'approve' THEN
                    'Congratulations {guardian_name}! {contestant_name} ({reg_number}) is approved. Download and print your registration form for stage day.'
                ELSE
                    'Dear {guardian_name}, registration {reg_number} for {contestant_name} was not approved for {competition_name}.'
            END;
        END IF;
    END IF;

    FOR v_rec IN
        UPDATE public.registrations r
        SET
            status = v_status,
            review_notes = v_reason,
            reviewed_by = auth.uid(),
            reviewed_at = now()
        FROM public.competitions c
        WHERE r.id = ANY(p_registration_ids)
          AND c.id = r.competition_id
        RETURNING
            r.id, r.reg_number, r.competition_id, r.contestant_name,
            r.guardian_name, r.guardian_phone, r.status, r.review_notes,
            c.name AS comp_name, c.event_date AS comp_event_date,
            c.venue AS comp_venue, c.fee_amount AS comp_fee_amount
    LOOP
        v_updated := v_updated + 1;

        IF COALESCE(p_send_sms, false) THEN
            v_msg := trim(public.render_sms_template(v_raw_tpl, jsonb_build_object(
                'guardian_name', v_rec.guardian_name,
                'contestant_name', v_rec.contestant_name,
                'reg_number', v_rec.reg_number,
                'competition_name', COALESCE(v_rec.comp_name, 'Junior Genius Competition'),
                'event_date', to_char(v_rec.comp_event_date, 'FMDD Mon YYYY'),
                'venue', COALESCE(NULLIF(v_rec.comp_venue, ''), 'TBA'),
                'fee_amount', COALESCE(v_rec.comp_fee_amount, 0),
                'reason', CASE WHEN COALESCE(p_include_reason, false) AND v_reason IS NOT NULL THEN v_reason ELSE '' END
            )));

            IF p_action = 'reject' AND COALESCE(p_include_reason, false) AND v_reason IS NOT NULL AND position('{reason}' IN v_raw_tpl) = 0 THEN
                v_msg := v_msg || ' Reason: ' || v_reason;
            END IF;

            v_sms := public.send_sms_via_db(
                v_rec.guardian_phone,
                v_msg,
                v_tpl_key,
                v_rec.id,
                v_rec.competition_id,
                auth.uid(),
                false
            );

            IF COALESCE((v_sms->>'ok')::BOOLEAN, false) THEN
                v_sent := v_sent + 1;
            ELSE
                v_failed := v_failed + 1;
                IF NOT COALESCE((v_sms->>'skipped')::BOOLEAN, false) THEN
                    v_sms_error := v_sms->>'error';
                END IF;
            END IF;
        END IF;
    END LOOP;

    IF v_updated = 0 THEN
        RAISE EXCEPTION 'No matching registration found.' USING ERRCODE = 'P0002';
    END IF;

    RETURN jsonb_build_object(
        'ok', true,
        'updated', v_updated,
        'sent', v_sent,
        'failed', v_failed,
        'sms_error', v_sms_error
    );
END;
$$;

-- ----------------------------------------------------------------------------
-- 5. Public Registration & Verification RPCs (work even without Edge Functions)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.submit_registration(
    p_competition_id UUID,
    p_contestant_name TEXT,
    p_dob DATE,
    p_gender TEXT DEFAULT NULL,
    p_grade_id UUID DEFAULT NULL,
    p_grade_label TEXT DEFAULT NULL,
    p_school_name TEXT DEFAULT NULL,
    p_guardian_name TEXT DEFAULT NULL,
    p_guardian_phone TEXT DEFAULT NULL,
    p_guardian_email TEXT DEFAULT NULL,
    p_address TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_comp RECORD;
    v_min_grade RECORD;
    v_max_grade RECORD;
    v_grade RECORD;
    v_phone TEXT;
    v_contestant TEXT := trim(COALESCE(p_contestant_name, ''));
    v_guardian TEXT := trim(COALESCE(p_guardian_name, ''));
    v_gender TEXT := NULLIF(trim(COALESCE(p_gender, '')), '');
    v_email TEXT := NULLIF(trim(COALESCE(p_guardian_email, '')), '');
    v_grade_label TEXT := NULLIF(trim(COALESCE(p_grade_label, '')), '');
    v_resolved_grade_id UUID := NULL;
    v_resolved_grade_label TEXT := v_grade_label;
    v_matched_grade TEXT := NULL;
    v_age INTEGER;
    v_reg_number TEXT;
    v_inserted RECORD;
    v_tpl RECORD;
    v_msg TEXT;
    v_sms JSONB := NULL;
BEGIN
    IF p_competition_id IS NULL OR v_contestant = '' OR p_dob IS NULL OR v_guardian = '' THEN
        RAISE EXCEPTION 'Please fill in all required registration fields.' USING ERRCODE = '22023';
    END IF;

    v_phone := public.normalize_ghana_phone(p_guardian_phone);
    IF v_phone IS NULL THEN
        RAISE EXCEPTION 'Please enter a valid Ghana phone number.' USING ERRCODE = '22023';
    END IF;

    IF v_gender IS NOT NULL AND v_gender NOT IN ('Male', 'Female') THEN
        RAISE EXCEPTION 'Invalid gender selection.' USING ERRCODE = '22023';
    END IF;

    IF v_email IS NOT NULL AND v_email !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' THEN
        RAISE EXCEPTION 'Please enter a valid guardian email address.' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_comp
    FROM public.competitions
    WHERE id = p_competition_id;

    IF NOT FOUND OR NOT v_comp.is_active THEN
        RAISE EXCEPTION 'This competition is not active.' USING ERRCODE = '22023';
    END IF;

    IF now() < v_comp.registration_opens_at OR now() > v_comp.registration_closes_at THEN
        RAISE EXCEPTION 'Registration is currently closed for this competition.' USING ERRCODE = '22023';
    END IF;

    IF p_dob > v_comp.event_date THEN
        RAISE EXCEPTION 'Date of birth cannot be after the competition event date.' USING ERRCODE = '22023';
    END IF;

    v_age := EXTRACT(YEAR FROM age(v_comp.event_date::timestamp, p_dob::timestamp))::INTEGER;

    IF v_comp.min_age IS NOT NULL AND v_age < v_comp.min_age THEN
        RAISE EXCEPTION 'Contestant does not meet the minimum age (%).' , v_comp.min_age USING ERRCODE = '22023';
    END IF;

    IF v_comp.max_age IS NOT NULL AND v_age > v_comp.max_age THEN
        RAISE EXCEPTION 'Contestant exceeds the maximum age (%).' , v_comp.max_age USING ERRCODE = '22023';
    END IF;

    IF COALESCE(array_length(v_comp.eligible_grades, 1), 0) > 0 THEN
        IF v_grade_label IS NULL THEN
            RAISE EXCEPTION 'Please select your child''s current grade.' USING ERRCODE = '22023';
        END IF;

        SELECT g INTO v_matched_grade
        FROM unnest(v_comp.eligible_grades) AS g
        WHERE lower(trim(g)) = lower(v_grade_label)
        LIMIT 1;

        IF v_matched_grade IS NULL THEN
            RAISE EXCEPTION 'Selected grade is not eligible. Allowed grades: %.', array_to_string(v_comp.eligible_grades, ', ') USING ERRCODE = '22023';
        END IF;

        v_resolved_grade_label := trim(v_matched_grade);
    ELSIF v_comp.min_grade_id IS NOT NULL OR v_comp.max_grade_id IS NOT NULL THEN
        IF p_grade_id IS NULL THEN
            RAISE EXCEPTION 'Please select a valid grade level.' USING ERRCODE = '22023';
        END IF;

        SELECT id, label, sort_order, is_active INTO v_grade
        FROM public.grade_levels
        WHERE id = p_grade_id;

        IF NOT FOUND OR NOT v_grade.is_active THEN
            RAISE EXCEPTION 'Selected grade level is invalid.' USING ERRCODE = '22023';
        END IF;

        IF v_comp.min_grade_id IS NOT NULL THEN
            SELECT label, sort_order INTO v_min_grade FROM public.grade_levels WHERE id = v_comp.min_grade_id;
            IF FOUND AND v_grade.sort_order < v_min_grade.sort_order THEN
                RAISE EXCEPTION 'Minimum eligible grade is %.', v_min_grade.label USING ERRCODE = '22023';
            END IF;
        END IF;

        IF v_comp.max_grade_id IS NOT NULL THEN
            SELECT label, sort_order INTO v_max_grade FROM public.grade_levels WHERE id = v_comp.max_grade_id;
            IF FOUND AND v_grade.sort_order > v_max_grade.sort_order THEN
                RAISE EXCEPTION 'Maximum eligible grade is %.', v_max_grade.label USING ERRCODE = '22023';
            END IF;
        END IF;

        v_resolved_grade_id := v_grade.id;
        v_resolved_grade_label := v_grade.label;
    END IF;

    v_reg_number := public.next_reg_number(EXTRACT(YEAR FROM v_comp.event_date)::INTEGER);

    INSERT INTO public.registrations (
        reg_number, competition_id, contestant_name, dob, gender,
        grade_id, grade_label, school_name, guardian_name, guardian_phone,
        guardian_email, address, status
    ) VALUES (
        v_reg_number,
        v_comp.id,
        v_contestant,
        p_dob,
        v_gender,
        v_resolved_grade_id,
        v_resolved_grade_label,
        NULLIF(trim(COALESCE(p_school_name, '')), ''),
        v_guardian,
        v_phone,
        v_email,
        NULLIF(trim(COALESCE(p_address, '')), ''),
        'pending_review'
    ) RETURNING id, reg_number, guardian_phone INTO v_inserted;

    SELECT body, is_enabled INTO v_tpl
    FROM public.sms_templates
    WHERE key = 'confirmation';

    IF FOUND AND COALESCE(v_tpl.is_enabled, false) AND COALESCE(trim(v_tpl.body), '') <> '' THEN
        v_msg := public.render_sms_template(v_tpl.body, jsonb_build_object(
            'guardian_name', v_guardian,
            'contestant_name', v_contestant,
            'reg_number', v_inserted.reg_number,
            'competition_name', v_comp.name,
            'event_date', to_char(v_comp.event_date, 'FMDD Mon YYYY'),
            'venue', COALESCE(NULLIF(v_comp.venue, ''), 'TBA'),
            'fee_amount', COALESCE(v_comp.fee_amount, 0)
        ));

        v_sms := public.send_sms_via_db(
            v_inserted.guardian_phone,
            v_msg,
            'confirmation',
            v_inserted.id,
            v_comp.id,
            NULL,
            false
        );
    END IF;

    RETURN jsonb_build_object(
        'reg_number', v_inserted.reg_number,
        'phone', v_inserted.guardian_phone,
        'sms', v_sms
    );
EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'This contestant appears to already be registered for this competition with that phone number.' USING ERRCODE = '23505';
END;
$$;

CREATE OR REPLACE FUNCTION public.verify_registration(
    p_reg_number TEXT,
    p_phone TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_reg_no TEXT := upper(trim(COALESCE(p_reg_number, '')));
    v_phone TEXT := public.normalize_ghana_phone(p_phone);
    v_result JSONB;
BEGIN
    IF v_reg_no = '' THEN
        RAISE EXCEPTION 'Please enter your registration number.' USING ERRCODE = '22023';
    END IF;

    IF v_phone IS NULL THEN
        RAISE EXCEPTION 'Please enter a valid guardian phone number.' USING ERRCODE = '22023';
    END IF;

    SELECT jsonb_build_object(
        'id', r.id,
        'reg_number', r.reg_number,
        'contestant_name', r.contestant_name,
        'dob', r.dob,
        'gender', r.gender,
        'school_name', r.school_name,
        'grade_label', r.grade_label,
        'guardian_name', r.guardian_name,
        'guardian_phone', r.guardian_phone,
        'guardian_email', r.guardian_email,
        'address', r.address,
        'status', r.status,
        'review_notes', r.review_notes,
        'created_at', r.created_at,
        'competition', jsonb_build_object(
            'id', c.id,
            'name', c.name,
            'event_date', c.event_date,
            'venue', c.venue,
            'fee_amount', c.fee_amount,
            'fee_note', c.fee_note
        ),
        'grade', CASE
            WHEN g.id IS NOT NULL THEN jsonb_build_object('id', g.id, 'label', g.label)
            ELSE NULL
        END
    ) INTO v_result
    FROM public.registrations r
    JOIN public.competitions c ON c.id = r.competition_id
    LEFT JOIN public.grade_levels g ON g.id = r.grade_id
    WHERE upper(trim(r.reg_number)) = v_reg_no
      AND r.guardian_phone = v_phone
    LIMIT 1;

    IF v_result IS NULL THEN
        RAISE EXCEPTION 'No registration found matching that registration number and phone number.' USING ERRCODE = 'P0002';
    END IF;

    RETURN jsonb_build_object('registration', v_result);
END;
$$;

-- ----------------------------------------------------------------------------
-- 6. Function Grants
-- ----------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.admin_get_sms_settings() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_get_sms_settings() TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.admin_update_sms_settings(TEXT, TEXT, TEXT, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_update_sms_settings(TEXT, TEXT, TEXT, BOOLEAN) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.admin_sync_sms_logs() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_sync_sms_logs() TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.admin_test_sms(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_test_sms(TEXT) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.admin_broadcast_sms(UUID, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_broadcast_sms(UUID, TEXT, TEXT) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.admin_review_registrations(UUID[], TEXT, BOOLEAN, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_review_registrations(UUID[], TEXT, BOOLEAN, BOOLEAN, TEXT) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.submit_registration(UUID, TEXT, DATE, TEXT, UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.submit_registration(UUID, TEXT, DATE, TEXT, UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT) TO anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.verify_registration(TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.verify_registration(TEXT, TEXT) TO anon, authenticated, service_role;

NOTIFY pgrst, 'reload schema';

-- ============================================================================
-- 003_stages_eligibility_and_grades.sql
-- Adds:
--   1. Strict unguessable Registration IDs (JGYY-XXXXXXXX via pgcrypto)
--   2. Expanded grade_levels catalog (KG, Grade 1-12, Primary 1-6, JHS 1-3, SHS 1-3)
--   3. Explicit eligibility_mode on competitions ('grade' | 'age' | 'grade_and_age' | 'open')
--   4. Multi-stage competition_stages table, competition_rules, & stage advancement tracking
--   5. Automatic registrant-to-grade linking, per-grade stats RPC, & SMS stage_advancement
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ----------------------------------------------------------------------------
-- 1. Strict, Unguessable Registration ID & Stage Pass Generators
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.random_code(p_len INTEGER DEFAULT 8)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
    v_alphabet CONSTANT TEXT := '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
    v_bytes BYTEA;
    v_out TEXT := '';
    i INTEGER;
BEGIN
    v_bytes := gen_random_bytes(GREATEST(p_len, 1));
    FOR i IN 0 .. p_len - 1 LOOP
        v_out := v_out || substr(v_alphabet, (get_byte(v_bytes, i) % 32) + 1, 1);
    END LOOP;
    RETURN v_out;
END;
$$;

CREATE OR REPLACE FUNCTION public.next_reg_number(p_year INTEGER)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
    v_yr TEXT := right(COALESCE(p_year, EXTRACT(YEAR FROM now())::INTEGER)::TEXT, 2);
    v_candidate TEXT;
    v_tries INTEGER := 0;
BEGIN
    LOOP
        v_tries := v_tries + 1;
        v_candidate := 'JG' || v_yr || '-' || public.random_code(8);
        EXIT WHEN NOT EXISTS (
            SELECT 1 FROM public.registrations WHERE reg_number = v_candidate
        );
        IF v_tries > 20 THEN
            RAISE EXCEPTION 'Could not generate a unique registration ID.';
        END IF;
    END LOOP;
    RETURN v_candidate;
END;
$$;

REVOKE ALL ON FUNCTION public.random_code(INTEGER) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.random_code(INTEGER) TO service_role;

REVOKE ALL ON FUNCTION public.next_reg_number(INTEGER) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.next_reg_number(INTEGER) TO service_role;

-- ----------------------------------------------------------------------------
-- 2. Expanded Grade Levels Catalog
-- ----------------------------------------------------------------------------
INSERT INTO public.grade_levels (label, sort_order, is_active) VALUES
    ('KG 1', -1, true),
    ('KG 2', 0, true),
    ('Primary 1', 1, true),
    ('Primary 2', 2, true),
    ('Primary 3', 3, true),
    ('Primary 4', 4, true),
    ('Primary 5', 5, true),
    ('Primary 6', 6, true),
    ('JHS 1', 7, true),
    ('JHS 2', 8, true),
    ('JHS 3', 9, true),
    ('SHS 1', 10, true),
    ('SHS 2', 11, true),
    ('SHS 3', 12, true),
    ('Grade 1', 101, true),
    ('Grade 2', 102, true),
    ('Grade 3', 103, true),
    ('Grade 4', 104, true),
    ('Grade 5', 105, true),
    ('Grade 6', 106, true),
    ('Grade 7', 107, true),
    ('Grade 8', 108, true),
    ('Grade 9', 109, true),
    ('Grade 10', 110, true),
    ('Grade 11', 111, true),
    ('Grade 12', 112, true)
ON CONFLICT (label) DO UPDATE SET
    sort_order = EXCLUDED.sort_order,
    is_active = true;

-- ----------------------------------------------------------------------------
-- 3. Competitions Eligibility Mode, Rules & Multi-Stage Columns
-- ----------------------------------------------------------------------------
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'competitions' AND column_name = 'eligibility_mode'
    ) THEN
        ALTER TABLE public.competitions
            ADD COLUMN eligibility_mode TEXT NOT NULL DEFAULT 'open'
            CHECK (eligibility_mode IN ('grade', 'age', 'grade_and_age', 'open'));

        UPDATE public.competitions
        SET eligibility_mode = CASE
            WHEN (COALESCE(array_length(eligible_grades, 1), 0) > 0 OR min_grade_id IS NOT NULL OR max_grade_id IS NOT NULL)
                 AND (min_age IS NOT NULL OR max_age IS NOT NULL) THEN 'grade_and_age'
            WHEN (COALESCE(array_length(eligible_grades, 1), 0) > 0 OR min_grade_id IS NOT NULL OR max_grade_id IS NOT NULL) THEN 'grade'
            WHEN (min_age IS NOT NULL OR max_age IS NOT NULL) THEN 'age'
            ELSE 'open'
        END;
    END IF;
END $$;

ALTER TABLE public.competitions
    ADD COLUMN IF NOT EXISTS has_stages BOOLEAN NOT NULL DEFAULT false;

ALTER TABLE public.competitions
    ADD COLUMN IF NOT EXISTS competition_rules TEXT;

-- ----------------------------------------------------------------------------
-- 4. Competition Stages Table
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.competition_stages (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    competition_id UUID NOT NULL REFERENCES public.competitions(id) ON DELETE CASCADE,
    stage_number INTEGER NOT NULL CHECK (stage_number >= 1),
    name TEXT NOT NULL,
    description TEXT,
    rules TEXT,
    fee_amount NUMERIC(10, 2) NOT NULL DEFAULT 0 CHECK (fee_amount >= 0),
    fee_note TEXT,
    event_date DATE,
    venue TEXT,
    registration_opens_at TIMESTAMPTZ,
    registration_closes_at TIMESTAMPTZ,
    is_active BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT uq_competition_stage_num UNIQUE (competition_id, stage_number),
    CONSTRAINT chk_stage_reg_window CHECK (
        registration_opens_at IS NULL
        OR registration_closes_at IS NULL
        OR registration_closes_at > registration_opens_at
    )
);

CREATE INDEX IF NOT EXISTS idx_comp_stages_comp_num
    ON public.competition_stages (competition_id, stage_number);

DROP TRIGGER IF EXISTS trg_competition_stages_updated_at ON public.competition_stages;
CREATE TRIGGER trg_competition_stages_updated_at
    BEFORE UPDATE ON public.competition_stages
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.competition_stages ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read stages of active competitions" ON public.competition_stages;
CREATE POLICY "Public read stages of active competitions"
    ON public.competition_stages FOR SELECT
    TO anon, authenticated
    USING (
        public.is_admin() OR EXISTS (
            SELECT 1 FROM public.competitions c
            WHERE c.id = competition_id AND c.is_active = true
        )
    );

DROP POLICY IF EXISTS "Admins manage competition stages" ON public.competition_stages;
CREATE POLICY "Admins manage competition stages"
    ON public.competition_stages FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

REVOKE ALL ON TABLE public.competition_stages FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.competition_stages TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.competition_stages TO authenticated;
GRANT ALL ON TABLE public.competition_stages TO service_role;

-- ----------------------------------------------------------------------------
-- 5. Registrations Stage, Qualification, & Nullable DOB Updates
-- ----------------------------------------------------------------------------
ALTER TABLE public.registrations
    ALTER COLUMN dob DROP NOT NULL;

ALTER TABLE public.registrations
    ADD COLUMN IF NOT EXISTS stage_id UUID REFERENCES public.competition_stages(id) ON DELETE RESTRICT;

ALTER TABLE public.registrations
    ADD COLUMN IF NOT EXISTS stage_number INTEGER NOT NULL DEFAULT 1;

ALTER TABLE public.registrations
    ADD COLUMN IF NOT EXISTS parent_registration_id UUID REFERENCES public.registrations(id) ON DELETE SET NULL;

ALTER TABLE public.registrations
    ADD COLUMN IF NOT EXISTS qualification_status TEXT NOT NULL DEFAULT 'not_reviewed'
    CHECK (qualification_status IN ('not_reviewed', 'qualified', 'not_qualified'));

ALTER TABLE public.registrations
    ADD COLUMN IF NOT EXISTS qualified_at TIMESTAMPTZ;

ALTER TABLE public.registrations
    ADD COLUMN IF NOT EXISTS qualified_by UUID REFERENCES public.admins(id) ON DELETE SET NULL;

ALTER TABLE public.registrations
    ADD COLUMN IF NOT EXISTS next_stage_pass TEXT UNIQUE;

-- Scope child duplicate protection per stage so qualifiers can register again for Stage 2, 3, etc.
DROP INDEX IF EXISTS public.idx_registrations_unique_child;
CREATE UNIQUE INDEX IF NOT EXISTS idx_registrations_unique_child_stage
    ON public.registrations (
        competition_id,
        stage_number,
        lower(trim(contestant_name)),
        COALESCE(dob, DATE '1900-01-01'),
        guardian_phone
    )
    WHERE status <> 'rejected';

CREATE UNIQUE INDEX IF NOT EXISTS idx_registrations_unique_parent_stage
    ON public.registrations (parent_registration_id, stage_number)
    WHERE parent_registration_id IS NOT NULL AND status <> 'rejected';

CREATE INDEX IF NOT EXISTS idx_registrations_stage_qual
    ON public.registrations (competition_id, stage_number, qualification_status);

CREATE INDEX IF NOT EXISTS idx_registrations_grade_comp
    ON public.registrations (competition_id, grade_id, grade_label);

-- ----------------------------------------------------------------------------
-- 6. Allow 'stage_advancement' in sms_logs & Seed Template
-- ----------------------------------------------------------------------------
DO $$
DECLARE
    v_con_name TEXT;
BEGIN
    SELECT c.conname INTO v_con_name
    FROM pg_constraint c
    JOIN pg_class t ON t.oid = c.conrelid
    JOIN pg_namespace n ON n.oid = t.relnamespace
    WHERE n.nspname = 'public'
      AND t.relname = 'sms_logs'
      AND c.contype = 'c'
      AND pg_get_constraintdef(c.oid) ILIKE '%confirmation%';

    IF v_con_name IS NOT NULL THEN
        EXECUTE format('ALTER TABLE public.sms_logs DROP CONSTRAINT %I', v_con_name);
    END IF;
END $$;

ALTER TABLE public.sms_logs
    DROP CONSTRAINT IF EXISTS sms_logs_type_check;

ALTER TABLE public.sms_logs
    ADD CONSTRAINT sms_logs_type_check
    CHECK (type IN ('confirmation', 'approval', 'rejection', 'reminder', 'stage_advancement', 'test'));

INSERT INTO public.sms_templates (key, body, is_enabled, description) VALUES
    (
        'stage_advancement',
        'Congratulations {guardian_first_name}! {contestant_name} ({reg_number}) has QUALIFIED for {next_stage_name} of {competition_name}. Fee: GHS {next_stage_fee}. Register with your Reg ID here: {next_stage_link}',
        true,
        'Sent when an admin marks a contestant qualified for the next stage'
    )
ON CONFLICT (key) DO NOTHING;

-- ----------------------------------------------------------------------------
-- 7. Internal Helper: Resolve or Create Normalized Grade Row
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.resolve_or_create_grade(p_label TEXT)
RETURNS TABLE(grade_id UUID, grade_label TEXT)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_clean TEXT := trim(COALESCE(p_label, ''));
    v_id UUID;
    v_label TEXT;
    v_next_sort INTEGER;
BEGIN
    IF v_clean = '' THEN
        RETURN;
    END IF;

    SELECT g.id, g.label INTO v_id, v_label
    FROM public.grade_levels g
    WHERE lower(trim(g.label)) = lower(v_clean)
    ORDER BY g.is_active DESC
    LIMIT 1;

    IF v_id IS NULL THEN
        SELECT COALESCE(MAX(sort_order), 200) + 1 INTO v_next_sort
        FROM public.grade_levels;

        INSERT INTO public.grade_levels (label, sort_order, is_active)
        VALUES (v_clean, v_next_sort, true)
        ON CONFLICT (label) DO UPDATE SET is_active = true
        RETURNING id, label INTO v_id, v_label;
    END IF;

    grade_id := v_id;
    grade_label := v_label;
    RETURN NEXT;
END;
$$;

REVOKE ALL ON FUNCTION public.resolve_or_create_grade(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.resolve_or_create_grade(TEXT) TO service_role;

-- ----------------------------------------------------------------------------
-- 8. Stage Pass / Strict Qualification Verification RPC (Public)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.verify_stage_access(
    p_competition_id UUID,
    p_stage_number INTEGER DEFAULT NULL,
    p_reg_number TEXT DEFAULT NULL,
    p_phone TEXT DEFAULT NULL,
    p_pass TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_pass TEXT := NULLIF(upper(trim(COALESCE(p_pass, ''))), '');
    v_reg_no TEXT := NULLIF(upper(trim(COALESCE(p_reg_number, ''))), '');
    v_phone TEXT := public.normalize_ghana_phone(p_phone);
    v_prev RECORD;
    v_comp RECORD;
    v_stage RECORD;
    v_target_stage INTEGER;
    v_opens TIMESTAMPTZ;
    v_closes TIMESTAMPTZ;
    v_existing_next TEXT;
BEGIN
    IF v_pass IS NOT NULL THEN
        SELECT r.*, g.label AS joined_grade_label
        INTO v_prev
        FROM public.registrations r
        LEFT JOIN public.grade_levels g ON g.id = r.grade_id
        WHERE r.next_stage_pass = v_pass
          AND (p_competition_id IS NULL OR r.competition_id = p_competition_id)
        LIMIT 1;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'This advancement pass is invalid, expired, or no longer active.' USING ERRCODE = 'P0002';
        END IF;
        v_target_stage := COALESCE(p_stage_number, v_prev.stage_number + 1);
    ELSE
        IF p_competition_id IS NULL OR p_stage_number IS NULL OR p_stage_number < 2 THEN
            RAISE EXCEPTION 'Select a valid competition stage (Stage 2 or higher).' USING ERRCODE = '22023';
        END IF;
        IF v_reg_no IS NULL THEN
            RAISE EXCEPTION 'Please enter your Registration ID.' USING ERRCODE = '22023';
        END IF;
        IF v_phone IS NULL THEN
            RAISE EXCEPTION 'Please enter the guardian phone number used in the previous stage.' USING ERRCODE = '22023';
        END IF;

        v_target_stage := p_stage_number;

        SELECT r.*, g.label AS joined_grade_label
        INTO v_prev
        FROM public.registrations r
        LEFT JOIN public.grade_levels g ON g.id = r.grade_id
        WHERE r.competition_id = p_competition_id
          AND r.stage_number = v_target_stage - 1
          AND upper(trim(r.reg_number)) = v_reg_no
          AND r.guardian_phone = v_phone
        LIMIT 1;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'No matching registration found for that Registration ID and guardian phone.' USING ERRCODE = 'P0002';
        END IF;
    END IF;

    IF v_prev.status = 'rejected' OR v_prev.qualification_status = 'not_qualified' THEN
        RAISE EXCEPTION 'This Registration ID did not qualify for the next stage and cannot be used for further stages in this competition.' USING ERRCODE = '42501';
    END IF;

    IF v_prev.qualification_status <> 'qualified' THEN
        RAISE EXCEPTION 'This Registration ID has not been approved/marked qualified for Stage % yet.', v_target_stage USING ERRCODE = '42501';
    END IF;

    SELECT * INTO v_comp
    FROM public.competitions
    WHERE id = v_prev.competition_id;

    IF NOT FOUND OR NOT v_comp.is_active THEN
        RAISE EXCEPTION 'This competition is currently inactive.' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_stage
    FROM public.competition_stages
    WHERE competition_id = v_comp.id
      AND stage_number = v_target_stage;

    IF NOT FOUND OR NOT v_stage.is_active THEN
        RAISE EXCEPTION 'Stage % is not currently open for registration.', v_target_stage USING ERRCODE = '22023';
    END IF;

    v_opens := COALESCE(v_stage.registration_opens_at, v_comp.registration_opens_at);
    v_closes := COALESCE(v_stage.registration_closes_at, v_comp.registration_closes_at);
    IF now() < v_opens OR now() > v_closes THEN
        RAISE EXCEPTION '% registration window is currently closed.', v_stage.name USING ERRCODE = '22023';
    END IF;

    SELECT reg_number INTO v_existing_next
    FROM public.registrations
    WHERE parent_registration_id = v_prev.id
      AND stage_number = v_target_stage
      AND status <> 'rejected'
    LIMIT 1;

    IF v_existing_next IS NOT NULL THEN
        RAISE EXCEPTION 'This contestant is already registered for % (Reg ID: %). Use Find Registration to view or download the slip.', v_stage.name, v_existing_next USING ERRCODE = '23505';
    END IF;

    RETURN jsonb_build_object(
        'ok', true,
        'competition_id', v_comp.id,
        'stage', jsonb_build_object(
            'id', v_stage.id,
            'stage_number', v_stage.stage_number,
            'name', v_stage.name,
            'description', v_stage.description,
            'rules', v_stage.rules,
            'fee_amount', v_stage.fee_amount,
            'fee_note', v_stage.fee_note,
            'event_date', v_stage.event_date,
            'venue', NULLIF(v_stage.venue, ''),
            'registration_opens_at', v_opens,
            'registration_closes_at', v_closes
        ),
        'previous_registration', jsonb_build_object(
            'id', v_prev.id,
            'reg_number', v_prev.reg_number,
            'stage_number', v_prev.stage_number,
            'contestant_name', v_prev.contestant_name,
            'dob', v_prev.dob,
            'gender', v_prev.gender,
            'grade_id', v_prev.grade_id,
            'grade_label', COALESCE(v_prev.grade_label, v_prev.joined_grade_label),
            'school_name', v_prev.school_name,
            'guardian_name', v_prev.guardian_name,
            'guardian_phone', v_prev.guardian_phone,
            'guardian_email', v_prev.guardian_email,
            'address', v_prev.address
        )
    );
END;
$$;

-- ----------------------------------------------------------------------------
-- 9. Updated submit_registration (Strict Grade/Age + Multi-Stage + Grade Linking)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.submit_registration(
    p_competition_id UUID,
    p_contestant_name TEXT,
    p_dob DATE DEFAULT NULL,
    p_gender TEXT DEFAULT NULL,
    p_grade_id UUID DEFAULT NULL,
    p_grade_label TEXT DEFAULT NULL,
    p_school_name TEXT DEFAULT NULL,
    p_guardian_name TEXT DEFAULT NULL,
    p_guardian_phone TEXT DEFAULT NULL,
    p_guardian_email TEXT DEFAULT NULL,
    p_address TEXT DEFAULT NULL,
    p_stage_number INTEGER DEFAULT 1,
    p_parent_reg_number TEXT DEFAULT NULL,
    p_stage_pass TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_comp RECORD;
    v_stage RECORD;
    v_prev RECORD;
    v_min_grade RECORD;
    v_max_grade RECORD;
    v_grade RECORD;
    v_linked RECORD;
    v_mode TEXT;
    v_phone TEXT;
    v_contestant TEXT := trim(COALESCE(p_contestant_name, ''));
    v_guardian TEXT := trim(COALESCE(p_guardian_name, ''));
    v_gender TEXT := NULLIF(trim(COALESCE(p_gender, '')), '');
    v_email TEXT := NULLIF(trim(COALESCE(p_guardian_email, '')), '');
    v_grade_label TEXT := NULLIF(trim(COALESCE(p_grade_label, '')), '');
    v_dob DATE := p_dob;
    v_resolved_grade_id UUID := p_grade_id;
    v_resolved_grade_label TEXT := v_grade_label;
    v_matched_grade TEXT := NULL;
    v_age INTEGER;
    v_target_stage INTEGER := GREATEST(COALESCE(p_stage_number, 1), 1);
    v_effective_stage_id UUID := NULL;
    v_effective_stage_name TEXT := NULL;
    v_effective_fee NUMERIC(10, 2);
    v_effective_event_date DATE;
    v_effective_venue TEXT;
    v_opens TIMESTAMPTZ;
    v_closes TIMESTAMPTZ;
    v_parent_reg_id UUID := NULL;
    v_pass TEXT := NULLIF(upper(trim(COALESCE(p_stage_pass, ''))), '');
    v_parent_reg_no TEXT := NULLIF(upper(trim(COALESCE(p_parent_reg_number, ''))), '');
    v_reg_number TEXT;
    v_inserted RECORD;
    v_tpl RECORD;
    v_msg TEXT;
    v_sms JSONB := NULL;
    v_reg_payload JSONB := NULL;
BEGIN
    IF p_competition_id IS NULL OR v_contestant = '' OR v_guardian = '' THEN
        RAISE EXCEPTION 'Please fill in all required registration fields.' USING ERRCODE = '22023';
    END IF;

    v_phone := public.normalize_ghana_phone(p_guardian_phone);
    IF v_phone IS NULL THEN
        RAISE EXCEPTION 'Please enter a valid Ghana phone number.' USING ERRCODE = '22023';
    END IF;

    IF v_gender IS NOT NULL AND v_gender NOT IN ('Male', 'Female') THEN
        RAISE EXCEPTION 'Invalid gender selection.' USING ERRCODE = '22023';
    END IF;

    IF v_email IS NOT NULL AND v_email !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' THEN
        RAISE EXCEPTION 'Please enter a valid guardian email address.' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_comp
    FROM public.competitions
    WHERE id = p_competition_id;

    IF NOT FOUND OR NOT v_comp.is_active THEN
        RAISE EXCEPTION 'This competition is not active.' USING ERRCODE = '22023';
    END IF;

    v_mode := COALESCE(v_comp.eligibility_mode, 'open');

    -- Check stage setup
    SELECT * INTO v_stage
    FROM public.competition_stages
    WHERE competition_id = v_comp.id
      AND stage_number = v_target_stage;

    IF COALESCE(v_comp.has_stages, false) THEN
        IF NOT FOUND OR NOT v_stage.is_active THEN
            RAISE EXCEPTION 'Stage % is not currently open for registration.', v_target_stage USING ERRCODE = '22023';
        END IF;
        v_effective_stage_id := v_stage.id;
        v_effective_stage_name := v_stage.name;
        v_effective_fee := COALESCE(v_stage.fee_amount, 0);
        v_effective_event_date := COALESCE(v_stage.event_date, v_comp.event_date);
        v_effective_venue := COALESCE(NULLIF(v_stage.venue, ''), v_comp.venue, 'TBA');
        v_opens := COALESCE(v_stage.registration_opens_at, v_comp.registration_opens_at);
        v_closes := COALESCE(v_stage.registration_closes_at, v_comp.registration_closes_at);
    ELSE
        IF v_target_stage > 1 THEN
            RAISE EXCEPTION 'This competition does not have Stage %.', v_target_stage USING ERRCODE = '22023';
        END IF;
        IF FOUND THEN
            v_effective_stage_id := v_stage.id;
            v_effective_stage_name := v_stage.name;
            v_effective_fee := COALESCE(v_stage.fee_amount, v_comp.fee_amount, 0);
            v_effective_event_date := COALESCE(v_stage.event_date, v_comp.event_date);
            v_effective_venue := COALESCE(NULLIF(v_stage.venue, ''), v_comp.venue, 'TBA');
            v_opens := COALESCE(v_stage.registration_opens_at, v_comp.registration_opens_at);
            v_closes := COALESCE(v_stage.registration_closes_at, v_comp.registration_closes_at);
        ELSE
            v_effective_fee := COALESCE(v_comp.fee_amount, 0);
            v_effective_event_date := v_comp.event_date;
            v_effective_venue := COALESCE(NULLIF(v_comp.venue, ''), 'TBA');
            v_opens := v_comp.registration_opens_at;
            v_closes := v_comp.registration_closes_at;
        END IF;
    END IF;

    IF now() < v_opens OR now() > v_closes THEN
        RAISE EXCEPTION 'Registration is currently closed for this competition stage.' USING ERRCODE = '22023';
    END IF;

    -- Stage 2+ requires strict qualification from previous stage
    IF v_target_stage > 1 THEN
        IF v_pass IS NOT NULL THEN
            SELECT * INTO v_prev
            FROM public.registrations
            WHERE competition_id = v_comp.id
              AND stage_number = v_target_stage - 1
              AND next_stage_pass = v_pass
            LIMIT 1;
        ELSIF v_parent_reg_no IS NOT NULL THEN
            SELECT * INTO v_prev
            FROM public.registrations
            WHERE competition_id = v_comp.id
              AND stage_number = v_target_stage - 1
              AND upper(trim(reg_number)) = v_parent_reg_no
              AND guardian_phone = v_phone
            LIMIT 1;
        ELSE
            RAISE EXCEPTION 'A verified Registration ID from Stage % is required to register for Stage %.', v_target_stage - 1, v_target_stage USING ERRCODE = '42501';
        END IF;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Invalid previous-stage Registration ID or phone number.' USING ERRCODE = 'P0002';
        END IF;

        IF v_prev.status = 'rejected' OR v_prev.qualification_status = 'not_qualified' THEN
            RAISE EXCEPTION 'This Registration ID did not qualify for Stage % and cannot be used again.', v_target_stage USING ERRCODE = '42501';
        END IF;

        IF v_prev.qualification_status <> 'qualified' THEN
            RAISE EXCEPTION 'Contestant has not been marked qualified for Stage % yet.', v_target_stage USING ERRCODE = '42501';
        END IF;

        v_parent_reg_id := v_prev.id;
        v_dob := COALESCE(v_dob, v_prev.dob);
        v_resolved_grade_id := COALESCE(v_resolved_grade_id, v_prev.grade_id);
        v_resolved_grade_label := COALESCE(v_resolved_grade_label, v_prev.grade_label);
    ELSE
        -- Stage 1: enforce configured eligibility_mode strictly
        IF v_mode IN ('age', 'grade_and_age') THEN
            IF v_dob IS NULL THEN
                RAISE EXCEPTION 'Date of birth is required to verify age eligibility.' USING ERRCODE = '22023';
            END IF;
            IF v_dob > v_effective_event_date THEN
                RAISE EXCEPTION 'Date of birth cannot be after the competition event date.' USING ERRCODE = '22023';
            END IF;
            v_age := EXTRACT(YEAR FROM age(v_effective_event_date::timestamp, v_dob::timestamp))::INTEGER;
            IF v_comp.min_age IS NOT NULL AND v_age < v_comp.min_age THEN
                RAISE EXCEPTION 'Contestant does not meet the minimum age (%).' , v_comp.min_age USING ERRCODE = '22023';
            END IF;
            IF v_comp.max_age IS NOT NULL AND v_age > v_comp.max_age THEN
                RAISE EXCEPTION 'Contestant exceeds the maximum age (%).' , v_comp.max_age USING ERRCODE = '22023';
            END IF;
        ELSIF v_dob IS NOT NULL AND v_dob > v_effective_event_date THEN
            RAISE EXCEPTION 'Date of birth cannot be after the competition event date.' USING ERRCODE = '22023';
        END IF;

        IF v_mode IN ('grade', 'grade_and_age') THEN
            IF COALESCE(array_length(v_comp.eligible_grades, 1), 0) > 0 THEN
                IF v_resolved_grade_label IS NULL AND v_resolved_grade_id IS NOT NULL THEN
                    SELECT label INTO v_resolved_grade_label FROM public.grade_levels WHERE id = v_resolved_grade_id;
                END IF;
                IF v_resolved_grade_label IS NULL THEN
                    RAISE EXCEPTION 'Please select your child''s current grade.' USING ERRCODE = '22023';
                END IF;

                SELECT g INTO v_matched_grade
                FROM unnest(v_comp.eligible_grades) AS g
                WHERE lower(trim(g)) = lower(trim(v_resolved_grade_label))
                LIMIT 1;

                IF v_matched_grade IS NULL THEN
                    RAISE EXCEPTION 'Not eligible: "%". Allowed grades: %.', v_resolved_grade_label, array_to_string(v_comp.eligible_grades, ', ') USING ERRCODE = '22023';
                END IF;
                v_resolved_grade_label := trim(v_matched_grade);
            ELSIF v_comp.min_grade_id IS NOT NULL OR v_comp.max_grade_id IS NOT NULL THEN
                IF v_resolved_grade_id IS NULL THEN
                    RAISE EXCEPTION 'Please select a valid grade level.' USING ERRCODE = '22023';
                END IF;
                SELECT id, label, sort_order, is_active INTO v_grade
                FROM public.grade_levels WHERE id = v_resolved_grade_id;
                IF NOT FOUND OR NOT v_grade.is_active THEN
                    RAISE EXCEPTION 'Selected grade level is invalid.' USING ERRCODE = '22023';
                END IF;
                IF v_comp.min_grade_id IS NOT NULL THEN
                    SELECT label, sort_order INTO v_min_grade FROM public.grade_levels WHERE id = v_comp.min_grade_id;
                    IF FOUND AND v_grade.sort_order < v_min_grade.sort_order THEN
                        RAISE EXCEPTION 'Minimum eligible grade is %.', v_min_grade.label USING ERRCODE = '22023';
                    END IF;
                END IF;
                IF v_comp.max_grade_id IS NOT NULL THEN
                    SELECT label, sort_order INTO v_max_grade FROM public.grade_levels WHERE id = v_comp.max_grade_id;
                    IF FOUND AND v_grade.sort_order > v_max_grade.sort_order THEN
                        RAISE EXCEPTION 'Maximum eligible grade is %.', v_max_grade.label USING ERRCODE = '22023';
                    END IF;
                END IF;
                v_resolved_grade_label := v_grade.label;
            END IF;
        END IF;
    END IF;

    -- Link grade_id cleanly in grade_levels whenever a grade label is known
    IF v_resolved_grade_label IS NOT NULL AND v_resolved_grade_id IS NULL THEN
        SELECT r.grade_id, r.grade_label INTO v_linked
        FROM public.resolve_or_create_grade(v_resolved_grade_label) AS r;
        IF FOUND THEN
            v_resolved_grade_id := v_linked.grade_id;
            v_resolved_grade_label := v_linked.grade_label;
        END IF;
    ELSIF v_resolved_grade_id IS NOT NULL AND v_resolved_grade_label IS NULL THEN
        SELECT label INTO v_resolved_grade_label FROM public.grade_levels WHERE id = v_resolved_grade_id;
    END IF;

    v_reg_number := public.next_reg_number(EXTRACT(YEAR FROM v_effective_event_date)::INTEGER);

    INSERT INTO public.registrations (
        reg_number, competition_id, stage_id, stage_number, parent_registration_id,
        contestant_name, dob, gender, grade_id, grade_label,
        school_name, guardian_name, guardian_phone, guardian_email, address, status
    ) VALUES (
        v_reg_number,
        v_comp.id,
        v_effective_stage_id,
        v_target_stage,
        v_parent_reg_id,
        v_contestant,
        v_dob,
        v_gender,
        v_resolved_grade_id,
        v_resolved_grade_label,
        NULLIF(trim(COALESCE(p_school_name, '')), ''),
        v_guardian,
        v_phone,
        v_email,
        NULLIF(trim(COALESCE(p_address, '')), ''),
        'pending_review'
    ) RETURNING id, reg_number, guardian_phone INTO v_inserted;

    SELECT body, is_enabled INTO v_tpl
    FROM public.sms_templates
    WHERE key = 'confirmation';

    IF FOUND AND COALESCE(v_tpl.is_enabled, false) AND COALESCE(trim(v_tpl.body), '') <> '' THEN
        v_msg := public.render_sms_template(v_tpl.body, jsonb_build_object(
            'guardian_name', v_guardian,
            'contestant_name', v_contestant,
            'reg_number', v_inserted.reg_number,
            'competition_name', CASE
                WHEN v_effective_stage_name IS NOT NULL THEN v_comp.name || ' (' || v_effective_stage_name || ')'
                ELSE v_comp.name
            END,
            'stage_name', COALESCE(v_effective_stage_name, 'Stage ' || v_target_stage::TEXT),
            'event_date', CASE
                WHEN COALESCE(v_comp.has_stages, false)
                    THEN COALESCE(to_char(v_stage.event_date, 'FMDD Mon YYYY'), 'TBA')
                ELSE to_char(v_effective_event_date, 'FMDD Mon YYYY')
            END,
            'venue', CASE
                WHEN COALESCE(v_comp.has_stages, false)
                    THEN COALESCE(NULLIF(v_stage.venue, ''), 'TBA')
                ELSE v_effective_venue
            END,
            'fee_amount', v_effective_fee
        ));

        v_sms := public.send_sms_via_db(
            v_inserted.guardian_phone,
            v_msg,
            'confirmation',
            v_inserted.id,
            v_comp.id,
            NULL,
            false
        );
    END IF;

    BEGIN
        v_reg_payload := (public.verify_registration(v_inserted.reg_number, v_inserted.guardian_phone))->'registration';
    EXCEPTION WHEN OTHERS THEN
        v_reg_payload := NULL;
    END;

    RETURN jsonb_build_object(
        'reg_number', v_inserted.reg_number,
        'phone', v_inserted.guardian_phone,
        'stage_number', v_target_stage,
        'stage_name', v_effective_stage_name,
        'fee_amount', v_effective_fee,
        'sms', v_sms,
        'registration', v_reg_payload
    );
EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'This contestant is already registered for this stage with that phone number.' USING ERRCODE = '23505';
END;
$$;

-- ----------------------------------------------------------------------------
-- 10. Updated verify_registration RPC (Stage, Qualification, Elimination Status)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.verify_registration(
    p_reg_number TEXT,
    p_phone TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_reg_no TEXT := upper(trim(COALESCE(p_reg_number, '')));
    v_phone TEXT := public.normalize_ghana_phone(p_phone);
    v_matched_id UUID;
    v_result JSONB;
    v_history JSONB := '[]'::jsonb;
BEGIN
    IF v_reg_no = '' THEN
        RAISE EXCEPTION 'Please enter your registration number.' USING ERRCODE = '22023';
    END IF;

    IF v_phone IS NULL THEN
        RAISE EXCEPTION 'Please enter a valid guardian phone number.' USING ERRCODE = '22023';
    END IF;

    SELECT r.id INTO v_matched_id
    FROM public.registrations r
    WHERE upper(trim(r.reg_number)) = v_reg_no
      AND r.guardian_phone = v_phone
    LIMIT 1;

    IF v_matched_id IS NULL THEN
        RAISE EXCEPTION 'No registration found matching that registration number and phone number.' USING ERRCODE = 'P0002';
    END IF;

    WITH RECURSIVE up_chain AS (
        SELECT id, parent_registration_id
        FROM public.registrations
        WHERE id = v_matched_id
        UNION ALL
        SELECT p.id, p.parent_registration_id
        FROM public.registrations p
        JOIN up_chain u ON u.parent_registration_id = p.id
    ),
    root_row AS (
        SELECT id FROM up_chain WHERE parent_registration_id IS NULL LIMIT 1
    ),
    down_chain AS (
        SELECT reg.* FROM public.registrations reg, root_row WHERE reg.id = root_row.id
        UNION ALL
        SELECT c.* FROM public.registrations c
        JOIN down_chain d ON c.parent_registration_id = d.id
    )
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
        'id', d.id,
        'reg_number', d.reg_number,
        'stage_number', d.stage_number,
        'stage_name', COALESCE(cs.name, 'Stage ' || d.stage_number::TEXT),
        'fee_amount', COALESCE(cs.fee_amount, c.fee_amount),
        'event_date', cs.event_date,
        'venue', NULLIF(cs.venue, ''),
        'status', d.status,
        'qualification_status', d.qualification_status,
        'next_stage_pass', CASE WHEN d.qualification_status = 'qualified' THEN d.next_stage_pass ELSE NULL END,
        'created_at', d.created_at
    ) ORDER BY d.stage_number ASC, d.created_at ASC), '[]'::jsonb)
    INTO v_history
    FROM down_chain d
    JOIN public.competitions c ON c.id = d.competition_id
    LEFT JOIN public.competition_stages cs
        ON (d.stage_id IS NOT NULL AND cs.id = d.stage_id)
        OR (d.stage_id IS NULL AND cs.competition_id = d.competition_id AND cs.stage_number = d.stage_number);

    SELECT jsonb_build_object(
        'id', r.id,
        'reg_number', r.reg_number,
        'contestant_name', r.contestant_name,
        'dob', r.dob,
        'gender', r.gender,
        'school_name', r.school_name,
        'grade_label', r.grade_label,
        'guardian_name', r.guardian_name,
        'guardian_phone', r.guardian_phone,
        'guardian_email', r.guardian_email,
        'address', r.address,
        'status', r.status,
        'review_notes', r.review_notes,
        'stage_id', r.stage_id,
        'stage_number', r.stage_number,
        'parent_reg_number', pr.reg_number,
        'qualification_status', r.qualification_status,
        'is_eliminated', (r.status = 'rejected' OR r.qualification_status = 'not_qualified'),
        'next_stage_pass', CASE WHEN r.qualification_status = 'qualified' THEN r.next_stage_pass ELSE NULL END,
        'stage_history', v_history,
        'created_at', r.created_at,
        'competition', jsonb_build_object(
            'id', c.id,
            'name', c.name,
            'has_stages', COALESCE(c.has_stages, false),
            'competition_rules', c.competition_rules,
            'event_date', c.event_date,
            'venue', c.venue,
            'fee_amount', COALESCE(cs.fee_amount, c.fee_amount),
            'fee_note', COALESCE(NULLIF(cs.fee_note, ''), c.fee_note)
        ),
        'stage', CASE
            WHEN cs.id IS NOT NULL THEN jsonb_build_object(
                'id', cs.id,
                'stage_number', cs.stage_number,
                'name', cs.name,
                'fee_amount', cs.fee_amount,
                'fee_note', cs.fee_note,
                'event_date', cs.event_date,
                'venue', NULLIF(cs.venue, ''),
                'rules', cs.rules
            )
            ELSE NULL
        END,
        'next_stage', CASE
            WHEN r.qualification_status = 'qualified' AND ns.id IS NOT NULL AND ns.is_active THEN jsonb_build_object(
                'id', ns.id,
                'stage_number', ns.stage_number,
                'name', ns.name,
                'fee_amount', ns.fee_amount,
                'event_date', ns.event_date,
                'venue', NULLIF(ns.venue, ''),
                'already_registered', EXISTS (
                    SELECT 1 FROM public.registrations nr
                    WHERE nr.parent_registration_id = r.id
                      AND nr.stage_number = ns.stage_number
                      AND nr.status <> 'rejected'
                )
            )
            ELSE NULL
        END,
        'grade', CASE
            WHEN g.id IS NOT NULL THEN jsonb_build_object('id', g.id, 'label', g.label)
            ELSE NULL
        END
    ) INTO v_result
    FROM public.registrations r
    JOIN public.competitions c ON c.id = r.competition_id
    LEFT JOIN public.registrations pr ON pr.id = r.parent_registration_id
    LEFT JOIN public.competition_stages cs
        ON (r.stage_id IS NOT NULL AND cs.id = r.stage_id)
        OR (r.stage_id IS NULL AND cs.competition_id = r.competition_id AND cs.stage_number = r.stage_number)
    LEFT JOIN public.competition_stages ns
        ON ns.competition_id = r.competition_id AND ns.stage_number = r.stage_number + 1
    LEFT JOIN public.grade_levels g ON g.id = r.grade_id
    WHERE r.id = v_matched_id;

    RETURN jsonb_build_object('registration', v_result);
END;
$$;

-- ----------------------------------------------------------------------------
-- 11. Admin Qualification, Elimination & Per-Grade Stats RPCs
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_qualify_registrations(
    p_registration_ids UUID[],
    p_qualification_status TEXT,
    p_send_sms BOOLEAN DEFAULT true,
    p_site_url TEXT DEFAULT 'https://junior-genius-competition.vercel.app'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
    v_rec RECORD;
    v_next RECORD;
    v_raw_tpl TEXT;
    v_msg TEXT;
    v_link TEXT;
    v_base_url TEXT := rtrim(COALESCE(NULLIF(trim(p_site_url), ''), 'https://junior-genius-competition.vercel.app'), '/');
    v_pass TEXT;
    v_sms JSONB;
    v_updated INTEGER := 0;
    v_sent INTEGER := 0;
    v_failed INTEGER := 0;
    v_missing_next INTEGER := 0;
    v_sms_error TEXT := NULL;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    IF p_registration_ids IS NULL OR COALESCE(array_length(p_registration_ids, 1), 0) = 0 OR array_length(p_registration_ids, 1) > 500 THEN
        RAISE EXCEPTION 'Provide between 1 and 500 registration IDs.' USING ERRCODE = '22023';
    END IF;

    IF p_qualification_status NOT IN ('qualified', 'not_qualified', 'not_reviewed') THEN
        RAISE EXCEPTION 'Invalid qualification status.' USING ERRCODE = '22023';
    END IF;

    IF COALESCE(p_send_sms, false) AND p_qualification_status = 'qualified' THEN
        SELECT body INTO v_raw_tpl
        FROM public.sms_templates
        WHERE key = 'stage_advancement';

        IF COALESCE(trim(v_raw_tpl), '') = '' THEN
            v_raw_tpl := 'Congratulations {guardian_first_name}! {contestant_name} ({reg_number}) has QUALIFIED for {next_stage_name} of {competition_name}. Fee: GHS {next_stage_fee}. Register with your Reg ID here: {next_stage_link}';
        END IF;
    END IF;

    FOR v_rec IN
        SELECT
            r.id, r.reg_number, r.competition_id, r.stage_number, r.contestant_name,
            r.guardian_name, r.guardian_phone, r.next_stage_pass,
            c.name AS comp_name,
            COALESCE(cs.name, 'Stage ' || r.stage_number::TEXT) AS cur_stage_name
        FROM public.registrations r
        JOIN public.competitions c ON c.id = r.competition_id
        LEFT JOIN public.competition_stages cs ON cs.id = r.stage_id
        WHERE r.id = ANY(p_registration_ids)
        ORDER BY r.reg_number ASC
    LOOP
        IF p_qualification_status = 'qualified' THEN
            v_pass := COALESCE(v_rec.next_stage_pass, public.random_code(10));
            UPDATE public.registrations
            SET
                qualification_status = 'qualified',
                next_stage_pass = v_pass,
                qualified_at = now(),
                qualified_by = auth.uid()
            WHERE id = v_rec.id;
        ELSE
            UPDATE public.registrations
            SET
                qualification_status = p_qualification_status,
                next_stage_pass = NULL,
                qualified_at = CASE WHEN p_qualification_status = 'not_reviewed' THEN NULL ELSE now() END,
                qualified_by = CASE WHEN p_qualification_status = 'not_reviewed' THEN NULL ELSE auth.uid() END
            WHERE id = v_rec.id;
        END IF;

        v_updated := v_updated + 1;

        IF COALESCE(p_send_sms, false) AND p_qualification_status = 'qualified' THEN
            SELECT * INTO v_next
            FROM public.competition_stages
            WHERE competition_id = v_rec.competition_id
              AND stage_number = v_rec.stage_number + 1;

            IF NOT FOUND THEN
                v_missing_next := v_missing_next + 1;
                CONTINUE;
            END IF;

            v_link := v_base_url || '/register.html?pass=' || v_pass;
            v_msg := public.render_sms_template(v_raw_tpl, jsonb_build_object(
                'guardian_name', v_rec.guardian_name,
                'guardian_first_name', public.guardian_first_name(v_rec.guardian_name),
                'contestant_name', v_rec.contestant_name,
                'reg_number', v_rec.reg_number,
                'competition_name', v_rec.comp_name,
                'stage_name', v_rec.cur_stage_name,
                'next_stage_name', v_next.name,
                'next_stage_fee', COALESCE(v_next.fee_amount, 0),
                'next_stage_link', v_link
            ));

            v_sms := public.send_sms_via_db(
                v_rec.guardian_phone,
                v_msg,
                'stage_advancement',
                v_rec.id,
                v_rec.competition_id,
                auth.uid(),
                false
            );

            IF COALESCE((v_sms->>'ok')::BOOLEAN, false) THEN
                v_sent := v_sent + 1;
            ELSE
                v_failed := v_failed + 1;
                IF NOT COALESCE((v_sms->>'skipped')::BOOLEAN, false) THEN
                    v_sms_error := v_sms->>'error';
                END IF;
            END IF;
        END IF;
    END LOOP;

    IF v_updated = 0 THEN
        RAISE EXCEPTION 'No matching registration found.' USING ERRCODE = 'P0002';
    END IF;

    RETURN jsonb_build_object(
        'ok', true,
        'updated', v_updated,
        'sent', v_sent,
        'failed', v_failed,
        'missing_next_stage', v_missing_next,
        'sms_error', v_sms_error
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_finalize_stage_elimination(
    p_competition_id UUID,
    p_stage_number INTEGER
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_closed INTEGER := 0;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    UPDATE public.registrations
    SET
        qualification_status = 'not_qualified',
        next_stage_pass = NULL,
        qualified_at = now(),
        qualified_by = auth.uid()
    WHERE competition_id = p_competition_id
      AND stage_number = p_stage_number
      AND qualification_status = 'not_reviewed';

    GET DIAGNOSTICS v_closed = ROW_COUNT;

    RETURN jsonb_build_object('ok', true, 'deactivated', v_closed);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_competition_grade_stats(
    p_competition_id UUID,
    p_stage_number INTEGER DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_rows JSONB;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(jsonb_agg(row_to_json(t)::jsonb ORDER BY t.sort_ord, t.grade_label), '[]'::jsonb)
    INTO v_rows
    FROM (
        SELECT
            COALESCE(NULLIF(trim(r.grade_label), ''), g.label, 'Unspecified') AS grade_label,
            MIN(g.id::TEXT)::UUID AS grade_id,
            MIN(COALESCE(g.sort_order, 999999)) AS sort_ord,
            COUNT(*)::INTEGER AS total_count,
            COUNT(*) FILTER (WHERE r.status = 'approved')::INTEGER AS approved_count,
            COUNT(*) FILTER (WHERE r.status = 'pending_review')::INTEGER AS pending_count,
            COUNT(*) FILTER (WHERE r.status = 'rejected')::INTEGER AS rejected_count,
            COUNT(*) FILTER (WHERE r.qualification_status = 'qualified')::INTEGER AS qualified_count
        FROM public.registrations r
        LEFT JOIN public.grade_levels g ON g.id = r.grade_id
        WHERE r.competition_id = p_competition_id
          AND (p_stage_number IS NULL OR r.stage_number = p_stage_number)
        GROUP BY COALESCE(NULLIF(trim(r.grade_label), ''), g.label, 'Unspecified')
    ) t;

    RETURN jsonb_build_object('grades', v_rows);
END;
$$;

-- Make admin_review_registrations stage-aware for date, venue, fee & stage name
CREATE OR REPLACE FUNCTION public.admin_review_registrations(
    p_registration_ids UUID[],
    p_action TEXT,
    p_send_sms BOOLEAN DEFAULT true,
    p_include_reason BOOLEAN DEFAULT false,
    p_reason TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_status TEXT;
    v_tpl_key TEXT;
    v_raw_tpl TEXT;
    v_rec RECORD;
    v_msg TEXT;
    v_sms JSONB;
    v_reason TEXT := NULLIF(trim(COALESCE(p_reason, '')), '');
    v_updated INTEGER := 0;
    v_sent INTEGER := 0;
    v_failed INTEGER := 0;
    v_sms_error TEXT := NULL;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    IF p_registration_ids IS NULL OR COALESCE(array_length(p_registration_ids, 1), 0) = 0 OR array_length(p_registration_ids, 1) > 500 THEN
        RAISE EXCEPTION 'Provide between 1 and 500 registration IDs.' USING ERRCODE = '22023';
    END IF;

    IF p_action NOT IN ('approve', 'reject') THEN
        RAISE EXCEPTION 'Action must be approve or reject.' USING ERRCODE = '22023';
    END IF;

    v_status := CASE WHEN p_action = 'approve' THEN 'approved' ELSE 'rejected' END;
    v_tpl_key := CASE WHEN p_action = 'approve' THEN 'approval' ELSE 'rejection' END;

    IF COALESCE(p_send_sms, false) THEN
        SELECT body INTO v_raw_tpl FROM public.sms_templates WHERE key = v_tpl_key;
        IF COALESCE(trim(v_raw_tpl), '') = '' THEN
            v_raw_tpl := CASE
                WHEN p_action = 'approve' THEN
                    'Congratulations {guardian_name}! {contestant_name} ({reg_number}) is approved. Download and print your registration form for stage day.'
                ELSE
                    'Dear {guardian_name}, registration {reg_number} for {contestant_name} was not approved for {competition_name}.'
            END;
        END IF;
    END IF;

    FOR v_rec IN
        WITH upd AS (
            UPDATE public.registrations
            SET
                status = v_status,
                review_notes = v_reason,
                reviewed_by = auth.uid(),
                reviewed_at = now()
            WHERE id = ANY(p_registration_ids)
            RETURNING
                id, reg_number, competition_id, stage_id, stage_number, contestant_name,
                guardian_name, guardian_phone, status, review_notes
        )
        SELECT
            r.id, r.reg_number, r.competition_id, r.stage_number, r.contestant_name,
            r.guardian_name, r.guardian_phone, r.status, r.review_notes,
            c.name AS comp_name,
            cs.name AS stage_name,
            CASE WHEN COALESCE(c.has_stages, false) THEN cs.event_date ELSE c.event_date END AS comp_event_date,
            CASE WHEN COALESCE(c.has_stages, false) THEN NULLIF(cs.venue, '') ELSE c.venue END AS comp_venue,
            COALESCE(cs.fee_amount, c.fee_amount) AS comp_fee_amount
        FROM upd r
        JOIN public.competitions c ON c.id = r.competition_id
        LEFT JOIN public.competition_stages cs
            ON (r.stage_id IS NOT NULL AND cs.id = r.stage_id)
            OR (r.stage_id IS NULL AND cs.competition_id = c.id AND cs.stage_number = r.stage_number)
    LOOP
        v_updated := v_updated + 1;

        IF COALESCE(p_send_sms, false) THEN
            v_msg := trim(public.render_sms_template(v_raw_tpl, jsonb_build_object(
                'guardian_name', v_rec.guardian_name,
                'contestant_name', v_rec.contestant_name,
                'reg_number', v_rec.reg_number,
                'competition_name', CASE
                    WHEN v_rec.stage_name IS NOT NULL THEN COALESCE(v_rec.comp_name, 'Junior Genius Competition') || ' (' || v_rec.stage_name || ')'
                    ELSE COALESCE(v_rec.comp_name, 'Junior Genius Competition')
                END,
                'stage_name', COALESCE(v_rec.stage_name, 'Stage ' || v_rec.stage_number::TEXT),
                'event_date', COALESCE(to_char(v_rec.comp_event_date, 'FMDD Mon YYYY'), 'TBA'),
                'venue', COALESCE(NULLIF(v_rec.comp_venue, ''), 'TBA'),
                'fee_amount', COALESCE(v_rec.comp_fee_amount, 0),
                'reason', CASE WHEN COALESCE(p_include_reason, false) AND v_reason IS NOT NULL THEN v_reason ELSE '' END
            )));

            IF p_action = 'reject' AND COALESCE(p_include_reason, false) AND v_reason IS NOT NULL AND position('{reason}' IN v_raw_tpl) = 0 THEN
                v_msg := v_msg || ' Reason: ' || v_reason;
            END IF;

            v_sms := public.send_sms_via_db(
                v_rec.guardian_phone, v_msg, v_tpl_key,
                v_rec.id, v_rec.competition_id, auth.uid(), false
            );

            IF COALESCE((v_sms->>'ok')::BOOLEAN, false) THEN
                v_sent := v_sent + 1;
            ELSE
                v_failed := v_failed + 1;
                IF NOT COALESCE((v_sms->>'skipped')::BOOLEAN, false) THEN
                    v_sms_error := v_sms->>'error';
                END IF;
            END IF;
        END IF;
    END LOOP;

    IF v_updated = 0 THEN
        RAISE EXCEPTION 'No matching registration found.' USING ERRCODE = 'P0002';
    END IF;

    RETURN jsonb_build_object(
        'ok', true, 'updated', v_updated, 'sent', v_sent, 'failed', v_failed, 'sms_error', v_sms_error
    );
END;
$$;

-- ----------------------------------------------------------------------------
-- 12. Grants for New/Updated RPCs
-- ----------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.verify_stage_access(UUID, INTEGER, TEXT, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.verify_stage_access(UUID, INTEGER, TEXT, TEXT, TEXT) TO anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.submit_registration(UUID, TEXT, DATE, TEXT, UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, INTEGER, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.submit_registration(UUID, TEXT, DATE, TEXT, UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT, INTEGER, TEXT, TEXT) TO anon, authenticated, service_role;

-- Drop older 11-arg overload from 002 so PostgREST resolves cleanly without signature ambiguity
DROP FUNCTION IF EXISTS public.submit_registration(UUID, TEXT, DATE, TEXT, UUID, TEXT, TEXT, TEXT, TEXT, TEXT, TEXT);

REVOKE ALL ON FUNCTION public.admin_qualify_registrations(UUID[], TEXT, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_qualify_registrations(UUID[], TEXT, BOOLEAN, TEXT) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.admin_finalize_stage_elimination(UUID, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_finalize_stage_elimination(UUID, INTEGER) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.admin_competition_grade_stats(UUID, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_competition_grade_stats(UUID, INTEGER) TO authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 13. Safe Admin Competition Delete RPC (handles registrations & cascades)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_delete_competition(
    p_competition_id UUID,
    p_delete_registrations BOOLEAN DEFAULT false
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_comp RECORD;
    v_reg_count INTEGER := 0;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    SELECT id, name, flyer_url INTO v_comp
    FROM public.competitions
    WHERE id = p_competition_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Competition not found.' USING ERRCODE = 'P0002';
    END IF;

    SELECT count(*)::INTEGER INTO v_reg_count
    FROM public.registrations
    WHERE competition_id = p_competition_id;

    IF v_reg_count > 0 AND NOT COALESCE(p_delete_registrations, false) THEN
        RAISE EXCEPTION 'This competition has % registration(s). Confirm deletion with registrations to proceed.', v_reg_count USING ERRCODE = '23503';
    END IF;

    IF v_reg_count > 0 THEN
        DELETE FROM public.registrations
        WHERE competition_id = p_competition_id;
    END IF;

    DELETE FROM public.competitions
    WHERE id = p_competition_id;

    RETURN jsonb_build_object(
        'ok', true,
        'deleted_registrations', v_reg_count,
        'flyer_url', v_comp.flyer_url
    );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_delete_competition(UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_delete_competition(UUID, BOOLEAN) TO authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 14. Atomic Admin Stage Builder RPC (set stage count, add, reorder, remove)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_save_competition_stages(
    p_competition_id UUID,
    p_has_stages BOOLEAN,
    p_stages JSONB DEFAULT '[]'::jsonb
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_stages JSONB := COALESCE(p_stages, '[]'::jsonb);
    v_len INTEGER := 0;
    v_keep_ids UUID[] := '{}';
    v_old RECORD;
    v_reg_cnt INTEGER := 0;
    v_idx INTEGER;
    v_item JSONB;
    v_stage_id UUID;
    v_num INTEGER;
    v_name TEXT;
    v_fee NUMERIC;
    v_fee_note TEXT;
    v_event_date DATE;
    v_venue TEXT;
    v_opens TIMESTAMPTZ;
    v_closes TIMESTAMPTZ;
    v_rules TEXT;
    v_active BOOLEAN;
    v_stage1_fee NUMERIC := NULL;
    v_stage1_note TEXT := NULL;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    PERFORM 1 FROM public.competitions WHERE id = p_competition_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Competition not found.' USING ERRCODE = 'P0002';
    END IF;

    IF jsonb_typeof(v_stages) <> 'array' THEN
        RAISE EXCEPTION 'Invalid stages payload.' USING ERRCODE = '22023';
    END IF;

    v_len := jsonb_array_length(v_stages);

    IF NOT COALESCE(p_has_stages, false) OR v_len = 0 THEN
        FOR v_old IN
            SELECT id, stage_number, name
            FROM public.competition_stages
            WHERE competition_id = p_competition_id
            ORDER BY stage_number
        LOOP
            SELECT count(*)::INTEGER INTO v_reg_cnt
            FROM public.registrations
            WHERE stage_id = v_old.id
               OR (competition_id = p_competition_id AND stage_number = v_old.stage_number);

            IF v_reg_cnt > 0 THEN
                RAISE EXCEPTION 'Cannot remove Stage % ("%") because % contestant(s) are already registered under it. Mark it inactive instead.',
                    v_old.stage_number, v_old.name, v_reg_cnt
                    USING ERRCODE = '23503';
            END IF;
        END LOOP;

        DELETE FROM public.competition_stages
        WHERE competition_id = p_competition_id;

        UPDATE public.competitions
        SET has_stages = false,
            updated_at = now()
        WHERE id = p_competition_id;

        RETURN jsonb_build_object('ok', true, 'has_stages', false, 'stage_count', 0);
    END IF;

    IF v_len > 20 THEN
        RAISE EXCEPTION 'A competition can have at most 20 stages.' USING ERRCODE = '22023';
    END IF;

    -- Collect existing stage UUIDs being kept
    FOR v_idx IN 0 .. v_len - 1 LOOP
        v_item := v_stages -> v_idx;
        IF COALESCE(NULLIF(btrim(v_item->>'id'), ''), '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
            v_keep_ids := array_append(v_keep_ids, (v_item->>'id')::UUID);
        END IF;
    END LOOP;

    -- Verify & remove deleted stages before renumbering survivors
    FOR v_old IN
        SELECT id, stage_number, name
        FROM public.competition_stages
        WHERE competition_id = p_competition_id
          AND NOT (id = ANY(v_keep_ids))
        ORDER BY stage_number
    LOOP
        SELECT count(*)::INTEGER INTO v_reg_cnt
        FROM public.registrations
        WHERE stage_id = v_old.id
           OR (competition_id = p_competition_id AND stage_number = v_old.stage_number);

        IF v_reg_cnt > 0 THEN
            RAISE EXCEPTION 'Cannot remove Stage % ("%") because % contestant(s) are already registered under it. Mark it inactive instead.',
                v_old.stage_number, v_old.name, v_reg_cnt
                USING ERRCODE = '23503';
        END IF;

        DELETE FROM public.competition_stages WHERE id = v_old.id;
    END LOOP;

    -- Temporarily shift remaining stages to avoid (competition_id, stage_number) unique collision
    UPDATE public.competition_stages
    SET stage_number = stage_number + 1000
    WHERE competition_id = p_competition_id;

    FOR v_idx IN 0 .. v_len - 1 LOOP
        v_item := v_stages -> v_idx;
        v_num := v_idx + 1;
        v_name := COALESCE(NULLIF(btrim(v_item->>'name'), ''), 'Stage ' || v_num);
        v_fee := GREATEST(0, COALESCE(NULLIF(btrim(v_item->>'fee_amount'), '')::NUMERIC, 0));
        v_fee_note := NULLIF(btrim(COALESCE(v_item->>'fee_note', '')), '');
        v_event_date := CASE
            WHEN NULLIF(btrim(COALESCE(v_item->>'event_date', '')), '') IS NOT NULL
            THEN left(btrim(v_item->>'event_date'), 10)::DATE
            ELSE NULL
        END;
        v_venue := NULLIF(btrim(COALESCE(v_item->>'venue', '')), '');
        v_opens := CASE
            WHEN NULLIF(btrim(COALESCE(v_item->>'registration_opens_at', '')), '') IS NOT NULL
            THEN (v_item->>'registration_opens_at')::TIMESTAMPTZ
            ELSE NULL
        END;
        v_closes := CASE
            WHEN NULLIF(btrim(COALESCE(v_item->>'registration_closes_at', '')), '') IS NOT NULL
            THEN (v_item->>'registration_closes_at')::TIMESTAMPTZ
            ELSE NULL
        END;
        v_rules := NULLIF(btrim(COALESCE(v_item->>'rules', '')), '');
        v_active := COALESCE((v_item->>'is_active')::BOOLEAN, false);

        IF v_num = 1 THEN
            v_stage1_fee := v_fee;
            v_stage1_note := v_fee_note;
        END IF;

        v_stage_id := NULL;
        IF COALESCE(NULLIF(btrim(v_item->>'id'), ''), '') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
            SELECT id INTO v_stage_id
            FROM public.competition_stages
            WHERE id = (v_item->>'id')::UUID
              AND competition_id = p_competition_id;
        END IF;

        IF v_stage_id IS NOT NULL THEN
            UPDATE public.competition_stages
            SET stage_number = v_num,
                name = v_name,
                fee_amount = v_fee,
                fee_note = v_fee_note,
                event_date = v_event_date,
                venue = v_venue,
                registration_opens_at = v_opens,
                registration_closes_at = v_closes,
                rules = v_rules,
                is_active = v_active,
                updated_at = now()
            WHERE id = v_stage_id;

            UPDATE public.registrations
            SET stage_number = v_num
            WHERE stage_id = v_stage_id
              AND stage_number IS DISTINCT FROM v_num;
        ELSE
            INSERT INTO public.competition_stages (
                competition_id, stage_number, name, fee_amount, fee_note,
                event_date, venue, registration_opens_at, registration_closes_at,
                rules, is_active
            ) VALUES (
                p_competition_id, v_num, v_name, v_fee, v_fee_note,
                v_event_date, v_venue, v_opens, v_closes,
                v_rules, v_active
            );
        END IF;
    END LOOP;

    UPDATE public.competitions
    SET has_stages = true,
        fee_amount = COALESCE(v_stage1_fee, fee_amount),
        fee_note = COALESCE(v_stage1_note, fee_note),
        updated_at = now()
    WHERE id = p_competition_id;

    RETURN jsonb_build_object('ok', true, 'has_stages', true, 'stage_count', v_len);
END;
$$;

REVOKE ALL ON FUNCTION public.admin_save_competition_stages(UUID, BOOLEAN, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_save_competition_stages(UUID, BOOLEAN, JSONB) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

-- ============================================================================
-- 004: Approval requires payment confirmation; short approval SMS with
-- download/print instructions. The public site only unlocks the registration
-- form download after the registration status becomes 'approved'.
-- ============================================================================

INSERT INTO public.sms_templates (key, body, is_enabled, description)
VALUES (
    'approval',
    'Congratulations {guardian_name}! {contestant_name} ({reg_number}) is approved. Download and print your registration form for stage day.',
    true,
    'Sent when an admin confirms payment and approves a registration'
)
ON CONFLICT (key) DO UPDATE
SET
    body = EXCLUDED.body,
    description = EXCLUDED.description,
    updated_at = now();

-- ============================================================================
-- 005: Bulk SMS personalization with guardian first name + qualified audience
-- - Adds guardian_first_name helper and auto-populates {guardian_first_name}
--   whenever a template is rendered with {guardian_name}.
-- - Allows Broadcast SMS to target contestants qualified for the next stage.
-- - Updates default stage advancement SMS to greet the guardian by first name.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.guardian_first_name(p_name TEXT)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
    v_clean TEXT := btrim(regexp_replace(COALESCE(p_name, ''), '[[:space:]]+', ' ', 'g'));
    v_part TEXT;
BEGIN
    IF v_clean = '' THEN
        RETURN '';
    END IF;
    v_part := split_part(v_clean, ' ', 1);
    WHILE length(v_clean) > length(v_part)
      AND lower(regexp_replace(v_part, '[^a-zA-Z]', '', 'g')) = ANY (
          ARRAY['mr', 'mrs', 'miss', 'ms', 'dr', 'prof', 'rev', 'sir', 'madam', 'pastor', 'mx']
      )
    LOOP
        v_clean := btrim(substr(v_clean, length(v_part) + 1));
        v_part := split_part(v_clean, ' ', 1);
    END LOOP;
    RETURN v_part;
END;
$$;

CREATE OR REPLACE FUNCTION public.render_sms_template(p_template TEXT, p_vars JSONB)
RETURNS TEXT
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
    v_out TEXT := COALESCE(p_template, '');
    v_vars JSONB := COALESCE(p_vars, '{}'::jsonb);
    v_k TEXT;
    v_v TEXT;
BEGIN
    IF NOT (v_vars ? 'guardian_first_name') AND (v_vars ? 'guardian_name') THEN
        v_vars := jsonb_set(
            v_vars,
            '{guardian_first_name}',
            to_jsonb(public.guardian_first_name(v_vars->>'guardian_name'))
        );
    END IF;

    FOR v_k, v_v IN SELECT key, value FROM jsonb_each_text(v_vars) LOOP
        v_out := replace(v_out, '{' || v_k || '}', COALESCE(v_v, ''));
    END LOOP;
    RETURN v_out;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_broadcast_sms(
    p_competition_id UUID,
    p_audience TEXT,
    p_message TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_comp RECORD;
    v_rec RECORD;
    v_msg_tpl TEXT := trim(COALESCE(p_message, ''));
    v_personalized TEXT;
    v_sms JSONB;
    v_total INTEGER := 0;
    v_sent INTEGER := 0;
    v_failed INTEGER := 0;
    v_last_err TEXT := NULL;
    v_no_http BOOLEAN := false;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    IF p_competition_id IS NULL OR v_msg_tpl = '' THEN
        RAISE EXCEPTION 'Competition and message are required.' USING ERRCODE = '22023';
    END IF;

    IF length(v_msg_tpl) > 480 THEN
        RAISE EXCEPTION 'Message must be 480 characters or fewer.' USING ERRCODE = '22023';
    END IF;

    IF p_audience NOT IN ('approved', 'pending', 'approved_pending', 'qualified', 'all') THEN
        RAISE EXCEPTION 'Invalid audience filter.' USING ERRCODE = '22023';
    END IF;

    SELECT id, name, event_date, venue
    INTO v_comp
    FROM public.competitions
    WHERE id = p_competition_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Competition not found.' USING ERRCODE = 'P0002';
    END IF;

    FOR v_rec IN
        SELECT id, reg_number, contestant_name, guardian_name, guardian_phone
        FROM public.registrations
        WHERE competition_id = p_competition_id
          AND (
              (p_audience = 'approved' AND status = 'approved')
              OR (p_audience = 'pending' AND status = 'pending_review')
              OR (p_audience = 'approved_pending' AND status IN ('approved', 'pending_review'))
              OR (p_audience = 'qualified' AND qualification_status = 'qualified')
              OR (p_audience = 'all')
          )
    LOOP
        v_total := v_total + 1;
        v_personalized := public.render_sms_template(v_msg_tpl, jsonb_build_object(
            'guardian_name', v_rec.guardian_name,
            'guardian_first_name', public.guardian_first_name(v_rec.guardian_name),
            'contestant_name', v_rec.contestant_name,
            'reg_number', v_rec.reg_number,
            'competition_name', v_comp.name,
            'event_date', to_char(v_comp.event_date, 'FMDD Mon YYYY'),
            'venue', COALESCE(NULLIF(v_comp.venue, ''), 'TBA')
        ));

        v_sms := public.send_sms_via_db(
            v_rec.guardian_phone,
            v_personalized,
            'reminder',
            v_rec.id,
            v_comp.id,
            auth.uid(),
            false
        );

        IF COALESCE((v_sms->>'ok')::BOOLEAN, false) THEN
            v_sent := v_sent + 1;
        ELSE
            v_failed := v_failed + 1;
            v_last_err := v_sms->>'error';
            IF COALESCE((v_sms->>'no_http_extension')::BOOLEAN, false) THEN
                v_no_http := true;
            END IF;
        END IF;
    END LOOP;

    IF v_total = 0 THEN
        RAISE EXCEPTION 'No matching recipients found for this audience.' USING ERRCODE = '22023';
    END IF;

    RETURN jsonb_build_object(
        'ok', true,
        'sent', v_sent,
        'failed', v_failed,
        'total', v_total,
        'no_http_extension', v_no_http,
        'error', v_last_err
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_qualify_registrations(
    p_registration_ids UUID[],
    p_qualification_status TEXT,
    p_send_sms BOOLEAN DEFAULT true,
    p_site_url TEXT DEFAULT 'https://junior-genius-competition.vercel.app'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
    v_rec RECORD;
    v_next RECORD;
    v_raw_tpl TEXT;
    v_msg TEXT;
    v_link TEXT;
    v_base_url TEXT := rtrim(COALESCE(NULLIF(trim(p_site_url), ''), 'https://junior-genius-competition.vercel.app'), '/');
    v_pass TEXT;
    v_sms JSONB;
    v_updated INTEGER := 0;
    v_sent INTEGER := 0;
    v_failed INTEGER := 0;
    v_missing_next INTEGER := 0;
    v_sms_error TEXT := NULL;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    IF p_registration_ids IS NULL OR COALESCE(array_length(p_registration_ids, 1), 0) = 0 OR array_length(p_registration_ids, 1) > 500 THEN
        RAISE EXCEPTION 'Provide between 1 and 500 registration IDs.' USING ERRCODE = '22023';
    END IF;

    IF p_qualification_status NOT IN ('qualified', 'not_qualified', 'not_reviewed') THEN
        RAISE EXCEPTION 'Invalid qualification status.' USING ERRCODE = '22023';
    END IF;

    IF COALESCE(p_send_sms, false) AND p_qualification_status = 'qualified' THEN
        SELECT body INTO v_raw_tpl
        FROM public.sms_templates
        WHERE key = 'stage_advancement';

        IF COALESCE(trim(v_raw_tpl), '') = '' THEN
            v_raw_tpl := 'Congratulations {guardian_first_name}! {contestant_name} ({reg_number}) has QUALIFIED for {next_stage_name} of {competition_name}. Fee: GHS {next_stage_fee}. Register with your Reg ID here: {next_stage_link}';
        END IF;
    END IF;

    FOR v_rec IN
        SELECT
            r.id, r.reg_number, r.competition_id, r.stage_number, r.contestant_name,
            r.guardian_name, r.guardian_phone, r.next_stage_pass,
            c.name AS comp_name,
            COALESCE(cs.name, 'Stage ' || r.stage_number::TEXT) AS cur_stage_name
        FROM public.registrations r
        JOIN public.competitions c ON c.id = r.competition_id
        LEFT JOIN public.competition_stages cs ON cs.id = r.stage_id
        WHERE r.id = ANY(p_registration_ids)
        ORDER BY r.reg_number ASC
    LOOP
        IF p_qualification_status = 'qualified' THEN
            v_pass := COALESCE(v_rec.next_stage_pass, public.random_code(10));
            UPDATE public.registrations
            SET
                qualification_status = 'qualified',
                next_stage_pass = v_pass,
                qualified_at = now(),
                qualified_by = auth.uid()
            WHERE id = v_rec.id;
        ELSE
            UPDATE public.registrations
            SET
                qualification_status = p_qualification_status,
                next_stage_pass = NULL,
                qualified_at = CASE WHEN p_qualification_status = 'not_reviewed' THEN NULL ELSE now() END,
                qualified_by = CASE WHEN p_qualification_status = 'not_reviewed' THEN NULL ELSE auth.uid() END
            WHERE id = v_rec.id;
        END IF;

        v_updated := v_updated + 1;

        IF COALESCE(p_send_sms, false) AND p_qualification_status = 'qualified' THEN
            SELECT * INTO v_next
            FROM public.competition_stages
            WHERE competition_id = v_rec.competition_id
              AND stage_number = v_rec.stage_number + 1;

            IF NOT FOUND THEN
                v_missing_next := v_missing_next + 1;
                CONTINUE;
            END IF;

            v_link := v_base_url || '/register.html?pass=' || v_pass;
            v_msg := public.render_sms_template(v_raw_tpl, jsonb_build_object(
                'guardian_name', v_rec.guardian_name,
                'guardian_first_name', public.guardian_first_name(v_rec.guardian_name),
                'contestant_name', v_rec.contestant_name,
                'reg_number', v_rec.reg_number,
                'competition_name', v_rec.comp_name,
                'stage_name', v_rec.cur_stage_name,
                'next_stage_name', v_next.name,
                'next_stage_fee', COALESCE(v_next.fee_amount, 0),
                'next_stage_link', v_link
            ));

            v_sms := public.send_sms_via_db(
                v_rec.guardian_phone,
                v_msg,
                'stage_advancement',
                v_rec.id,
                v_rec.competition_id,
                auth.uid(),
                false
            );

            IF COALESCE((v_sms->>'ok')::BOOLEAN, false) THEN
                v_sent := v_sent + 1;
            ELSE
                v_failed := v_failed + 1;
                IF NOT COALESCE((v_sms->>'skipped')::BOOLEAN, false) THEN
                    v_sms_error := v_sms->>'error';
                END IF;
            END IF;
        END IF;
    END LOOP;

    IF v_updated = 0 THEN
        RAISE EXCEPTION 'No matching registration found.' USING ERRCODE = 'P0002';
    END IF;

    RETURN jsonb_build_object(
        'ok', true,
        'updated', v_updated,
        'sent', v_sent,
        'failed', v_failed,
        'missing_next_stage', v_missing_next,
        'sms_error', v_sms_error
    );
END;
$$;

UPDATE public.sms_templates
SET
    body = 'Congratulations {guardian_first_name}! {contestant_name} ({reg_number}) has QUALIFIED for {next_stage_name} of {competition_name}. Fee: GHS {next_stage_fee}. Register with your Reg ID here: {next_stage_link}',
    updated_at = now()
WHERE key = 'stage_advancement'
  AND body = 'Congratulations {guardian_name}! {contestant_name} ({reg_number}) has QUALIFIED for {next_stage_name} of {competition_name}. Fee: GHS {next_stage_fee}. Register with your Reg ID here: {next_stage_link}';

REVOKE ALL ON FUNCTION public.guardian_first_name(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.guardian_first_name(TEXT) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.render_sms_template(TEXT, JSONB) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.render_sms_template(TEXT, JSONB) TO service_role;
REVOKE ALL ON FUNCTION public.admin_broadcast_sms(UUID, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_broadcast_sms(UUID, TEXT, TEXT) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.admin_qualify_registrations(UUID[], TEXT, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_qualify_registrations(UUID[], TEXT, BOOLEAN, TEXT) TO authenticated, service_role;

-- ============================================================================
-- 006_registration_dob_required.sql
-- Require date of birth for every Stage 1 registration, including grade-only
-- and open eligibility modes, so it is always captured as registrant info.
-- Date of registration is recorded automatically via registrations.created_at.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.submit_registration(
    p_competition_id UUID,
    p_contestant_name TEXT,
    p_dob DATE DEFAULT NULL,
    p_gender TEXT DEFAULT NULL,
    p_grade_id UUID DEFAULT NULL,
    p_grade_label TEXT DEFAULT NULL,
    p_school_name TEXT DEFAULT NULL,
    p_guardian_name TEXT DEFAULT NULL,
    p_guardian_phone TEXT DEFAULT NULL,
    p_guardian_email TEXT DEFAULT NULL,
    p_address TEXT DEFAULT NULL,
    p_stage_number INTEGER DEFAULT 1,
    p_parent_reg_number TEXT DEFAULT NULL,
    p_stage_pass TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_comp RECORD;
    v_stage RECORD;
    v_prev RECORD;
    v_min_grade RECORD;
    v_max_grade RECORD;
    v_grade RECORD;
    v_linked RECORD;
    v_mode TEXT;
    v_phone TEXT;
    v_contestant TEXT := trim(COALESCE(p_contestant_name, ''));
    v_guardian TEXT := trim(COALESCE(p_guardian_name, ''));
    v_gender TEXT := NULLIF(trim(COALESCE(p_gender, '')), '');
    v_email TEXT := NULLIF(trim(COALESCE(p_guardian_email, '')), '');
    v_grade_label TEXT := NULLIF(trim(COALESCE(p_grade_label, '')), '');
    v_dob DATE := p_dob;
    v_resolved_grade_id UUID := p_grade_id;
    v_resolved_grade_label TEXT := v_grade_label;
    v_matched_grade TEXT := NULL;
    v_age INTEGER;
    v_target_stage INTEGER := GREATEST(COALESCE(p_stage_number, 1), 1);
    v_effective_stage_id UUID := NULL;
    v_effective_stage_name TEXT := NULL;
    v_effective_fee NUMERIC(10, 2);
    v_effective_event_date DATE;
    v_effective_venue TEXT;
    v_opens TIMESTAMPTZ;
    v_closes TIMESTAMPTZ;
    v_parent_reg_id UUID := NULL;
    v_pass TEXT := NULLIF(upper(trim(COALESCE(p_stage_pass, ''))), '');
    v_parent_reg_no TEXT := NULLIF(upper(trim(COALESCE(p_parent_reg_number, ''))), '');
    v_reg_number TEXT;
    v_inserted RECORD;
    v_tpl RECORD;
    v_msg TEXT;
    v_sms JSONB := NULL;
    v_reg_payload JSONB := NULL;
BEGIN
    IF p_competition_id IS NULL OR v_contestant = '' OR v_guardian = '' THEN
        RAISE EXCEPTION 'Please fill in all required registration fields.' USING ERRCODE = '22023';
    END IF;

    v_phone := public.normalize_ghana_phone(p_guardian_phone);
    IF v_phone IS NULL THEN
        RAISE EXCEPTION 'Please enter a valid Ghana phone number.' USING ERRCODE = '22023';
    END IF;

    IF v_gender IS NOT NULL AND v_gender NOT IN ('Male', 'Female') THEN
        RAISE EXCEPTION 'Invalid gender selection.' USING ERRCODE = '22023';
    END IF;

    IF v_email IS NOT NULL AND v_email !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' THEN
        RAISE EXCEPTION 'Please enter a valid guardian email address.' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_comp
    FROM public.competitions
    WHERE id = p_competition_id;

    IF NOT FOUND OR NOT v_comp.is_active THEN
        RAISE EXCEPTION 'This competition is not active.' USING ERRCODE = '22023';
    END IF;

    v_mode := COALESCE(v_comp.eligibility_mode, 'open');

    -- Check stage setup
    SELECT * INTO v_stage
    FROM public.competition_stages
    WHERE competition_id = v_comp.id
      AND stage_number = v_target_stage;

    IF COALESCE(v_comp.has_stages, false) THEN
        IF NOT FOUND OR NOT v_stage.is_active THEN
            RAISE EXCEPTION 'Stage % is not currently open for registration.', v_target_stage USING ERRCODE = '22023';
        END IF;
        v_effective_stage_id := v_stage.id;
        v_effective_stage_name := v_stage.name;
        v_effective_fee := COALESCE(v_stage.fee_amount, 0);
        v_effective_event_date := COALESCE(v_stage.event_date, v_comp.event_date);
        v_effective_venue := COALESCE(NULLIF(v_stage.venue, ''), v_comp.venue, 'TBA');
        v_opens := COALESCE(v_stage.registration_opens_at, v_comp.registration_opens_at);
        v_closes := COALESCE(v_stage.registration_closes_at, v_comp.registration_closes_at);
    ELSE
        IF v_target_stage > 1 THEN
            RAISE EXCEPTION 'This competition does not have Stage %.', v_target_stage USING ERRCODE = '22023';
        END IF;
        IF FOUND THEN
            v_effective_stage_id := v_stage.id;
            v_effective_stage_name := v_stage.name;
            v_effective_fee := COALESCE(v_stage.fee_amount, v_comp.fee_amount, 0);
            v_effective_event_date := COALESCE(v_stage.event_date, v_comp.event_date);
            v_effective_venue := COALESCE(NULLIF(v_stage.venue, ''), v_comp.venue, 'TBA');
            v_opens := COALESCE(v_stage.registration_opens_at, v_comp.registration_opens_at);
            v_closes := COALESCE(v_stage.registration_closes_at, v_comp.registration_closes_at);
        ELSE
            v_effective_fee := COALESCE(v_comp.fee_amount, 0);
            v_effective_event_date := v_comp.event_date;
            v_effective_venue := COALESCE(NULLIF(v_comp.venue, ''), 'TBA');
            v_opens := v_comp.registration_opens_at;
            v_closes := v_comp.registration_closes_at;
        END IF;
    END IF;

    IF now() < v_opens OR now() > v_closes THEN
        RAISE EXCEPTION 'Registration is currently closed for this competition stage.' USING ERRCODE = '22023';
    END IF;

    -- Stage 2+ requires strict qualification from previous stage
    IF v_target_stage > 1 THEN
        IF v_pass IS NOT NULL THEN
            SELECT * INTO v_prev
            FROM public.registrations
            WHERE competition_id = v_comp.id
              AND stage_number = v_target_stage - 1
              AND next_stage_pass = v_pass
            LIMIT 1;
        ELSIF v_parent_reg_no IS NOT NULL THEN
            SELECT * INTO v_prev
            FROM public.registrations
            WHERE competition_id = v_comp.id
              AND stage_number = v_target_stage - 1
              AND upper(trim(reg_number)) = v_parent_reg_no
              AND guardian_phone = v_phone
            LIMIT 1;
        ELSE
            RAISE EXCEPTION 'A verified Registration ID from Stage % is required to register for Stage %.', v_target_stage - 1, v_target_stage USING ERRCODE = '42501';
        END IF;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Invalid previous-stage Registration ID or phone number.' USING ERRCODE = 'P0002';
        END IF;

        IF v_prev.status = 'rejected' OR v_prev.qualification_status = 'not_qualified' THEN
            RAISE EXCEPTION 'This Registration ID did not qualify for Stage % and cannot be used again.', v_target_stage USING ERRCODE = '42501';
        END IF;

        IF v_prev.qualification_status <> 'qualified' THEN
            RAISE EXCEPTION 'Contestant has not been marked qualified for Stage % yet.', v_target_stage USING ERRCODE = '42501';
        END IF;

        v_parent_reg_id := v_prev.id;
        v_dob := COALESCE(v_dob, v_prev.dob);
        IF v_dob IS NULL THEN
            RAISE EXCEPTION 'Date of birth is required as part of the contestant''s information.' USING ERRCODE = '22023';
        END IF;
        IF v_dob > CURRENT_DATE THEN
            RAISE EXCEPTION 'Date of birth cannot be in the future.' USING ERRCODE = '22023';
        END IF;
        IF v_dob > v_effective_event_date THEN
            RAISE EXCEPTION 'Date of birth cannot be after the competition event date.' USING ERRCODE = '22023';
        END IF;
        v_resolved_grade_id := COALESCE(v_resolved_grade_id, v_prev.grade_id);
        v_resolved_grade_label := COALESCE(v_resolved_grade_label, v_prev.grade_label);
    ELSE
        -- Stage 1: date of birth is required for every contestant regardless of eligibility mode
        IF v_dob IS NULL THEN
            RAISE EXCEPTION 'Date of birth is required as part of the contestant''s information.' USING ERRCODE = '22023';
        END IF;
        IF v_dob > CURRENT_DATE THEN
            RAISE EXCEPTION 'Date of birth cannot be in the future.' USING ERRCODE = '22023';
        END IF;
        IF v_dob > v_effective_event_date THEN
            RAISE EXCEPTION 'Date of birth cannot be after the competition event date.' USING ERRCODE = '22023';
        END IF;

        IF v_mode IN ('age', 'grade_and_age') THEN
            v_age := EXTRACT(YEAR FROM age(v_effective_event_date::timestamp, v_dob::timestamp))::INTEGER;
            IF v_comp.min_age IS NOT NULL AND v_age < v_comp.min_age THEN
                RAISE EXCEPTION 'Contestant does not meet the minimum age (%).' , v_comp.min_age USING ERRCODE = '22023';
            END IF;
            IF v_comp.max_age IS NOT NULL AND v_age > v_comp.max_age THEN
                RAISE EXCEPTION 'Contestant exceeds the maximum age (%).' , v_comp.max_age USING ERRCODE = '22023';
            END IF;
        END IF;

        IF v_mode IN ('grade', 'grade_and_age') THEN
            IF COALESCE(array_length(v_comp.eligible_grades, 1), 0) > 0 THEN
                IF v_resolved_grade_label IS NULL AND v_resolved_grade_id IS NOT NULL THEN
                    SELECT label INTO v_resolved_grade_label FROM public.grade_levels WHERE id = v_resolved_grade_id;
                END IF;
                IF v_resolved_grade_label IS NULL THEN
                    RAISE EXCEPTION 'Please select your child''s current grade.' USING ERRCODE = '22023';
                END IF;

                SELECT g INTO v_matched_grade
                FROM unnest(v_comp.eligible_grades) AS g
                WHERE lower(trim(g)) = lower(trim(v_resolved_grade_label))
                LIMIT 1;

                IF v_matched_grade IS NULL THEN
                    RAISE EXCEPTION 'Not eligible: "%". Allowed grades: %.', v_resolved_grade_label, array_to_string(v_comp.eligible_grades, ', ') USING ERRCODE = '22023';
                END IF;
                v_resolved_grade_label := trim(v_matched_grade);
            ELSIF v_comp.min_grade_id IS NOT NULL OR v_comp.max_grade_id IS NOT NULL THEN
                IF v_resolved_grade_id IS NULL THEN
                    RAISE EXCEPTION 'Please select a valid grade level.' USING ERRCODE = '22023';
                END IF;
                SELECT id, label, sort_order, is_active INTO v_grade
                FROM public.grade_levels WHERE id = v_resolved_grade_id;
                IF NOT FOUND OR NOT v_grade.is_active THEN
                    RAISE EXCEPTION 'Selected grade level is invalid.' USING ERRCODE = '22023';
                END IF;
                IF v_comp.min_grade_id IS NOT NULL THEN
                    SELECT label, sort_order INTO v_min_grade FROM public.grade_levels WHERE id = v_comp.min_grade_id;
                    IF FOUND AND v_grade.sort_order < v_min_grade.sort_order THEN
                        RAISE EXCEPTION 'Minimum eligible grade is %.', v_min_grade.label USING ERRCODE = '22023';
                    END IF;
                END IF;
                IF v_comp.max_grade_id IS NOT NULL THEN
                    SELECT label, sort_order INTO v_max_grade FROM public.grade_levels WHERE id = v_comp.max_grade_id;
                    IF FOUND AND v_grade.sort_order > v_max_grade.sort_order THEN
                        RAISE EXCEPTION 'Maximum eligible grade is %.', v_max_grade.label USING ERRCODE = '22023';
                    END IF;
                END IF;
                v_resolved_grade_label := v_grade.label;
            END IF;
        END IF;
    END IF;

    -- Link grade_id cleanly in grade_levels whenever a grade label is known
    IF v_resolved_grade_label IS NOT NULL AND v_resolved_grade_id IS NULL THEN
        SELECT r.grade_id, r.grade_label INTO v_linked
        FROM public.resolve_or_create_grade(v_resolved_grade_label) AS r;
        IF FOUND THEN
            v_resolved_grade_id := v_linked.grade_id;
            v_resolved_grade_label := v_linked.grade_label;
        END IF;
    ELSIF v_resolved_grade_id IS NOT NULL AND v_resolved_grade_label IS NULL THEN
        SELECT label INTO v_resolved_grade_label FROM public.grade_levels WHERE id = v_resolved_grade_id;
    END IF;

    v_reg_number := public.next_reg_number(EXTRACT(YEAR FROM v_effective_event_date)::INTEGER);

    INSERT INTO public.registrations (
        reg_number, competition_id, stage_id, stage_number, parent_registration_id,
        contestant_name, dob, gender, grade_id, grade_label,
        school_name, guardian_name, guardian_phone, guardian_email, address, status
    ) VALUES (
        v_reg_number,
        v_comp.id,
        v_effective_stage_id,
        v_target_stage,
        v_parent_reg_id,
        v_contestant,
        v_dob,
        v_gender,
        v_resolved_grade_id,
        v_resolved_grade_label,
        NULLIF(trim(COALESCE(p_school_name, '')), ''),
        v_guardian,
        v_phone,
        v_email,
        NULLIF(trim(COALESCE(p_address, '')), ''),
        'pending_review'
    ) RETURNING id, reg_number, guardian_phone INTO v_inserted;

    SELECT body, is_enabled INTO v_tpl
    FROM public.sms_templates
    WHERE key = 'confirmation';

    IF FOUND AND COALESCE(v_tpl.is_enabled, false) AND COALESCE(trim(v_tpl.body), '') <> '' THEN
        v_msg := public.render_sms_template(v_tpl.body, jsonb_build_object(
            'guardian_name', v_guardian,
            'contestant_name', v_contestant,
            'reg_number', v_inserted.reg_number,
            'competition_name', CASE
                WHEN v_effective_stage_name IS NOT NULL THEN v_comp.name || ' (' || v_effective_stage_name || ')'
                ELSE v_comp.name
            END,
            'stage_name', COALESCE(v_effective_stage_name, 'Stage ' || v_target_stage::TEXT),
            'event_date', CASE
                WHEN COALESCE(v_comp.has_stages, false)
                    THEN COALESCE(to_char(v_stage.event_date, 'FMDD Mon YYYY'), 'TBA')
                ELSE to_char(v_effective_event_date, 'FMDD Mon YYYY')
            END,
            'venue', CASE
                WHEN COALESCE(v_comp.has_stages, false)
                    THEN COALESCE(NULLIF(v_stage.venue, ''), 'TBA')
                ELSE v_effective_venue
            END,
            'fee_amount', v_effective_fee
        ));

        v_sms := public.send_sms_via_db(
            v_inserted.guardian_phone,
            v_msg,
            'confirmation',
            v_inserted.id,
            v_comp.id,
            NULL,
            false
        );
    END IF;

    BEGIN
        v_reg_payload := (public.verify_registration(v_inserted.reg_number, v_inserted.guardian_phone))->'registration';
    EXCEPTION WHEN OTHERS THEN
        v_reg_payload := NULL;
    END;

    RETURN jsonb_build_object(
        'reg_number', v_inserted.reg_number,
        'phone', v_inserted.guardian_phone,
        'stage_number', v_target_stage,
        'stage_name', v_effective_stage_name,
        'fee_amount', v_effective_fee,
        'sms', v_sms,
        'registration', v_reg_payload
    );
EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'This contestant is already registered for this stage with that phone number.' USING ERRCODE = '23505';
END;
$$;

-- ============================================================================
-- 007_rejected_delete_move.sql
-- Allow administrators to permanently delete or move rejected (and misfiled)
-- registrations:
--   1. Admin DELETE RLS policy + table GRANT on public.registrations.
--   2. admin_delete_registrations(UUID[], BOOLEAN) RPC for safe bulk/single
--      deletion of rejected registrations.
--   3. admin_move_registrations(UUID[], TEXT, UUID, INTEGER, BOOLEAN, TEXT) RPC
--      to move registrations out of Rejected (to Pending Review or Approved)
--      and/or transfer them to another competition or stage cleanly.
-- ============================================================================

DROP POLICY IF EXISTS "Admins delete registrations" ON public.registrations;
CREATE POLICY "Admins delete registrations"
    ON public.registrations FOR DELETE
    TO authenticated
    USING (public.is_admin());

GRANT DELETE ON TABLE public.registrations TO authenticated;

-- ----------------------------------------------------------------------------
-- 1. Safe Admin Delete Rejected Registrations RPC
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_delete_registrations(
    p_registration_ids UUID[],
    p_only_rejected BOOLEAN DEFAULT true
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_total_matched INTEGER := 0;
    v_eligible INTEGER := 0;
    v_deleted INTEGER := 0;
    v_only_rejected BOOLEAN := COALESCE(p_only_rejected, true);
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    IF p_registration_ids IS NULL OR COALESCE(array_length(p_registration_ids, 1), 0) = 0 OR array_length(p_registration_ids, 1) > 500 THEN
        RAISE EXCEPTION 'Provide between 1 and 500 registration IDs.' USING ERRCODE = '22023';
    END IF;

    SELECT
        count(*)::INTEGER,
        count(*) FILTER (WHERE NOT v_only_rejected OR status = 'rejected')::INTEGER
    INTO v_total_matched, v_eligible
    FROM public.registrations
    WHERE id = ANY(p_registration_ids);

    IF v_total_matched = 0 THEN
        RAISE EXCEPTION 'No matching registration found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_only_rejected AND v_eligible = 0 THEN
        RAISE EXCEPTION 'Only rejected registrations can be deleted. Reject the registration first before deleting it.' USING ERRCODE = '22023';
    END IF;

    DELETE FROM public.registrations
    WHERE id = ANY(p_registration_ids)
      AND (NOT v_only_rejected OR status = 'rejected');

    GET DIAGNOSTICS v_deleted = ROW_COUNT;

    RETURN jsonb_build_object(
        'ok', true,
        'deleted', v_deleted,
        'skipped', GREATEST(v_total_matched - v_deleted, 0)
    );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_delete_registrations(UUID[], BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_delete_registrations(UUID[], BOOLEAN) TO authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 2. Admin Move Registrations RPC (reopen status & optionally switch comp/stage)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_move_registrations(
    p_registration_ids UUID[],
    p_target_status TEXT DEFAULT 'pending_review',
    p_target_competition_id UUID DEFAULT NULL,
    p_target_stage_number INTEGER DEFAULT NULL,
    p_send_sms BOOLEAN DEFAULT false,
    p_note TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_status TEXT := lower(trim(COALESCE(p_target_status, 'pending_review')));
    v_note TEXT := NULLIF(trim(COALESCE(p_note, '')), '');
    v_raw_tpl TEXT;
    v_rec RECORD;
    v_dest_comp RECORD;
    v_dest_stage RECORD;
    v_dest_comp_id UUID;
    v_dest_stage_num INTEGER;
    v_dest_stage_id UUID;
    v_location_changed BOOLEAN;
    v_msg TEXT;
    v_sms JSONB;
    v_moved INTEGER := 0;
    v_sent INTEGER := 0;
    v_failed INTEGER := 0;
    v_sms_error TEXT := NULL;
BEGIN
    IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Forbidden: admin access required.' USING ERRCODE = '42501';
    END IF;

    IF p_registration_ids IS NULL OR COALESCE(array_length(p_registration_ids, 1), 0) = 0 OR array_length(p_registration_ids, 1) > 500 THEN
        RAISE EXCEPTION 'Provide between 1 and 500 registration IDs.' USING ERRCODE = '22023';
    END IF;

    IF v_status NOT IN ('pending_review', 'approved', 'rejected') THEN
        RAISE EXCEPTION 'Target status must be pending_review, approved, or rejected.' USING ERRCODE = '22023';
    END IF;

    IF p_target_stage_number IS NOT NULL AND p_target_stage_number < 1 THEN
        RAISE EXCEPTION 'Target stage number must be 1 or greater.' USING ERRCODE = '22023';
    END IF;

    IF COALESCE(p_send_sms, false) AND v_status = 'approved' THEN
        SELECT body INTO v_raw_tpl FROM public.sms_templates WHERE key = 'approval';
        IF COALESCE(trim(v_raw_tpl), '') = '' THEN
            v_raw_tpl := 'Congratulations {guardian_name}! {contestant_name} ({reg_number}) is approved. Download and print your registration form for stage day.';
        END IF;
    END IF;

    FOR v_rec IN
        SELECT *
        FROM public.registrations
        WHERE id = ANY(p_registration_ids)
        ORDER BY reg_number ASC
    LOOP
        v_dest_comp_id := COALESCE(p_target_competition_id, v_rec.competition_id);
        v_dest_stage_num := COALESCE(p_target_stage_number, v_rec.stage_number, 1);

        SELECT * INTO v_dest_comp
        FROM public.competitions
        WHERE id = v_dest_comp_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Target competition not found.' USING ERRCODE = 'P0002';
        END IF;

        SELECT * INTO v_dest_stage
        FROM public.competition_stages
        WHERE competition_id = v_dest_comp_id
          AND stage_number = v_dest_stage_num;

        IF COALESCE(v_dest_comp.has_stages, false) AND NOT FOUND THEN
            RAISE EXCEPTION 'Stage % is not configured for competition "%".', v_dest_stage_num, v_dest_comp.name USING ERRCODE = 'P0002';
        END IF;

        IF NOT COALESCE(v_dest_comp.has_stages, false) AND p_target_competition_id IS NOT NULL AND v_dest_stage_num > 1 THEN
            RAISE EXCEPTION 'Competition "%" does not have Stage %.', v_dest_comp.name, v_dest_stage_num USING ERRCODE = '22023';
        END IF;

        v_dest_stage_id := v_dest_stage.id;
        v_location_changed := (v_dest_comp_id IS DISTINCT FROM v_rec.competition_id)
            OR (v_dest_stage_num IS DISTINCT FROM v_rec.stage_number);

        BEGIN
            UPDATE public.registrations
            SET
                competition_id = v_dest_comp_id,
                stage_id = v_dest_stage_id,
                stage_number = v_dest_stage_num,
                status = v_status,
                parent_registration_id = CASE WHEN v_location_changed THEN NULL ELSE parent_registration_id END,
                qualification_status = CASE
                    WHEN v_location_changed OR v_status IN ('pending_review', 'rejected') THEN 'not_reviewed'
                    ELSE qualification_status
                END,
                next_stage_pass = CASE
                    WHEN v_location_changed OR v_status IN ('pending_review', 'rejected') THEN NULL
                    ELSE next_stage_pass
                END,
                qualified_at = CASE
                    WHEN v_location_changed OR v_status IN ('pending_review', 'rejected') THEN NULL
                    ELSE qualified_at
                END,
                qualified_by = CASE
                    WHEN v_location_changed OR v_status IN ('pending_review', 'rejected') THEN NULL
                    ELSE qualified_by
                END,
                review_notes = CASE
                    WHEN v_note IS NOT NULL THEN v_note
                    WHEN v_status = 'pending_review' AND status = 'rejected' THEN NULL
                    WHEN v_status = 'approved' AND status = 'rejected' THEN NULL
                    ELSE review_notes
                END,
                reviewed_by = CASE WHEN v_status = 'pending_review' THEN NULL ELSE auth.uid() END,
                reviewed_at = CASE WHEN v_status = 'pending_review' THEN NULL ELSE now() END
            WHERE id = v_rec.id;
        EXCEPTION WHEN unique_violation THEN
            RAISE EXCEPTION 'Cannot move % (%) because an active registration for this contestant already exists in that stage.',
                v_rec.contestant_name, v_rec.reg_number USING ERRCODE = '23505';
        END;

        v_moved := v_moved + 1;

        IF COALESCE(p_send_sms, false) AND v_status = 'approved' THEN
            v_msg := trim(public.render_sms_template(v_raw_tpl, jsonb_build_object(
                'guardian_name', v_rec.guardian_name,
                'contestant_name', v_rec.contestant_name,
                'reg_number', v_rec.reg_number,
                'competition_name', CASE
                    WHEN v_dest_stage.name IS NOT NULL THEN COALESCE(v_dest_comp.name, 'Junior Genius Competition') || ' (' || v_dest_stage.name || ')'
                    ELSE COALESCE(v_dest_comp.name, 'Junior Genius Competition')
                END,
                'stage_name', COALESCE(v_dest_stage.name, 'Stage ' || v_dest_stage_num::TEXT),
                'event_date', COALESCE(to_char(
                    CASE WHEN COALESCE(v_dest_comp.has_stages, false) THEN v_dest_stage.event_date ELSE v_dest_comp.event_date END,
                    'FMDD Mon YYYY'
                ), 'TBA'),
                'venue', COALESCE(NULLIF(
                    CASE WHEN COALESCE(v_dest_comp.has_stages, false) THEN v_dest_stage.venue ELSE v_dest_comp.venue END,
                    ''
                ), 'TBA'),
                'fee_amount', COALESCE(v_dest_stage.fee_amount, v_dest_comp.fee_amount, 0),
                'reason', COALESCE(v_note, '')
            )));

            v_sms := public.send_sms_via_db(
                v_rec.guardian_phone, v_msg, 'approval',
                v_rec.id, v_dest_comp_id, auth.uid(), false
            );

            IF COALESCE((v_sms->>'ok')::BOOLEAN, false) THEN
                v_sent := v_sent + 1;
            ELSE
                v_failed := v_failed + 1;
                IF NOT COALESCE((v_sms->>'skipped')::BOOLEAN, false) THEN
                    v_sms_error := v_sms->>'error';
                END IF;
            END IF;
        END IF;
    END LOOP;

    IF v_moved = 0 THEN
        RAISE EXCEPTION 'No matching registration found.' USING ERRCODE = 'P0002';
    END IF;

    RETURN jsonb_build_object(
        'ok', true,
        'moved', v_moved,
        'sent', v_sent,
        'failed', v_failed,
        'sms_error', v_sms_error
    );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_move_registrations(UUID[], TEXT, UUID, INTEGER, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_move_registrations(UUID[], TEXT, UUID, INTEGER, BOOLEAN, TEXT) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

-- ============================================================================
-- 008_organization_website_cms.sql
-- Hybrid Organization Website CMS for Junior Genius Competition:
--   1. public.site_profile       — Editable About copy, mission/vision, awards,
--                                  location/hours, contacts, & social links.
--   2. public.competition_winners — Admin-managed Winners Hall of Fame (CRUD + photo).
--   3. public.site_gallery       — Admin-managed Event Gallery & Highlights.
--   4. public.get_public_past_competitions() — Safe non-PII past edition summary.
--   5. Storage bucket `site-media` for winner photos & event gallery images.
-- All public reads are fail-soft and never expose contestant/guardian PII.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Organization Website Profile & Copy (single-row id = 1)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.site_profile (
    id INTEGER PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    organization_tagline TEXT NOT NULL DEFAULT 'Celebrating young spellers, building confidence — one word at a time.',
    hero_eyebrow TEXT NOT NULL DEFAULT 'Junior Genius Organization',
    hero_announcement TEXT NULL,
    about_headline TEXT NOT NULL DEFAULT 'Nurturing Confident Young Scholars Across Ghana',
    about_story TEXT NOT NULL DEFAULT 'Junior Genius Competition was established to spark a lifelong love for literacy, vocabulary mastery, and poised public speaking among school-aged children. Through structured, stage-by-stage competitions, students gain confidence on stage while parents enjoy transparent communication and verifiable digital registration from Stage 1 to the Grand Finale.',
    mission_text TEXT NOT NULL DEFAULT 'To inspire excellence in spelling, comprehension, and public expression through fair, welcoming, stage-structured academic competitions for students across Ghana.',
    vision_text TEXT NOT NULL DEFAULT 'A generation of articulate, confident young learners across every community and school division who embrace reading and intellectual growth.',
    awards_summary TEXT NOT NULL DEFAULT 'Top performers receive merit trophies, academic scholarships or educational support packages, official certificates of excellence, books, and medals, with certificates of participation for qualifying contestants.',
    founded_year TEXT NOT NULL DEFAULT '2024',
    office_location TEXT NOT NULL DEFAULT 'Accra, Ghana (Serving Participating Schools Nationwide)',
    office_hours TEXT NOT NULL DEFAULT 'Monday – Saturday, 8:30 AM – 5:30 PM GMT',
    support_email TEXT NULL DEFAULT 'juniorgeniuscompetition@gmail.com',
    support_phones TEXT[] NOT NULL DEFAULT ARRAY['+233 547272733', '+233 55 677 5815'],
    whatsapp_number TEXT NULL DEFAULT '0547272733',
    social_links JSONB NOT NULL DEFAULT '{"facebook":"","instagram":"","tiktok":"","youtube":""}'::jsonb,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

DROP TRIGGER IF EXISTS trg_site_profile_updated_at ON public.site_profile;
CREATE TRIGGER trg_site_profile_updated_at
    BEFORE UPDATE ON public.site_profile
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.site_profile ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read site profile" ON public.site_profile;
CREATE POLICY "Public read site profile"
    ON public.site_profile FOR SELECT
    TO anon, authenticated
    USING (true);

DROP POLICY IF EXISTS "Admins manage site profile" ON public.site_profile;
CREATE POLICY "Admins manage site profile"
    ON public.site_profile FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

REVOKE ALL ON TABLE public.site_profile FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.site_profile TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.site_profile TO authenticated;
GRANT ALL ON TABLE public.site_profile TO service_role;

INSERT INTO public.site_profile (id)
VALUES (1)
ON CONFLICT (id) DO NOTHING;

-- ----------------------------------------------------------------------------
-- 2. Competition Winners / Hall of Fame
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.competition_winners (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    competition_id UUID NULL REFERENCES public.competitions(id) ON DELETE SET NULL,
    competition_name TEXT NOT NULL,
    edition_year INTEGER NOT NULL DEFAULT EXTRACT(YEAR FROM CURRENT_DATE)::INTEGER,
    winner_name TEXT NOT NULL,
    position_title TEXT NOT NULL DEFAULT '1st Place — Champion',
    grade_label TEXT NULL,
    school_name TEXT NULL,
    prize_awarded TEXT NULL,
    quote_or_note TEXT NULL,
    photo_url TEXT NULL,
    is_featured BOOLEAN NOT NULL DEFAULT true,
    sort_order INTEGER NOT NULL DEFAULT 100,
    is_published BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_competition_winners_public
    ON public.competition_winners (is_published, edition_year DESC, sort_order ASC, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_competition_winners_featured
    ON public.competition_winners (is_published, is_featured, sort_order ASC);

DROP TRIGGER IF EXISTS trg_competition_winners_updated_at ON public.competition_winners;
CREATE TRIGGER trg_competition_winners_updated_at
    BEFORE UPDATE ON public.competition_winners
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.competition_winners ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read published winners" ON public.competition_winners;
CREATE POLICY "Public read published winners"
    ON public.competition_winners FOR SELECT
    TO anon, authenticated
    USING (is_published = true OR public.is_admin());

DROP POLICY IF EXISTS "Admins manage winners" ON public.competition_winners;
CREATE POLICY "Admins manage winners"
    ON public.competition_winners FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

REVOKE ALL ON TABLE public.competition_winners FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.competition_winners TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.competition_winners TO authenticated;
GRANT ALL ON TABLE public.competition_winners TO service_role;

-- ----------------------------------------------------------------------------
-- 3. Event Gallery & Organization Highlights
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.site_gallery (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    title TEXT NOT NULL,
    caption TEXT NULL,
    category TEXT NOT NULL DEFAULT 'Competition Day',
    event_date DATE NULL,
    image_url TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 100,
    is_published BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_site_gallery_public
    ON public.site_gallery (is_published, sort_order ASC, created_at DESC);

DROP TRIGGER IF EXISTS trg_site_gallery_updated_at ON public.site_gallery;
CREATE TRIGGER trg_site_gallery_updated_at
    BEFORE UPDATE ON public.site_gallery
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.site_gallery ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read published gallery" ON public.site_gallery;
CREATE POLICY "Public read published gallery"
    ON public.site_gallery FOR SELECT
    TO anon, authenticated
    USING (is_published = true OR public.is_admin());

DROP POLICY IF EXISTS "Admins manage gallery" ON public.site_gallery;
CREATE POLICY "Admins manage gallery"
    ON public.site_gallery FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

REVOKE ALL ON TABLE public.site_gallery FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.site_gallery TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.site_gallery TO authenticated;
GRANT ALL ON TABLE public.site_gallery TO service_role;

-- ----------------------------------------------------------------------------
-- 4. Safe Non-PII Past Competitions Reader (for Competitions Showcase)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_public_past_competitions(p_limit INTEGER DEFAULT 12)
RETURNS TABLE (
    id UUID,
    name TEXT,
    description TEXT,
    event_date DATE,
    venue TEXT,
    flyer_url TEXT,
    eligibility_mode TEXT,
    eligible_grades TEXT[],
    has_stages BOOLEAN
)
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = public, pg_temp
AS $$
    SELECT
        c.id,
        c.name,
        c.description,
        c.event_date,
        c.venue,
        c.flyer_url,
        c.eligibility_mode,
        c.eligible_grades,
        c.has_stages
    FROM public.competitions c
    WHERE c.is_active = false
    ORDER BY c.event_date DESC NULLS LAST, c.created_at DESC
    LIMIT LEAST(GREATEST(COALESCE(p_limit, 12), 1), 30);
$$;

REVOKE ALL ON FUNCTION public.get_public_past_competitions(INTEGER) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_past_competitions(INTEGER) TO anon, authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 5. Storage Bucket & Policies for Winner Photos & Event Gallery Images
-- ----------------------------------------------------------------------------
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'site-media',
    'site-media',
    true,
    5242880,
    ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
ON CONFLICT (id) DO UPDATE SET
    public = true,
    file_size_limit = 5242880,
    allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif'];

DO $$
BEGIN
    DROP POLICY IF EXISTS "Public read site media" ON storage.objects;
    CREATE POLICY "Public read site media"
        ON storage.objects FOR SELECT
        TO anon, authenticated
        USING (bucket_id = 'site-media');

    DROP POLICY IF EXISTS "Admins manage site media" ON storage.objects;
    CREATE POLICY "Admins manage site media"
        ON storage.objects FOR ALL
        TO authenticated
        USING (bucket_id = 'site-media' AND public.is_admin())
        WITH CHECK (bucket_id = 'site-media' AND public.is_admin());
EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'Skipped site-media storage.objects policies due to table ownership; configure policies in Supabase Storage UI.';
END $$;

NOTIFY pgrst, 'reload schema';

-- ============================================================================
-- 009_sponsors_and_partners.sql
-- Advertising Partners & Sponsors Showcase on Homepage (before footer):
--   1. public.site_sponsors — Admin-managed sponsor names, logos, tiers,
--                             optional advertising notes, and promo links.
--   2. Reuses `site-media` bucket (folder: sponsors/) created in 008.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.site_sponsors (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL,
    tier TEXT NOT NULL DEFAULT 'Official Sponsor',
    tagline TEXT NULL,
    logo_url TEXT NULL,
    website_url TEXT NULL,
    sort_order INTEGER NOT NULL DEFAULT 100,
    is_published BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_site_sponsors_public
    ON public.site_sponsors (is_published, sort_order ASC, created_at DESC);

DROP TRIGGER IF EXISTS trg_site_sponsors_updated_at ON public.site_sponsors;
CREATE TRIGGER trg_site_sponsors_updated_at
    BEFORE UPDATE ON public.site_sponsors
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.site_sponsors ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read published sponsors" ON public.site_sponsors;
CREATE POLICY "Public read published sponsors"
    ON public.site_sponsors FOR SELECT
    TO anon, authenticated
    USING (is_published = true OR public.is_admin());

DROP POLICY IF EXISTS "Admins manage sponsors" ON public.site_sponsors;
CREATE POLICY "Admins manage sponsors"
    ON public.site_sponsors FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

REVOKE ALL ON TABLE public.site_sponsors FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.site_sponsors TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.site_sponsors TO authenticated;
GRANT ALL ON TABLE public.site_sponsors TO service_role;

NOTIFY pgrst, 'reload schema';


-- ============================================================================
-- 009_sponsors_and_partners.sql
-- Advertising Partners & Sponsors Showcase on Homepage (before footer):
--   1. public.site_sponsors — Admin-managed sponsor names, logos, tiers,
--                             optional advertising notes, and promo links.
--   2. Reuses `site-media` bucket (folder: sponsors/) created in 008.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.site_sponsors (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL,
    tier TEXT NOT NULL DEFAULT 'Official Sponsor',
    tagline TEXT NULL,
    logo_url TEXT NULL,
    website_url TEXT NULL,
    sort_order INTEGER NOT NULL DEFAULT 100,
    is_published BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_site_sponsors_public
    ON public.site_sponsors (is_published, sort_order ASC, created_at DESC);

DROP TRIGGER IF EXISTS trg_site_sponsors_updated_at ON public.site_sponsors;
CREATE TRIGGER trg_site_sponsors_updated_at
    BEFORE UPDATE ON public.site_sponsors
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.site_sponsors ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read published sponsors" ON public.site_sponsors;
CREATE POLICY "Public read published sponsors"
    ON public.site_sponsors FOR SELECT
    TO anon, authenticated
    USING (is_published = true OR public.is_admin());

DROP POLICY IF EXISTS "Admins manage sponsors" ON public.site_sponsors;
CREATE POLICY "Admins manage sponsors"
    ON public.site_sponsors FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

REVOKE ALL ON TABLE public.site_sponsors FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.site_sponsors TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.site_sponsors TO authenticated;
GRANT ALL ON TABLE public.site_sponsors TO service_role;

NOTIFY pgrst, 'reload schema';
