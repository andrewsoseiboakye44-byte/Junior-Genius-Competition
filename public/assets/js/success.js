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
    await hydrateRegistrationStage(parsed.registration);
    document.getElementById('loading').classList.add('d-none');
    render(parsed.registration);
    try {
      const { registration } = await verifyRegistrationLookup(reg_number, phone);
      if (registration) {
        await hydrateRegistrationStage(registration);
        sessionStorage.setItem('sb_reg', JSON.stringify({ reg_number, phone, registration }));
        render(registration);
      }
    } catch {}
    return;
  }

  try {
    const { registration } = await verifyRegistrationLookup(reg_number, phone);
    await hydrateRegistrationStage(registration);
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
  const displayFeeNote = reg.stage?.fee_note || comp.fee_note;
  // Each stage keeps its own date & venue. Only fall back to the competition
  // date/venue for single-stage competitions (or an unset Stage 1).
  const fallbackToComp = !showStage || Number(reg.stage_number || 1) === 1;
  const displayEventDate = reg.stage?.event_date || (fallbackToComp ? comp.event_date : null);
  const displayVenue = reg.stage?.venue || (fallbackToComp ? comp.venue : null);

  renderPaymentCard(reg, displayFee, stageName, showStage);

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
      <strong>${escapeHtml(formatDate(displayEventDate) || 'TBA')}</strong>
    </div>
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">Venue</div>
      <strong>${escapeHtml(displayVenue || 'TBA')}</strong>
    </div>
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">Grade</div>
      <strong>${escapeHtml(getGradeDisplay(reg))}</strong>
    </div>
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">Fee</div>
      <strong>GHS ${escapeHtml(displayFee)}${displayFeeNote ? ` <small class="text-muted-sb">(${escapeHtml(displayFeeNote)})</small>` : ''}</strong>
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

/* ===== Mobile Money payment card ===== */
function renderPaymentCard(reg, amount, stageName, showStage) {
  const card = document.getElementById('paymentCard');
  if (!card) return;

  const fee = Number(amount) || 0;
  if (reg.status !== 'pending_review' || fee <= 0) {
    card.classList.add('d-none');
    card.innerHTML = '';
    return;
  }

  const momoNumber = SITE_INFO?.momoNumber || '0591380741';
  const accountName = SITE_INFO?.momoAccountName || 'E. DARKO 77 ENTERPRISE';
  const whatsapp = SITE_INFO?.paymentWhatsApp || '+233 54 727 7233';
  const waMessage = `Hello Junior Genius, I have made payment for ${reg.contestant_name} (Registration ID: ${reg.reg_number}). Amount: GHS ${fee}${showStage ? ` for ${stageName}` : ''}. I have attached my payment screenshot for confirmation.`;

  card.classList.remove('d-none');
  card.innerHTML = `
    <div class="payment-card-head">
      <span class="payment-card-icon" aria-hidden="true"><i class="bi bi-phone"></i></span>
      <div class="payment-card-heading">
        <h2 class="payment-card-title">Complete your payment</h2>
        <p class="payment-card-sub">
          Pay by Mobile Money, then send your payment screenshot on WhatsApp so we can confirm it before approval.
        </p>
      </div>
      <div class="payment-card-amount">
        <span>Amount due</span>
        <strong>GHS ${escapeHtml(fee)}</strong>
        ${showStage ? `<small>${escapeHtml(stageName)}</small>` : ''}
      </div>
    </div>
    <div class="payment-card-body">
      <div class="payment-details">
        <div class="payment-detail">
          <span class="payment-label">MoMo Number</span>
          <div class="payment-value-row">
            <span class="payment-value payment-value-mono">${escapeHtml(momoNumber)}</span>
            <button type="button" class="payment-copy-btn" id="copyPaymentMomoBtn"
              aria-label="Copy Mobile Money number">
              <i class="bi bi-clipboard"></i> Copy
            </button>
          </div>
        </div>
        <div class="payment-detail">
          <span class="payment-label">Account Name</span>
          <span class="payment-value">${escapeHtml(accountName)}</span>
        </div>
        <div class="payment-detail">
          <span class="payment-label">Payment Reference</span>
          <span class="payment-value payment-value-ref">${escapeHtml(reg.reg_number)}</span>
        </div>
      </div>
      <ol class="payment-steps">
        <li>Open your Mobile Money app or USSD menu.</li>
        <li>Send <strong>GHS ${escapeHtml(fee)}</strong> to <strong>${escapeHtml(momoNumber)}</strong>
          (${escapeHtml(accountName)}).</li>
        <li>Use <strong>${escapeHtml(reg.reg_number)}</strong> as the payment reference.</li>
        <li>Send the payment screenshot to us on WhatsApp for confirmation.</li>
      </ol>
      <div class="payment-actions">
        <a class="btn btn-whatsapp" id="paymentWhatsAppBtn"
          href="${escapeHtml(whatsappHref(whatsapp, waMessage))}" target="_blank" rel="noopener">
          <i class="bi bi-whatsapp"></i> Send payment screenshot
        </a>
        <span class="payment-wa-number">WhatsApp ${escapeHtml(whatsapp)}</span>
      </div>
      <p class="payment-note">
        <i class="bi bi-info-circle"></i>
        Your registration will be approved after your payment is confirmed.
      </p>
    </div>`;

  document.getElementById('copyPaymentMomoBtn')?.addEventListener('click', () => {
    copyText(momoNumber, 'MoMo number copied');
  });
}
