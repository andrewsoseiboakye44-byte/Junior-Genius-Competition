/* ============================================================
   register.js — Registration flow (register.html)
   Depends on: config.js, utils.js
   ============================================================ */

renderPublicNav('register.html');
renderSiteFooter();

let competition = null;
let legacyGrades = [];
let gradeMode = 'open'; // 'manual' | 'legacy' | 'open'
let eligible = false;

(async function init() {
    const loadingEl = document.getElementById('loading');
    const closedEl = document.getElementById('closedMsg');

    if (!sb) {
        loadingEl.classList.add('d-none');
        closedEl.innerHTML = '<i class="bi bi-exclamation-triangle me-2"></i><strong>Setup required.</strong> Please configure Supabase in <code>assets/js/config.js</code>.';
        closedEl.classList.remove('d-none');
        return;
    }

    const { data: comp, error: compErr } = await fetchActiveCompetition();

    if (compErr) {
        loadingEl.classList.add('d-none');
        closedEl.innerHTML = `<i class="bi bi-exclamation-circle me-2"></i><strong>Unable to load competition.</strong> ${escapeHtml(compErr.message)}`;
        closedEl.classList.remove('d-none');
        return;
    }

    if (!comp) {
        loadingEl.classList.add('d-none');
        closedEl.classList.remove('d-none');
        return;
    }

    const win = getCompetitionWindowState(comp);

    if (!win.open) {
        loadingEl.classList.add('d-none');
        closedEl.innerHTML = win.state === 'scheduled'
            ? `<i class="bi bi-clock me-2"></i><strong>Registration hasn't opened yet.</strong> Opens on ${escapeHtml(formatDateTime(comp.registration_opens_at))}.`
            : `<i class="bi bi-x-circle me-2"></i><strong>Registration has closed.</strong> Deadline was ${escapeHtml(formatDateTime(comp.registration_closes_at))}.`;
        closedEl.classList.remove('d-none');
        return;
    }

    competition = comp;
    const manualGrades = Array.isArray(comp.eligible_grades)
        ? comp.eligible_grades.map(g => String(g).trim()).filter(Boolean)
        : [];

    if (manualGrades.length > 0) {
        gradeMode = 'manual';
    } else if (comp.min_grade || comp.max_grade) {
        gradeMode = 'legacy';
        const { data: g, error: gradeErr } = await sb.from('grade_levels')
            .select('*').eq('is_active', true).order('sort_order');
        if (gradeErr) {
            loadingEl.classList.add('d-none');
            closedEl.innerHTML = `<i class="bi bi-exclamation-circle me-2"></i><strong>Unable to load grade levels.</strong> ${escapeHtml(gradeErr.message)}`;
            closedEl.classList.remove('d-none');
            return;
        }
        legacyGrades = g || [];
    } else {
        gradeMode = 'open';
    }

    loadingEl.classList.add('d-none');
    document.getElementById('mainWrap').classList.remove('d-none');
    document.getElementById('compStatusPill').textContent = 'Registration Open';
    document.getElementById('compTitle').textContent = comp.name;

    const metaPills = [
        `<span class="comp-meta-pill"><i class="bi bi-calendar-event"></i>${escapeHtml(formatDate(comp.event_date))}</span>`,
        comp.venue ? `<span class="comp-meta-pill"><i class="bi bi-geo-alt"></i>${escapeHtml(comp.venue)}</span>` : '',
        `<span class="comp-meta-pill"><i class="bi bi-cash-coin"></i>Fee: GHS ${escapeHtml(comp.fee_amount ?? 0)}${comp.fee_note ? ` (${escapeHtml(comp.fee_note)})` : ''}</span>`,
        `<span class="comp-meta-pill"><i class="bi bi-clock"></i>Closes ${escapeHtml(formatDateTime(comp.registration_closes_at))}</span>`,
    ].filter(Boolean);
    document.getElementById('compMeta').innerHTML = metaPills.join('');

    document.getElementById('eligRequirements').innerHTML =
        `<i class="bi bi-info-circle me-2"></i><strong>Eligibility:</strong> ${escapeHtml(formatEligibilitySummary(comp))}`;

    if (comp.event_date) {
        document.getElementById('checkDob').max = String(comp.event_date).slice(0, 10);
    }

    setupFlyer(comp);

    const gradeSelectWrap = document.getElementById('gradeSelectWrap');
    const gradeTextWrap = document.getElementById('gradeTextWrap');
    const gradeSelect = document.getElementById('checkGrade');
    const gradeHint = document.getElementById('checkGradeHint');
    const gradeLabelEl = document.getElementById('checkGradeLabel');

    if (gradeMode === 'manual') {
        gradeSelectWrap.classList.remove('d-none');
        gradeTextWrap.classList.add('d-none');
        if (gradeLabelEl) gradeLabelEl.textContent = 'Eligible Grade / Class *';
        manualGrades.forEach(label => {
            gradeSelect.insertAdjacentHTML('beforeend',
                `<option value="${escapeHtml(label)}">${escapeHtml(label)}</option>`);
        });
        gradeSelect.insertAdjacentHTML('beforeend',
            '<option value="__OTHER__">Other / Not listed</option>');
        if (manualGrades.length === 1) {
            gradeSelect.value = manualGrades[0];
        }
        if (gradeHint) {
            gradeHint.textContent = `Showing ${manualGrades.length} eligible option(s) set for this competition.`;
        }
    } else if (gradeMode === 'legacy') {
        const minOrder = comp.min_grade?.sort_order ?? -Infinity;
        const maxOrder = comp.max_grade?.sort_order ?? Infinity;
        const allowedLegacy = legacyGrades.filter(
            gr => gr.sort_order >= minOrder && gr.sort_order <= maxOrder,
        );
        const listToRender = allowedLegacy.length ? allowedLegacy : legacyGrades;

        gradeSelectWrap.classList.remove('d-none');
        gradeTextWrap.classList.add('d-none');
        if (gradeLabelEl) gradeLabelEl.textContent = 'Eligible Grade *';
        listToRender.forEach(gr => {
            gradeSelect.insertAdjacentHTML('beforeend',
                `<option value="${escapeHtml(gr.id)}">${escapeHtml(gr.label)}</option>`);
        });
        gradeSelect.insertAdjacentHTML('beforeend',
            '<option value="__OTHER__">Other / Grade not listed</option>');
        if (gradeHint && allowedLegacy.length) {
            gradeHint.textContent = `Showing ${allowedLegacy.length} eligible grade(s) for this competition.`;
        }
    } else {
        gradeSelectWrap.classList.add('d-none');
        gradeSelect.required = false;
        gradeTextWrap.classList.remove('d-none');
    }

    document.getElementById('eligForm').addEventListener('submit', checkEligibility);
    document.getElementById('backToStep1Btn').addEventListener('click', goBackToStep1);
    document.getElementById('s1').addEventListener('click', () => {
        if (eligible) goBackToStep1();
    });
    document.getElementById('regForm').addEventListener('submit', submitForm);
    document.getElementById('regForm').addEventListener('input', (e) => {
        if (e.target.classList?.contains('is-invalid')) e.target.classList.remove('is-invalid');
    });
})();

function setupFlyer(comp) {
    const rawUrl = String(comp?.flyer_url || '').trim();
    if (!/^https?:\/\//i.test(rawUrl)) return;

    const card = document.getElementById('flyerCard');
    const img = document.getElementById('compFlyerImg');
    const modalImg = document.getElementById('flyerModalImg');
    const zoomBtn = document.getElementById('zoomFlyerBtn');
    const mobileBtn = document.getElementById('mobileFlyerBtn');
    const modalEl = document.getElementById('flyerModal');
    if (!card || !img) return;

    img.alt = `${comp.name || 'Competition'} flyer`;
    img.src = rawUrl;
    if (modalImg) modalImg.src = rawUrl;
    document.getElementById('flyerModalLabel').textContent = comp.name || 'Competition Flyer';

    img.addEventListener('load', () => {
        card.classList.remove('d-none');
        mobileBtn?.classList.remove('d-none');
    });
    img.addEventListener('error', () => {
        card.classList.add('d-none');
        mobileBtn?.classList.add('d-none');
    });

    if (modalEl && window.bootstrap?.Modal) {
        const flyerModal = new bootstrap.Modal(modalEl);
        img.addEventListener('click', () => flyerModal.show());
        zoomBtn?.addEventListener('click', () => flyerModal.show());
        mobileBtn?.addEventListener('click', () => flyerModal.show());
    }
}

function goBackToStep1() {
    eligible = false;
    document.getElementById('step2').classList.add('d-none');
    document.getElementById('step1').classList.remove('d-none');
    const s1 = document.getElementById('s1');
    s1.classList.remove('completed');
    s1.classList.add('active');
    document.getElementById('s1Num').textContent = '1';
    document.getElementById('s2').classList.remove('active');
    document.getElementById('formError').classList.add('d-none');
    window.scrollTo({ top: 0, behavior: 'smooth' });
}

/* ===== Step 1 — Eligibility check ===== */
function checkEligibility(e) {
    e.preventDefault();
    const dob = document.getElementById('checkDob').value;
    const out = document.getElementById('eligResult');

    if (!dob) {
        out.innerHTML = '<div class="sb-alert sb-alert-warning">Please enter your child\'s date of birth to continue.</div>';
        return;
    }

    const eventDate = parseLocalDate(String(competition.event_date).slice(0, 10));
    const dobDate = parseLocalDate(dob);

    if (!eventDate || !dobDate) {
        out.innerHTML = '<div class="sb-alert sb-alert-danger">Please enter a valid date of birth.</div>';
        return;
        continu
    }

    if (dobDate > eventDate) {
        out.innerHTML = '<div class="sb-alert sb-alert-danger">Date of birth is after the event date. Please check.</div>';
        return;
    }

    let age = eventDate.getFullYear() - dobDate.getFullYear();
    const m = eventDate.getMonth() - dobDate.getMonth();
    if (m < 0 || (m === 0 && eventDate.getDate() < dobDate.getDate())) age--;

    if (competition.min_age != null && age < competition.min_age) {
        out.innerHTML = `<div class="sb-alert sb-alert-danger">
      <i class="bi bi-x-circle me-2"></i>
      <strong>Not eligible.</strong> Minimum age is <strong>${escapeHtml(competition.min_age)}</strong>
      (as of event date). Your child would be <strong>${escapeHtml(age)}</strong>.
    </div>`;
        return;
    }
    if (competition.max_age != null && age > competition.max_age) {
        out.innerHTML = `<div class="sb-alert sb-alert-danger">
      <i class="bi bi-x-circle me-2"></i>
      <strong>Not eligible.</strong> Maximum age is <strong>${escapeHtml(competition.max_age)}</strong>
      (as of event date). Your child would be <strong>${escapeHtml(age)}</strong>.
    </div>`;
        return;
    }

    let chosenGradeId = '';
    let chosenGradeLabel = '';

    if (gradeMode === 'manual') {
        const val = document.getElementById('checkGrade').value;
        if (!val) {
            out.innerHTML = '<div class="sb-alert sb-alert-warning">Please select your child\'s current grade or class.</div>';
            return;
        }
        if (val === '__OTHER__') {
            const allowed = competition.eligible_grades.join(', ');
            out.innerHTML = `<div class="sb-alert sb-alert-danger">
        <i class="bi bi-x-circle me-2"></i>
        <strong>Not eligible.</strong> Allowed grades/classes: <strong>${escapeHtml(allowed)}</strong>.
      </div>`;
            return;
        }
        chosenGradeLabel = val;
    } else if (gradeMode === 'legacy') {
        const gradeId = document.getElementById('checkGrade').value;
        if (!gradeId) {
            out.innerHTML = '<div class="sb-alert sb-alert-warning">Please select your child\'s current grade.</div>';
            return;
        }
        if (gradeId === '__OTHER__') {
            const minOrder = competition.min_grade?.sort_order ?? -Infinity;
            const maxOrder = competition.max_grade?.sort_order ?? Infinity;
            const allowed = legacyGrades
                .filter(g => g.sort_order >= minOrder && g.sort_order <= maxOrder)
                .map(g => g.label)
                .join(', ');
            out.innerHTML = `<div class="sb-alert sb-alert-danger">
        <i class="bi bi-x-circle me-2"></i>
        <strong>Not eligible.</strong> Allowed grades: <strong>${escapeHtml(allowed || 'see competition eligibility rules')}</strong>.
      </div>`;
            return;
        }
        const grade = legacyGrades.find(g => String(g.id) === String(gradeId));
        if (!grade) {
            out.innerHTML = '<div class="sb-alert sb-alert-danger">Please select a valid grade level.</div>';
            return;
        }
        if (competition.min_grade && grade.sort_order < competition.min_grade.sort_order) {
            out.innerHTML = `<div class="sb-alert sb-alert-danger">
        <i class="bi bi-x-circle me-2"></i>
        <strong>Not eligible.</strong> Minimum grade is <strong>${escapeHtml(competition.min_grade.label)}</strong>.
      </div>`;
            return;
        }
        if (competition.max_grade && grade.sort_order > competition.max_grade.sort_order) {
            out.innerHTML = `<div class="sb-alert sb-alert-danger">
        <i class="bi bi-x-circle me-2"></i>
        <strong>Not eligible.</strong> Maximum grade is <strong>${escapeHtml(competition.max_grade.label)}</strong>.
      </div>`;
            return;
        }
        chosenGradeId = String(grade.id);
        chosenGradeLabel = grade.label;
    } else {
        chosenGradeLabel = document.getElementById('checkGradeText').value.trim();
    }

    eligible = true;
    out.innerHTML = '';

    document.getElementById('step1').classList.add('d-none');
    document.getElementById('step2').classList.remove('d-none');

    const s1 = document.getElementById('s1');
    s1.classList.remove('active');
    s1.classList.add('completed');
    document.getElementById('s1Num').innerHTML = '<i class="bi bi-check-lg"></i>';
    document.getElementById('s2').classList.add('active');

    document.getElementById('eligibleBanner').innerHTML =
        `<i class="bi bi-check-circle-fill text-success me-1"></i>
     ${chosenGradeLabel ? `${escapeHtml(chosenGradeLabel)} • ` : ''}Age ${escapeHtml(age)} at event date`;

    document.getElementById('regForm').dataset.dob = dob;
    document.getElementById('regForm').dataset.gradeId = chosenGradeId;
    document.getElementById('regForm').dataset.gradeLabel = chosenGradeLabel;

    window.scrollTo({ top: 0, behavior: 'smooth' });
}

/* ===== Step 2 — Form submission ===== */
async function submitForm(e) {
    e.preventDefault();
    if (!eligible) return;

    const form = e.target;
    const btn = document.getElementById('submitBtn');
    const errEl = document.getElementById('formError');
    errEl.classList.add('d-none');
    form.querySelectorAll('.is-invalid').forEach(el => el.classList.remove('is-invalid'));

    const fd = new FormData(form);
    const contestantName = String(fd.get('contestant_name') || '').trim();
    const guardianName = String(fd.get('guardian_name') || '').trim();
    const phone = normalizePhone(fd.get('guardian_phone'));
    const email = String(fd.get('guardian_email') || '').trim();

    if (!contestantName) document.getElementById('contestantName').classList.add('is-invalid');
    if (!guardianName) document.getElementById('guardianName').classList.add('is-invalid');

    if (!contestantName || !guardianName) {
        errEl.textContent = 'Please fill all required fields.';
        errEl.classList.remove('d-none');
        return;
    }
    if (!phone) {
        document.getElementById('guardianPhone').classList.add('is-invalid');
        errEl.textContent = 'Please enter a valid Ghana phone number (e.g. 024 XXX XXXX).';
        errEl.classList.remove('d-none');
        return;
    }
    if (email && !isValidEmail(email)) {
        document.getElementById('guardianEmail').classList.add('is-invalid');
        errEl.textContent = 'Please enter a valid guardian email address (or leave it blank).';
        errEl.classList.remove('d-none');
        return;
    }
    if (!document.getElementById('consent').checked) {
        errEl.textContent = 'Please tick the consent checkbox to continue.';
        errEl.classList.remove('d-none');
        return;
    }

    setBtnLoading(btn, true, 'Registering…');

    try {
        const payload = {
            competition_id: competition.id,
            contestant_name: contestantName,
            dob: form.dataset.dob,
            gender: fd.get('gender') || null,
            grade_id: form.dataset.gradeId || null,
            grade_label: form.dataset.gradeLabel || null,
            school_name: String(fd.get('school_name') || '').trim() || null,
            guardian_name: guardianName,
            guardian_phone: phone,
            guardian_email: email || null,
            address: String(fd.get('address') || '').trim() || null,
        };

        let res;
        const { data: rpcData, error: rpcErr } = await sb.rpc('submit_registration', {
            p_competition_id: payload.competition_id,
            p_contestant_name: payload.contestant_name,
            p_dob: payload.dob,
            p_gender: payload.gender,
            p_grade_id: payload.grade_id,
            p_grade_label: payload.grade_label,
            p_school_name: payload.school_name,
            p_guardian_name: payload.guardian_name,
            p_guardian_phone: payload.guardian_phone,
            p_guardian_email: payload.guardian_email,
            p_address: payload.address,
        });

        if (!rpcErr && rpcData) {
            res = rpcData;
        } else if (isRpcMissingError(rpcErr)) {
            res = await callFunction('submit-registration', payload);
        } else {
            throw new Error(rpcErr?.message || 'Unable to complete registration.');
        }

        sessionStorage.setItem('sb_reg', JSON.stringify({
            reg_number: res.reg_number,
            phone: res.phone,
        }));

        location.href = 'success.html';
    } catch (err) {
        errEl.textContent = err.message;
        errEl.classList.remove('d-none');
        errEl.scrollIntoView({ behavior: 'smooth', block: 'center' });
        setBtnLoading(btn, false);
    }
}
