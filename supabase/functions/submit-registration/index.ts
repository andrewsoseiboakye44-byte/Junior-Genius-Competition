import { errorResponse, handleOptions, jsonResponse } from '../_shared/cors.ts';
import {
    formatDateLabel,
    getServiceClient,
    HttpError,
    normalizePhone,
    renderTemplate,
    sendSms,
} from '../_shared/sms.ts';

function parseDateParts(dateStr: string): { y: number; m: number; d: number } | null {
    const match = String(dateStr || '').trim().match(/^(\d{4})-(\d{2})-(\d{2})$/);
    if (!match) return null;
    const y = Number(match[1]);
    const m = Number(match[2]);
    const d = Number(match[3]);
    const dt = new Date(Date.UTC(y, m - 1, d));
    if (
        dt.getUTCFullYear() !== y ||
        dt.getUTCMonth() !== m - 1 ||
        dt.getUTCDate() !== d
    ) {
        return null;
    }
    return { y, m, d };
}

function calcAgeAtDate(
    dob: { y: number; m: number; d: number },
    eventDate: { y: number; m: number; d: number },
): number {
    let age = eventDate.y - dob.y;
    if (eventDate.m < dob.m || (eventDate.m === dob.m && eventDate.d < dob.d)) {
        age--;
    }
    return age;
}

Deno.serve(async (req) => {
    const preflight = handleOptions(req);
    if (preflight) return preflight;
    if (req.method !== 'POST') return errorResponse('Method not allowed', 405);

    try {
        const body = await req.json().catch(() => null);
        if (!body || typeof body !== 'object') {
            return errorResponse('Invalid JSON payload.');
        }

        const sbAdmin = getServiceClient();

        const { data: rpcData, error: rpcErr } = await sbAdmin.rpc('submit_registration', {
            p_competition_id: body.competition_id || null,
            p_contestant_name: body.contestant_name || null,
            p_dob: body.dob || null,
            p_gender: body.gender || null,
            p_grade_id: body.grade_id || null,
            p_grade_label: body.grade_label || null,
            p_school_name: body.school_name || null,
            p_guardian_name: body.guardian_name || null,
            p_guardian_phone: body.guardian_phone || null,
            p_guardian_email: body.guardian_email || null,
            p_address: body.address || null,
            p_stage_number: body.stage_number ?? 1,
            p_parent_reg_number: body.parent_reg_number || null,
            p_stage_pass: body.stage_pass || null,
        });

        if (!rpcErr && rpcData) {
            return jsonResponse(rpcData, 201);
        }

        // Clean fallback for older pre-003 schemas
        if (rpcErr && !rpcErr.message?.includes('Could not find the function')) {
            const status = rpcErr.code === '23505' ? 409 : (rpcErr.code === '42501' ? 403 : 400);
            return errorResponse(rpcErr.message, status);
        }

        const competitionId = String(body.competition_id || '').trim();
        const contestantName = String(body.contestant_name || '').trim();
        const dobRaw = body.dob ? String(body.dob).trim() : '';
        const guardianName = String(body.guardian_name || '').trim();
        const phone = normalizePhone(body.guardian_phone);

        if (!competitionId || !contestantName || !dobRaw || !guardianName || !phone) {
            return errorResponse('Please fill in all required registration fields, including the contestant\'s date of birth.');
        }
        if (!parseDateParts(dobRaw)) {
            return errorResponse('Invalid date of birth format.');
        }

        const { data: comp, error: compErr } = await sbAdmin
            .from('competitions')
            .select('id, name, event_date, venue, fee_amount, is_active, registration_opens_at, registration_closes_at, min_age, max_age, eligible_grades')
            .eq('id', competitionId)
            .maybeSingle();

        if (compErr) throw new HttpError(500, compErr.message);
        if (!comp || !comp.is_active) return errorResponse('This competition is not active.', 400);

        const eventParts = parseDateParts(String(comp.event_date).slice(0, 10));
        if (!eventParts) return errorResponse('Invalid competition event date.', 500);
        if (dobRaw) {
            const dobParts = parseDateParts(dobRaw)!;
            const age = calcAgeAtDate(dobParts, eventParts);
            if (comp.min_age != null && age < comp.min_age) return errorResponse(`Minimum age is ${comp.min_age}.`, 400);
            if (comp.max_age != null && age > comp.max_age) return errorResponse(`Maximum age is ${comp.max_age}.`, 400);
        }

        const { data: regNumber, error: seqErr } = await sbAdmin.rpc('next_reg_number', { p_year: eventParts.y });
        if (seqErr || !regNumber) throw new HttpError(500, seqErr?.message || 'Failed to generate registration number.');

        const { data: inserted, error: insertErr } = await sbAdmin
            .from('registrations')
            .insert({
                reg_number: regNumber,
                competition_id: comp.id,
                contestant_name: contestantName,
                dob: dobRaw || null,
                gender: body.gender || null,
                grade_id: body.grade_id || null,
                grade_label: body.grade_label || null,
                school_name: body.school_name || null,
                guardian_name: guardianName,
                guardian_phone: phone,
                guardian_email: body.guardian_email || null,
                address: body.address || null,
                status: 'pending_review',
            })
            .select('id, reg_number, guardian_phone')
            .single();

        if (insertErr) throw new HttpError(insertErr.code === '23505' ? 409 : 500, insertErr.message);

        const { data: tpl } = await sbAdmin.from('sms_templates').select('body, is_enabled').eq('key', 'confirmation').maybeSingle();
        if (tpl?.is_enabled && tpl.body) {
            const msg = renderTemplate(tpl.body, {
                guardian_name: guardianName,
                contestant_name: contestantName,
                reg_number: inserted.reg_number,
                competition_name: comp.name,
                event_date: formatDateLabel(comp.event_date),
                venue: comp.venue || 'TBA',
                fee_amount: comp.fee_amount ?? 0,
            });
            await sendSms(sbAdmin, { phone: inserted.guardian_phone, message: msg, type: 'confirmation', registrationId: inserted.id, competitionId: comp.id });
        }

        return jsonResponse({ reg_number: inserted.reg_number, phone: inserted.guardian_phone }, 201);
    } catch (err) {
        if (err instanceof HttpError) return errorResponse(err.message, err.status);
        const msg = err instanceof Error ? err.message : 'Unexpected server error.';
        return errorResponse(msg, 500);
    }
});
