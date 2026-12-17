/* ============================================================
   competitions.js — Programs, Active Edition & Archive (competitions.html)
   Depends on: config.js, utils.js, org.js
   ============================================================ */

renderPublicNav('competitions.html');
renderSiteFooter();

function renderActiveCompetitionBox(comp) {
    const box = document.getElementById('activeCompBox');
    if (!box) return;

    if (!comp) {
        box.innerHTML = `
          <div class="sb-card sb-card-lg sb-card-accent">
            <div class="row align-items-center g-4">
              <div class="col-lg-8">
                <span class="badge-scheduled mb-2">Next Season Upcoming</span>
                <h2 class="mb-2">Registration Is Currently Between Editions</h2>
                <p class="text-muted-sb mb-3">
                  We are preparing the next Junior Genius Competition edition. Already registered for an earlier stage or need school group details? Track your record anytime or reach our organizing team on WhatsApp or email.
                </p>
                <div class="d-flex flex-wrap gap-2">
                  <a href="lookup.html" class="btn btn-navy"><i class="bi bi-search me-1"></i> Find Registration</a>
                  <a href="contact.html" class="btn btn-honey"><i class="bi bi-chat-dots me-1"></i> Contact Organizing Desk</a>
                </div>
              </div>
              <div class="col-lg-4 text-center">
                <div class="p-4 rounded border" style="background:#faf9fd;">
                  <i class="bi bi-calendar2-week text-purple" style="font-size:2.6rem;"></i>
                  <div class="fw-bold mt-2">Stay Updated</div>
                  <div class="small text-muted-sb">Check back soon or message us on WhatsApp for upcoming dates.</div>
                </div>
              </div>
            </div>
          </div>`;
        return;
    }

    const stages = getStageList(comp);
    const entryStage = comp.has_stages ? getCompetitionEntryStage(comp) : null;
    const win = entryStage ? getStageWindowState(comp, entryStage) : getCompetitionWindowState(comp);
    const activeAdvStage = stages.find(s => Number(s.stage_number) >= 2 && getStageWindowState(comp, s).open);

    const displayDate = entryStage?.event_date || comp.event_date;
    const displayVenue = entryStage?.venue || comp.venue || 'To be announced';
    const displayFee = entryStage ? (entryStage.fee_amount ?? comp.fee_amount ?? 0) : (comp.fee_amount ?? 0);
    const displayFeeNote = entryStage?.fee_note || comp.fee_note;
    const displayCloses = entryStage?.registration_closes_at || comp.registration_closes_at;
    const displayOpens = entryStage?.registration_opens_at || comp.registration_opens_at;

    const statusBadge = win.open
        ? `<span class="badge-open"><i class="bi bi-check-circle me-1"></i>${comp.has_stages && entryStage ? escapeHtml(entryStage.name) + ' Open' : 'Registration Open'}</span>`
        : win.state === 'scheduled'
          ? `<span class="badge-scheduled"><i class="bi bi-clock me-1"></i>Opens ${escapeHtml(formatDate(displayOpens))}</span>`
          : `<span class="badge-closed"><i class="bi bi-x-circle me-1"></i>Stage 1 Closed</span>`;

    const hasFlyer = Boolean(safeHttpUrl(comp.flyer_url));
    const rulesText = String(comp.competition_rules || '').trim();

    box.innerHTML = `
      <div class="sb-card sb-card-lg sb-card-accent">
        <div class="row g-4 align-items-start">
          <div class="${hasFlyer ? 'col-lg-8' : 'col-12'}">
            <div class="d-flex flex-wrap align-items-center gap-2 mb-2">
              ${statusBadge}
              <span class="badge-inactive">${escapeHtml(formatEligibilitySummary(comp))}</span>
              ${comp.has_stages ? `<span class="badge-approved">${stages.length} Stage${stages.length === 1 ? '' : 's'}</span>` : ''}
            </div>
            <h2 class="mb-2">${escapeHtml(comp.name)}</h2>
            <p class="text-muted-sb mb-3">${escapeHtml(comp.description || 'Official competition edition.')}</p>

            <div class="row g-3 mb-4">
              <div class="col-sm-6 col-lg-3">
                <div class="p-3 rounded border h-100" style="background:#faf9fd;">
                  <div class="small text-muted-sb">Event Date</div>
                  <div class="fw-bold">${escapeHtml(formatDate(displayDate) || 'TBA')}</div>
                </div>
              </div>
              <div class="col-sm-6 col-lg-3">
                <div class="p-3 rounded border h-100" style="background:#faf9fd;">
                  <div class="small text-muted-sb">Venue</div>
                  <div class="fw-bold">${escapeHtml(displayVenue)}</div>
                </div>
              </div>
              <div class="col-sm-6 col-lg-3">
                <div class="p-3 rounded border h-100" style="background:#faf9fd;">
                  <div class="small text-muted-sb">${comp.has_stages ? 'Stage 1 Fee' : 'Entry Fee'}</div>
                  <div class="fw-bold">${Number(displayFee) > 0 ? `GHS ${escapeHtml(displayFee)}` : 'Free'}</div>
                  ${displayFeeNote ? `<div class="small text-muted-sb">${escapeHtml(displayFeeNote)}</div>` : ''}
                </div>
              </div>
              <div class="col-sm-6 col-lg-3">
                <div class="p-3 rounded border h-100" style="background:#faf9fd;">
                  <div class="small text-muted-sb">${win.state === 'scheduled' ? 'Registration Opens' : 'Registration Closes'}</div>
                  <div class="fw-bold small">${escapeHtml(formatDateTime(win.state === 'scheduled' ? displayOpens : displayCloses))}</div>
                </div>
              </div>
            </div>

            <div class="p-3 rounded border mb-3 d-flex align-items-center gap-2" style="background:var(--sb-purple-soft);border-color:#ddd6fe !important;">
              <i class="bi bi-shield-check text-purple fs-5"></i>
              <div class="small"><strong>Eligibility:</strong> ${escapeHtml(formatEligibilitySummary(comp))}</div>
            </div>

            <div class="d-flex flex-wrap gap-2 mb-3">
              ${win.open ? `
                <a href="register.html" class="btn btn-honey">
                  <i class="bi bi-pencil-square me-1"></i>Register for ${comp.has_stages ? 'Stage 1' : 'Competition'}
                </a>` : ''}
              ${activeAdvStage ? `
                <a href="register.html?stage=${encodeURIComponent(activeAdvStage.stage_number)}" class="btn btn-navy">
                  <i class="bi bi-award me-1"></i>Register for Stage ${escapeHtml(activeAdvStage.stage_number)} (Qualified)
                </a>` : ''}
              <a href="lookup.html" class="btn btn-outline-navy">
                <i class="bi bi-search me-1"></i>Check Registration / Download PDF
              </a>
            </div>
          </div>
          ${hasFlyer ? `
          <div class="col-lg-4">
            <div class="p-2 rounded border text-center" style="background:#faf9fd;">
              <img src="${escapeHtml(comp.flyer_url)}" alt="${escapeHtml(comp.name)} flyer"
                id="compFlyerPreview" class="img-fluid rounded" style="max-height:310px;cursor:zoom-in;"
                onerror="this.closest('.col-lg-4')?.remove()">
              <div class="mt-2">
                <button type="button" class="btn btn-ghost btn-sm" id="compFlyerZoomBtn">
                  <i class="bi bi-arrows-fullscreen me-1"></i>View Full Flyer
                </button>
              </div>
            </div>
          </div>` : ''}
        </div>

        ${comp.has_stages && stages.length ? `
          <hr class="my-4">
          <div class="d-flex flex-wrap justify-content-between align-items-center gap-2 mb-2">
            <h5 class="mb-0"><i class="bi bi-layers me-2 text-purple"></i>Competition Stages (${stages.length}) &amp; Entry Fees</h5>
          </div>
          <p class="small text-muted-sb mb-3">New applicants start at Stage 1. Only qualified contestants receive a pass to advance to the next stage — eliminated contestants cannot advance.</p>
          <div class="row g-3">
            ${stages.map(st => {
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
                return `
                  <div class="col-md-6 col-lg-4">
                    <div class="p-3 rounded border h-100" style="background:#faf9fd;">
                      <div class="d-flex justify-content-between align-items-center mb-1">
                        <span class="small fw-bold text-purple">Stage ${escapeHtml(st.stage_number)}</span>
                        ${badge}
                      </div>
                      <div class="fw-bold mb-2">${escapeHtml(st.name)}</div>
                      <div class="stage-detail-list">
                        <div class="stage-detail"><i class="bi bi-calendar-event"></i><span class="stage-detail-label">Date</span><strong>${escapeHtml(formatDate(stDate) || 'TBA')}</strong></div>
                        <div class="stage-detail"><i class="bi bi-geo-alt"></i><span class="stage-detail-label">Venue</span><strong>${escapeHtml(stVenue || 'TBA')}</strong></div>
                        <div class="stage-detail"><i class="bi bi-cash-coin"></i><span class="stage-detail-label">Fee</span><strong>${Number(st.fee_amount || 0) > 0 ? `GHS ${escapeHtml(st.fee_amount)}` : 'Free'}</strong></div>
                      </div>
                      ${st.rules ? `<div class="small text-muted-sb mt-2 pt-2 border-top">${escapeHtml(st.rules)}</div>` : ''}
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

    if (hasFlyer && window.bootstrap?.Modal) {
        const modal = new bootstrap.Modal(document.getElementById('compFlyerModal'));
        const openModal = () => {
            document.getElementById('compFlyerTitle').textContent = comp.name;
            document.getElementById('compFlyerModalImg').src = comp.flyer_url;
            modal.show();
        };
        document.getElementById('compFlyerPreview')?.addEventListener('click', openModal);
        document.getElementById('compFlyerZoomBtn')?.addEventListener('click', openModal);
    }
}

(async function init() {
    const [{ data: comp }, winners, past] = await Promise.all([
        fetchActiveCompetition(),
        fetchPublishedWinners({ limit: 3 }),
        fetchPastCompetitions(9),
    ]);

    renderActiveCompetitionBox(comp);

    if (winners.length) {
        const sec = document.getElementById('compWinnersSection');
        const grid = document.getElementById('compWinnersGrid');
        if (sec && grid) {
            grid.innerHTML = winners.map(w => `<div class="col-md-6 col-lg-4">${renderWinnerCard(w)}</div>`).join('');
            sec.classList.remove('d-none');
        }
    }

    if (past.length) {
        const sec = document.getElementById('pastEditionsSection');
        const grid = document.getElementById('pastEditionsGrid');
        if (sec && grid) {
            grid.innerHTML = past.map(p => `
              <div class="col-md-6 col-lg-4">
                <div class="past-comp-card">
                  <div class="small text-purple fw-bold mb-1">
                    ${p.event_date ? escapeHtml(formatDate(p.event_date)) : 'Completed Edition'}
                  </div>
                  <h6 class="mb-1">${escapeHtml(p.name)}</h6>
                  <div class="small text-muted-sb mb-2">${escapeHtml(formatEligibilitySummary(p))}</div>
                  ${p.venue ? `<div class="small text-muted-sb"><i class="bi bi-geo-alt me-1 text-purple"></i>${escapeHtml(p.venue)}</div>` : ''}
                  ${p.description ? `<p class="small text-muted-sb mt-2 mb-0">${escapeHtml(p.description)}</p>` : ''}
                </div>
              </div>`).join('');
            sec.classList.remove('d-none');
        }
    }
})();
