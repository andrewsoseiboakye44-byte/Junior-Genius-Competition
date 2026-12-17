/* ============================================================
   competitions.js — Programs, Active Edition & Archive (competitions.html)
   Handles active competition (Stage 1 & Stage 2+ progression),
   error retry state, between-seasons state (including when all
   active and past competitions have been deleted), and past archive.
   Depends on: config.js, utils.js, org.js
   ============================================================ */

renderPublicNav('competitions.html');
renderSiteFooter();

let flyerModalInstance = null;

function openFlyerModal(title, imgUrl) {
    const safeUrl = safeHttpUrl(imgUrl);
    if (!safeUrl || !flyerModalInstance) return;
    document.getElementById('compFlyerTitle').textContent = title || 'Competition Flyer';
    document.getElementById('compFlyerModalImg').src = safeUrl;
    flyerModalInstance.show();
}

function updateBannerAction(comp, entryWin, activeAdvStage) {
    const btn = document.getElementById('bannerRegisterBtn');
    if (!btn) return;

    if (!comp) {
        btn.href = 'contact.html';
        btn.className = 'btn btn-honey';
        btn.innerHTML = '<i class="bi bi-bell me-1"></i> Get Season Updates';
        return;
    }

    if (entryWin.open) {
        btn.href = 'register.html';
        btn.className = 'btn btn-honey';
        btn.innerHTML = `${comp.has_stages ? 'Register Stage 1' : 'Register Now'} <i class="bi bi-arrow-right ms-1"></i>`;
        return;
    }

    if (activeAdvStage) {
        btn.href = `register.html?stage=${encodeURIComponent(activeAdvStage.stage_number)}`;
        btn.className = 'btn btn-honey';
        btn.innerHTML = `<i class="bi bi-award me-1"></i> Stage ${escapeHtml(activeAdvStage.stage_number)} Pass`;
        return;
    }

    btn.href = 'contact.html';
    btn.className = 'btn btn-outline-light';
    btn.innerHTML = '<i class="bi bi-chat-dots me-1"></i> Ask About Next Edition';
}

function renderEmptyCompetitionState(errorMsg = '') {
    const box = document.getElementById('activeCompBox');
    if (!box) return;

    const site = getSiteConfig();
    const wa = site.paymentWhatsApp;
    const waUrl = wa
        ? whatsappHref(wa, `Hello ${site.brandName || 'Junior Genius'}, please notify me when the next competition opens for registration.`)
        : '';

    if (errorMsg) {
        box.innerHTML = `
          <div class="sb-card sb-card-lg sb-card-accent text-center py-4">
            <span class="comp-pill comp-pill-closed mb-2"><i class="bi bi-exclamation-triangle-fill"></i> Connection Notice</span>
            <h3 class="mb-2">Unable to Load Live Competition Details</h3>
            <p class="text-muted-sb mb-3 mx-auto" style="max-width:52ch;">${escapeHtml(errorMsg)}</p>
            <div class="d-flex flex-wrap justify-content-center gap-2 comp-cta-row">
              <button type="button" class="btn btn-honey" onclick="location.reload()">
                <i class="bi bi-arrow-clockwise me-1"></i> Try Again
              </button>
              <a href="contact.html" class="btn btn-outline-navy">
                <i class="bi bi-chat-dots me-1"></i> Contact Support
              </a>
            </div>
          </div>`;
        return;
    }

    box.innerHTML = `
      <div class="sb-card sb-card-lg sb-card-accent">
        <div class="row g-4 align-items-stretch">
          <div class="col-lg-7 d-flex flex-column justify-content-center">
            <div class="comp-spotlight-pills">
              <span class="comp-pill comp-pill-scheduled"><i class="bi bi-calendar2-week"></i> Between Seasons</span>
              <span class="comp-pill comp-pill-purple"><i class="bi bi-stars"></i> Upcoming Edition</span>
            </div>
            <h2 class="mb-2">No Active Competition Open Right Now</h2>
            <p class="text-muted-sb mb-4">
              Our organizing team is preparing the upcoming Junior Genius Competition season. Dates, venue, eligibility rules, entry fees, and official flyers will be published right here as soon as registration opens.
            </p>
            <div class="d-flex flex-wrap gap-2 comp-cta-row">
              ${waUrl ? `
                <a href="${escapeHtml(waUrl)}" target="_blank" rel="noopener" class="btn btn-whatsapp">
                  <i class="bi bi-whatsapp me-1"></i> Notify Me on WhatsApp
                </a>` : ''}
              <a href="contact.html" class="btn btn-honey">
                <i class="bi bi-envelope-fill me-1"></i> School &amp; Parent Inquiry
              </a>
              <a href="lookup.html" class="btn btn-outline-navy">
                <i class="bi bi-search me-1"></i> Track Earlier Registration
              </a>
            </div>
          </div>
          <div class="col-lg-5">
            <div class="comp-season-panel">
              <span class="comp-season-badge"><i class="bi bi-trophy-fill"></i> What Every Edition Offers</span>
              <h5 class="mt-3 mb-1">Structured, Fair &amp; Rewarding</h5>
              <p class="small mb-0" style="color:rgba(255,255,255,0.82);">
                ${escapeHtml(site.awardsSummary || 'Top performers earn trophies, educational packages, certificates, and Hall of Fame honours.')}
              </p>
              <ul class="comp-season-list">
                <li>
                  <i class="bi bi-check-circle-fill"></i>
                  <span><strong>Clear Grade or Age Brackets:</strong> Contestants compete safely within matching academic levels.</span>
                </li>
                <li>
                  <i class="bi bi-signpost-split-fill"></i>
                  <span><strong>Stage-by-Stage Progression:</strong> Transparent advancement with SMS pass links for qualifiers.</span>
                </li>
                <li>
                  <i class="bi bi-file-earmark-pdf-fill"></i>
                  <span><strong>Verified Registration Slips:</strong> Unique IDs, online tracking, and downloadable PDF slips.</span>
                </li>
              </ul>
            </div>
          </div>
        </div>
      </div>`;
}

function formatNoticeBodyHtml(rawText, tagClass = '') {
    const clean = String(rawText || '').trim();
    if (!clean) return '';
    const match = clean.match(/^(IMPORTANT|NOTE|NOTICE|WARNING)\s*:\s*([\s\S]+)$/i);
    if (match) {
        const tag = match[1].charAt(0).toUpperCase() + match[1].slice(1).toLowerCase();
        return `<span class="comp-notice-tag ${tagClass}">${escapeHtml(tag)}</span> ${escapeHtml(match[2].trim())}`;
    }
    return escapeHtml(clean);
}

function buildNoticesRowHtml(comp, displayFeeLabel, displayFeeText, displayFeeNote) {
    const elig = getEligibilityBreakdown(comp);
    const hasGradeChips = elig.gradesList.length > 0;
    const hasEligNote = Boolean(elig.note);
    const showEligCard = hasGradeChips || hasEligNote || Boolean(elig.ageLabel);
    const hasFeeNote = Boolean(displayFeeNote && String(displayFeeNote).trim());

    if (!showEligCard && !hasFeeNote) return '';

    const colClass = showEligCard && hasFeeNote ? 'col-lg-6' : 'col-12';

    const eligTitle = elig.mode === 'grade'
        ? 'Grade Eligibility &amp; Entry Notice'
        : elig.mode === 'grade_and_age'
            ? 'Grade, Age &amp; Entry Notice'
            : elig.mode === 'age'
                ? 'Age Eligibility &amp; Entry Notice'
                : 'Eligibility &amp; Entry Notice';
    const eligIcon = elig.mode === 'age' ? 'bi-calendar-heart-fill' : 'bi-mortarboard-fill';

    const bracketHtml = hasGradeChips
        ? `<div class="comp-grade-chips">
            ${elig.gradesList.map(g => `<span class="comp-grade-chip">${escapeHtml(g)}</span>`).join('')}
            ${elig.ageLabel ? `<span class="comp-grade-chip is-age">${escapeHtml(elig.ageLabel)}</span>` : ''}
          </div>`
        : elig.bracketLabel && elig.bracketLabel !== 'Open to all'
            ? `<div class="comp-grade-chips"><span class="comp-grade-chip ${elig.mode === 'age' ? 'is-age' : ''}">${escapeHtml(elig.bracketLabel)}</span></div>`
            : '';

    const eligCardHtml = showEligCard ? `
      <div class="${colClass}">
        <div class="comp-notice-card is-eligibility">
          <div class="comp-notice-header">
            <span class="comp-notice-icon icon-purple"><i class="bi ${eligIcon}"></i></span>
            <h6 class="mb-0">${eligTitle}</h6>
          </div>
          ${bracketHtml}
          ${hasEligNote ? `<p class="comp-notice-text mb-0">${formatNoticeBodyHtml(elig.note)}</p>` : ''}
        </div>
      </div>` : '';

    const feeCardHtml = hasFeeNote ? `
      <div class="${colClass}">
        <div class="comp-notice-card is-payment">
          <div class="comp-notice-header justify-content-between">
            <div class="d-flex align-items-center gap-2">
              <span class="comp-notice-icon icon-honey"><i class="bi bi-wallet2"></i></span>
              <h6 class="mb-0">Payment &amp; Registration Note</h6>
            </div>
            <span class="comp-notice-amount">${escapeHtml(displayFeeLabel)}: ${escapeHtml(displayFeeText)}</span>
          </div>
          <p class="comp-notice-text mb-0">${formatNoticeBodyHtml(displayFeeNote, 'is-honey')}</p>
        </div>
      </div>` : '';

    return `<div class="row g-3 mt-3">${eligCardHtml}${feeCardHtml}</div>`;
}

function renderActiveCompetitionBox(comp) {
    const box = document.getElementById('activeCompBox');
    if (!box) return;

    const stages = getStageList(comp);
    const entryStage = comp.has_stages ? getCompetitionEntryStage(comp) : null;
    const win = entryStage ? getStageWindowState(comp, entryStage) : getCompetitionWindowState(comp);
    const activeAdvStage = comp.has_stages
        ? stages.find(s => Number(s.stage_number) >= 2 && getStageWindowState(comp, s).open)
        : null;

    updateBannerAction(comp, win, activeAdvStage);

    // If Stage 1 is closed and a later stage is currently open, spotlight that open stage's date/venue/fee too
    const spotlightStage = (!win.open && activeAdvStage) ? activeAdvStage : entryStage;
    const spotlightNum = Number(spotlightStage?.stage_number || 1);
    const displayDate = spotlightStage?.event_date || (spotlightNum === 1 ? comp.event_date : null);
    const displayVenue = spotlightStage?.venue || (spotlightNum === 1 ? comp.venue : null) || 'To be announced';
    const displayFee = spotlightStage
        ? (spotlightStage.fee_amount ?? (spotlightNum === 1 ? comp.fee_amount : 0) ?? 0)
        : (comp.fee_amount ?? 0);
    const displayFeeNote = spotlightStage?.fee_note || (spotlightNum === 1 ? comp.fee_note : '');
    const displayFeeLabel = comp.has_stages ? `Stage ${spotlightNum} Fee` : 'Entry Fee';
    const displayFeeText = Number(displayFee) > 0 ? `GHS ${displayFee}` : 'Free';
    const displayCloses = spotlightStage?.registration_closes_at || comp.registration_closes_at;
    const displayOpens = spotlightStage?.registration_opens_at || comp.registration_opens_at;

    let primaryStatusPill = '';
    if (win.open) {
        const label = comp.has_stages && entryStage ? `${entryStage.name} Open` : 'Registration Open';
        primaryStatusPill = `<span class="comp-pill comp-pill-open"><i class="bi bi-check-circle-fill"></i> ${escapeHtml(label)}</span>`;
    } else if (activeAdvStage) {
        primaryStatusPill = `<span class="comp-pill comp-pill-open"><i class="bi bi-award-fill"></i> ${escapeHtml(activeAdvStage.name)} Open (Qualified)</span>`;
    } else if (win.state === 'scheduled') {
        primaryStatusPill = `<span class="comp-pill comp-pill-scheduled"><i class="bi bi-clock-fill"></i> Opens ${escapeHtml(formatDate(displayOpens))}</span>`;
    } else {
        const closedLabel = comp.has_stages ? 'Stage 1 Closed' : 'Registration Closed';
        primaryStatusPill = `<span class="comp-pill comp-pill-closed"><i class="bi bi-x-circle-fill"></i> ${closedLabel}</span>`;
    }

    const elig = getEligibilityBreakdown(comp);
    const flyerUrl = safeHttpUrl(comp.flyer_url);
    const hasFlyer = Boolean(flyerUrl);
    const rulesText = String(comp.competition_rules || '').trim();
    const isAdvWindowOpen = Boolean(!win.open && activeAdvStage);
    const noticesHtml = buildNoticesRowHtml(comp, displayFeeLabel, displayFeeText, displayFeeNote);

    box.innerHTML = `
      <div class="sb-card sb-card-lg sb-card-accent">
        <div class="row g-4 align-items-lg-center">
          <div class="${hasFlyer ? 'col-lg-6 col-xl-5 order-2 order-lg-1' : 'col-12'}" id="compMainCol">
            <div class="comp-spotlight-pills">
              ${primaryStatusPill}
              ${comp.has_stages ? `<span class="comp-pill comp-pill-purple"><i class="bi bi-layers-fill"></i> ${stages.length} Stage${stages.length === 1 ? '' : 's'}</span>` : ''}
              <span class="comp-pill comp-pill-grade"><i class="bi bi-mortarboard-fill"></i> ${escapeHtml(elig.bracketLabel)}</span>
            </div>

            <h2 class="mb-2">${escapeHtml(comp.name)}</h2>
            <p class="text-muted-sb mb-3" style="white-space:pre-line;">${escapeHtml(comp.description || 'Official Junior Genius competition edition.')}</p>

            <div class="comp-facts-grid">
              <div class="comp-fact-item">
                <span class="comp-fact-icon icon-purple"><i class="bi bi-calendar-event"></i></span>
                <div class="comp-fact-body">
                  <span class="comp-fact-label">${isAdvWindowOpen ? `Stage ${spotlightNum} Date` : 'Event Date'}</span>
                  <strong class="comp-fact-value">${escapeHtml(formatDate(displayDate) || 'TBA')}</strong>
                </div>
              </div>
              <div class="comp-fact-item">
                <span class="comp-fact-icon icon-pink"><i class="bi bi-geo-alt"></i></span>
                <div class="comp-fact-body">
                  <span class="comp-fact-label">${isAdvWindowOpen ? `Stage ${spotlightNum} Venue` : 'Venue'}</span>
                  <strong class="comp-fact-value">${escapeHtml(displayVenue)}</strong>
                </div>
              </div>
              <div class="comp-fact-item">
                <span class="comp-fact-icon icon-honey"><i class="bi bi-cash-coin"></i></span>
                <div class="comp-fact-body">
                  <span class="comp-fact-label">${escapeHtml(displayFeeLabel)}</span>
                  <strong class="comp-fact-value">${escapeHtml(displayFeeText)}</strong>
                </div>
              </div>
              <div class="comp-fact-item">
                <span class="comp-fact-icon icon-sky"><i class="bi bi-clock-history"></i></span>
                <div class="comp-fact-body">
                  <span class="comp-fact-label">${win.state === 'scheduled' && !activeAdvStage ? 'Registration Opens' : 'Registration Closes'}</span>
                  <strong class="comp-fact-value">${escapeHtml(formatDateTime(win.state === 'scheduled' && !activeAdvStage ? displayOpens : displayCloses))}</strong>
                </div>
              </div>
            </div>

            <div class="d-flex flex-wrap gap-2 comp-cta-row">
              ${win.open ? `
                <a href="register.html" class="btn btn-honey">
                  <i class="bi bi-pencil-square me-1"></i>Register for ${comp.has_stages ? 'Stage 1' : 'Competition'}
                </a>` : ''}
              ${activeAdvStage ? `
                <a href="register.html?stage=${encodeURIComponent(activeAdvStage.stage_number)}" class="btn btn-navy">
                  <i class="bi bi-award me-1"></i>Register for ${escapeHtml(activeAdvStage.name)} (Qualified)
                </a>` : ''}
              <a href="lookup.html" class="btn btn-outline-navy">
                <i class="bi bi-search me-1"></i>Check Registration / Download PDF
              </a>
              ${(!win.open && !activeAdvStage) ? `
                <a href="contact.html" class="btn btn-honey">
                  <i class="bi bi-chat-dots me-1"></i>Inquire / Notify Me
                </a>` : ''}
            </div>
          </div>
          ${hasFlyer ? `
          <div class="col-lg-6 col-xl-7 order-1 order-lg-2" id="compFlyerCol">
            <div class="comp-flyer-card">
              <button type="button" class="comp-flyer-preview-btn" id="compFlyerPreview" aria-label="View full competition flyer">
                <img src="${escapeHtml(flyerUrl)}" alt="${escapeHtml(comp.name)} flyer"
                  onerror="document.getElementById('compFlyerCol')?.remove();const m=document.getElementById('compMainCol');if(m)m.className='col-12';">
              </button>
              <div class="comp-flyer-footer">
                <span class="small fw-semibold text-muted-sb"><i class="bi bi-image me-1 text-purple"></i>Official Competition Flyer</span>
                <button type="button" class="btn btn-ghost btn-sm" id="compFlyerZoomBtn">
                  <i class="bi bi-arrows-fullscreen me-1"></i>Enlarge Flyer
                </button>
              </div>
            </div>
          </div>` : ''}
        </div>

        ${noticesHtml}

        ${comp.has_stages && stages.length ? `
          <hr class="my-4">
          <div class="d-flex flex-wrap justify-content-between align-items-center gap-2 mb-2">
            <h5 class="mb-0"><i class="bi bi-layers me-2 text-purple"></i>Competition Stages (${stages.length}) &amp; Entry Fees</h5>
          </div>
          <p class="small text-muted-sb mb-3">All new contestants start at Stage 1. Only qualified contestants receive a private pass link to advance to the next stage — eliminated contestants cannot advance.</p>
          <div class="row g-3">
            ${stages.map(st => {
                const stWin = getStageWindowState(comp, st);
                const stNum = Number(st.stage_number || 1);
                const stDate = st.event_date || (stNum === 1 ? comp.event_date : null);
                const stVenue = st.venue || (stNum === 1 ? comp.venue : null);
                const pill = stWin.open
                    ? '<span class="comp-pill comp-pill-open">Open</span>'
                    : stWin.state === 'scheduled'
                      ? '<span class="comp-pill comp-pill-scheduled">Upcoming</span>'
                      : stWin.state === 'closed'
                        ? '<span class="comp-pill comp-pill-closed">Closed</span>'
                        : '<span class="comp-pill comp-pill-purple">Locked</span>';
                return `
                  <div class="col-md-6 col-lg-4">
                    <div class="comp-stage-card ${stWin.open ? 'is-open' : ''}">
                      <div class="d-flex justify-content-between align-items-center gap-2 mb-1">
                        <span class="small fw-bold text-purple text-uppercase" style="letter-spacing:.05em;">Stage ${escapeHtml(st.stage_number)} of ${stages.length}</span>
                        ${pill}
                      </div>
                      <h6 class="mb-1">${escapeHtml(st.name)}</h6>
                      <div class="comp-stage-fee">${Number(st.fee_amount || 0) > 0 ? `GHS ${escapeHtml(st.fee_amount)}` : 'Free'}</div>
                      <div class="stage-detail-list mb-3">
                        <div class="stage-detail"><i class="bi bi-calendar-event"></i><span class="stage-detail-label">Date</span><strong>${escapeHtml(formatDate(stDate) || 'TBA')}</strong></div>
                        <div class="stage-detail"><i class="bi bi-geo-alt"></i><span class="stage-detail-label">Venue</span><strong>${escapeHtml(stVenue || 'TBA')}</strong></div>
                      </div>
                      ${st.rules ? `<div class="small text-muted-sb mt-auto pt-2 border-top">${escapeHtml(st.rules)}</div>` : ''}
                    </div>
                  </div>`;
            }).join('')}
          </div>` : ''}

        ${rulesText ? `
          <div class="sb-alert sb-alert-info mt-4 mb-0">
            <strong><i class="bi bi-journal-check me-1"></i>Official Competition Rules:</strong>
            <div class="mt-1 small" style="white-space:pre-line;">${escapeHtml(rulesText)}</div>
          </div>` : ''}
      </div>`;

    if (hasFlyer) {
        const open = () => openFlyerModal(comp.name, flyerUrl);
        document.getElementById('compFlyerPreview')?.addEventListener('click', open);
        document.getElementById('compFlyerZoomBtn')?.addEventListener('click', open);
    }
}

function configureBetweenSeasonsCallout() {
    const site = getSiteConfig();
    const noteEl = document.getElementById('betweenSeasonsAwardsNote');
    const actionsEl = document.getElementById('betweenSeasonsActions');
    if (noteEl && site.awardsSummary) {
        noteEl.textContent = `Next season details will be announced soon. ${site.awardsSummary}`;
    }
    if (actionsEl && site.paymentWhatsApp) {
        const waUrl = whatsappHref(site.paymentWhatsApp, `Hello ${site.brandName || 'Junior Genius'}, I would like information about upcoming competition editions or school participation.`);
        actionsEl.innerHTML = `
          <a href="${escapeHtml(waUrl)}" target="_blank" rel="noopener" class="btn btn-whatsapp">
            <i class="bi bi-whatsapp me-1"></i> WhatsApp Desk
          </a>
          <a href="contact.html" class="btn btn-honey">
            <i class="bi bi-envelope me-1"></i> Contact Us
          </a>`;
    }
    document.getElementById('betweenSeasonsCallout')?.classList.remove('d-none');
}

function renderPastEditions(past) {
    if (!past.length) return;
    const sec = document.getElementById('pastEditionsSection');
    const grid = document.getElementById('pastEditionsGrid');
    if (!sec || !grid) return;

    grid.innerHTML = past.map((p, idx) => {
        const poster = safeHttpUrl(p.flyer_url);
        return `
          <div class="col-md-6 col-lg-4">
            <article class="past-comp-card">
              ${poster ? `
                <button type="button" class="past-comp-poster" data-past-poster="${escapeHtml(poster)}" data-past-title="${escapeHtml(p.name)}" aria-label="View poster for ${escapeHtml(p.name)}">
                  <img src="${escapeHtml(poster)}" alt="${escapeHtml(p.name)} poster" loading="lazy"
                    onerror="this.closest('.past-comp-poster')?.remove()">
                </button>` : ''}
              <div class="small text-purple fw-bold mb-1">
                ${p.event_date ? escapeHtml(formatDate(p.event_date)) : 'Completed Edition'}
              </div>
              <h6 class="mb-1">${escapeHtml(p.name)}</h6>
              <div class="small text-muted-sb mb-2">${escapeHtml(getEligibilityBreakdown(p).bracketLabel)}</div>
              ${p.venue ? `<div class="small text-muted-sb"><i class="bi bi-geo-alt me-1 text-purple"></i>${escapeHtml(p.venue)}</div>` : ''}
              ${p.description ? `<p class="small text-muted-sb mt-2 mb-0">${escapeHtml(p.description)}</p>` : ''}
            </article>
          </div>`;
    }).join('');

    sec.classList.remove('d-none');
    grid.querySelectorAll('button[data-past-poster]').forEach(btn => {
        btn.addEventListener('click', () => {
            openFlyerModal(btn.dataset.pastTitle, btn.dataset.pastPoster);
        });
    });
}

(async function init() {
    const modalEl = document.getElementById('compFlyerModal');
    if (modalEl && window.bootstrap?.Modal) {
        flyerModalInstance = new bootstrap.Modal(modalEl);
    }

    const [, compRes, winners, past] = await Promise.all([
        fetchSiteProfile().catch(() => null),
        fetchActiveCompetition(),
        fetchPublishedWinners({ limit: 3 }),
        fetchPastCompetitions(9),
    ]);

    const comp = compRes?.data || null;
    const compErr = compRes?.error || null;

    if (compErr) {
        updateBannerAction(null, { open: false }, null);
        renderEmptyCompetitionState(compErr.message);
    } else if (comp) {
        renderActiveCompetitionBox(comp);
    } else {
        updateBannerAction(null, { open: false }, null);
        renderEmptyCompetitionState();
    }

    if (winners.length) {
        const sec = document.getElementById('compWinnersSection');
        const grid = document.getElementById('compWinnersGrid');
        if (sec && grid) {
            grid.innerHTML = winners.map(w => `<div class="col-md-6 col-lg-4">${renderWinnerCard(w)}</div>`).join('');
            sec.classList.remove('d-none');
        }
    }

    renderPastEditions(past);

    if (!comp && !past.length) {
        configureBetweenSeasonsCallout();
    }
})();
