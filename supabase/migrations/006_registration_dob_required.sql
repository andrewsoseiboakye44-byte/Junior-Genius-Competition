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
