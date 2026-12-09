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
                <strong>Qualified for ${escapeHtml(reg.next_stage.name)}!</strong> Entry Fee: <strong>GHS ${escapeHtml(reg.next_stage.fee_amount ?? 0)}</strong>. Click below to register for the next stage.
              </div>
              <a href="register.html?pass=${encodeURIComponent(reg.next_stage_pass)}" class="btn btn-honey btn-lg w-100 mb-2">
                Register for ${escapeHtml(reg.next_stage.name)} <i class="bi bi-arrow-right ms-1"></i>
              </a>`;
        }
    }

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
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Event Date</div><strong>${escapeHtml(formatDate(comp.event_date) || '—')}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Venue</div><strong>${escapeHtml(comp.venue || '—')}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Fee</div><strong>GHS ${escapeHtml(displayFee)}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Guardian</div><strong>${escapeHtml(reg.guardian_name)}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Submitted</div><strong>${escapeHtml(formatDate(reg.created_at) || '—')}</strong></div>
      </div>
      ${reg.review_notes ? `<div class="sb-alert sb-alert-info mb-3"><strong>Review note:</strong> ${escapeHtml(reg.review_notes)}</div>` : ''}
      ${stageCallout}
      ${reg.is_eliminated ? '' : '<button type="button" class="btn btn-outline-navy btn-lg w-100" id="dlBtn"><i class="bi bi-download me-2"></i>Download PDF Slip</button>'}
      <button type="button" class="btn btn-ghost border w-100 mt-2" id="newSearchBtn"><i class="bi bi-arrow-repeat me-1"></i> New Search</button>
    </div>`;

    document.getElementById('copyLookupBtn')?.addEventListener('click', () => {
        copyText(reg.reg_number, 'Registration number copied');
    });
    document.getElementById('dlBtn')?.addEventListener('click', () => generateRegistrationPdf(reg));
    document.getElementById('newSearchBtn').addEventListener('click', () => {
        el.classList.add('d-none');
        el.innerHTML = '';
        document.getElementById('formCard').classList.remove('d-none');
        document.getElementById('lookupForm').reset();
        document.getElementById('err').classList.add('d-none');
        regInput.focus();
    });
}
