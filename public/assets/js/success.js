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

  // Always verify against the server before showing status or allowing a download.
  // Never trust a cached registration from sessionStorage as the approval source.
  try {
    const { registration } = await verifyRegistrationLookup(reg_number, phone);
    if (!registration) throw new Error('No registration found matching that registration number and phone number.');
    await hydrateRegistrationStage(registration);
    document.getElementById('loading').classList.add('d-none');
    sessionStorage.setItem('sb_reg', JSON.stringify({ reg_number, phone, registration }));
    render(registration);
  } catch (err) {
    sessionStorage.setItem('sb_reg', JSON.stringify({ reg_number, phone }));
    document.getElementById('loading').classList.add('d-none');
    document.getElementById('content').classList.add('d-none');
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
    subtitle.textContent = 'Your child is approved to participate. Download and print your official registration form below.';
    circle.style.background = '';
    icon.className = 'bi bi-check-lg';
    icon.style.color = '';
    nextBox.className = 'sb-alert sb-alert-success mb-4';
    nextBox.innerHTML = '<i class="bi bi-check-circle-fill me-2"></i><strong>Approved!</strong> Download and print your registration form and present it at the venue on the stage day.';
  } else if (reg.status === 'rejected') {
    title.textContent = 'Registration Not Approved';
    subtitle.textContent = 'This registration was not approved. See details below.';
    circle.style.background = '#ffe4e6';
    icon.className = 'bi bi-x-lg';
    icon.style.color = '#e11d48';
    nextBox.className = 'sb-alert sb-alert-danger mb-4';
    const brandName = getSiteConfig().brandName || 'competition';
    nextBox.innerHTML = reg.review_notes
      ? `<i class="bi bi-info-circle me-2"></i><strong>Review note:</strong> ${escapeHtml(reg.review_notes)}`
      : `<i class="bi bi-info-circle me-2"></i>Please contact the ${escapeHtml(brandName)} team if you need further clarification.`;
  } else {
    title.textContent = 'Registration Received — Awaiting Approval';
    subtitle.textContent = 'Your registration has been submitted. Download will unlock after your payment is confirmed and your registration is approved.';
    circle.style.background = '#fef3c7';
    icon.className = 'bi bi-hourglass-split';
    icon.style.color = '#b45309';
    nextBox.className = 'sb-alert sb-alert-warning mb-4';
    nextBox.innerHTML = '<i class="bi bi-hourglass-split me-2"></i><strong>Payment confirmation pending.</strong> Send your payment screenshot on WhatsApp using the card below. Once the admin confirms your payment and approves your registration, you will receive an SMS and can download your registration form.';
  }

  const canDownload = reg.status === 'approved';
  const dlBtn = document.getElementById('downloadBtn');
  const dlNote = document.getElementById('downloadNote');
  if (dlBtn) {
    dlBtn.disabled = !canDownload;
    dlBtn.setAttribute('aria-disabled', String(!canDownload));
    dlBtn.innerHTML = canDownload
      ? '<i class="bi bi-download me-2"></i>Download Registration Form (PDF)'
      : '<i class="bi bi-lock me-2"></i>Download Locked Until Approved';
  }
  if (dlNote) {
    if (canDownload) {
      dlNote.textContent = '';
      dlNote.classList.add('d-none');
    } else {
      dlNote.textContent = reg.status === 'rejected'
        ? 'This registration was not approved, so the registration form cannot be downloaded.'
        : 'The registration form can only be downloaded after the admin confirms your payment and approves your registration.';
      dlNote.classList.remove('d-none');
    }
  }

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
      <div class="text-muted-sb small">Date of Birth</div>
      <strong>${escapeHtml(formatDate(reg.dob) || '—')}</strong>
    </div>
    <div class="col-12 col-sm-6">
      <div class="text-muted-sb small">Date of Registration</div>
      <strong>${escapeHtml(formatDate(reg.created_at) || '—')}</strong>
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
      if (!currentReg) return;
      if (currentReg.status !== 'approved') {
        showToast('Download is available only after your payment is confirmed and your registration is approved.', 'warning');
        return;
      }
      generateRegistrationPdf(currentReg);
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

  const { momoNumber, momoAccountName: accountName, paymentWhatsApp: whatsapp, brandName } = getSiteConfig();
  if (!momoNumber || !accountName) {
    card.classList.add('d-none');
    card.innerHTML = '';
    return;
  }
  const waMessage = `Hello ${brandName || 'there'}, I have made payment for ${reg.contestant_name} (Registration ID: ${reg.reg_number}). Amount: GHS ${fee}${showStage ? ` for ${stageName}` : ''}. I have attached my payment screenshot for confirmation.`;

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
      ${whatsapp ? `
      <div class="payment-actions">
        <a class="btn btn-whatsapp" id="paymentWhatsAppBtn"
          href="${escapeHtml(whatsappHref(whatsapp, waMessage))}" target="_blank" rel="noopener">
          <i class="bi bi-whatsapp"></i> Send payment screenshot
        </a>
        <span class="payment-wa-number">WhatsApp ${escapeHtml(whatsapp)}</span>
      </div>` : ''}
      <p class="payment-note">
        <i class="bi bi-info-circle"></i>
        Your registration will be approved after your payment is confirmed.
      </p>
    </div>`;

  document.getElementById('copyPaymentMomoBtn')?.addEventListener('click', () => {
    copyText(momoNumber, 'MoMo number copied');
  });
}
