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

        const competitionId = String(body.competition_id || '').trim();
        const contestantName = String(body.contestant_name || '').trim();
        const dobRaw = String(body.dob || '').trim();
        const gradeId = body.grade_id ? String(body.grade_id).trim() : null;
        const rawGradeLabel = body.grade_label ? String(body.grade_label).trim() : null;
        const guardianName = String(body.guardian_name || '').trim();
        const phone = normalizePhone(body.guardian_phone);
        const gender = body.gender ? String(body.gender).trim() : null;
        const schoolName = body.school_name ? String(body.school_name).trim() : null;
        const guardianEmail = body.guardian_email ? String(body.guardian_email).trim() : null;
        const address = body.address ? String(body.address).trim() : null;

        if (!competitionId || !contestantName || !dobRaw || !guardianName) {
            return errorResponse('Please fill in all required registration fields.');
        }
        if (!phone) {
            return errorResponse('Please enter a valid Ghana phone number.');
        }
        if (gender && gender !== 'Male' && gender !== 'Female') {
            return errorResponse('Invalid gender selection.');
        }
        if (guardianEmail && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(guardianEmail)) {
            return errorResponse('Please enter a valid guardian email address.');
        }

        const dobParts = parseDateParts(dobRaw);
        if (!dobParts) {
            return errorResponse('Invalid date of birth format.');
        }

        const sbAdmin = getServiceClient();

        const { data: comp, error: compErr } = await sbAdmin
            .from('competitions')
            .select(`
                id, name, event_date, venue, fee_amount, is_active,
                registration_opens_at, registration_closes_at,
                min_age, max_age, eligible_grades, eligibility_note,
                min_grade:min_grade_id(id, label, sort_order),
                max_grade:max_grade_id(id, label, sort_order)
            `)
            .eq('id', competitionId)
            .maybeSingle();

        if (compErr) throw new HttpError(500, compErr.message);
        if (!comp || !comp.is_active) {
            return errorResponse('This competition is not active.', 400);
        }

        const now = Date.now();
        const opensAt = new Date(comp.registration_opens_at).getTime();
        const closesAt = new Date(comp.registration_closes_at).getTime();
        if (now < opensAt || now > closesAt) {
            return errorResponse('Registration is currently closed for this competition.', 400);
        }

        const eventParts = parseDateParts(String(comp.event_date).slice(0, 10));
        if (!eventParts) {
            return errorResponse('Competition event date is invalid.', 500);
        }

        const dobTime = Date.UTC(dobParts.y, dobParts.m - 1, dobParts.d);
        const eventTime = Date.UTC(eventParts.y, eventParts.m - 1, eventParts.d);
        if (dobTime > eventTime) {
            return errorResponse('Date of birth cannot be after the competition event date.', 400);
        }

        const age = calcAgeAtDate(dobParts, eventParts);
        if (comp.min_age != null && age < comp.min_age) {
            return errorResponse(`Contestant does not meet the minimum age (${comp.min_age}).`, 400);
        }
        if (comp.max_age != null && age > comp.max_age) {
            return errorResponse(`Contestant exceeds the maximum age (${comp.max_age}).`, 400);
        }

        const manualGrades = Array.isArray(comp.eligible_grades)
            ? comp.eligible_grades.map((g: unknown) => String(g).trim()).filter(Boolean)
            : [];
        const minGrade = Array.isArray(comp.min_grade) ? comp.min_grade[0] : comp.min_grade;
        const maxGrade = Array.isArray(comp.max_grade) ? comp.max_grade[0] : comp.max_grade;

        let resolvedGradeId: string | null = null;
        let resolvedGradeLabel: string | null = rawGradeLabel;

        if (manualGrades.length > 0) {
            if (!rawGradeLabel) {
                return errorResponse('Please select your child\'s current grade.', 400);
            }
            const matched = manualGrades.find(
                (g: string) => g.toLowerCase() === rawGradeLabel.toLowerCase(),
            );
            if (!matched) {
                return errorResponse(
                    `Selected grade is not eligible. Allowed grades: ${manualGrades.join(', ')}.`,
                    400,
                );
            }
            resolvedGradeLabel = matched;
        } else if (minGrade || maxGrade) {
            if (!gradeId) {
                return errorResponse('Please select a valid grade level.', 400);
            }
            const { data: grade, error: gradeErr } = await sbAdmin
                .from('grade_levels')
                .select('id, label, sort_order, is_active')
                .eq('id', gradeId)
                .maybeSingle();

            if (gradeErr) throw new HttpError(500, gradeErr.message);
            if (!grade || !grade.is_active) {
                return errorResponse('Selected grade level is invalid.', 400);
            }
            if (minGrade && grade.sort_order < minGrade.sort_order) {
                return errorResponse(`Minimum eligible grade is ${minGrade.label}.`, 400);
            }
            if (maxGrade && grade.sort_order > maxGrade.sort_order) {
                return errorResponse(`Maximum eligible grade is ${maxGrade.label}.`, 400);
            }
            resolvedGradeId = grade.id;
            resolvedGradeLabel = grade.label;
        }

        const { data: regNumber, error: seqErr } = await sbAdmin.rpc('next_reg_number', {
            p_year: eventParts.y,
        });
        if (seqErr || !regNumber) {
            throw new HttpError(500, seqErr?.message || 'Failed to generate registration number.');
        }

        const { data: inserted, error: insertErr } = await sbAdmin
            .from('registrations')
            .insert({
                reg_number: regNumber,
                competition_id: comp.id,
                contestant_name: contestantName,
                dob: dobRaw,
                gender,
                grade_id: resolvedGradeId,
                grade_label: resolvedGradeLabel,
                school_name: schoolName,
                guardian_name: guardianName,
                guardian_phone: phone,
                guardian_email: guardianEmail,
                address,
                status: 'pending_review',
            })
            .select('id, reg_number, guardian_phone')
            .single();

        if (insertErr) {
            if (insertErr.code === '23505') {
                return errorResponse(
                    'This contestant appears to already be registered for this competition with that phone number.',
                    409,
                );
            }
            throw new HttpError(500, insertErr.message);
        }

        const { data: tpl } = await sbAdmin
            .from('sms_templates')
            .select('body, is_enabled')
            .eq('key', 'confirmation')
            .maybeSingle();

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
            await sendSms(sbAdmin, {
                phone: inserted.guardian_phone,
                message: msg,
                type: 'confirmation',
                registrationId: inserted.id,
                competitionId: comp.id,
            });
        }

        return jsonResponse({
            reg_number: inserted.reg_number,
            phone: inserted.guardian_phone,
        }, 201);
    } catch (err) {
        if (err instanceof HttpError) return errorResponse(err.message, err.status);
        const msg = err instanceof Error ? err.message : 'Unexpected server error.';
        return errorResponse(msg, 500);
    }
});
