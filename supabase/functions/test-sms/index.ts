import { errorResponse, handleOptions, jsonResponse } from '../_shared/cors.ts';
import {
    getServiceClient,
    HttpError,
    normalizePhone,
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

        const phone = normalizePhone(body.phone);
        if (!phone) {
            return errorResponse('Please enter a valid Ghana phone number.');
        }

        const result = await sendSms(sbAdmin, {
            phone,
            message: 'Junior Genius Competition: This is a test SMS from your admin settings.',
            type: 'test',
            createdBy: admin.userId,
            force: true,
        });

        return jsonResponse({ ok: result.ok, error: result.error || null });
    } catch (err) {
        if (err instanceof HttpError) return errorResponse(err.message, err.status);
        const msg = err instanceof Error ? err.message : 'Unexpected server error.';
        return errorResponse(msg, 500);
    }
});
