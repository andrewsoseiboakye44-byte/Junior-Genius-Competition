import { errorResponse, handleOptions, jsonResponse } from '../_shared/cors.ts';
import { getServiceClient, HttpError, verifyAdmin } from '../_shared/sms.ts';

function maskApiKey(key: string): string {
    if (!key) return '';
    if (key.length <= 6) return '••••••';
    return `${key.slice(0, 3)}••••••${key.slice(-4)}`;
}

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

        const action = String(body.action || '').trim();

        if (action === 'get') {
            const { data, error } = await sbAdmin
                .from('sms_settings')
                .select('provider, sender_id, api_key, is_active, updated_at')
                .eq('id', 1)
                .maybeSingle();

            if (error) throw new HttpError(500, error.message);

            const apiKey = data?.api_key || '';
            return jsonResponse({
                settings: {
                    provider: data?.provider || 'mnotify',
                    sender_id: data?.sender_id || '',
                    is_active: Boolean(data?.is_active),
                    api_key_set: Boolean(apiKey),
                    api_key_masked: maskApiKey(apiKey),
                },
            });
        }

        if (action === 'update') {
            const provider = String(body.provider || 'mnotify').trim();
            const senderId = String(body.sender_id || '').trim();
            const isActive = Boolean(body.is_active);
            const apiKey = body.api_key !== undefined ? String(body.api_key).trim() : null;

            if (provider !== 'mnotify') {
                return errorResponse('Unsupported SMS provider.');
            }
            if (senderId.length > 11) {
                return errorResponse('Sender ID must be 11 characters or fewer.');
            }

            const { data: existing } = await sbAdmin
                .from('sms_settings')
                .select('api_key')
                .eq('id', 1)
                .maybeSingle();

            const nextKey = apiKey ? apiKey : (existing?.api_key || '');
            if (isActive && (!nextKey || !senderId)) {
                return errorResponse('Sender ID and API key are required before activating SMS sending.');
            }

            const { error } = await sbAdmin
                .from('sms_settings')
                .upsert({
                    id: 1,
                    provider,
                    sender_id: senderId,
                    api_key: nextKey,
                    is_active: isActive,
                    updated_by: admin.userId,
                }, { onConflict: 'id' });

            if (error) throw new HttpError(500, error.message);

            return jsonResponse({ ok: true });
        }

        return errorResponse('Invalid action. Expected "get" or "update".');
    } catch (err) {
        if (err instanceof HttpError) return errorResponse(err.message, err.status);
        const msg = err instanceof Error ? err.message : 'Unexpected server error.';
        return errorResponse(msg, 500);
    }
});
