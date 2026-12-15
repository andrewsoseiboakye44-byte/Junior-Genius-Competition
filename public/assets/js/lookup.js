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

    const regNumber = regInput.value.trim().toUpperCase();
    const phone = normalizePhone(phoneInput.value);

    if (!regNumber) {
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
        const { registration } = await verifyRegistrationLookup(regNumber, phone);
        await hydrateRegistrationStage(registration);
        document.getElementById('formCard').classList.add('d-none');
        document.getElementById('lookupBenefits')?.classList.add('d-none');
        await renderResult(registration);
        document.getElementById('result')?.scrollIntoView({ behavior: 'smooth', block: 'start' });
    } catch (e2) {
        err.textContent = e2.message;
        err.classList.remove('d-none');
    } finally {
        setBtnLoading(btn, false);
    }
});

/* ===== Data helpers ===== */

function sortedStageHistory(reg) {
    return Array.isArray(reg.stage_history)
        ? [...reg.stage_history].sort((a, b) => Number(a.stage_number) - Number(b.stage_number))
        : [];
}

async function loadCompetitionStages(reg) {
    const comp = reg.competition || {};
    const history = sortedStageHistory(reg);
    let rows = [];

    if (comp.id && sb) {
        try {
            const { data, error } = await sb.from('competition_stages')
                .select('*')
                .eq('competition_id', comp.id)
                .order('stage_number');
            if (!error && Array.isArray(data)) rows = data;
        } catch {}
    }

    const byNumber = new Map();
    rows.forEach((stage) => {
        byNumber.set(Number(stage.stage_number), stage);
    });

    // Keep slips for stages that exist in the registration history even if the
    // competition stage row is no longer listed.
    history.forEach((entry) => {
        const num = Number(entry.stage_number);
        if (!byNumber.has(num)) {
            byNumber.set(num, {
                stage_number: num,
                name: entry.stage_name,
                event_date: entry.event_date,
                venue: entry.venue,
                fee_amount: entry.fee_amount,
            });
        }
    });

    if (!byNumber.size) {
        const num = Number(reg.stage_number || 1);
        byNumber.set(num, {
            stage_number: num,
            name: comp.has_stages ? `Stage ${num}` : 'Main Competition',
            event_date: comp.event_date,
            venue: comp.venue,
            fee_amount: comp.fee_amount,
        });
    }

    return [...byNumber.values()].sort((a, b) => Number(a.stage_number) - Number(b.stage_number));
}

function stageDateFor(stage, comp) {
    const num = Number(stage.stage_number);
    return stage.event_date || (num === 1 ? comp.event_date : null);
}

function stageVenueFor(stage, comp) {
    const num = Number(stage.stage_number);
    return stage.venue || (num === 1 ? comp.venue : null);
}

function stageFeeFor(stage, comp) {
    const num = Number(stage.stage_number);
    return stage.fee_amount ?? (num === 1 ? comp.fee_amount : 0) ?? 0;
}

function getJourneyState(reg, stage, historyEntry, context) {
    const num = Number(stage.stage_number);
    const isFinal = num === context.totalStages;

    if (historyEntry) {
        if (historyEntry.status === 'rejected') {
            return {
                key: 'eliminated',
                label: 'Not approved',
                icon: 'bi-x-circle-fill',
                note: 'This registration was not approved for this stage.',
            };
        }
        if (historyEntry.qualification_status === 'not_qualified') {
            return {
                key: 'eliminated',
                label: 'Eliminated',
                icon: 'bi-x-circle-fill',
                note: 'Did not qualify to advance from this stage.',
            };
        }
        if (historyEntry.qualification_status === 'qualified') {
            return {
                key: 'qualified',
                label: isFinal ? 'Qualified · Final' : 'Qualified',
                icon: 'bi-check-circle-fill',
                note: isFinal
                    ? 'Qualified at the final stage. The competition record is complete.'
                    : 'Advanced to the next stage.',
            };
        }
        if (historyEntry.status === 'approved') {
            return {
                key: 'approved',
                label: 'Approved · Awaiting result',
                icon: 'bi-patch-check-fill',
                note: 'Entry approved. The stage result will appear here after judging is completed.',
            };
        }
        return {
            key: 'pending',
            label: 'Pending review',
            icon: 'bi-hourglass-split',
            note: 'This entry is waiting for admin review.',
        };
    }

    if (context.eliminatedAt != null && num > context.eliminatedAt) {
        return {
            key: 'locked',
            label: 'Not reached',
            icon: 'bi-lock-fill',
            note: 'This stage was not reached because the contestant was eliminated earlier.',
        };
    }

    if (num === context.currentStageNumber) {
        return {
            key: 'current',
            label: 'Current stage',
            icon: 'bi-record-circle',
        };
    }

    if (num < context.currentStageNumber) {
        return {
            key: 'missed',
            label: 'Not entered',
            icon: 'bi-dash-circle',
            note: 'No registration was recorded for this stage.',
        };
    }

    if (
        num === context.currentStageNumber + 1
        && reg.qualification_status === 'qualified'
        && reg.next_stage
        && !reg.next_stage.already_registered
    ) {
        return {
            key: 'ready',
            label: 'Ready to register',
            icon: 'bi-door-open-fill',
            note: 'You qualified from the previous stage. Complete this registration before the window closes.',
        };
    }

    return {
        key: 'upcoming',
        label: 'Upcoming',
        icon: 'bi-lock',
        note: 'This stage opens after the previous stage results are published.',
    };
}

function buildOverallCallout(reg, context) {
    const comp = reg.competition || {};
    const currentStage = context.stages.find((s) => Number(s.stage_number) === context.currentStageNumber);
    const currentName = currentStage?.name || `Stage ${context.currentStageNumber}`;

    if (context.eliminatedEntry) {
        const entry = context.eliminatedEntry;
        const isRejected = entry.status === 'rejected';
        const stageLabel = entry.stage_name || `Stage ${entry.stage_number}`;
        return `
          <div class="journey-callout is-danger">
            <span class="journey-callout-icon"><i class="bi bi-shield-x"></i></span>
            <div>
              <div class="journey-callout-title">${isRejected ? 'Registration not approved' : 'Eliminated'} at ${escapeHtml(stageLabel)}</div>
              <p>
                ${isRejected
                    ? 'This registration was not approved for this stage.'
                    : 'This contestant did not qualify to advance from this stage.'}
                The Registration ID cannot be used for later stages, but the full stage record stays available here until the competition ends.
              </p>
            </div>
          </div>`;
    }

    if (reg.qualification_status === 'qualified') {
        const next = reg.next_stage;
        const totalStages = Array.isArray(context.stages) ? context.stages.length : 0;
        const viewedNum = Number(reg.stage_number || 1);

        if (next && next.already_registered) {
            return `
              <div class="journey-callout is-info">
                <span class="journey-callout-icon"><i class="bi bi-check2-circle"></i></span>
                <div>
                  <div class="journey-callout-title">Already registered for ${escapeHtml(next.name)}</div>
                  <p>Your next-stage entry is recorded. Scroll to that stage below to view its slip.</p>
                </div>
              </div>`;
        }

        if (next && reg.next_stage_pass) {
            return `
              <div class="journey-callout is-success">
                <span class="journey-callout-icon"><i class="bi bi-award-fill"></i></span>
                <div>
                  <div class="journey-callout-title">Qualified for ${escapeHtml(next.name)}</div>
                  <p>
                    <strong>Date:</strong> <strong>${escapeHtml(formatDate(next.event_date) || 'TBA')}</strong> •
                    <strong>Venue:</strong> <strong>${escapeHtml(next.venue || 'TBA')}</strong> •
                    <strong>Entry fee:</strong> <strong>GHS ${escapeHtml(next.fee_amount ?? 0)}</strong>
                  </p>
                  <p class="journey-callout-sub">Use your Registration ID to complete the next-stage registration.</p>
                  <a href="register.html?pass=${encodeURIComponent(reg.next_stage_pass)}" class="btn btn-honey">
                    Register for ${escapeHtml(next.name)} <i class="bi bi-arrow-right ms-1"></i>
                  </a>
                </div>
              </div>`;
        }

        const isFinalStage = totalStages > 0 && viewedNum >= totalStages;
        if (isFinalStage) {
            return `
              <div class="journey-callout is-success">
                <span class="journey-callout-icon"><i class="bi bi-trophy-fill"></i></span>
                <div>
                  <div class="journey-callout-title">Qualified at the final stage</div>
                  <p>This contestant has completed every stage in the competition. Final results and next steps will be shared by the organisers.</p>
                </div>
              </div>`;
        }

        return `
          <div class="journey-callout is-info">
            <span class="journey-callout-icon"><i class="bi bi-award-fill"></i></span>
            <div>
              <div class="journey-callout-title">Qualified for the next stage</div>
              <p>
                ${next
                    ? `Next up is <strong>${escapeHtml(next.name)}</strong>. Its date, venue and fee will appear here once the stage opens for registration.`
                    : 'The next stage has not opened for registration yet. Its date, venue and fee will appear here when it is published.'}
              </p>
            </div>
          </div>`;
    }

    if (reg.status === 'pending_review') {
        return `
          <div class="journey-callout is-warning">
            <span class="journey-callout-icon"><i class="bi bi-hourglass-split"></i></span>
            <div>
              <div class="journey-callout-title">Awaiting approval — ${escapeHtml(currentName)}</div>
              <p>This registration has been received. The stage status will update here after the admin reviews it.</p>
            </div>
          </div>`;
    }

    if (reg.status === 'approved') {
        return `
          <div class="journey-callout is-info">
            <span class="journey-callout-icon"><i class="bi bi-patch-check-fill"></i></span>
            <div>
              <div class="journey-callout-title">Approved — awaiting ${escapeHtml(currentName)} result</div>
              <p>This entry is approved. The qualification result will appear here after judging is completed.</p>
            </div>
          </div>`;
    }

    return `
      <div class="journey-callout is-info">
        <span class="journey-callout-icon"><i class="bi bi-info-circle-fill"></i></span>
        <div>
          <div class="journey-callout-title">Registration found</div>
          <p>Your full stage journey is shown below${comp.name ? ` for ${escapeHtml(comp.name)}` : ''}.</p>
        </div>
      </div>`;
}

function detailItem(label, value) {
    return `
      <div class="col-12 col-sm-6 col-lg-3">
        <div class="lookup-detail">
          <div class="lookup-detail-label">${escapeHtml(label)}</div>
          <div class="lookup-detail-value">${escapeHtml(value ?? '—')}</div>
        </div>
      </div>`;
}

/* ===== Result rendering ===== */

async function renderResult(reg) {
    const comp = reg.competition || {};
    const stages = await loadCompetitionStages(reg);
    const history = sortedStageHistory(reg);
    // Older database RPCs may not return stage_history yet. Fall back to the
    // registration itself so the current stage still shows a status.
    if (!history.length) {
        history.push({
            reg_number: reg.reg_number,
            stage_number: Number(reg.stage_number || 1),
            stage_name: reg.stage?.name,
            event_date: reg.stage?.event_date,
            venue: reg.stage?.venue,
            fee_amount: reg.stage?.fee_amount,
            status: reg.status,
            qualification_status: reg.qualification_status,
        });
    }
    const historyByStage = new Map(history.map((entry) => [Number(entry.stage_number), entry]));
    const latestEntry = history[history.length - 1] || null;
    const latestRegNumber = latestEntry?.reg_number || reg.reg_number;
    const viewingPast = String(reg.reg_number) !== String(latestRegNumber);
    const viewedStageNumber = Number(reg.stage_number || latestEntry?.stage_number || 1);
    const currentStageNumber = Number(latestEntry?.stage_number || viewedStageNumber);
    const eliminatedEntry = [...historyByStage.values()]
        .sort((a, b) => Number(a.stage_number) - Number(b.stage_number))
        .find((entry) => entry.status === 'rejected' || entry.qualification_status === 'not_qualified') || null;
    const eliminatedAt = eliminatedEntry ? Number(eliminatedEntry.stage_number) : null;

    const statusMeta = getRegistrationStatusMeta(reg.status);
    const qualMeta = getQualificationStatusMeta(reg.qualification_status);
    const showQualification = reg.qualification_status && reg.qualification_status !== 'not_reviewed';
    const viewedStage = stages.find((s) => Number(s.stage_number) === viewedStageNumber);
    const viewedStageName = viewedStage?.name || `Stage ${viewedStageNumber}`;
    const currentStage = stages.find((s) => Number(s.stage_number) === currentStageNumber);
    const currentStageName = currentStage?.name || `Stage ${currentStageNumber}`;
    const latestStage = stages.find((s) => Number(s.stage_number) === Number(latestEntry?.stage_number));

    const callout = buildOverallCallout(reg, {
        stages,
        currentStageNumber: viewedStageNumber,
        eliminatedEntry,
    });

    const journeyRows = stages.map((stage) => {
        const num = Number(stage.stage_number);
        const historyEntry = historyByStage.get(num) || null;
        const state = getJourneyState(reg, stage, historyEntry, {
            totalStages: stages.length,
            currentStageNumber,
            eliminatedAt,
        });
        const isViewing = Boolean(historyEntry && String(historyEntry.reg_number) === String(reg.reg_number));
        const dateLabel = formatDate(stageDateFor(stage, comp)) || 'TBA';
        const venueLabel = stageVenueFor(stage, comp) || 'TBA';
        const feeLabel = stageFeeFor(stage, comp);
        const note = state.note ? `<p class="journey-note">${escapeHtml(state.note)}</p>` : '';
        const entry = historyEntry
            ? `
              <div class="journey-entry">
                <span class="journey-entry-label">Registration ID</span>
                <span class="journey-entry-reg">${escapeHtml(historyEntry.reg_number)}</span>
              </div>`
            : '';
        const action = historyEntry
            ? `
              <div class="journey-actions">
                ${isViewing
                    ? '<span class="journey-viewing"><i class="bi bi-eye"></i> Viewing this slip</span>'
                    : `<button type="button" class="btn btn-outline-navy btn-sm" data-switch-reg="${escapeHtml(historyEntry.reg_number)}">
                         <i class="bi bi-file-earmark-text me-1"></i>View stage slip
                       </button>`}
              </div>`
            : '';

        return `
          <li class="journey-step is-${state.key}${num === currentStageNumber ? ' is-current' : ''}${isViewing ? ' is-viewing' : ''}">
            <div class="journey-marker" aria-hidden="true">${escapeHtml(num)}</div>
            <div class="journey-body">
              <div class="journey-step-head">
                <div>
                  <span class="journey-step-kicker">Stage ${num}${num === stages.length ? ' · Final stage' : ''}</span>
                  <h6 class="journey-step-title">${escapeHtml(stage.name || `Stage ${num}`)}</h6>
                </div>
                <span class="journey-badge"><i class="bi ${state.icon}"></i>${escapeHtml(state.label)}</span>
              </div>
              <div class="journey-meta">
                <span><i class="bi bi-calendar-event"></i><strong>Date:</strong> ${escapeHtml(dateLabel)}</span>
                <span><i class="bi bi-geo-alt"></i><strong>Venue:</strong> ${escapeHtml(venueLabel)}</span>
                <span><i class="bi bi-cash-coin"></i><strong>Fee:</strong> GHS ${escapeHtml(feeLabel)}</span>
              </div>
              ${entry}
              ${note}
              ${action}
            </div>
          </li>`;
    }).join('');

    const reviewNote = reg.review_notes
        ? `
          <div class="lookup-review-note">
            <i class="bi bi-chat-left-text"></i>
            <div>
              <strong>Review note</strong>
              <p>${escapeHtml(reg.review_notes)}</p>
            </div>
          </div>`
        : '';

    const el = document.getElementById('result');
    el.classList.remove('d-none');
    el.innerHTML = `
      <div class="sb-card sb-card-lg lookup-result-card">
        <div class="lookup-result-head">
          <div class="lookup-id-block">
            <span class="lookup-kicker">Registration ID</span>
            <div class="lookup-id-line">
              <h4 class="lookup-id">${escapeHtml(reg.reg_number)}</h4>
              <button type="button" class="btn btn-ghost btn-sm border" id="copyLookupBtn" title="Copy registration number">
                <i class="bi bi-clipboard"></i>
              </button>
            </div>
            <div class="lookup-contestant-line">
              <strong>${escapeHtml(reg.contestant_name)}</strong>
              <span class="lookup-dot">•</span>
              <span>${escapeHtml(getGradeDisplay(reg))}</span>
              ${viewingPast ? '<span class="lookup-past-tag"><i class="bi bi-clock-history"></i> Viewing past stage</span>' : ''}
            </div>
          </div>
          <div class="lookup-status-badges">
            <span class="${statusMeta.badgeClass}">${statusMeta.label}</span>
            ${showQualification ? `<span class="${qualMeta.badgeClass}">${qualMeta.label}</span>` : ''}
            ${viewingPast
                ? `<button type="button" class="btn btn-outline-navy btn-sm" data-switch-reg="${escapeHtml(latestRegNumber)}">
                     <i class="bi bi-skip-forward me-1"></i>Latest stage
                   </button>`
                : ''}
          </div>
        </div>

        ${callout}

        <section class="journey-panel" aria-label="Competition stage journey">
          <div class="journey-panel-head">
            <div>
              <span class="lookup-kicker">Competition journey</span>
              <h5 class="journey-panel-title">Stage progress</h5>
            </div>
            <span class="journey-count">
              <i class="bi bi-layers"></i> Stage ${escapeHtml(currentStageNumber)} of ${escapeHtml(stages.length)}
            </span>
          </div>
          <ol class="journey-list">
            ${journeyRows}
          </ol>
        </section>

        <section class="lookup-details">
          <div class="lookup-section-title"><i class="bi bi-person-vcard me-1"></i>Registration details</div>
          <div class="row g-2">
            ${detailItem('Contestant', reg.contestant_name)}
            ${detailItem('Grade / Class', getGradeDisplay(reg))}
            ${detailItem('Competition', comp.name || '—')}
            ${detailItem('Latest stage', latestStage?.name || currentStageName)}
            ${detailItem('Guardian', reg.guardian_name)}
            ${detailItem('Guardian phone', formatPhoneDisplay(reg.guardian_phone) || '—')}
            ${detailItem('School', reg.school_name || '—')}
            ${detailItem('Submitted', formatDate(reg.created_at) || '—')}
          </div>
        </section>

        ${reviewNote}

        <div class="lookup-actions">
          <button type="button" class="btn btn-navy btn-lg" id="dlBtn">
            <i class="bi bi-download me-2"></i>Download ${escapeHtml(viewedStageName)} slip (PDF)
          </button>
          <button type="button" class="btn btn-ghost border" id="newSearchBtn">
            <i class="bi bi-arrow-repeat me-1"></i>Search another registration
          </button>
        </div>
      </div>`;

    document.getElementById('copyLookupBtn')?.addEventListener('click', () => {
        copyText(reg.reg_number, 'Registration number copied');
    });
    document.getElementById('dlBtn')?.addEventListener('click', () => generateRegistrationPdf(reg));
    el.querySelectorAll('button[data-switch-reg]').forEach((btn) => {
        btn.addEventListener('click', async () => {
            setBtnLoading(btn, true, 'Loading…');
            try {
                const { registration: nextReg } = await verifyRegistrationLookup(btn.dataset.switchReg, reg.guardian_phone);
                await hydrateRegistrationStage(nextReg);
                await renderResult(nextReg);
                document.getElementById('result')?.scrollIntoView({ behavior: 'smooth', block: 'start' });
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
        document.getElementById('lookupBenefits')?.classList.remove('d-none');
        document.getElementById('lookupForm').reset();
        document.getElementById('err').classList.add('d-none');
        regInput.focus();
    });
}
