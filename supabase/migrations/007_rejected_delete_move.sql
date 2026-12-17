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
