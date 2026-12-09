/* ============================================================
   success.js — Confirmation page (success.html)
   Depends on: config.js, utils.js, jsPDF
   ============================================================ */

renderPublicNav('');
renderSiteFooter();

let currentReg = null;
let listenersBound = false;

(async function init() {
  const saved = sessionStorage.getItem('sb_reg');
  const params = new URLSearchParams(location.search);
  const urlReg = String(params.get('reg') || '').trim().toUpperCase();

  let parsed = null;
  if (saved) {
    try {
      parsed = JSON.parse(saved);
    } catch {
      sessionStorage.removeItem('sb_reg');
    }
  }

  const reg_number = parsed?.reg_number || urlReg;
  const phone = parsed?.phone || '';

  if (!reg_number || !phone) {
    location.href = 'lookup.html';
    return;
  }

  if (parsed?.registration && parsed.registration.reg_number === reg_number) {
    document.getElementById('loading').classList.add('d-none');
    render(parsed.registration);
    try {
      const { registration } = await verifyRegistrationLookup(reg_number, phone);
      if (registration) {
        sessionStorage.setItem('sb_reg', JSON.stringify({ reg_number, phone, registration }));
        render(registration);
      }
    } catch {}
    return;
  }

  try {
    const { registration } = await verifyRegistrationLookup(reg_number, phone);
    document.getElementById('loading').classList.add('d-none');
    sessionStorage.setItem('sb_reg', JSON.stringify({ reg_number, phone, registration }));
    render(registration);
  } catch (err) {
    document.getElementById('loading').classList.add('d-none');
    document.getElementById('errorText').textContent = err.message;
    document.getElementById('errorState').classList.remove('d-none');
    showToast(err.message, 'danger');
  }
})();

function render(reg) {
  currentReg = reg;
  document.getElementById('content').classList.remove('d-none');
  document.getElementById('regNo').textContent = reg.reg_number;

  const statusMeta = getRegistrationStatusMeta(reg.status);
  const badge = document.getElementById('regStatusBadge');
  badge.className = `${statusMeta.badgeClass} mt-2 d-inline-flex`;
  badge.textContent = statusMeta.label;

  const title = document.getElementById('pageTitle');
  const subtitle = document.getElementById('statusSubtitle');
  const nextBox = document.getElementById('nextStepsBox');
  const circle = document.getElementById('statusCircle');
  const icon = document.getElementById('statusIcon');

  if (reg.status === 'approved') {
    title.textContent = 'Registration Approved!';
    subtitle.textContent = 'Your child is approved to participate. Download your official slip below.';
    nextBox.className = 'sb-alert sb-alert-success mb-4';
    nextBox.innerHTML = '<i class="bi bi-check-circle-fill me-2"></i><strong>Approved!</strong> Present your printed or digital PDF slip at the venue on event day.';
  } else if (reg.status === 'rejected') {
    title.textContent = 'Registration Not Approved';
    subtitle.textContent = 'This registration was not approved. See details below.';
    circle.style.background = '#ffe4e6';
    icon.className = 'bi bi-x-lg';
    icon.style.color = '#e11d48';
    nextBox.className = 'sb-alert sb-alert-danger mb-4';
    nextBox.innerHTML = reg.review_notes
      ? `<i class="bi bi-info-circle me-2"></i><strong>Review note:</strong> ${escapeHtml(reg.review_notes)}`
      : '<i class="bi bi-info-circle me-2"></i>Please contact the Junior Genius team if you need further clarification.';
  }

  document.getElementById('copyRegBtn')?.addEventListener('click', () => {
    copyText(reg.reg_number, 'Registration number copied');
  });

  const comp = reg.competition || {};
  const showStage = comp.has_stages || reg.stage?.name || (reg.stage_number && Number(reg.stage_number) > 1);
  const stageName = reg.stage?.name || `Stage ${reg.stage_number || 1}`;
  const displayFee = reg.stage?.fee_amount ?? comp.fee_amount ?? 0;

  document.getElementById('summary').innerHTML = `
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">Contestant</div>
      <strong>${escapeHtml(reg.contestant_name)}</strong>
    </div>
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">Guardian</div>
      <strong>${escapeHtml(reg.guardian_name)}</strong>
    </div>
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">Competition</div>
      <strong>${escapeHtml(comp.name || '—')}</strong>
    </div>
    ${showStage ? `
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">Stage</div>
      <strong>${escapeHtml(stageName)}</strong>
    </div>` : ''}
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">Event Date</div>
      <strong>${escapeHtml(formatDate(comp.event_date) || '—')}</strong>
    </div>
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">Grade</div>
      <strong>${escapeHtml(getGradeDisplay(reg))}</strong>
    </div>
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">Fee</div>
      <strong>GHS ${escapeHtml(displayFee)}${comp.fee_note ? ` <small class="text-muted-sb">(${escapeHtml(comp.fee_note)})</small>` : ''}</strong>
    </div>
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">Guardian Phone</div>
      <strong>${escapeHtml(formatPhoneDisplay(reg.guardian_phone) || '—')}</strong>
    </div>
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">School</div>
      <strong>${escapeHtml(reg.school_name || '—')}</strong>
    </div>
  `;

  if (!listenersBound) {
    listenersBound = true;
    document.getElementById('copyRegBtn')?.addEventListener('click', () => {
      if (currentReg) copyText(currentReg.reg_number, 'Registration number copied');
    });
    document.getElementById('downloadBtn').addEventListener('click', () => {
      if (currentReg) generateRegistrationPdf(currentReg);
    });
    document.getElementById('anotherBtn').addEventListener('click', () => {
      sessionStorage.removeItem('sb_reg');
    });
  }
}
