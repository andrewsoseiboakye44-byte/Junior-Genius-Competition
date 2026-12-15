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
