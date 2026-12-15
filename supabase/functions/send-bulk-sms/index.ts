import { errorResponse, handleOptions, jsonResponse } from '../_shared/cors.ts';
import {
    formatDateLabel,
    getServiceClient,
    guardianFirstName,
    HttpError,
    renderTemplate,
    sendSms,
    verifyAdmin,
} from '../_shared/sms.ts';

Deno.serve(async (req) => {
    const preflight = handleOptions(req);
    if (preflight) return preflight;
    if (req.method !== 'POST') return errorResponse('Method not allowed', 405);

    try {
        const sbAdmin = getServiceClient();
        const admin = await verifyAdmin(req, sbAdmin);

        const body = await req.json().catch(() => null);
        if (!body || typeof body !== 'object') {
            return errorResponse('Invalid JSON payload.');
        }

        const competitionId = String(body.competition_id || '').trim();
        const audience = String(body.audience || '').trim();
        const messageTemplate = String(body.message || '').trim();

        if (!competitionId || !messageTemplate) {
            return errorResponse('Competition and message are required.');
        }
        if (messageTemplate.length > 480) {
            return errorResponse('Message must be 480 characters or fewer.');
        }
        if (!['approved', 'pending', 'approved_pending', 'qualified', 'all'].includes(audience)) {
            return errorResponse('Invalid audience filter.');
        }

        const { data: comp, error: compErr } = await sbAdmin
            .from('competitions')
            .select('id, name, event_date, venue')
            .eq('id', competitionId)
            .maybeSingle();

        if (compErr) throw new HttpError(500, compErr.message);
        if (!comp) return errorResponse('Competition not found.', 404);

        let q = sbAdmin
            .from('registrations')
            .select('id, reg_number, contestant_name, guardian_name, guardian_phone')
            .eq('competition_id', competitionId);

        if (audience === 'approved') q = q.eq('status', 'approved');
        else if (audience === 'pending') q = q.eq('status', 'pending_review');
        else if (audience === 'approved_pending') q = q.in('status', ['approved', 'pending_review']);
        else if (audience === 'qualified') q = q.eq('qualification_status', 'qualified');

        const { data: recipients, error: recErr } = await q;
        if (recErr) throw new HttpError(500, recErr.message);

        if (!recipients?.length) {
            return errorResponse('No matching recipients found for this audience.', 400);
        }

        let sent = 0;
        let failed = 0;

        for (const r of recipients) {
            const personalized = renderTemplate(messageTemplate, {
                guardian_name: r.guardian_name,
                guardian_first_name: guardianFirstName(r.guardian_name),
                contestant_name: r.contestant_name,
                reg_number: r.reg_number,
                competition_name: comp.name,
                event_date: formatDateLabel(comp.event_date),
                venue: comp.venue || 'TBA',
            });

            const res = await sendSms(sbAdmin, {
                phone: r.guardian_phone,
                message: personalized,
                type: 'reminder',
                registrationId: r.id,
                competitionId: comp.id,
                createdBy: admin.userId,
            });

            if (res.ok) sent++;
            else failed++;
        }

        return jsonResponse({ sent, failed, total: recipients.length });
    } catch (err) {
        if (err instanceof HttpError) return errorResponse(err.message, err.status);
        const msg = err instanceof Error ? err.message : 'Unexpected server error.';
        return errorResponse(msg, 500);
    }
});
