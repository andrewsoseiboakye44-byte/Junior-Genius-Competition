/* ============================================================
   org.js — Shared Organization Website Data & Card Helpers
   Depends on: config.js, utils.js
   All Supabase CMS queries fail soft so public pages stay
   populated with clean defaults even before running migrations.
   ============================================================ */

function _withTimeout(promise, ms = 6500, label = 'Request timed out') {
    const timer = new Promise((resolve) => {
        setTimeout(() => resolve({ data: null, error: new Error(label) }), ms);
    });
    return Promise.race([promise, timer]);
}

async function fetchPublishedWinners(opts = {}) {
    if (!sb) return [];
    const limit = Math.min(Math.max(Number(opts.limit || 24), 1), 60);
    try {
        let q = sb.from('competition_winners')
            .select('id, competition_id, competition_name, edition_year, winner_name, position_title, grade_label, school_name, prize_awarded, quote_or_note, photo_url, is_featured, sort_order')
            .eq('is_published', true);
        if (opts.featuredOnly) q = q.eq('is_featured', true);
        q = q.order('edition_year', { ascending: false })
            .order('sort_order', { ascending: true })
            .order('created_at', { ascending: false })
            .limit(limit);

        const { data, error } = await _withTimeout(q, 6500, 'Winners lookup timed out');
        if (error || !Array.isArray(data)) return [];
        return data;
    } catch {
        return [];
    }
}

async function fetchPublishedGallery(opts = {}) {
    if (!sb) return [];
    const limit = Math.min(Math.max(Number(opts.limit || 24), 1), 60);
    try {
        const q = sb.from('site_gallery')
            .select('id, title, caption, category, event_date, image_url, sort_order')
            .eq('is_published', true)
            .order('sort_order', { ascending: true })
            .order('created_at', { ascending: false })
            .limit(limit);

        const { data, error } = await _withTimeout(q, 6500, 'Gallery lookup timed out');
        if (error || !Array.isArray(data)) return [];
        return data;
    } catch {
        return [];
    }
}

async function fetchPublishedSponsors(opts = {}) {
    if (!sb) return [];
    const limit = Math.min(Math.max(Number(opts.limit || 24), 1), 60);
    try {
        const q = sb.from('site_sponsors')
            .select('id, name, tier, tagline, logo_url, website_url, sort_order')
            .eq('is_published', true)
            .order('sort_order', { ascending: true })
            .order('created_at', { ascending: false })
            .limit(limit);

        const { data, error } = await _withTimeout(q, 6500, 'Sponsors lookup timed out');
        if (error || !Array.isArray(data)) return [];
        return data;
    } catch {
        return [];
    }
}

async function fetchPastCompetitions(limit = 12) {
    if (!sb) return [];
    try {
        const q = sb.rpc('get_public_past_competitions', { p_limit: limit });
        const { data, error } = await _withTimeout(q, 6500, 'Past competitions timed out');
        if (error || !Array.isArray(data)) return [];
        return data;
    } catch {
        return [];
    }
}

function personInitials(name) {
    const parts = String(name || '').trim().split(/\s+/).filter(Boolean);
    if (!parts.length) return 'JG';
    if (parts.length === 1) return parts[0].slice(0, 2).toUpperCase();
    return (parts[0][0] + parts[parts.length - 1][0]).toUpperCase();
}

function renderWinnerCard(w) {
    const photo = safeHttpUrl(w.photo_url);
    const initials = personInitials(w.winner_name);
    const yearBadge = w.edition_year ? `<span class="winner-year-pill">${escapeHtml(w.edition_year)}</span>` : '';
    const mediaHtml = photo
        ? `<img src="${escapeHtml(photo)}" alt="${escapeHtml(w.winner_name)}" data-initials="${escapeHtml(initials)}" loading="lazy"
             onerror="const s=document.createElement('span');s.className='winner-initials';s.textContent=this.dataset.initials||'JG';this.replaceWith(s);">`
        : `<span class="winner-initials" aria-hidden="true">${escapeHtml(initials)}</span>`;

    return `
    <article class="winner-card">
      <div class="winner-media">
        ${mediaHtml}
        <span class="winner-position-pill"><i class="bi bi-trophy-fill"></i>${escapeHtml(w.position_title || 'Winner')}</span>
        ${yearBadge}
      </div>
      <div class="winner-body">
        <div class="winner-edition">${escapeHtml(w.competition_name || 'Junior Genius Competition')}</div>
        <h5 class="winner-name">${escapeHtml(w.winner_name)}</h5>
        ${(w.grade_label || w.school_name) ? `
          <div class="winner-meta">
            ${w.grade_label ? `<span><i class="bi bi-mortarboard text-purple"></i>${escapeHtml(w.grade_label)}</span>` : ''}
            ${w.school_name ? `<span><i class="bi bi-building text-purple"></i>${escapeHtml(w.school_name)}</span>` : ''}
          </div>` : ''}
        ${w.prize_awarded ? `<div class="winner-prize"><i class="bi bi-award-fill me-1"></i>${escapeHtml(w.prize_awarded)}</div>` : ''}
        ${w.quote_or_note ? `<p class="winner-quote">“${escapeHtml(w.quote_or_note)}”</p>` : ''}
      </div>
    </article>`;
}

function renderGalleryCard(item) {
    const imgUrl = safeHttpUrl(item.image_url);
    if (!imgUrl) return '';
    return `
    <article class="gallery-card">
      <button type="button" class="gallery-thumb-btn" data-gallery-view="${escapeHtml(imgUrl)}"
        data-gallery-title="${escapeHtml(item.title || '')}"
        data-gallery-caption="${escapeHtml(item.caption || '')}"
        aria-label="View photo: ${escapeHtml(item.title || 'Event Highlight')}">
        <img src="${escapeHtml(imgUrl)}" alt="${escapeHtml(item.title || 'Event Highlight')}" loading="lazy">
        ${item.category ? `<span class="gallery-cat-badge">${escapeHtml(item.category)}</span>` : ''}
      </button>
      <div class="gallery-body">
        ${item.event_date ? `<div class="small text-purple fw-semibold mb-1"><i class="bi bi-calendar3 me-1"></i>${escapeHtml(formatDate(item.event_date))}</div>` : ''}
        <h6 class="mb-1">${escapeHtml(item.title)}</h6>
        ${item.caption ? `<p class="small text-muted-sb mb-0">${escapeHtml(item.caption)}</p>` : ''}
      </div>
    </article>`;
}

function renderSponsorCard(s) {
    const logoUrl = safeHttpUrl(s.logo_url);
    const webUrl = safeHttpUrl(s.website_url);
    const initials = personInitials(s.name);
    const logoInner = logoUrl
        ? `<img src="${escapeHtml(logoUrl)}" alt="${escapeHtml(s.name)}" class="sponsor-logo-img" data-initials="${escapeHtml(initials)}" loading="lazy"
             onload="if(this.naturalWidth&&this.naturalHeight){const r=this.naturalWidth/this.naturalHeight;if(r>1.32||r<0.75)this.classList.add('is-contain');}"
             onerror="const sp=document.createElement('span');sp.className='sponsor-initials';sp.textContent=this.dataset.initials||'JG';this.replaceWith(sp);">`
        : `<span class="sponsor-initials" aria-hidden="true">${escapeHtml(initials)}</span>`;

    const tag = webUrl ? 'a' : 'article';
    const linkAttrs = webUrl
        ? ` href="${escapeHtml(webUrl)}" target="_blank" rel="noopener noreferrer" aria-label="${escapeHtml(s.name)} — Visit website"`
        : '';

    return `
    <${tag} class="sponsor-card${webUrl ? ' is-linked' : ''}"${linkAttrs}>
      <div class="sponsor-logo-wrap">
        ${logoInner}
      </div>
      <div class="sponsor-info">
        ${s.tier ? `<span class="sponsor-tier">${escapeHtml(s.tier)}</span>` : ''}
        <h6 class="sponsor-name">${escapeHtml(s.name)}</h6>
        ${s.tagline ? `<p class="sponsor-tagline">${escapeHtml(s.tagline)}</p>` : ''}
        ${webUrl ? `<span class="sponsor-link-cue">Visit Partner <i class="bi bi-arrow-up-right"></i></span>` : ''}
      </div>
    </${tag}>`;
}
