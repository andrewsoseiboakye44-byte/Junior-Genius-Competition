/* ============================================================
   lookup.js — Find registration page (lookup.html)
   Depends on: config.js, utils.js, jsPDF
   ============================================================ */

renderPublicNav('lookup.html');
renderSiteFooter();

const regInput = document.getElementById('regNo');
const phoneInput = document.getElementById('phone');

regInput.addEventListener('input', () => {
  regInput.classList.remove('is-invalid');
});
phoneInput.addEventListener('input', () => {
  phoneInput.classList.remove('is-invalid');
});

document.getElementById('lookupForm').addEventListener('submit', async (e) => {
  e.preventDefault();

  const btn = document.getElementById('lookupBtn');
  const err = document.getElementById('err');
  err.classList.add('d-none');
  regInput.classList.remove('is-invalid');
  phoneInput.classList.remove('is-invalid');

  const reg_number = regInput.value.trim().toUpperCase();
  const phone = normalizePhone(phoneInput.value);

  if (!reg_number) {
    regInput.classList.add('is-invalid');
    err.textContent = 'Please enter your registration number.';
    err.classList.remove('d-none');
    return;
  }

  if (!phone) {
    phoneInput.classList.add('is-invalid');
    err.textContent = 'Please enter a valid Ghana phone number (e.g. 024 XXX XXXX).';
    err.classList.remove('d-none');
    return;
  }

  setBtnLoading(btn, true, 'Searching…');

  try {
    const { registration } = await verifyRegistrationLookup(reg_number, phone);
    await hydrateRegistrationStage(registration);
    document.getElementById('formCard').classList.add('d-none');
    renderResult(registration);
  } catch (e2) {
    err.textContent = e2.message;
    err.classList.remove('d-none');
  } finally {
    setBtnLoading(btn, false);
  }
});

function renderResult(reg) {
  const comp = reg.competition || {};
  const statusMeta = getRegistrationStatusMeta(reg.status);
  const qualMeta = getQualificationStatusMeta(reg.qualification_status);
  const showStage = comp.has_stages || reg.stage?.name || (reg.stage_number && Number(reg.stage_number) > 1);
  const stageName = reg.stage?.name || `Stage ${reg.stage_number || 1}`;
  const displayFee = reg.stage?.fee_amount ?? comp.fee_amount ?? 0;
  const fallbackToComp = !showStage || Number(reg.stage_number || 1) === 1;
  const effectiveDate = reg.stage?.event_date || (fallbackToComp ? comp.event_date : null);
  const effectiveVenue = reg.stage?.venue || (fallbackToComp ? comp.venue : null);

  let stageCallout = '';
  if (reg.is_eliminated || reg.qualification_status === 'not_qualified') {
    stageCallout = `
          <div class="sb-alert sb-alert-danger mb-3">
            <i class="bi bi-shield-x me-2"></i>
            <strong>Registration ID Deactivated for Further Stages:</strong> This contestant did not qualify to advance. This Registration ID can no longer be used for subsequent stages of this competition.
          </div>`;
  } else if (reg.qualification_status === 'qualified' && reg.next_stage) {
    if (reg.next_stage.already_registered) {
      stageCallout = `
              <div class="sb-alert sb-alert-info mb-3">
                <i class="bi bi-check-circle me-2"></i>
                Already registered for <strong>${escapeHtml(reg.next_stage.name)}</strong>.
              </div>`;
    } else if (reg.next_stage_pass) {
      stageCallout = `
              <div class="sb-alert sb-alert-success mb-3">
                <i class="bi bi-award-fill me-2"></i>
                <strong>Qualified for ${escapeHtml(reg.next_stage.name)}!</strong>
                <strong>Date:</strong> <strong>${escapeHtml(formatDate(reg.next_stage.event_date) || 'TBA')}</strong> •
                <strong>Venue:</strong> <strong>${escapeHtml(reg.next_stage.venue || 'TBA')}</strong> •
                <strong>Entry Fee:</strong> <strong>GHS ${escapeHtml(reg.next_stage.fee_amount ?? 0)}</strong>.
                Click below to register for the next stage.
              </div>
              <a href="register.html?pass=${encodeURIComponent(reg.next_stage_pass)}" class="btn btn-honey btn-lg w-100 mb-2">
                Register for ${escapeHtml(reg.next_stage.name)} <i class="bi bi-arrow-right ms-1"></i>
              </a>`;
    }
  }

    const historyList = Array.isArray(reg.stage_history) ? reg.stage_history : [];
    const stageTrackerHtml = historyList.length > 0 && (comp.has_stages || historyList.length > 1) ? `
      <div class="mb-4 pt-3 border-top">
        <div class="small fw-bold text-uppercase text-purple mb-2" style="letter-spacing:.06em;">
          <i class="bi bi-layers me-1"></i>Stage Progress &amp; Slips
        </div>
        <div class="d-grid gap-2">
          ${historyList.map(h => {
              const isCur = String(h.reg_number) === String(reg.reg_number);
              const hStatus = getRegistrationStatusMeta(h.status);
              const hQual = h.qualification_status && h.qualification_status !== 'not_reviewed'
                  ? `<span class="${getQualificationStatusMeta(h.qualification_status).badgeClass}">${getQualificationStatusMeta(h.qualification_status).label}</span>`
                  : '';
              return `
                <div class="stage-track-item ${isCur ? 'is-current' : ''}">
                  <div>
                    <div class="fw-bold small">${escapeHtml(h.stage_name)} <span class="text-muted-sb fw-normal">(${escapeHtml(h.reg_number)})</span></div>
                    <div class="d-flex flex-wrap gap-1 mt-1">
                      <span class="${hStatus.badgeClass}">${hStatus.label}</span>
                      ${hQual}
                    </div>
                  </div>
                  <div class="d-flex align-items-center gap-2">
                    <span class="small fw-semibold text-ink">GHS ${escapeHtml(h.fee_amount ?? 0)}</span>
                    ${isCur
                        ? '<span class="badge-inactive">Viewing</span>'
                        : `<button type="button" class="btn btn-outline-navy btn-sm" data-switch-reg="${escapeHtml(h.reg_number)}">View &amp; PDF</button>`}
                  </div>
                </div>`;
          }).join('')}
        </div>
      </div>` : '';

  const el = document.getElementById('result');
  el.classList.remove('d-none');
  el.innerHTML = `
    <div class="sb-card sb-card-lg sb-card-accent">
      <div class="d-flex justify-content-between align-items-center mb-3 pb-3 border-bottom gap-2 flex-wrap">
        <div>
          <div class="text-muted-sb small">REGISTRATION ID</div>
          <div class="d-flex align-items-center gap-2">
            <h4 class="mb-0">${escapeHtml(reg.reg_number)}</h4>
            <button type="button" class="btn btn-ghost btn-sm border" id="copyLookupBtn" title="Copy registration number">
              <i class="bi bi-clipboard"></i>
            </button>
          </div>
        </div>
        <div class="d-flex flex-wrap gap-2">
          <span class="${statusMeta.badgeClass}">${statusMeta.label}</span>
          ${reg.qualification_status && reg.qualification_status !== 'not_reviewed' ? `<span class="${qualMeta.badgeClass}">${qualMeta.label}</span>` : ''}
        </div>
      </div>
      <div class="row g-3 mb-4">
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Contestant</div><strong>${escapeHtml(reg.contestant_name)}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Grade</div><strong>${escapeHtml(getGradeDisplay(reg))}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Competition</div><strong>${escapeHtml(comp.name || '—')}</strong></div>
        ${showStage ? `<div class="col-12 col-sm-6"><div class="text-muted-sb small">Stage</div><strong>${escapeHtml(stageName)}</strong></div>` : ''}
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Event Date</div><strong>${escapeHtml(formatDate(effectiveDate) || 'TBA')}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Venue</div><strong>${escapeHtml(effectiveVenue || 'TBA')}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Fee</div><strong>GHS ${escapeHtml(displayFee)}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Guardian</div><strong>${escapeHtml(reg.guardian_name)}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Submitted</div><strong>${escapeHtml(formatDate(reg.created_at) || '—')}</strong></div>
      </div>
      ${stageTrackerHtml}
      ${reg.review_notes ? `<div class="sb-alert sb-alert-info mb-3"><strong>Review note:</strong> ${escapeHtml(reg.review_notes)}</div>` : ''}
      ${stageCallout}
      <button type="button" class="btn btn-navy btn-lg w-100" id="dlBtn"><i class="bi bi-download me-2"></i>Download Registration Slip (PDF)</button>
      <button type="button" class="btn btn-ghost border w-100 mt-2" id="newSearchBtn"><i class="bi bi-arrow-repeat me-1"></i> New Search</button>
    </div>`;

    document.getElementById('copyLookupBtn')?.addEventListener('click', () => {
        copyText(reg.reg_number, 'Registration number copied');
    });
    document.getElementById('dlBtn')?.addEventListener('click', () => generateRegistrationPdf(reg));
    el.querySelectorAll('button[data-switch-reg]').forEach(btn => {
        btn.addEventListener('click', async () => {
            setBtnLoading(btn, true, 'Loading…');
            try {
                const { registration: nextReg } = await verifyRegistrationLookup(btn.dataset.switchReg, reg.guardian_phone);
                await hydrateRegistrationStage(nextReg);
                renderResult(nextReg);
            } catch (err) {
                showToast(err.message, 'danger');
                setBtnLoading(btn, false);
            }
        });
    });
    document.getElementById('newSearchBtn').addEventListener('click', () => {
        el.classList.add('d-none');
        el.innerHTML = '';
        document.getElementById('formCard').classList.remove('d-none');
        document.getElementById('lookupForm').reset();
        document.getElementById('err').classList.add('d-none');
        regInput.focus();
    });
}
