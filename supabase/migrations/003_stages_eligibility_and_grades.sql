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
