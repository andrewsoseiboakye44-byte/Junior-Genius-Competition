/* ============================================================
   home.js — Homepage logic (index.html)
   Depends on: config.js, utils.js
   ============================================================ */

renderPublicNav('index.html');
renderSiteFooter();

function disableCta(label) {
    const cta = document.getElementById('ctaBtn');
    cta.classList.add('disabled');
    cta.setAttribute('aria-disabled', 'true');
    cta.setAttribute('tabindex', '-1');
    cta.removeAttribute('href');
    cta.textContent = label;
}

function renderCardShell(title, innerHtml, topHtml = '') {
    return `
    <div class="hero-info-card">
      <div class="hero-info-strip"></div>
      ${topHtml}
      <div class="p-4">
        <div class="d-flex justify-content-between align-items-center mb-3 pb-2 border-bottom">
          <h6 class="text-uppercase text-muted-sb small mb-0" style="letter-spacing:.08em;">${escapeHtml(title)}</h6>
          <img src="assets/img/logo.png" alt="Junior Genius Competition" style="height:34px;width:auto;">
        </div>
        ${innerHtml}
      </div>
    </div>`;
}

(async function init() {
    if (!sb) {
        document.getElementById('statusBadge').innerHTML =
            '<i class="bi bi-exclamation-triangle-fill"></i> Setup Required';
        document.getElementById('heroDesc').textContent =
            'Supabase connection is not configured yet. Please update public/assets/js/config.js.';
        disableCta('Unavailable');
        document.getElementById('infoCard').innerHTML = renderCardShell(
            'Competition Info',
            '<div class="sb-alert sb-alert-warning mb-0">Configure <code>SUPABASE_URL</code> and <code>SUPABASE_ANON_KEY</code> in <code>assets/js/config.js</code>.</div>',
        );
        return;
    }

    const { data: comp, error } = await fetchActiveCompetition();

    if (error) {
        document.getElementById('statusBadge').innerHTML =
            '<i class="bi bi-exclamation-circle-fill"></i> Unable to Load';
        document.getElementById('heroDesc').textContent =
            'We could not load competition details right now. Please refresh or try again shortly.';
        disableCta('Unavailable');
        document.getElementById('infoCard').innerHTML = renderCardShell(
            'Competition Info',
            `<div class="sb-alert sb-alert-danger mb-0">${escapeHtml(error.message)}</div>`,
        );
        return;
    }

    if (!comp) {
        document.getElementById('statusBadge').innerHTML =
            '<i class="bi bi-info-circle"></i> No Competition Open';
        document.getElementById('heroTitle').textContent = 'No Competition Currently Open';
        document.getElementById('heroDesc').textContent =
            'Please check back later for the next Junior Genius spelling bee competition.';
        disableCta('Registration Closed');
        document.getElementById('infoCard').innerHTML = renderCardShell(
            'Competition Info',
            '<p class="text-muted-sb mb-0 text-center py-3">Upcoming competition details will appear here.</p>',
        );
        return;
    }

    const win = getCompetitionWindowState(comp);

    document.getElementById('heroTitle').textContent = comp.name;
    document.getElementById('heroDesc').textContent =
        comp.description || 'Register for the upcoming Junior Genius spelling bee competition.';

    document.getElementById('statusBadge').innerHTML = win.open
        ? '<i class="bi bi-check-circle-fill"></i> Registration Open'
        : (win.state === 'scheduled'
            ? '<i class="bi bi-clock-fill"></i> Opens Soon'
            : '<i class="bi bi-x-circle-fill"></i> Registration Closed');

    if (!win.open) {
        disableCta(win.state === 'scheduled'
            ? `Opens ${formatDate(comp.registration_opens_at)}`
            : 'Registration Closed');
    }

    const hasFlyer = /^https?:\/\//i.test(comp.flyer_url || '');
    const flyerTopHtml = hasFlyer ? `
      <button type="button" class="home-flyer-top" id="homeFlyerThumb" aria-label="View full competition flyer">
        <img src="${escapeHtml(comp.flyer_url)}" alt="${escapeHtml(comp.name)} flyer"
          class="home-flyer-thumb" onerror="this.closest('.home-flyer-top')?.remove()">
        <span class="home-flyer-hint"><i class="bi bi-arrows-fullscreen"></i> Tap to view full flyer</span>
      </button>` : '';

    document.getElementById('infoCard').innerHTML = renderCardShell('Competition Information', `
      <div class="mb-3 d-flex align-items-start gap-3">
        <span class="info-item-icon icon-purple"><i class="bi bi-calendar-event"></i></span>
        <div><small class="text-muted-sb d-block">Event Date</small><strong>${escapeHtml(formatDate(comp.event_date))}</strong></div>
      </div>
      <div class="mb-3 d-flex align-items-start gap-3">
        <span class="info-item-icon icon-pink"><i class="bi bi-geo-alt"></i></span>
        <div><small class="text-muted-sb d-block">Venue</small><strong>${escapeHtml(comp.venue || 'To be announced')}</strong></div>
      </div>
      <div class="mb-3 d-flex align-items-start gap-3">
        <span class="info-item-icon icon-honey"><i class="bi bi-cash-coin"></i></span>
        <div>
          <small class="text-muted-sb d-block">Entry Fee</small>
          <strong>GHS ${escapeHtml(comp.fee_amount ?? 0)}</strong>
          ${comp.fee_note ? `<div class="text-muted-sb small">${escapeHtml(comp.fee_note)}</div>` : ''}
        </div>
      </div>
      <div class="mb-3 d-flex align-items-start gap-3">
        <span class="info-item-icon icon-emerald"><i class="bi bi-people"></i></span>
        <div><small class="text-muted-sb d-block">Eligibility</small><strong>${escapeHtml(formatEligibilitySummary(comp))}</strong></div>
      </div>
      <div class="d-flex align-items-start gap-3">
        <span class="info-item-icon icon-sky"><i class="bi bi-clock-history"></i></span>
        <div>
          <small class="text-muted-sb d-block">${win.state === 'scheduled' ? 'Registration Opens' : 'Registration Closes'}</small>
          <strong>${escapeHtml(formatDateTime(win.state === 'scheduled' ? comp.registration_opens_at : comp.registration_closes_at))}</strong>
        </div>
      </div>
    `, flyerTopHtml);

    const thumb = document.getElementById('homeFlyerThumb');
    if (thumb && window.bootstrap?.Modal) {
        const modal = new bootstrap.Modal(document.getElementById('homeFlyerModal'));
        thumb.addEventListener('click', () => {
            document.getElementById('homeFlyerTitle').textContent = comp.name;
            document.getElementById('homeFlyerImg').src = comp.flyer_url;
            modal.show();
        });
    }
})();
