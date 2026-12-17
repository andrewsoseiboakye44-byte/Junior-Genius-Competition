/* ============================================================
   register.js — Registration flow (register.html)
   Supports Grade-only (hides Age), Age-only (hides Grade),
   Grade & Age, Open, and multi-stage Qualified Advancement.
   Depends on: config.js, utils.js
   ============================================================ */

renderPublicNav('register.html');
renderSiteFooter();

let competition = null;
let allGrades = [];
let eligMode = 'open'; // 'grade' | 'age' | 'grade_and_age' | 'open'
let manualGrades = [];
let eligible = false;
let isAdvancementMode = false;
let verifiedPassState = null;

(async function init() {
    const loadingEl = document.getElementById('loading');
    const closedEl = document.getElementById('closedMsg');
    const closedTextEl = document.getElementById('closedMsgText');
    const params = new URLSearchParams(location.search);
    const passParam = String(params.get('pass') || '').trim().toUpperCase();
    const stageParam = Number(params.get('stage') || 0);

    setupSupportInfo();
    setupPaymentInfo();

    if (!sb) {
        loadingEl.classList.add('d-none');
        closedTextEl.innerHTML = '<i class="bi bi-exclamation-triangle me-2"></i><strong>Setup required.</strong> Please configure Supabase in <code>assets/js/config.js</code>.';
        closedEl.classList.remove('d-none');
        return;
    }

    const { data: comp, error: compErr } = await fetchActiveCompetition();

    if (compErr) {
        loadingEl.classList.add('d-none');
        closedTextEl.innerHTML = `<i class="bi bi-exclamation-circle me-2"></i><strong>Unable to load competition.</strong> ${escapeHtml(compErr.message)}`;
        closedEl.classList.remove('d-none');
        return;
    }

    if (!comp) {
        loadingEl.classList.add('d-none');
        closedEl.classList.remove('d-none');
        return;
    }

    competition = comp;
    eligMode = getCompetitionMode(comp);
    manualGrades = Array.isArray(comp.eligible_grades)
        ? comp.eligible_grades.map(g => String(g).trim()).filter(Boolean)
        : [];

    const stages = getStageList(comp);
    const stage1 = stages.find(s => Number(s.stage_number) === 1) || stages[0];
    const stage1Win = comp.has_stages
        ? getStageWindowState(comp, stage1)
        : getCompetitionWindowState(comp);
    const advStages = comp.has_stages
        ? stages.filter(s => Number(s.stage_number) >= 2 && getStageWindowState(comp, s).open)
        : [];

    const allowStage1 = stage1Win.open;
    const allowAdvStages = advStages.length > 0 || Boolean(passParam);

    if (!allowStage1 && !allowAdvStages) {
        loadingEl.classList.add('d-none');
        const opensAt = stage1?.registration_opens_at || comp.registration_opens_at;
        const closesAt = stage1?.registration_closes_at || comp.registration_closes_at;
        closedTextEl.innerHTML = stage1Win.state === 'scheduled'
            ? `<i class="bi bi-clock me-2"></i><strong>Registration hasn't opened yet.</strong> Opens on ${escapeHtml(formatDateTime(opensAt))}.`
            : `<i class="bi bi-x-circle me-2"></i><strong>Registration has closed.</strong> Deadline was ${escapeHtml(formatDateTime(closesAt))}.`;
        closedEl.classList.remove('d-none');
        return;
    }

    const { data: gradeRows } = await sb.from('grade_levels')
        .select('*').eq('is_active', true).order('sort_order');
    allGrades = gradeRows || [];

    loadingEl.classList.add('d-none');
    document.getElementById('mainWrap').classList.remove('d-none');

    document.getElementById('compStatusPill').textContent = allowStage1
        ? (comp.has_stages && stage1 ? `${stage1.name} Open` : 'Registration Open')
        : `${advStages[0]?.name || 'Next Stage'} Open`;
    document.getElementById('compTitle').textContent = comp.name;

    const bannerStage = allowStage1
        ? stage1
        : (advStages.find(s => Number(s.stage_number) === stageParam) || advStages[0] || stage1);
    const effectiveDate = bannerStage?.event_date || comp.event_date;
    const effectiveVenue = bannerStage?.venue || comp.venue;
    const effectiveFee = bannerStage ? (bannerStage.fee_amount ?? comp.fee_amount ?? 0) : (comp.fee_amount ?? 0);
    const effectiveFeeNote = bannerStage?.fee_note || comp.fee_note;
    const effectiveCloses = bannerStage?.registration_closes_at || comp.registration_closes_at;
    const feePrefix = comp.has_stages && bannerStage ? `Stage ${bannerStage.stage_number} Fee` : 'Fee';

    const metaPills = [
        effectiveDate ? `<span class="comp-meta-pill"><i class="bi bi-calendar-event"></i><strong>${escapeHtml(formatDate(effectiveDate))}</strong></span>` : '',
        effectiveVenue ? `<span class="comp-meta-pill"><i class="bi bi-geo-alt"></i><strong>${escapeHtml(effectiveVenue)}</strong></span>` : '',
        `<span class="comp-meta-pill"><i class="bi bi-cash-coin"></i>${escapeHtml(feePrefix)}: <strong>GHS ${escapeHtml(effectiveFee)}</strong>${effectiveFeeNote ? ` (${escapeHtml(effectiveFeeNote)})` : ''}</span>`,
        `<span class="comp-meta-pill"><i class="bi bi-clock"></i>Closes <strong>${escapeHtml(formatDateTime(effectiveCloses))}</strong></span>`,
    ].filter(Boolean);
    document.getElementById('compMeta').innerHTML = metaPills.join('');

    renderStagesOverview(comp, stages);
    setupFlyer(comp);
    configureStep1Fields(effectiveDate);
    syncRegistrationDateField();
    setupAdvancementSelector(advStages, stageParam);

    if (allowStage1 && advStages.length > 0) {
        document.getElementById('entryModeTabs').classList.remove('d-none');
    }

    document.getElementById('tabStage1').addEventListener('click', () => switchEntryTab('stage1'));
    document.getElementById('tabStageNext').addEventListener('click', () => switchEntryTab('next'));
    document.getElementById('eligForm').addEventListener('submit', checkEligibility);
    document.getElementById('advancementForm').addEventListener('submit', verifyAdvancement);
    document.getElementById('advRegNo')?.addEventListener('input', () => {
        const out = document.getElementById('advResult');
        if (out) out.innerHTML = '';
    });
    document.getElementById('advPhone')?.addEventListener('input', () => {
        const out = document.getElementById('advResult');
        if (out) out.innerHTML = '';
    });
    document.getElementById('backToStep1Btn').addEventListener('click', goBackToStep1);
    document.getElementById('s1').addEventListener('click', () => {
        if (eligible) goBackToStep1();
    });
    document.getElementById('regForm').addEventListener('submit', submitForm);
    document.getElementById('regForm').addEventListener('input', (e) => {
        if (e.target.classList?.contains('is-invalid')) e.target.classList.remove('is-invalid');
    });

    if (passParam) {
        await verifyDirectPass(passParam);
    } else if (!allowStage1 || (stageParam >= 2 && advStages.length > 0)) {
        switchEntryTab('next');
    } else {
        switchEntryTab('stage1');
    }
})();

function renderStagesOverview(comp, stages) {
    const box = document.getElementById('stagesOverviewBox');
    if (!box) return;
    const hasMulti = comp.has_stages && stages.length > 0;
    const rulesText = String(comp.competition_rules || '').trim();
    if (!hasMulti && !rulesText) {
        box.classList.add('d-none');
        return;
    }

    box.classList.remove('d-none');
    box.innerHTML = `
      <div class="d-flex flex-wrap justify-content-between align-items-center gap-2 mb-3">
        <div>
          <h6 class="text-uppercase text-purple small fw-bold mb-0" style="letter-spacing:.07em;">
            <i class="bi bi-layers me-1"></i>${hasMulti ? `Competition Stages (${stages.length} Stage${stages.length > 1 ? 's' : ''}), Fees &amp; Rules` : 'Competition Rules'}
          </h6>
        </div>
        ${hasMulti ? `<span class="badge-open">${stages.length} Total Stage${stages.length > 1 ? 's' : ''}</span>` : ''}
      </div>
      ${hasMulti ? `
        <div class="sb-alert sb-alert-warning mb-3 small">
          <strong><i class="bi bi-signpost-split me-1"></i>Stage Progression Rule:</strong>
          All new contestants begin at <strong>Stage 1</strong>. After each stage, only contestants marked <strong>Qualified</strong> receive an SMS link &amp; pass to register for the next stage.
          <strong>If a contestant is out (does not qualify), they cannot move to the next stage.</strong>
        </div>
        <div class="row g-2 mb-3">
          ${stages.map(st => {
        const stWin = getStageWindowState(comp, st);
        const stNum = Number(st.stage_number || 1);
        const stDate = st.event_date || (stNum === 1 ? comp.event_date : null);
        const stVenue = st.venue || (stNum === 1 ? comp.venue : null);
        const badge = stWin.open
            ? '<span class="badge-open">Open</span>'
            : (stWin.state === 'scheduled' ? '<span class="badge-scheduled">Upcoming</span>'
                : (stWin.state === 'closed' ? '<span class="badge-closed">Closed</span>' : '<span class="badge-inactive">Locked</span>'));
        return `
                <div class="col-md-${stages.length >= 3 ? '4' : '6'}">
                  <div class="p-3 rounded border h-100" style="background:#faf9fd;">
                    <div class="d-flex justify-content-between align-items-center mb-1">
                      <span class="small fw-bold text-purple">Stage ${escapeHtml(st.stage_number)} of ${stages.length}</span>
                      ${badge}
                    </div>
                    <div class="fw-bold">${escapeHtml(st.name)}</div>
                    <div class="stage-detail-list">
                      <div class="stage-detail">
                        <i class="bi bi-calendar-event"></i>
                        <span class="stage-detail-label">Date</span>
                        <strong>${escapeHtml(formatDate(stDate) || 'TBA')}</strong>
                      </div>
                      <div class="stage-detail">
                        <i class="bi bi-geo-alt"></i>
                        <span class="stage-detail-label">Venue</span>
                        <strong>${escapeHtml(stVenue || 'TBA')}</strong>
                      </div>
                      <div class="stage-detail">
                        <i class="bi bi-cash-coin"></i>
                        <span class="stage-detail-label">Fee</span>
                        <span><strong>GHS ${escapeHtml(st.fee_amount ?? 0)}</strong>${st.fee_note ? ` <span class="stage-detail-note">(${escapeHtml(st.fee_note)})</span>` : ''}</span>
                      </div>
                    </div>
                    ${st.rules ? `<div class="small text-muted-sb mt-1 pt-1 border-top">${escapeHtml(st.rules)}</div>` : ''}
                  </div>
                </div>`;
    }).join('')}
        </div>` : ''}
      ${rulesText ? `<div class="sb-alert sb-alert-info mb-0 small"><strong><i class="bi bi-journal-check me-1"></i>Rules:</strong> <span style="white-space:pre-line;">${escapeHtml(rulesText)}</span></div>` : ''}
    `;
}

function populateFullGradeDropdown(selectEl) {
    const known = new Map();
    allGrades.forEach(g => known.set(g.label.toLowerCase(), g));

    const groups = [
        { label: 'Grades (1–12)', items: Array.from({ length: 12 }, (_, i) => `Grade ${i + 1}`) },
        { label: 'Primary School', items: Array.from({ length: 6 }, (_, i) => `Primary ${i + 1}`) },
        { label: 'Junior High (JHS)', items: ['JHS 1', 'JHS 2', 'JHS 3'] },
        { label: 'Senior High (SHS)', items: ['SHS 1', 'SHS 2', 'SHS 3'] },
        { label: 'Kindergarten', items: ['KG 1', 'KG 2'] },
    ];

    const usedKeys = new Set();
    groups.forEach(grp => {
        const optgroup = document.createElement('optgroup');
        optgroup.label = grp.label;
        grp.items.forEach(lbl => {
            const k = lbl.toLowerCase();
            usedKeys.add(k);
            const row = known.get(k);
            const opt = document.createElement('option');
            opt.value = lbl;
            opt.textContent = lbl;
            if (row) opt.dataset.gradeId = row.id;
            optgroup.appendChild(opt);
        });
        selectEl.appendChild(optgroup);
    });

    // Include any extra DB or competition custom grades not yet listed
    const extraLabels = [];
    allGrades.forEach(g => {
        if (!usedKeys.has(g.label.toLowerCase())) {
            usedKeys.add(g.label.toLowerCase());
            extraLabels.push({ id: g.id, label: g.label });
        }
    });
    manualGrades.forEach(lbl => {
        if (!usedKeys.has(lbl.toLowerCase())) {
            usedKeys.add(lbl.toLowerCase());
            extraLabels.push({ id: '', label: lbl });
        }
    });

    if (extraLabels.length) {
        const customGrp = document.createElement('optgroup');
        customGrp.label = 'Other Classes';
        extraLabels.forEach(item => {
            const opt = document.createElement('option');
            opt.value = item.label;
            opt.textContent = item.label;
            if (item.id) opt.dataset.gradeId = item.id;
            customGrp.appendChild(opt);
        });
        selectEl.appendChild(customGrp);
    }

    const otherOpt = document.createElement('option');
    otherOpt.value = '__OTHER__';
    otherOpt.textContent = 'Other / Grade not listed';
    selectEl.appendChild(otherOpt);
}

function configureStep1Fields(effectiveDate) {
    const dobWrap = document.getElementById('dobFieldWrap');
    const dobInput = document.getElementById('checkDob');
    const dobHint = document.getElementById('dobHint');
    const gradeSelectWrap = document.getElementById('gradeSelectWrap');
    const gradeTextWrap = document.getElementById('gradeTextWrap');
    const gradeSelect = document.getElementById('checkGrade');
    const gradeLabelEl = document.getElementById('checkGradeLabel');
    const gradeHint = document.getElementById('checkGradeHint');
    const eligReqs = document.getElementById('eligRequirements');
    const eligIntro = document.getElementById('eligIntro');
    const regDob = document.getElementById('regDob');

    eligReqs.innerHTML = `<i class="bi bi-info-circle me-2"></i><strong>Eligibility:</strong> ${escapeHtml(formatEligibilitySummary(competition))}`;

    if (effectiveDate) {
        dobInput.max = String(effectiveDate).slice(0, 10);
    }
    const regDobMax = localDateInputValue(new Date());
    const regDobInput = document.getElementById('regDob');
    if (regDobInput) regDobInput.max = regDobMax;
    if (regDob) {
        const today = localDateInputValue(new Date());
        const effectiveDay = String(effectiveDate || '').slice(0, 10);
        regDob.max = effectiveDay && effectiveDay < today ? effectiveDay : today;
    }

    if (eligMode === 'grade') {
        // Strict Grade-only mode: hide Age/DOB completely
        dobWrap.classList.add('d-none');
        dobInput.required = false;
        dobInput.value = '';

        gradeSelectWrap.classList.remove('d-none');
        gradeSelectWrap.className = 'col-12';
        gradeSelect.required = true;
        gradeTextWrap.classList.add('d-none');
        gradeLabelEl.textContent = 'Select Your Current Grade / Class *';
        populateFullGradeDropdown(gradeSelect);
        gradeHint.textContent = 'Select your current grade — the system will check if you qualify for this competition.';
        eligIntro.textContent = 'Select your current grade below to verify whether you qualify.';
    } else if (eligMode === 'age') {
        // Strict Age-only mode: hide Grade completely
        dobWrap.classList.remove('d-none');
        dobWrap.className = 'col-12';
        dobInput.required = true;
        dobHint.textContent = `Age is calculated as of event date (${formatDate(effectiveDate)}).`;

        gradeSelectWrap.classList.add('d-none');
        gradeSelect.required = false;
        gradeTextWrap.classList.add('d-none');
        eligIntro.textContent = 'Enter your child\'s date of birth to confirm they fall within the allowed age range.';
    } else if (eligMode === 'grade_and_age') {
        dobWrap.classList.remove('d-none');
        dobWrap.className = 'col-md-6';
        dobInput.required = true;
        dobHint.textContent = '';

        gradeSelectWrap.classList.remove('d-none');
        gradeSelectWrap.className = 'col-md-6';
        gradeSelect.required = true;
        gradeTextWrap.classList.add('d-none');
        gradeLabelEl.textContent = 'Select Your Current Grade / Class *';
        populateFullGradeDropdown(gradeSelect);
        gradeHint.textContent = 'Both age and grade are checked against competition requirements.';
    } else {
        dobWrap.classList.add('d-none');
        dobInput.required = false;
        gradeSelectWrap.classList.add('d-none');
        gradeSelect.required = false;
        gradeTextWrap.classList.remove('d-none');
        gradeTextWrap.className = 'col-12';
        eligIntro.textContent = 'Registration is open to everyone. Continue to fill in contestant details.';
    }
}

function localDateInputValue(d = new Date()) {
    const y = d.getFullYear();
    const m = String(d.getMonth() + 1).padStart(2, '0');
    const day = String(d.getDate()).padStart(2, '0');
    return `${y}-${m}-${day}`;
}

function syncRegistrationDateField() {
    const el = document.getElementById('regDate');
    if (el) el.value = localDateInputValue(new Date());
}

function setupAdvancementSelector(advStages, stageParam) {
    const sel = document.getElementById('advStageSelect');
    const hint = document.getElementById('advStageFeeHint');
    sel.innerHTML = '';
    advStages.forEach(s => {
        sel.insertAdjacentHTML('beforeend',
            `<option value="${s.stage_number}">Stage ${s.stage_number}: ${escapeHtml(s.name)} (Fee: GHS ${escapeHtml(s.fee_amount ?? 0)})</option>`);
    });
    if (stageParam >= 2 && advStages.some(s => Number(s.stage_number) === stageParam)) {
        sel.value = String(stageParam);
    }
    const updateFeeHint = () => {
        const chosen = advStages.find(s => String(s.stage_number) === sel.value);
        hint.innerHTML = chosen
            ? `<strong>Date:</strong> <strong>${escapeHtml(formatDate(chosen.event_date) || 'TBA')}</strong> • <strong>Venue:</strong> <strong>${escapeHtml(chosen.venue || 'TBA')}</strong> • <strong>Fee:</strong> <strong>GHS ${escapeHtml(chosen.fee_amount ?? 0)}</strong>${chosen.fee_note ? ` <span class="text-muted-sb">(${escapeHtml(chosen.fee_note)})</span>` : ''}`
            : '';
    };
    sel.addEventListener('change', updateFeeHint);
    updateFeeHint();
}

function switchEntryTab(which) {
    const isNext = which === 'next';
    isAdvancementMode = isNext;
    document.getElementById('stage1EligWrap').classList.toggle('d-none', isNext);
    document.getElementById('advancementWrap').classList.toggle('d-none', !isNext);

    const t1 = document.getElementById('tabStage1');
    const tNext = document.getElementById('tabStageNext');
    t1.className = isNext ? 'btn btn-outline-navy' : 'btn btn-navy active';
    tNext.className = isNext ? 'btn btn-navy active' : 'btn btn-outline-navy';
    document.getElementById('s1Label').textContent = isNext ? 'Verify Qualification' : 'Check Eligibility';
}

async function verifyDirectPass(passCode) {
    switchEntryTab('next');
    const out = document.getElementById('advResult');
    out.innerHTML = '<div class="sb-alert sb-alert-info"><i class="bi bi-hourglass-split me-2"></i>Verifying your next-stage qualification pass…</div>';
    try {
        const { data, error } = await sb.rpc('verify_stage_access', {
            p_competition_id: competition.id,
            p_stage_number: null,
            p_reg_number: null,
            p_phone: null,
            p_pass: passCode,
        });
        if (error) throw new Error(error.message);
        verifiedPassState = { ...data, passCode };
        unlockStep2ForAdvancement(data, '', passCode);
    } catch (err) {
        out.innerHTML = `<div class="sb-alert sb-alert-danger"><i class="bi bi-shield-x me-2"></i>${escapeHtml(err.message)}</div>`;
    }
}

async function verifyAdvancement(e) {
    e.preventDefault();
    const stageNum = Number(document.getElementById('advStageSelect').value || 2);
    const regNo = document.getElementById('advRegNo').value.trim().toUpperCase();
    const phone = normalizePhone(document.getElementById('advPhone').value);
    const out = document.getElementById('advResult');
    const btn = document.getElementById('advVerifyBtn');

    if (!regNo) {
        out.innerHTML = '<div class="sb-alert sb-alert-warning">Please enter your previous stage Registration ID.</div>';
        return;
    }
    if (!phone) {
        out.innerHTML = '<div class="sb-alert sb-alert-warning">Please enter the valid guardian phone number from Stage 1.</div>';
        return;
    }

    setBtnLoading(btn, true, 'Verifying…');
    out.innerHTML = '';
    try {
        const { data, error } = await sb.rpc('verify_stage_access', {
            p_competition_id: competition.id,
            p_stage_number: stageNum,
            p_reg_number: regNo,
            p_phone: phone,
            p_pass: null,
        });
        if (error) throw new Error(error.message);
        verifiedPassState = { ...data, regNo };
        unlockStep2ForAdvancement(data, regNo, '');
    } catch (err) {
        out.innerHTML = `<div class="sb-alert sb-alert-danger"><i class="bi bi-shield-x me-2"></i>${escapeHtml(err.message)}</div>`;
    } finally {
        setBtnLoading(btn, false);
    }
}

function unlockStep2ForAdvancement(accessData, parentRegNo, passCode) {
    const prev = accessData.previous_registration;
    const st = accessData.stage;
    const localStage = getStageList(competition).find(s => Number(s.stage_number) === Number(st.stage_number));
    const stageDate = localStage ? localStage.event_date : st.event_date;
    const stageVenue = localStage ? localStage.venue : st.venue;
    const stageFee = localStage ? (localStage.fee_amount ?? 0) : (st.fee_amount ?? 0);
    eligible = true;
    isAdvancementMode = true;

    const f = document.getElementById('regForm');
    f.dataset.stageNumber = String(st.stage_number);
    f.dataset.parentRegNumber = parentRegNo || prev.reg_number;
    f.dataset.stagePass = passCode || '';
    f.dataset.dob = prev.dob || '';
    f.dataset.gradeId = prev.grade_id || '';
    f.dataset.gradeLabel = prev.grade_label || '';

    document.getElementById('contestantName').value = prev.contestant_name || '';
    document.getElementById('gender').value = prev.gender || '';
    const regDob = document.getElementById('regDob');
    if (regDob) regDob.value = prev.dob ? String(prev.dob).slice(0, 10) : '';
    document.getElementById('school').value = prev.school_name || '';
    document.getElementById('guardianName').value = prev.guardian_name || '';
    document.getElementById('guardianPhone').value = prev.guardian_phone ? formatPhoneDisplay(prev.guardian_phone) : '';
    document.getElementById('guardianEmail').value = prev.guardian_email || '';
    document.getElementById('address').value = prev.address || '';
    syncRegistrationDateField();

    document.getElementById('step1').classList.add('d-none');
    document.getElementById('step2').classList.remove('d-none');
    const s1 = document.getElementById('s1');
    s1.classList.remove('active');
    s1.classList.add('completed');
    document.getElementById('s1Num').innerHTML = '<i class="bi bi-check-lg"></i>';
    document.getElementById('s2').classList.add('active');

    document.getElementById('eligibleBanner').innerHTML =
        `<i class="bi bi-award-fill text-success me-1"></i>
         Qualified for <strong>${escapeHtml(st.name)}</strong> • <strong>Date:</strong> <strong>${escapeHtml(formatDate(stageDate) || 'TBA')}</strong> • <strong>Venue:</strong> <strong>${escapeHtml(stageVenue || 'TBA')}</strong> • <strong>Fee:</strong> <strong>GHS ${escapeHtml(stageFee)}</strong> (From ${escapeHtml(prev.reg_number)})`;
    window.scrollTo({ top: 0, behavior: 'smooth' });
}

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

/* ===== Step 1 — Stage 1 Eligibility check ===== */
function checkEligibility(e) {
    e.preventDefault();
    const out = document.getElementById('eligResult');
    out.innerHTML = '';

    const stage1 = competition.has_stages ? getCompetitionEntryStage(competition) : null;
    const effectiveEventDate = String(stage1?.event_date || competition.event_date).slice(0, 10);

    let dob = '';
    let age = null;

    if (eligMode === 'age' || eligMode === 'grade_and_age') {
        dob = document.getElementById('checkDob').value;
        if (!dob) {
            out.innerHTML = '<div class="sb-alert sb-alert-warning">Please enter your child\'s date of birth to continue.</div>';
            return;
        }
        const eventDate = parseLocalDate(effectiveEventDate);
        const dobDate = parseLocalDate(dob);
        if (!eventDate || !dobDate) {
            out.innerHTML = '<div class="sb-alert sb-alert-danger">Please enter a valid date of birth.</div>';
            return;
        }
        if (dobDate > eventDate) {
            out.innerHTML = '<div class="sb-alert sb-alert-danger">Date of birth is after the event date. Please check.</div>';
            return;
        }

        age = eventDate.getFullYear() - dobDate.getFullYear();
        const m = eventDate.getMonth() - dobDate.getMonth();
        if (m < 0 || (m === 0 && eventDate.getDate() < dobDate.getDate())) age--;

        if (competition.min_age != null && age < competition.min_age) {
            out.innerHTML = `<div class="sb-alert sb-alert-danger">
              <i class="bi bi-x-circle me-2"></i>
              <strong>Not eligible.</strong> Minimum age is <strong>${escapeHtml(competition.min_age)}</strong> (as of event date). Your child would be <strong>${escapeHtml(age)}</strong>.
            </div>`;
            return;
        }
        if (competition.max_age != null && age > competition.max_age) {
            out.innerHTML = `<div class="sb-alert sb-alert-danger">
              <i class="bi bi-x-circle me-2"></i>
              <strong>Not eligible.</strong> Maximum age is <strong>${escapeHtml(competition.max_age)}</strong> (as of event date). Your child would be <strong>${escapeHtml(age)}</strong>.
            </div>`;
            return;
        }
    }

    let chosenGradeId = '';
    let chosenGradeLabel = '';

    if (eligMode === 'grade' || eligMode === 'grade_and_age') {
        const gradeSel = document.getElementById('checkGrade');
        const val = gradeSel.value;
        if (!val) {
            out.innerHTML = '<div class="sb-alert sb-alert-warning">Please select your child\'s current grade or class.</div>';
            return;
        }
        if (val === '__OTHER__') {
            out.innerHTML = `<div class="sb-alert sb-alert-danger">
              <i class="bi bi-x-circle me-2"></i>
              <strong>Not eligible.</strong> Eligible grades for this competition: <strong>${escapeHtml(formatEligibilitySummary(competition))}</strong>.
            </div>`;
            return;
        }

        if (manualGrades.length > 0) {
            const matched = manualGrades.find(g => g.toLowerCase() === val.toLowerCase());
            if (!matched) {
                out.innerHTML = `<div class="sb-alert sb-alert-danger">
                  <i class="bi bi-x-circle me-2"></i>
                  <strong>Not eligible.</strong> You selected <strong>${escapeHtml(val)}</strong>, but this competition is open to: <strong>${escapeHtml(manualGrades.join(', '))}</strong>.
                </div>`;
                return;
            }
            const opt = gradeSel.options[gradeSel.selectedIndex];
            chosenGradeId = opt?.dataset?.gradeId || '';
            chosenGradeLabel = matched;
        } else {
            const grade = allGrades.find(g => g.label.toLowerCase() === val.toLowerCase());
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
        }
    } else if (eligMode === 'open') {
        chosenGradeLabel = document.getElementById('checkGradeText').value.trim();
    }

    eligible = true;
    const f = document.getElementById('regForm');
    f.dataset.stageNumber = '1';
    f.dataset.parentRegNumber = '';
    f.dataset.stagePass = '';
    f.dataset.dob = dob;
    f.dataset.gradeId = chosenGradeId;
    f.dataset.gradeLabel = chosenGradeLabel;
    const regDob = document.getElementById('regDob');
    if (regDob && dob) regDob.value = dob;
    syncRegistrationDateField();

    document.getElementById('step1').classList.add('d-none');
    document.getElementById('step2').classList.remove('d-none');

    const s1 = document.getElementById('s1');
    s1.classList.remove('active');
    s1.classList.add('completed');
    document.getElementById('s1Num').innerHTML = '<i class="bi bi-check-lg"></i>';
    document.getElementById('s2').classList.add('active');

    const summaryBits = [];
    if (competition.has_stages && stage1) summaryBits.push(stage1.name);
    if (chosenGradeLabel) summaryBits.push(chosenGradeLabel);
    if (age !== null) summaryBits.push(`Age ${age} at event date`);

    document.getElementById('eligibleBanner').innerHTML =
        `<i class="bi bi-check-circle-fill text-success me-1"></i> Qualified${summaryBits.length ? `: ${escapeHtml(summaryBits.join(' • '))}` : ''}`;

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
    const dob = String(fd.get('dob') || '').trim();
    const guardianName = String(fd.get('guardian_name') || '').trim();
    const phone = normalizePhone(fd.get('guardian_phone'));
    const email = String(fd.get('guardian_email') || '').trim();
    const regDobEl = document.getElementById('regDob');

    if (!contestantName) document.getElementById('contestantName').classList.add('is-invalid');
    if (!dob) regDobEl?.classList.add('is-invalid');
    if (!guardianName) document.getElementById('guardianName').classList.add('is-invalid');

    if (!contestantName || !dob || !guardianName) {
        errEl.textContent = 'Please fill all required fields, including the contestant\'s date of birth.';
        errEl.classList.remove('d-none');
        form.querySelector('.is-invalid')?.focus();
        errEl.scrollIntoView({ behavior: 'smooth', block: 'center' });
        return;
    }

    const dobDate = parseLocalDate(dob);
    if (!dobDate) {
        regDobEl?.classList.add('is-invalid');
        errEl.textContent = 'Please enter a valid date of birth.';
        errEl.classList.remove('d-none');
        regDobEl?.focus();
        errEl.scrollIntoView({ behavior: 'smooth', block: 'center' });
        return;
    }
    const todayDate = new Date();
    todayDate.setHours(0, 0, 0, 0);
    if (dobDate > todayDate) {
        regDobEl?.classList.add('is-invalid');
        errEl.textContent = 'Date of birth cannot be in the future.';
        errEl.classList.remove('d-none');
        regDobEl?.focus();
        errEl.scrollIntoView({ behavior: 'smooth', block: 'center' });
        return;
    }
    const stageNum = Number(form.dataset.stageNumber || 1);
    const stageRow = getStageList(competition).find(s => Number(s.stage_number) === stageNum);
    const eventDateRaw = String(stageRow?.event_date || (stageNum === 1 ? competition.event_date : '') || '').slice(0, 10);
    const eventDateObj = eventDateRaw ? parseLocalDate(eventDateRaw) : null;
    if (eventDateObj && dobDate > eventDateObj) {
        regDobEl?.classList.add('is-invalid');
        errEl.textContent = 'Date of birth cannot be after the competition event date.';
        errEl.classList.remove('d-none');
        regDobEl?.focus();
        errEl.scrollIntoView({ behavior: 'smooth', block: 'center' });
        return;
    }
    if (!phone) {
        const phoneEl = document.getElementById('guardianPhone');
        phoneEl.classList.add('is-invalid');
        errEl.textContent = 'Please enter a valid Ghana phone number (e.g. 024 XXX XXXX).';
        errEl.classList.remove('d-none');
        phoneEl.focus();
        errEl.scrollIntoView({ behavior: 'smooth', block: 'center' });
        return;
    }
    if (email && !isValidEmail(email)) {
        const emailEl = document.getElementById('guardianEmail');
        emailEl.classList.add('is-invalid');
        errEl.textContent = 'Please enter a valid guardian email address (or leave it blank).';
        errEl.classList.remove('d-none');
        emailEl.focus();
        errEl.scrollIntoView({ behavior: 'smooth', block: 'center' });
        return;
    }
    if (!document.getElementById('consent').checked) {
        errEl.textContent = 'Please tick the consent checkbox to continue.';
        errEl.classList.remove('d-none');
        errEl.scrollIntoView({ behavior: 'smooth', block: 'center' });
        return;
    }

    setBtnLoading(btn, true, 'Registering…');

    try {
        const payload = {
            competition_id: competition.id,
            contestant_name: contestantName,
            dob: dob || null,
            gender: fd.get('gender') || null,
            grade_id: form.dataset.gradeId || null,
            grade_label: form.dataset.gradeLabel || null,
            school_name: String(fd.get('school_name') || '').trim() || null,
            guardian_name: guardianName,
            guardian_phone: phone,
            guardian_email: email || null,
            address: String(fd.get('address') || '').trim() || null,
            stage_number: Number(form.dataset.stageNumber || 1),
            parent_reg_number: form.dataset.parentRegNumber || null,
            stage_pass: form.dataset.stagePass || null,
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
            p_stage_number: payload.stage_number,
            p_parent_reg_number: payload.parent_reg_number,
            p_stage_pass: payload.stage_pass,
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
            registration: res.registration || null,
        }));

        location.href = `success.html?reg=${encodeURIComponent(res.reg_number)}`;
    } catch (err) {
        errEl.textContent = err.message;
        errEl.classList.remove('d-none');
        errEl.scrollIntoView({ behavior: 'smooth', block: 'center' });
        setBtnLoading(btn, false);
    }
}

/* ===== Support contacts ===== */
function setupSupportInfo() {
    const { supportEmail: email, supportPhones: phones } = getSiteConfig();
    const telHref = phone => String(phone || '').replace(/[^\d+]/g, '');
    const links = [
        ...phones.map(phone => `
            <a class="support-link" href="tel:${escapeHtml(telHref(phone))}">
                <i class="bi bi-telephone-fill"></i> ${escapeHtml(phone)}
            </a>`),
        email
            ? `<a class="support-link support-link-email" href="mailto:${escapeHtml(email)}">
                <i class="bi bi-envelope-fill"></i><span>${escapeHtml(email)}</span>
            </a>`
            : '',
    ].join('');

    const linksEl = document.getElementById('registerSupportLinks');
    if (linksEl) linksEl.innerHTML = links;
    document.getElementById('registerSupport')?.classList.toggle('d-none', !links);

    const closed = document.getElementById('closedSupport');
    if (!closed) return;
    if (!links) {
        closed.classList.add('d-none');
        return;
    }
    const bits = [];
    if (phones.length) {
        bits.push(`Call ${phones.map(phone => `<a class="alert-link" href="tel:${escapeHtml(telHref(phone))}">${escapeHtml(phone)}</a>`).join(' / ')}`);
    }
    if (email) bits.push(`email <a class="alert-link" href="mailto:${escapeHtml(email)}">${escapeHtml(email)}</a>`);
    closed.innerHTML = `Need assistance? ${bits.join(' or ')}.`;
    closed.classList.remove('d-none');
}

/* ===== Mobile Money payment info ===== */
function setupPaymentInfo() {
    const { momoNumber: number, momoAccountName: accountName, paymentWhatsApp: whatsapp, brandName } = getSiteConfig();
    const section = document.getElementById('paymentAside');
    if (!number || !accountName) {
        section?.classList.add('d-none');
        return;
    }

    const numberEl = document.getElementById('momoNumberText');
    const accountEl = document.getElementById('momoAccountNameText');
    const waNumberEl = document.getElementById('momoWhatsAppNumber');
    const waLink = document.getElementById('momoWhatsAppLink');
    const actionsEl = document.getElementById('paymentActions');
    const copyBtn = document.getElementById('copyMomoBtn');

    if (numberEl) numberEl.textContent = number;
    if (accountEl) accountEl.textContent = accountName;
    if (waNumberEl) waNumberEl.textContent = whatsapp;
    if (waLink) {
        waLink.href = whatsapp
            ? whatsappHref(
                whatsapp,
                `Hello ${brandName || 'there'}, I have made payment for my registration and I am sending my payment screenshot for confirmation.`,
            )
            : '#';
    }
    actionsEl?.classList.toggle('d-none', !whatsapp);
    copyBtn?.addEventListener('click', () => copyText(number, 'MoMo number copied'));
}
