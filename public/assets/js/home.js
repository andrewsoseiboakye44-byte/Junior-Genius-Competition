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

async function loadHeroRollingMedia(compPromise = null) {
  const container = document.getElementById('heroBgRoll');
  if (!container) return;

  const items = [];
  const seen = new Set();
  const pushPhoto = (url) => {
    const clean = typeof safeHttpUrl === 'function' ? safeHttpUrl(url) : '';
    if (!clean || seen.has(clean)) return;
    seen.add(clean);
    items.push(clean);
  };

  try {
    const [galleryRows, winnerRows, pastComps, compRes] = await Promise.all([
      typeof fetchPublishedGallery === 'function' ? fetchPublishedGallery({ limit: 18 }) : Promise.resolve([]),
      typeof fetchPublishedWinners === 'function' ? fetchPublishedWinners({ limit: 12 }) : Promise.resolve([]),
      typeof fetchPastCompetitions === 'function' ? fetchPastCompetitions(8) : Promise.resolve([]),
      compPromise || Promise.resolve({ data: null }),
    ]);

    galleryRows.forEach(g => pushPhoto(g.image_url));
    winnerRows.forEach(w => pushPhoto(w.photo_url));
    pastComps.forEach(c => pushPhoto(c.flyer_url));
    if (compRes?.data?.flyer_url) pushPhoto(compRes.data.flyer_url);
  } catch {
    // Keep clean gradient backdrop when offline
  }

  if (!items.length) return;

  const rotateItems = (arr, offset) => {
    if (arr.length <= 1) return arr;
    const shift = offset % arr.length;
    return [...arr.slice(shift), ...arr.slice(0, shift)];
  };

  const buildRow = (sourceUrls, dirClass) => {
    const minTiles = 6;
    const expanded = [];
    while (expanded.length < minTiles) {
      expanded.push(...sourceUrls);
    }
    const doubled = [...expanded, ...expanded];
    return `
      <div class="hero-roll-track ${dirClass}">
        ${doubled.map(url => `
          <div class="hero-roll-tile">
            <img src="${escapeHtml(url)}" alt="" decoding="async"
              onerror="this.closest('.hero-roll-tile')?.remove()">
          </div>
        `).join('')}
      </div>`;
  };

  const rowOne = items;
  const rowTwo = rotateItems(items, 1);
  const rowThree = rotateItems(items, Math.min(2, items.length));

  container.innerHTML =
    buildRow(rowOne, 'is-forward') +
    buildRow(rowTwo, 'is-reverse') +
    buildRow(rowThree, 'is-forward-slow');

  if (typeof requestAnimationFrame === 'function') {
    requestAnimationFrame(() => container.classList.add('is-active'));
  } else {
    container.classList.add('is-active');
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

async function loadHomeSponsors() {
  if (typeof fetchPublishedSponsors !== 'function') return;
  const rows = await fetchPublishedSponsors({ limit: 24 });
  const sec = document.getElementById('sponsorsSection');
  const grid = document.getElementById('sponsorsGrid');
  if (!sec || !grid) return;

  if (!rows.length) {
    grid.innerHTML = '';
    sec.classList.add('d-none');
    return;
  }

  grid.innerHTML = rows.map(s => renderSponsorCard(s)).join('');
  sec.classList.remove('d-none');
}

function renderHomeFlyer(comp) {
  const sec = document.getElementById('homeFlyerSection');
  const imgEl = document.getElementById('homeFlyerImg');
  const titleEl = document.getElementById('homeFlyerTitle');
  const badgeEl = document.getElementById('homeFlyerBadge');
  if (!sec || !imgEl) return;

  const flyerUrl = comp && typeof safeHttpUrl === 'function' ? safeHttpUrl(comp.flyer_url) : '';
  if (!flyerUrl) {
    sec.classList.add('d-none');
    imgEl.removeAttribute('src');
    return;
  }

  const stages = typeof getStageList === 'function' ? getStageList(comp) : [];
  const entryStage = comp.has_stages && typeof getCompetitionEntryStage === 'function'
    ? getCompetitionEntryStage(comp)
    : null;
  const win = entryStage && typeof getStageWindowState === 'function'
    ? getStageWindowState(comp, entryStage)
    : (typeof getCompetitionWindowState === 'function' ? getCompetitionWindowState(comp) : { open: true });
  const advOpen = comp.has_stages && typeof getStageWindowState === 'function'
    ? stages.find(s => Number(s.stage_number) >= 2 && getStageWindowState(comp, s).open)
    : null;

  if (badgeEl) {
    badgeEl.textContent = win.open
      ? (comp.has_stages && entryStage ? `${entryStage.name} Open` : 'Registration Open')
      : advOpen
        ? `${advOpen.name} Open`
        : win.state === 'scheduled'
          ? `Opens ${formatDate(entryStage?.registration_opens_at || comp.registration_opens_at)}`
          : 'Current Competition';
  }
  if (titleEl) titleEl.textContent = comp.name || 'Current Competition Flyer';

  imgEl.src = flyerUrl;
  imgEl.alt = `${comp.name || 'Current competition'} flyer`;
  sec.classList.remove('d-none');
}

(async function init() {
  applyHomeProfile();

  const compPromise = sb
    ? fetchActiveCompetition().catch(() => ({ data: null }))
    : Promise.resolve({ data: null });

  loadHeroRollingMedia(compPromise).catch(() => { });
  loadHomeWinners().catch(() => { });
  loadHomeSponsors().catch(() => { });

  if (!sb) return;

  const [, compRes] = await Promise.all([
    fetchSiteProfile().catch(() => null),
    compPromise,
  ]);
  applyHomeProfile();

  const comp = compRes?.data || null;
  renderHomeFlyer(comp);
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
  }
})();
