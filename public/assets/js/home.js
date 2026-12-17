/* ============================================================
   home.js — Organization Homepage Logic (index.html)
   Showcases the organization, rolling past competition highlights,
   featured winners, registration workflow, and FAQ.
   Active competition flyer, details & stages live on competitions.html.
   Depends on: config.js, utils.js, org.js
   ============================================================ */

renderPublicNav('index.html');
renderSiteFooter();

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
  const orgBadge = document.getElementById('heroOrgBadge');
  const orgTitle = document.getElementById('heroOrgTitle');
  const orgTagline = document.getElementById('heroOrgTagline');
  const headlineEl = document.getElementById('homeAboutHeadline');
  const missionEl = document.getElementById('homeMissionText');
  const annEl = document.getElementById('heroAnnouncementPill');

  if (orgBadge && site.heroEyebrow) {
    orgBadge.innerHTML = `<i class="bi bi-stars"></i> ${escapeHtml(site.heroEyebrow)}`;
  }
  if (orgTitle && site.aboutHeadline) orgTitle.textContent = site.aboutHeadline;
  if (orgTagline && site.tagline) orgTagline.textContent = site.tagline;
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

async function loadHeroPastEventsReel() {
  const reel = document.getElementById('heroPastReel');
  if (!reel) return;

  const items = [];
  const seen = new Set();
  const pushPhoto = (url, tag, title, href = 'gallery.html') => {
    const clean = typeof safeHttpUrl === 'function' ? safeHttpUrl(url) : '';
    if (!clean || seen.has(clean)) return;
    seen.add(clean);
    items.push({ url: clean, tag: String(tag || 'Event Highlight'), title: String(title || 'Junior Genius Competition'), href });
  };

  if (typeof fetchPublishedGallery === 'function') {
    try {
      const [galleryRows, winnerRows, pastComps] = await Promise.all([
        fetchPublishedGallery({ limit: 16 }),
        fetchPublishedWinners({ limit: 12 }),
        fetchPastCompetitions(8),
      ]);

      galleryRows.forEach(g => pushPhoto(g.image_url, g.category || 'Event Highlight', g.title, 'gallery.html'));
      winnerRows.forEach(w => pushPhoto(w.photo_url, `${w.edition_year || ''} Winner`.trim(), `${w.winner_name} — ${w.position_title || 'Champion'}`, 'gallery.html'));
      pastComps.forEach(c => pushPhoto(c.flyer_url, c.event_date ? formatDate(c.event_date) : 'Past Edition', c.name, 'competitions.html'));
    } catch {
      // Fall back smoothly to organization highlight slides below
    }
  }

  if (items.length) {
    const minCards = 6;
    const expanded = [];
    while (expanded.length < minCards) {
      expanded.push(...items);
    }
    const doubled = [...expanded, ...expanded];
    reel.innerHTML = `
      <div class="hero-roll-track is-forward">
        ${doubled.map(item => `
          <a class="hero-reel-card" href="${escapeHtml(item.href)}">
            <img src="${escapeHtml(item.url)}" alt="${escapeHtml(item.title)}" decoding="async"
              onerror="this.closest('.hero-reel-card')?.remove()">
            <div class="hero-reel-caption">
              <div class="hero-reel-tag">${escapeHtml(item.tag)}</div>
              <div class="hero-reel-title">${escapeHtml(item.title)}</div>
            </div>
          </a>
        `).join('')}
      </div>`;
    return;
  }

  const fallbackHighlights = [
    { icon: 'bi-trophy-fill', tag: 'Hall of Fame', title: 'Celebrating Top Spellers & Awards', href: 'gallery.html' },
    { icon: 'bi-signpost-split-fill', tag: 'Stage Progression', title: 'Fair Grade & Age Divisions', href: 'competitions.html' },
    { icon: 'bi-patch-check-fill', tag: 'Verified Portal', title: 'Strict Registration ID & PDF Slip', href: 'lookup.html' },
    { icon: 'bi-chat-dots-fill', tag: 'Parent Alerts', title: 'Real-Time SMS Stage Notifications', href: 'about.html' },
    { icon: 'bi-building', tag: 'School Partnerships', title: 'Participating Schools Across Ghana', href: 'contact.html' },
  ];
  const doubled = [...fallbackHighlights, ...fallbackHighlights];
  reel.innerHTML = `
    <div class="hero-roll-track is-forward">
      ${doubled.map(item => `
        <a class="hero-reel-card hero-reel-fallback" href="${escapeHtml(item.href)}">
          <div class="d-flex justify-content-between align-items-center">
            <span class="hero-reel-fallback-icon"><i class="bi ${item.icon.replace(/^bi\s+/, '')}"></i></span>
            <span class="hero-reel-tag m-0">${escapeHtml(item.tag)}</span>
          </div>
          <div>
            <div class="hero-reel-title" style="white-space:normal;">${escapeHtml(item.title)}</div>
            <div class="small mt-1" style="color:rgba(255,255,255,.72);">Explore <i class="bi bi-arrow-right"></i></div>
          </div>
        </a>
      `).join('')}
    </div>`;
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
  loadHeroPastEventsReel().catch(() => { });
  loadHomeWinners().catch(() => { });

  if (!sb) return;

  const [, compRes] = await Promise.all([
    fetchSiteProfile().catch(() => null),
    fetchActiveCompetition().catch(() => ({ data: null })),
  ]);
  applyHomeProfile();

  const comp = compRes?.data || null;
  if (comp) {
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

    const entryStage = comp.has_stages ? getCompetitionEntryStage(comp) : null;
    const win = entryStage ? getStageWindowState(comp, entryStage) : getCompetitionWindowState(comp);
    const ctaBtn = document.getElementById('ctaBtn');
    if (ctaBtn && !win.open) {
      ctaBtn.classList.add('disabled');
      ctaBtn.setAttribute('aria-disabled', 'true');
      ctaBtn.setAttribute('tabindex', '-1');
      ctaBtn.removeAttribute('href');
      ctaBtn.textContent = win.state === 'scheduled'
        ? `Opens ${formatDate(entryStage?.registration_opens_at || comp.registration_opens_at)}`
        : 'Registration Closed';
    }
  }
})();
