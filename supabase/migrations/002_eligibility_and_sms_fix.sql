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
