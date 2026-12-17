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
  const brandName = getSiteConfig().brandName;
  return `
    <div class="hero-info-card">
      <div class="hero-info-strip"></div>
      ${topHtml}
      <div class="hero-info-body">
        <div class="hero-info-head">
          <h6 class="text-uppercase text-muted-sb small mb-0" style="letter-spacing:.08em;">${escapeHtml(title)}</h6>
          <img src="assets/img/logo.png" alt="${escapeHtml(brandName)}" style="height:26px;width:auto;">
        </div>
        ${innerHtml}
      </div>
    </div>`;
}

function renderStagesAndRules(comp) {
  const sec = document.getElementById('stagesRulesSection');
  if (!sec) return;

  const stages = comp.has_stages && Array.isArray(comp.stages) ? comp.stages : [];
  const rules = comp.competition_rules ? String(comp.competition_rules).trim() : '';
  if (!stages.length && !rules) {
    sec.classList.add('d-none');
    return;
  }

  const activeAdvStage = stages.find(s => Number(s.stage_number) >= 2 && getStageWindowState(comp, s).open);

  sec.classList.remove('d-none');
  sec.innerHTML = `
      <div class="text-center mb-4">
        <span class="section-eyebrow">${stages.length ? `${stages.length} Stage${stages.length > 1 ? 's' : ''} • ` : ''}Competition Structure &amp; Rules</span>
        <h2>${stages.length ? `Competition Stages (${stages.length}) &amp; Entry Fees` : 'Competition Rules'}</h2>
        <p class="text-muted-sb mb-0">${stages.length ? 'New applicants start at Stage 1. Only qualified contestants can move to the next stage — eliminated contestants cannot advance.' : 'Review official competition rules before registering'}</p>
      </div>
      ${stages.length
      ? `
        <div class="row g-3 mb-4">
          ${stages
        .map(st => {
          const stWin = getStageWindowState(comp, st);
          const stNum = Number(st.stage_number || 1);
          const stDate = st.event_date || (stNum === 1 ? comp.event_date : null);
          const stVenue = st.venue || (stNum === 1 ? comp.venue : null);
          const badge = stWin.open
            ? '<span class="badge-open">Open</span>'
            : stWin.state === 'scheduled'
              ? '<span class="badge-scheduled">Upcoming</span>'
              : stWin.state === 'closed'
                ? '<span class="badge-closed">Closed</span>'
                : '<span class="badge-inactive">Locked</span>';
          const feeLabel = Number(st.fee_amount || 0) > 0 ? `GHS ${escapeHtml(st.fee_amount)}` : 'Free';
          return `
                <div class="col-md-6 col-lg-4">
                  <div class="stage-road-card ${stWin.open ? 'is-open' : ''}">
                    <div class="d-flex justify-content-between align-items-center gap-2 mb-2">
                      <span class="stage-road-num">Stage ${escapeHtml(st.stage_number)}</span>
                      ${badge}
                    </div>
                    <h5 class="mb-1">${escapeHtml(st.name)}</h5>
                    <div class="stage-road-fee mb-2">${feeLabel}</div>
                    ${st.fee_note ? `<div class="small text-muted-sb mb-2">${escapeHtml(st.fee_note)}</div>` : ''}
                    <div class="stage-detail-list mb-2">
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
                    </div>
                    ${st.rules ? `<div class="mt-auto pt-2 border-top small text-muted-sb">${escapeHtml(st.rules)}</div>` : ''}
                  </div>
                </div>`;
        })
        .join('')}
        </div>`
      : ''
    }
      ${rules
      ? `
        <div class="sb-card sb-card-accent">
          <div class="d-flex flex-wrap justify-content-between align-items-start gap-3">
            <div>
              <h5 class="mb-2"><i class="bi bi-journal-check me-2 text-purple"></i>Official Competition &amp; Advancement Rules</h5>
              <div class="text-muted-sb small" style="white-space:pre-line;">${escapeHtml(rules)}</div>
            </div>
            ${activeAdvStage
        ? `
              <a href="register.html?stage=${activeAdvStage.stage_number}" class="btn btn-honey btn-sm flex-shrink-0">
                Qualified for Stage ${activeAdvStage.stage_number}? Register <i class="bi bi-arrow-right ms-1"></i>
              </a>`
        : ''
      }
          </div>
        </div>`
      : ''
    }
    `;
}

function setupFaqSupport() {
  const { momoNumber, momoAccountName, paymentWhatsApp, supportPhones, brandName } = getSiteConfig();

  const payTextEl = document.getElementById('faqPaymentText');
  if (payTextEl && momoNumber && momoAccountName) {
    const waPart = paymentWhatsApp
      ? ` to WhatsApp <strong>${escapeHtml(paymentWhatsApp)}</strong>`
      : ' on WhatsApp';
    payTextEl.innerHTML =
      `Right after submitting your entry (when a stage fee applies), send the entry fee via Mobile Money to <strong>${escapeHtml(momoNumber)}</strong> (<strong>${escapeHtml(momoAccountName)}</strong>) using your <strong>Registration ID</strong> as the reference. Then tap <strong>Send payment screenshot</strong>${waPart} so the admin can confirm your payment and approve your registration.`;
  }

  const actionsEl = document.getElementById('faqHelpActions');
  if (!actionsEl) return;
  const btns = [];
  if (paymentWhatsApp) {
    const waMsg = `Hello ${brandName || 'there'}, I have a question about competition registration.`;
    btns.push(`
          <a class="btn btn-whatsapp btn-sm" href="${escapeHtml(whatsappHref(paymentWhatsApp, waMsg))}" target="_blank" rel="noopener">
            <i class="bi bi-whatsapp me-1"></i>WhatsApp (${escapeHtml(paymentWhatsApp)})
          </a>`);
  }
  if (supportPhones.length) {
    const telHref = String(supportPhones[0]).replace(/[^\d+]/g, '');
    btns.push(`
          <a class="btn btn-outline-light btn-sm" href="tel:${escapeHtml(telHref)}">
            <i class="bi bi-telephone-fill me-1"></i>Call ${escapeHtml(supportPhones[0])}
          </a>`);
  }
  actionsEl.innerHTML = btns.join('');
  actionsEl.classList.toggle('d-none', btns.length === 0);
}

function applyHomeProfile() {
  const site = getSiteConfig();
  const headlineEl = document.getElementById('homeAboutHeadline');
  const missionEl = document.getElementById('homeMissionText');
  const annEl = document.getElementById('heroAnnouncementPill');

  if (headlineEl && site.aboutHeadline) headlineEl.textContent = site.aboutHeadline;
  if (missionEl && site.missionText) missionEl.textContent = site.missionText;
  if (annEl) {
    if (site.heroAnnouncement) {
      annEl.innerHTML = `<i class="bi bi-megaphone-fill"></i> ${escapeHtml(site.heroAnnouncement)}`;
      annEl.classList.remove('d-none');
    } else {
      annEl.classList.add('d-none');
    }
  }
  setupFaqSupport();
}

async function loadHeroRollingMedia() {
  const container = document.getElementById('heroBgRoll');
  if (!container || typeof fetchPublishedGallery !== 'function') return;

  try {
    const [galleryRows, winnerRows, pastComps] = await Promise.all([
      fetchPublishedGallery({ limit: 16 }),
      fetchPublishedWinners({ limit: 12 }),
      fetchPastCompetitions(8),
    ]);

    const seen = new Set();
    const items = [];
    const pushItem = (url, alt) => {
      const clean = safeHttpUrl(url);
      if (!clean || seen.has(clean)) return;
      seen.add(clean);
      items.push({ url: clean, alt: String(alt || 'Junior Genius Competition highlight').trim() });
    };

    galleryRows.forEach(g => pushItem(g.image_url, g.title));
    winnerRows.forEach(w => pushItem(w.photo_url, w.winner_name));
    pastComps.forEach(c => pushItem(c.flyer_url, c.name));

    if (!items.length) return;

    const buildRow = (sourceItems, reverse = false) => {
      const minCards = 6;
      const expanded = [];
      while (expanded.length < minCards) {
        expanded.push(...sourceItems);
      }
      const doubled = [...expanded, ...expanded];
      return `
        <div class="hero-roll-track ${reverse ? 'is-reverse' : 'is-forward'}">
          ${doubled.map(item => `
            <div class="hero-roll-tile">
              <img src="${escapeHtml(item.url)}" alt="" decoding="async"
                onerror="this.closest('.hero-roll-tile')?.remove()">
            </div>
          `).join('')}
        </div>`;
    };

    const rowOne = items;
    const rowTwo = items.length > 2 ? [...items.slice(Math.floor(items.length / 2)), ...items.slice(0, Math.floor(items.length / 2))] : [...items].reverse();

    container.innerHTML = buildRow(rowOne, false) + buildRow(rowTwo, true);
    requestAnimationFrame(() => container.classList.add('is-active'));
  } catch {
    // Keep clean gradient hero fallback when no media is loaded
  }
}

async function loadHomeWinners() {
  let rows = await fetchPublishedWinners({ featuredOnly: true, limit: 3 });
  if (!rows.length) rows = await fetchPublishedWinners({ limit: 3 });
  const sec = document.getElementById('homeWinnersSection');
  const grid = document.getElementById('homeWinnersGrid');
  if (!sec || !grid || !rows.length) return;
  grid.innerHTML = rows.map(w => `<div class="col-md-6 col-lg-4">${renderWinnerCard(w)}</div>`).join('');
  sec.classList.remove('d-none');
}

(async function init() {
  applyHomeProfile();
  loadHeroRollingMedia().catch(() => { });
  loadHomeWinners().catch(() => { });
  if (!sb) {
    document.getElementById('statusBadge').innerHTML =
      '<i class="bi bi-exclamation-triangle-fill"></i> Setup Required';
    document.getElementById('heroDesc').textContent =
      'Supabase connection is not configured yet. Please update public/assets/js/config.js.';
    disableCta('Unavailable');
    document.getElementById('infoCard').innerHTML = renderCardShell(
      'Competition Information',
      '<div class="sb-alert sb-alert-warning mb-0">Configure <code>SUPABASE_URL</code> and <code>SUPABASE_ANON_KEY</code> in <code>assets/js/config.js</code>.</div>',
    );
    return;
  }

  const [, { data: comp, error }] = await Promise.all([
    fetchSiteProfile().catch(() => null),
    fetchActiveCompetition(),
  ]);
  applyHomeProfile();

  if (error) {
    document.getElementById('statusBadge').innerHTML =
      '<i class="bi bi-exclamation-circle-fill"></i> Unable to Load';
    document.getElementById('heroDesc').textContent =
      'We could not load competition details right now. Please refresh or try again shortly.';
    disableCta('Unavailable');
    document.getElementById('infoCard').innerHTML = renderCardShell(
      'Competition Information',
      `<div class="sb-alert sb-alert-danger mb-0">${escapeHtml(error.message)}</div>`,
    );
    return;
  }

  if (!comp) {
    const site = getSiteConfig();
    const brandName = site.brandName || 'Junior Genius Competition';
    document.getElementById('statusBadge').innerHTML = `<i class="bi bi-stars"></i> ${escapeHtml(site.heroEyebrow || 'Official Organization Portal')}`;
    document.getElementById('heroTitle').textContent = brandName;
    document.getElementById('heroDesc').textContent =
      site.tagline || 'Celebrating young spellers, building confidence — one word at a time.';
    const cta = document.getElementById('ctaBtn');
    if (cta) {
      cta.href = 'competitions.html';
      cta.innerHTML = 'Explore Competitions <i class="bi bi-arrow-right ms-1"></i>';
    }
    document.getElementById('infoCard').innerHTML = renderCardShell(
      'Upcoming Competition Season',
      `
            <div class="text-center py-2">
              <div class="mb-2 text-purple" style="font-size:2rem;"><i class="bi bi-trophy-fill"></i></div>
              <h6 class="mb-1">New Edition Coming Soon</h6>
              <p class="small text-muted-sb mb-3">No registration window is open at the moment. Explore past winners or message our team on WhatsApp for upcoming dates and school participation.</p>
              <div class="d-grid gap-2">
                <a href="gallery.html" class="btn btn-navy btn-sm"><i class="bi bi-award me-1"></i>View Winners &amp; Gallery</a>
                <a href="contact.html" class="btn btn-outline-navy btn-sm"><i class="bi bi-chat-dots me-1"></i>Contact Organizing Desk</a>
              </div>
            </div>`,
    );
    return;
  }

  const entryStage = comp.has_stages ? getCompetitionEntryStage(comp) : null;
  const win = entryStage ? getStageWindowState(comp, entryStage) : getCompetitionWindowState(comp);

  document.getElementById('heroTitle').textContent = comp.name;
  document.getElementById('heroDesc').textContent =
    comp.description || 'Register for the upcoming competition.';

  document.getElementById('statusBadge').innerHTML = win.open
    ? `<i class="bi bi-check-circle-fill"></i> ${comp.has_stages && entryStage ? `${entryStage.name} Open` : 'Registration Open'}`
    : win.state === 'scheduled'
      ? '<i class="bi bi-clock-fill"></i> Opens Soon'
      : '<i class="bi bi-x-circle-fill"></i> Registration Closed';

  if (!win.open) {
    disableCta(
      win.state === 'scheduled'
        ? `Opens ${formatDate(entryStage?.registration_opens_at || comp.registration_opens_at)}`
        : 'Registration Closed',
    );
  } else if (comp.has_stages && entryStage) {
    document.getElementById('ctaBtn').innerHTML = `Register for Stage 1 <i class="bi bi-arrow-right ms-1"></i>`;
  }

  const hasFlyer = /^https?:\/\//i.test(comp.flyer_url || '');
  const flyerTopHtml = hasFlyer
    ? `
      <button type="button" class="home-flyer-top" id="homeFlyerThumb" aria-label="View full competition flyer">
        <span class="home-flyer-frame">
          <img src="${escapeHtml(comp.flyer_url)}" alt="${escapeHtml(comp.name)} flyer"
            class="home-flyer-thumb" onerror="this.closest('.home-flyer-top')?.remove()">
        </span>
        <span class="home-flyer-hint"><i class="bi bi-arrows-fullscreen"></i> Click to view full flyer</span>
      </button>`
    : '';

  const displayFee = entryStage ? (entryStage.fee_amount ?? comp.fee_amount ?? 0) : (comp.fee_amount ?? 0);
  const displayFeeNote = entryStage?.fee_note || comp.fee_note;
  const displayEventDate = entryStage?.event_date || comp.event_date;
  const displayVenue = entryStage?.venue || comp.venue || 'To be announced';
  const displayCloses = entryStage?.registration_closes_at || comp.registration_closes_at;
  const displayOpens = entryStage?.registration_opens_at || comp.registration_opens_at;

  document.getElementById('infoCard').innerHTML = renderCardShell(
    'Competition Information',
    `
      <div class="hero-info-grid">
        <div class="hero-info-tile">
          <span class="info-item-icon icon-purple"><i class="bi bi-calendar-event"></i></span>
          <div class="hero-info-text">
            <small class="text-muted-sb d-block">Event Date</small>
            <strong>${escapeHtml(formatDate(displayEventDate))}</strong>
          </div>
        </div>
        <div class="hero-info-tile">
          <span class="info-item-icon icon-pink"><i class="bi bi-geo-alt"></i></span>
          <div class="hero-info-text">
            <small class="text-muted-sb d-block">Venue</small>
            <strong>${escapeHtml(displayVenue)}</strong>
          </div>
        </div>
        <div class="hero-info-tile">
          <span class="info-item-icon icon-honey"><i class="bi bi-cash-coin"></i></span>
          <div class="hero-info-text">
            <small class="text-muted-sb d-block">${comp.has_stages ? 'Stage 1 Entry Fee' : 'Entry Fee'}</small>
            <strong>GHS ${escapeHtml(displayFee)}</strong>
            ${comp.has_stages && comp.stages?.length > 1 ? `<div class="text-purple small fw-semibold">${comp.stages.length} stages total</div>` : ''}
            ${displayFeeNote ? `<div class="text-muted-sb small">${escapeHtml(displayFeeNote)}</div>` : ''}
          </div>
        </div>
        <div class="hero-info-tile">
          <span class="info-item-icon icon-emerald"><i class="bi bi-people"></i></span>
          <div class="hero-info-text">
            <small class="text-muted-sb d-block">Eligibility</small>
            <strong>${escapeHtml(formatEligibilitySummary(comp))}</strong>
          </div>
        </div>
        <div class="hero-info-tile hero-info-tile-full">
          <span class="info-item-icon icon-sky"><i class="bi bi-clock-history"></i></span>
          <div class="hero-info-text">
            <small class="text-muted-sb d-block">${win.state === 'scheduled' ? 'Registration Opens' : 'Registration Closes'}</small>
            <strong>${escapeHtml(formatDateTime(win.state === 'scheduled' ? displayOpens : displayCloses))}</strong>
          </div>
        </div>
      </div>
    `,
    flyerTopHtml,
  );

  const heroMetaStrip = document.getElementById('heroMetaStrip');
  if (heroMetaStrip) {
    const chips = [
      `<span class="hero-chip"><i class="bi bi-mortarboard-fill"></i> ${escapeHtml(formatEligibilitySummary(comp))}</span>`,
      comp.has_stages && comp.stages?.length > 1
        ? `<span class="hero-chip"><i class="bi bi-layers-fill"></i> ${escapeHtml(comp.stages.length)} Competition Stages</span>`
        : '',
      `<span class="hero-chip"><i class="bi bi-cash-coin"></i> ${comp.has_stages ? 'Stage 1: ' : ''}${Number(displayFee || 0) > 0 ? `GHS ${escapeHtml(displayFee)}` : 'Free Entry'}</span>`,
    ].filter(Boolean);
    heroMetaStrip.innerHTML = chips.join('');
    heroMetaStrip.classList.remove('d-none');
  }

  const step1EligCopy = document.getElementById('howStep1Text');
  if (step1EligCopy) {
    const mode = getCompetitionMode(comp);
    if (mode === 'grade') {
      step1EligCopy.textContent = 'Select from the competition\'s eligible grades — we confirm qualification before showing the registration form.';
    } else if (mode === 'age') {
      step1EligCopy.textContent = 'Enter your child\'s date of birth — we instantly confirm their age qualifies before showing the registration form.';
    } else if (mode === 'open') {
      step1EligCopy.textContent = 'This competition is open to all eligible contestants — proceed directly to complete contestant details.';
    }
  }

  renderStagesAndRules(comp);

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
