import { errorResponse, handleOptions, jsonResponse } from '../_shared/cors.ts';
import { getServiceClient, HttpError, normalizePhone } from '../_shared/sms.ts';

Deno.serve(async (req) => {
    const preflight = handleOptions(req);
    if (preflight) return preflight;
    if (req.method !== 'POST') return errorResponse('Method not allowed', 405);

    try {
        const body = await req.json().catch(() => null);
        if (!body || typeof body !== 'object') {
            return errorResponse('Invalid JSON payload.');
        }

        const regNumber = String(body.reg_number || '').trim().toUpperCase();
        const phone = normalizePhone(body.phone);

        if (!regNumber) return errorResponse('Please enter your registration number.');
        if (!phone) return errorResponse('Please enter a valid guardian phone number.');

        const sbAdmin = getServiceClient();

        const { data: rpcData, error: rpcErr } = await sbAdmin.rpc('verify_registration', {
            p_reg_number: regNumber,
            p_phone: phone,
        });

        if (!rpcErr && rpcData?.registration) {
            return jsonResponse(rpcData);
        }

        if (rpcErr && !rpcErr.message?.includes('Could not find the function')) {
            return errorResponse(rpcErr.message, rpcErr.code === 'P0002' ? 404 : 400);
        }

        const { data: registration, error } = await sbAdmin
            .from('registrations')
            .select(`
                id, reg_number, contestant_name, dob, gender, school_name, grade_label,
                guardian_name, guardian_phone, guardian_email, address,
                status, review_notes, stage_id, stage_number, qualification_status, created_at,
                competition:competition_id(id, name, has_stages, competition_rules, event_date, venue, fee_amount, fee_note),
                grade:grade_id(id, label)
            `)
            .eq('reg_number', regNumber)
            .eq('guardian_phone', phone)
            .maybeSingle();

        if (error) throw new HttpError(500, error.message);
        if (!registration) {
            return errorResponse('No registration found matching that registration number and phone number.', 404);
        }

        return jsonResponse({ registration });
    } catch (err) {
        if (err instanceof HttpError) return errorResponse(err.message, err.status);
        const msg = err instanceof Error ? err.message : 'Unexpected server error.';
        return errorResponse(msg, 500);
    }
});
