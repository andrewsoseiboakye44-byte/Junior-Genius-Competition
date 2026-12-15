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

const DEFAULT_TEMPLATES: Record<'approve' | 'reject', string> = {
    approve:
        'Congratulations {guardian_name}! {contestant_name} ({reg_number}) is approved. Download and print your registration form for stage day.',
    reject:
        'Dear {guardian_name}, registration {reg_number} for {contestant_name} was not approved for {competition_name}.',
};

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

        const ids = Array.isArray(body.registration_ids)
            ? body.registration_ids.map((id: unknown) => String(id).trim()).filter(Boolean)
            : [];
        const action = String(body.action || '').trim();
        const sendSmsFlag = Boolean(body.send_sms);
        const includeReason = Boolean(body.include_reason);
        const reason = body.reason ? String(body.reason).trim() : null;

        if (!ids.length || ids.length > 500 || (action !== 'approve' && action !== 'reject')) {
            return errorResponse('Provide between 1 and 500 registration_ids and a valid action.');
        }

        const newStatus = action === 'approve' ? 'approved' : 'rejected';

        const { data: updatedRows, error: updateErr } = await sbAdmin
            .from('registrations')
            .update({
                status: newStatus,
                review_notes: reason,
                reviewed_by: admin.userId,
                reviewed_at: new Date().toISOString(),
            })
            .in('id', ids)
            .select(`
                id, reg_number, competition_id, contestant_name, guardian_name, guardian_phone,
                competition:competition_id(id, name, event_date, venue, fee_amount)
            `);

        if (updateErr) throw new HttpError(500, updateErr.message);

        let sent = 0;
        let failed = 0;

        if (sendSmsFlag && updatedRows?.length) {
            const tplKey = action === 'approve' ? 'approval' : 'rejection';
            const { data: tpl } = await sbAdmin
                .from('sms_templates')
                .select('body')
                .eq('key', tplKey)
                .maybeSingle();

            const LEGACY_APPROVAL =
                'Congratulations {guardian_name}! {contestant_name} ({reg_number}) has been APPROVED for {competition_name} on {event_date} at {venue}.';
            let rawTpl = tpl?.body?.trim() || DEFAULT_TEMPLATES[action];
            if (tplKey === 'approval' && rawTpl === LEGACY_APPROVAL) {
                rawTpl = DEFAULT_TEMPLATES.approve;
            }

            for (const row of updatedRows) {
                const comp = Array.isArray(row.competition) ? row.competition[0] : row.competition;
                let message = renderTemplate(rawTpl, {
                    guardian_name: row.guardian_name,
                    guardian_first_name: guardianFirstName(row.guardian_name),
                    contestant_name: row.contestant_name,
                    reg_number: row.reg_number,
                    competition_name: comp?.name || 'Junior Genius Competition',
                    event_date: formatDateLabel(comp?.event_date),
                    venue: comp?.venue || 'TBA',
                    fee_amount: comp?.fee_amount ?? 0,
                    reason: includeReason && reason ? reason : '',
                }).trim();

                if (action === 'reject' && includeReason && reason && !rawTpl.includes('{reason}')) {
                    message = `${message} Reason: ${reason}`;
                }

                const res = await sendSms(sbAdmin, {
                    phone: row.guardian_phone,
                    message,
                    type: tplKey,
                    registrationId: row.id,
                    competitionId: row.competition_id,
                    createdBy: admin.userId,
                });
                if (res.ok) sent++;
                else failed++;
            }
        }

        return jsonResponse({
            ok: true,
            updated: updatedRows?.length ?? 0,
            sent,
            failed,
        });
    } catch (err) {
        if (err instanceof HttpError) return errorResponse(err.message, err.status);
        const msg = err instanceof Error ? err.message : 'Unexpected server error.';
        return errorResponse(msg, 500);
    }
});
