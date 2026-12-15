import { createClient, SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2';

export class HttpError extends Error {
    status: number;
    constructor(status: number, message: string) {
        super(message);
        this.status = status;
    }
}

export function getServiceClient(): SupabaseClient {
    const url = Deno.env.get('SUPABASE_URL');
    const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
    if (!url || !key) {
        throw new HttpError(500, 'Supabase server environment variables are not configured.');
    }
    return createClient(url, key, { auth: { persistSession: false } });
}

export async function verifyAdmin(
    req: Request,
    sbAdmin: SupabaseClient,
): Promise<{ userId: string; email: string }> {
    const authHeader = req.headers.get('Authorization') || '';
    if (!authHeader.startsWith('Bearer ')) {
        throw new HttpError(401, 'Missing authorization header.');
    }
    const token = authHeader.slice(7).trim();
    if (!token) {
        throw new HttpError(401, 'Invalid authorization token.');
    }

    const { data: { user }, error: userErr } = await sbAdmin.auth.getUser(token);
    if (userErr || !user) {
        throw new HttpError(401, 'Unauthorized or expired session.');
    }

    const { data: admin, error: adminErr } = await sbAdmin
        .from('admins')
        .select('id, email')
        .eq('id', user.id)
        .maybeSingle();

    if (adminErr) {
        throw new HttpError(500, adminErr.message);
    }
    if (!admin) {
        throw new HttpError(403, 'Forbidden: admin access required.');
    }

    return { userId: admin.id, email: admin.email };
}

export function normalizePhone(input: unknown): string | null {
    const d = String(input ?? '').replace(/\D/g, '');
    if (!d) return null;
    if (d.startsWith('233') && d.length === 12) return d;
    if (d.startsWith('0') && d.length === 10) return '233' + d.slice(1);
    if (d.length === 9) return '233' + d;
    return null;
}

export function formatDateLabel(dateStr: string | null | undefined): string {
    if (!dateStr) return 'TBA';
    const match = String(dateStr).match(/^(\d{4})-(\d{2})-(\d{2})/);
    const d = match
        ? new Date(Date.UTC(Number(match[1]), Number(match[2]) - 1, Number(match[3])))
        : new Date(dateStr);
    if (Number.isNaN(d.getTime())) return String(dateStr);
    return d.toLocaleDateString('en-GB', {
        day: 'numeric',
        month: 'short',
        year: 'numeric',
        timeZone: 'UTC',
    });
}

export function guardianFirstName(input: unknown): string {
    const clean = String(input ?? '').trim().replace(/\s+/g, ' ');
    if (!clean) return '';
    const parts = clean.split(' ');
    const titles = new Set(['mr', 'mrs', 'miss', 'ms', 'dr', 'prof', 'rev', 'sir', 'madam', 'pastor', 'mx']);
    while (parts.length > 1 && titles.has(parts[0].replace(/[^a-zA-Z]/g, '').toLowerCase())) {
        parts.shift();
    }
    return parts[0] || '';
}

export function renderTemplate(
    template: string,
    vars: Record<string, string | number | null | undefined>,
): string {
    const resolved: Record<string, string | number | null | undefined> = { ...vars };
    if (resolved.guardian_first_name === undefined && resolved.guardian_name !== undefined) {
        resolved.guardian_first_name = guardianFirstName(resolved.guardian_name);
    }
    let out = template;
    for (const [k, v] of Object.entries(resolved)) {
        out = out.replaceAll(`{${k}}`, String(v ?? ''));
    }
    return out;
}

export interface SendSmsOptions {
    phone: string;
    message: string;
    type: 'confirmation' | 'approval' | 'rejection' | 'reminder' | 'stage_advancement' | 'test';
    registrationId?: string | null;
    competitionId?: string | null;
    createdBy?: string | null;
    force?: boolean;
}

export interface SendSmsResult {
    ok: boolean;
    skipped?: boolean;
    error?: string;
}

export async function sendSms(
    sbAdmin: SupabaseClient,
    opts: SendSmsOptions,
): Promise<SendSmsResult> {
    const { data: settings, error: settingsErr } = await sbAdmin
        .from('sms_settings')
        .select('provider, sender_id, api_key, is_active')
        .eq('id', 1)
        .maybeSingle();

    if (settingsErr) {
        return { ok: false, error: settingsErr.message };
    }

    if (!settings || (!opts.force && !settings.is_active)) {
        return { ok: false, skipped: true, error: 'SMS sending is currently disabled.' };
    }

    if (!settings.api_key) {
        const msg = 'SMS API key is not configured.';
        await logSms(sbAdmin, opts, settings.provider, 'failed', null, msg);
        return { ok: false, error: msg };
    }

    if (!settings.sender_id) {
        const msg = 'SMS Sender ID is not configured.';
        await logSms(sbAdmin, opts, settings.provider, 'failed', null, msg);
        return { ok: false, error: msg };
    }

    try {
        const endpoint = `https://api.mnotify.com/api/sms/quick?key=${encodeURIComponent(settings.api_key)}`;
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), 12000);

        let res: Response;
        try {
            res = await fetch(endpoint, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    recipient: [opts.phone],
                    sender: settings.sender_id,
                    message: opts.message,
                    is_schedule: false,
                    schedule_date: '',
                }),
                signal: controller.signal,
            });
        } finally {
            clearTimeout(timer);
        }

        const payload = await res.json().catch(() => ({ rawStatus: res.status }));
        const codeStr = String(payload?.code ?? '');
        const statusStr = String(payload?.status ?? '').toLowerCase();
        const ok = res.ok && (statusStr === 'success' || codeStr === '2000');

        const errMsg = ok
            ? null
            : String(payload?.message || payload?.error || `Provider returned HTTP ${res.status}`);

        await logSms(
            sbAdmin,
            opts,
            settings.provider,
            ok ? 'sent' : 'failed',
            payload,
            errMsg,
        );

        return ok ? { ok: true } : { ok: false, error: errMsg ?? 'SMS delivery failed.' };
    } catch (err) {
        const errMsg = err instanceof Error ? err.message : 'Network error sending SMS.';
        await logSms(sbAdmin, opts, settings.provider, 'failed', null, errMsg);
        return { ok: false, error: errMsg };
    }
}

async function logSms(
    sbAdmin: SupabaseClient,
    opts: SendSmsOptions,
    provider: string,
    status: 'sent' | 'failed',
    providerResponse: unknown,
    errorMessage: string | null,
): Promise<void> {
    await sbAdmin.from('sms_logs').insert({
        registration_id: opts.registrationId ?? null,
        competition_id: opts.competitionId ?? null,
        type: opts.type,
        phone: opts.phone,
        message: opts.message,
        status,
        provider: provider || 'mnotify',
        provider_response: providerResponse,
        error_message: errorMessage,
        created_by: opts.createdBy ?? null,
    });
}
