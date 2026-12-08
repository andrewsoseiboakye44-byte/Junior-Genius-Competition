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
        const { registration } = await callFunction('verify-reg', { reg_number, phone });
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

    const el = document.getElementById('result');
    el.classList.remove('d-none');
    el.innerHTML = `
    <div class="sb-card sb-card-lg sb-card-accent">
      <div class="d-flex justify-content-between align-items-center mb-3 pb-3 border-bottom gap-2 flex-wrap">
        <div>
          <div class="text-muted-sb small">REGISTRATION NO.</div>
          <div class="d-flex align-items-center gap-2">
            <h4 class="mb-0">${escapeHtml(reg.reg_number)}</h4>
            <button type="button" class="btn btn-ghost btn-sm border" id="copyLookupBtn" title="Copy registration number">
              <i class="bi bi-clipboard"></i>
            </button>
          </div>
        </div>
        <span class="${statusMeta.badgeClass}">${statusMeta.label}</span>
      </div>
      <div class="row g-3 mb-4">
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Contestant</div><strong>${escapeHtml(reg.contestant_name)}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Grade</div><strong>${escapeHtml(getGradeDisplay(reg))}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Competition</div><strong>${escapeHtml(comp.name || '—')}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Event Date</div><strong>${escapeHtml(formatDate(comp.event_date) || '—')}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Venue</div><strong>${escapeHtml(comp.venue || '—')}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Fee</div><strong>GHS ${escapeHtml(comp.fee_amount ?? 0)}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Guardian</div><strong>${escapeHtml(reg.guardian_name)}</strong></div>
        <div class="col-12 col-sm-6"><div class="text-muted-sb small">Submitted</div><strong>${escapeHtml(formatDate(reg.created_at) || '—')}</strong></div>
      </div>
      ${reg.review_notes ? `<div class="sb-alert sb-alert-info mb-3"><strong>Review note:</strong> ${escapeHtml(reg.review_notes)}</div>` : ''}
      <button type="button" class="btn btn-honey btn-lg w-100" id="dlBtn"><i class="bi bi-download me-2"></i>Download PDF Slip</button>
      <button type="button" class="btn btn-outline-navy w-100 mt-2" id="newSearchBtn"><i class="bi bi-arrow-repeat me-1"></i> New Search</button>
    </div>`;

    document.getElementById('copyLookupBtn')?.addEventListener('click', () => {
        copyText(reg.reg_number, 'Registration number copied');
    });
    document.getElementById('dlBtn').addEventListener('click', () => generateRegistrationPdf(reg));
    document.getElementById('newSearchBtn').addEventListener('click', () => {
        el.classList.add('d-none');
        el.innerHTML = '';
        document.getElementById('formCard').classList.remove('d-none');
        document.getElementById('lookupForm').reset();
        document.getElementById('err').classList.add('d-none');
        regInput.focus();
    });
}
