/* ============================================================
   utils.js — Shared utilities, layout shells, & PDF registration form generator
   Depends on: config.js (sb, FN_URL, SUPABASE_ANON_KEY, SITE_INFO)
   ============================================================ */

/* ===== HTML escaping ===== */
function escapeHtml(s) {
    return String(s ?? '').replace(/[&<>"']/g, c =>
        ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

/* ===== Debounce ===== */
function debounce(fn, ms = 250) {
    let t;
    return (...args) => {
        clearTimeout(t);
        t = setTimeout(() => fn(...args), ms);
    };
}

/* ===== Clipboard helper ===== */
async function copyText(text, successMsg = 'Copied to clipboard') {
    const val = String(text ?? '');
    if (!val) return;
    try {
        await navigator.clipboard.writeText(val);
        showToast(successMsg, 'success');
    } catch {
        showToast(val, 'info');
    }
}

/* ===== CSV export helper ===== */
function exportToCsv(filename, headers, rowArrays) {
    if (!rowArrays?.length) {
        showToast('No records available to export.', 'warning');
        return;
    }
    const cell = (v) => `"${String(v ?? '').replace(/"/g, '""')}"`;
    const lines = [headers.map(cell).join(','), ...rowArrays.map(r => r.map(cell).join(','))];
    const blob = new Blob([lines.join('\r\n')], { type: 'text/csv;charset=utf-8;' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = filename;
    a.click();
    URL.revokeObjectURL(url);
}

/* ===== Phone normalization ===== */
// Accepts 0XXXXXXXXX, +233XXXXXXXXX, 233XXXXXXXXX, 9 digits
// Returns normalized 233XXXXXXXXX or null
function normalizePhone(input) {
    const d = (input || '').replace(/\D/g, '');
    if (!d) return null;
    if (d.startsWith('233') && d.length === 12) return d;
    if (d.startsWith('0') && d.length === 10) return '233' + d.slice(1);
    if (d.length === 9) return '233' + d;
    return null;
}

function formatPhoneDisplay(p) {
    if (!p) return '';
    const d = String(p).replace(/\D/g, '');
    if (d.startsWith('233') && d.length === 12) {
        return '+233 ' + d.slice(3, 5) + ' ' + d.slice(5, 8) + ' ' + d.slice(8);
    }
    return String(p);
}

// Builds a WhatsApp click-to-chat link from a local or international number
function whatsappHref(phone, message = '') {
    const digits = normalizePhone(phone)
        || String(phone || '').replace(/\D/g, '').replace(/^00/, '');
    const query = message ? `?text=${encodeURIComponent(message)}` : '';
    return `https://wa.me/${digits}${query}`;
}

// Extracts the guardian's first name for friendly SMS greetings.
// Strips common titles (Mr., Mrs., Dr., etc.) and returns the first remaining word.
function guardianFirstName(name) {
    const clean = String(name ?? '').trim().replace(/\s+/g, ' ');
    if (!clean) return '';
    const parts = clean.split(' ');
    const titles = new Set(['mr', 'mrs', 'miss', 'ms', 'dr', 'prof', 'rev', 'sir', 'madam', 'pastor', 'mx']);
    if (parts.length > 1 && titles.has(parts[0].replace(/[^a-zA-Z]/g, '').toLowerCase())) {
        return parts[1];
    }
    return parts[0];
}

/* ===== Email validation ===== */
function isValidEmail(email) {
    return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(String(email || '').trim());
}

/* ===== Date parsing & formatting ===== */
function parseLocalDate(d) {
    if (!d) return null;
    if (d instanceof Date) return Number.isNaN(d.getTime()) ? null : d;
    const match = String(d).trim().match(/^(\d{4})-(\d{2})-(\d{2})$/);
    if (match) {
        const y = Number(match[1]);
        const m = Number(match[2]);
        const day = Number(match[3]);
        const local = new Date(y, m - 1, day);
        if (local.getFullYear() === y && local.getMonth() === m - 1 && local.getDate() === day) {
            return local;
        }
        return null;
    }
    const parsed = new Date(d);
    return Number.isNaN(parsed.getTime()) ? null : parsed;
}

function formatDate(d) {
    const dt = parseLocalDate(d);
    if (!dt) return '';
    return dt.toLocaleDateString('en-GB', {
        day: 'numeric', month: 'short', year: 'numeric',
    });
}

function formatDateTime(d) {
    const dt = parseLocalDate(d);
    if (!dt) return '';
    return dt.toLocaleString('en-GB', {
        day: 'numeric', month: 'short', year: 'numeric',
        hour: '2-digit', minute: '2-digit',
    });
}

/* ===== Shared Competition Helpers ===== */
const GRADE_SCALE_GROUPS = [
    { key: 'kg', label: 'KG (KG 1–2)', items: ['KG 1', 'KG 2'] },
    { key: 'grade', label: 'Grades 1–12', items: Array.from({ length: 12 }, (_, i) => `Grade ${i + 1}`) },
    { key: 'primary', label: 'Primary 1–6', items: Array.from({ length: 6 }, (_, i) => `Primary ${i + 1}`) },
    { key: 'jhs', label: 'JHS 1–3', items: ['JHS 1', 'JHS 2', 'JHS 3'] },
    { key: 'shs', label: 'SHS 1–3', items: ['SHS 1', 'SHS 2', 'SHS 3'] },
];

async function fetchActiveCompetition() {
    if (!sb) return { data: null, error: new Error('Supabase is not configured yet.') };
    const { data, error } = await sb.from('competitions')
        .select('*, min_grade:min_grade_id(label,sort_order), max_grade:max_grade_id(label,sort_order)')
        .eq('is_active', true)
        .order('created_at', { ascending: false })
        .limit(1)
        .maybeSingle();

    if (error || !data) return { data, error };

    const { data: stageRows, error: stErr } = await sb.from('competition_stages')
        .select('*')
        .eq('competition_id', data.id)
        .order('stage_number');

    data.stages = (!stErr && Array.isArray(stageRows)) ? stageRows : [];
    return { data, error: null };
}

function getCompetitionMode(c) {
    if (!c) return 'open';
    const explicit = c.eligibility_mode;
    if (explicit && ['grade', 'age', 'grade_and_age', 'open'].includes(explicit)) {
        return explicit;
    }
    const hasGrades = (Array.isArray(c.eligible_grades) && c.eligible_grades.length > 0)
        || Boolean(c.min_grade_id || c.max_grade_id || c.min_grade || c.max_grade);
    const hasAges = c.min_age != null || c.max_age != null;
    if (hasGrades && hasAges) return 'grade_and_age';
    if (hasGrades) return 'grade';
    if (hasAges) return 'age';
    return 'open';
}

function getStageList(comp) {
    if (!comp) return [];
    if (Array.isArray(comp.stages) && comp.stages.length > 0) {
        return [...comp.stages].sort((a, b) => Number(a.stage_number) - Number(b.stage_number));
    }
    return [{
        stage_number: 1,
        name: 'Main Competition',
        description: comp.description || '',
        rules: comp.competition_rules || '',
        fee_amount: comp.fee_amount ?? 0,
        fee_note: comp.fee_note || '',
        event_date: comp.event_date,
        venue: comp.venue || '',
        registration_opens_at: comp.registration_opens_at,
        registration_closes_at: comp.registration_closes_at,
        is_active: comp.is_active,
    }];
}

function getCompetitionEntryStage(comp) {
    const stages = getStageList(comp);
    return stages.find(s => Number(s.stage_number) === 1) || stages[0] || null;
}

function getStageWindowState(comp, stage) {
    if (!comp || !comp.is_active) return { state: 'inactive', open: false };
    if (stage && stage.is_active === false) return { state: 'inactive', open: false };
    const opensRaw = stage?.registration_opens_at || comp.registration_opens_at;
    const closesRaw = stage?.registration_closes_at || comp.registration_closes_at;
    const now = new Date();
    const opensAt = new Date(opensRaw);
    const closesAt = new Date(closesRaw);
    if (now >= opensAt && now <= closesAt) return { state: 'open', open: true, opensAt, closesAt };
    if (now < opensAt) return { state: 'scheduled', open: false, opensAt, closesAt };
    return { state: 'closed', open: false, opensAt, closesAt };
}

function getCompetitionWindowState(comp) {
    if (!comp || !comp.is_active) return { state: 'inactive', open: false };
    const now = new Date();
    const opensAt = new Date(comp.registration_opens_at);
    const closesAt = new Date(comp.registration_closes_at);
    if (now >= opensAt && now <= closesAt) return { state: 'open', open: true, opensAt, closesAt };
    if (now < opensAt) return { state: 'scheduled', open: false, opensAt, closesAt };
    return { state: 'closed', open: false, opensAt, closesAt };
}

function parseManualGrades(raw) {
    const text = String(raw || '').trim();
    if (!text) return [];
    const tokens = text.split(/[,\n;]+/).map(t => t.trim()).filter(Boolean);
    const result = [];
    const seen = new Set();
    const pushUnique = (label) => {
        const clean = label.trim();
        if (!clean) return;
        const key = clean.toLowerCase();
        if (!seen.has(key)) {
            seen.add(key);
            result.push(clean);
        }
    };

    tokens.forEach(tok => {
        const rangeMatch = tok.match(/^([a-zA-Z\s]*?)(\d+)\s*(?:to|-|–)\s*(?:([a-zA-Z\s]*?))?(\d+)$/i);
        if (rangeMatch) {
            const prefix1 = (rangeMatch[1] || '').trim();
            const start = Number(rangeMatch[2]);
            const prefix2 = (rangeMatch[3] || '').trim();
            const end = Number(rangeMatch[4]);
            const prefix = prefix1 || prefix2;
            if (end >= start && (end - start) <= 20 && (!prefix2 || prefix1.toLowerCase() === prefix2.toLowerCase())) {
                for (let i = start; i <= end; i++) {
                    pushUnique(prefix ? `${prefix} ${i}` : String(i));
                }
                return;
            }
        }
        pushUnique(tok);
    });
    return result;
}

function getGradeDisplay(reg) {
    return reg?.grade_label || reg?.grade?.label || '—';
}

function getEligibilityBreakdown(c) {
    if (!c) {
        return {
            mode: 'open',
            bracketLabel: 'Open to all',
            gradesList: [],
            gradeLabel: '',
            ageLabel: '',
            note: '',
        };
    }

    const mode = getCompetitionMode(c);
    const note = c.eligibility_note && String(c.eligibility_note).trim()
        ? String(c.eligibility_note).trim()
        : '';

    let ageLabel = '';
    if (mode === 'age' || mode === 'grade_and_age') {
        if (c.min_age != null && c.max_age != null) {
            ageLabel = `Age ${c.min_age}–${c.max_age}`;
        } else if (c.min_age != null) {
            ageLabel = `Age ${c.min_age}+`;
        } else if (c.max_age != null) {
            ageLabel = `Up to age ${c.max_age}`;
        }
    }

    const gradesList = [];
    let gradeLabel = '';
    if (mode === 'grade' || mode === 'grade_and_age') {
        const manualGrades = Array.isArray(c.eligible_grades)
            ? c.eligible_grades.map(g => String(g).trim()).filter(Boolean)
            : [];
        manualGrades.forEach(g => gradesList.push(g));

        if (manualGrades.length === 1) {
            gradeLabel = manualGrades[0];
        } else if (manualGrades.length > 1 && manualGrades.length <= 3) {
            gradeLabel = manualGrades.join(', ');
        } else if (manualGrades.length > 3) {
            gradeLabel = `${manualGrades[0]} to ${manualGrades[manualGrades.length - 1]}`;
        } else if (c.min_grade?.label || c.max_grade?.label) {
            if (c.min_grade?.label && c.max_grade?.label) {
                gradeLabel = `${c.min_grade.label} to ${c.max_grade.label}`;
            } else if (c.min_grade?.label) {
                gradeLabel = `From ${c.min_grade.label} up`;
            } else {
                gradeLabel = `Up to ${c.max_grade.label}`;
            }
        }
    }

    const parts = [ageLabel, gradeLabel].filter(Boolean);
    const bracketLabel = parts.join(' • ') || 'Open to all';

    return {
        mode,
        bracketLabel,
        gradesList,
        gradeLabel,
        ageLabel,
        note,
    };
}

function formatEligibilitySummary(c) {
    if (!c) return 'Open to all';
    const { bracketLabel, note } = getEligibilityBreakdown(c);
    if (note && bracketLabel && bracketLabel !== 'Open to all') {
        return note.toLowerCase() === bracketLabel.toLowerCase()
            ? note
            : `${bracketLabel} • ${note}`;
    }
    return note || bracketLabel || 'Open to all';
}

function getQualificationStatusMeta(qStatus) {
    if (qStatus === 'qualified') {
        return { label: 'Qualified (Next Stage)', badgeClass: 'badge-approved' };
    }
    if (qStatus === 'not_qualified') {
        return { label: 'Did Not Qualify', badgeClass: 'badge-rejected' };
    }
    return { label: 'Awaiting Result', badgeClass: 'badge-pending' };
}

function getRegistrationStatusMeta(status) {
    if (status === 'approved') {
        return { label: 'Approved', badgeClass: 'badge-approved', pdfLabel: 'APPROVED', color: [16, 185, 129] };
    }
    if (status === 'rejected') {
        return { label: 'Rejected', badgeClass: 'badge-rejected', pdfLabel: 'REJECTED', color: [239, 68, 68] };
    }
    return { label: 'Pending Review', badgeClass: 'badge-pending', pdfLabel: 'PENDING REVIEW', color: [245, 158, 11] };
}

/* ===== Site configuration helpers (single source: SITE_INFO + optional CMS profile) ===== */
const DEFAULT_SITE_PROFILE = {
    organization_tagline: 'Celebrating young spellers, building confidence — one word at a time.',
    hero_eyebrow: 'Junior Genius Organization',
    hero_announcement: '',
    about_headline: 'Nurturing Confident Young Scholars Across Ghana',
    about_story: 'Junior Genius Competition was established to spark a lifelong love for literacy, vocabulary mastery, and poised public speaking among school-aged children. Through structured, stage-by-stage competitions, students gain confidence on stage while parents enjoy transparent communication and verifiable digital registration from Stage 1 to the Grand Finale.',
    mission_text: 'To inspire excellence in spelling, comprehension, and public expression through fair, welcoming, stage-structured academic competitions for students across Ghana.',
    vision_text: 'A generation of articulate, confident young learners across every community and school division who embrace reading and intellectual growth.',
    awards_summary: 'Top performers receive merit trophies, educational support packages, official certificates of excellence, books, and medals, with recognition for advancing finalists and schools.',
    founded_year: '2024',
    office_location: 'Accra, Ghana (Serving Participating Schools Nationwide)',
    office_hours: 'Monday – Saturday, 8:30 AM – 5:30 PM GMT',
    support_email: '',
    support_phones: [],
    whatsapp_number: '',
    social_links: { facebook: '', instagram: '', tiktok: '', youtube: '' },
};

let _siteProfileCache = null;
let _siteProfilePromise = null;
let _lastPublicFooterOpts = null;

function safeHttpUrl(raw) {
    const clean = String(raw || '').trim();
    return /^https?:\/\/[^\s"'<>]+$/i.test(clean) ? clean : '';
}

function getSiteConfig() {
    const info = (typeof SITE_INFO !== 'undefined' && SITE_INFO) ? SITE_INFO : {};
    const prof = _siteProfileCache || {};

    let phones = Array.isArray(prof.support_phones) && prof.support_phones.length
        ? prof.support_phones.map(p => String(p || '').trim()).filter(Boolean)
        : (Array.isArray(info.supportPhones)
            ? info.supportPhones.map(p => String(p || '').trim()).filter(Boolean)
            : []);

    if (!phones.length && info.supportPhone) {
        String(info.supportPhone).split('/').forEach(p => {
            const clean = p.trim();
            if (clean) phones.push(clean);
        });
    }

    const rawSocials = (prof.social_links && typeof prof.social_links === 'object')
        ? prof.social_links
        : ((info.socialLinks && typeof info.socialLinks === 'object') ? info.socialLinks : {});

    return {
        brandName: String(info.brandName || '').trim(),
        tagline: String(prof.organization_tagline || info.tagline || DEFAULT_SITE_PROFILE.organization_tagline).trim(),
        website: String(info.website || '').trim(),
        supportEmail: String(prof.support_email || info.supportEmail || '').trim(),
        supportPhones: phones,
        momoNumber: String(info.momoNumber || '').trim(),
        momoAccountName: String(info.momoAccountName || '').trim(),
        paymentWhatsApp: String(prof.whatsapp_number || info.paymentWhatsApp || '').trim(),
        officeLocation: String(prof.office_location || info.officeLocation || DEFAULT_SITE_PROFILE.office_location).trim(),
        officeHours: String(prof.office_hours || info.officeHours || DEFAULT_SITE_PROFILE.office_hours).trim(),
        foundedYear: String(prof.founded_year || info.foundedYear || DEFAULT_SITE_PROFILE.founded_year).trim(),
        heroEyebrow: String(prof.hero_eyebrow || DEFAULT_SITE_PROFILE.hero_eyebrow).trim(),
        heroAnnouncement: String(prof.hero_announcement || '').trim(),
        aboutHeadline: String(prof.about_headline || DEFAULT_SITE_PROFILE.about_headline).trim(),
        aboutStory: String(prof.about_story || DEFAULT_SITE_PROFILE.about_story).trim(),
        missionText: String(prof.mission_text || DEFAULT_SITE_PROFILE.mission_text).trim(),
        visionText: String(prof.vision_text || DEFAULT_SITE_PROFILE.vision_text).trim(),
        awardsSummary: String(prof.awards_summary || DEFAULT_SITE_PROFILE.awards_summary).trim(),
        socialLinks: {
            facebook: safeHttpUrl(rawSocials.facebook),
            instagram: safeHttpUrl(rawSocials.instagram),
            tiktok: safeHttpUrl(rawSocials.tiktok),
            youtube: safeHttpUrl(rawSocials.youtube),
        },
    };
}

async function fetchSiteProfile(forceRefresh = false) {
    if (!forceRefresh && _siteProfileCache) return _siteProfileCache;
    if (!sb) {
        _siteProfileCache = { ...DEFAULT_SITE_PROFILE };
        return _siteProfileCache;
    }
    if (!forceRefresh && _siteProfilePromise) return _siteProfilePromise;

    _siteProfilePromise = (async () => {
        try {
            const query = sb.from('site_profile')
                .select('*')
                .eq('id', 1)
                .maybeSingle();
            const timeout = new Promise((resolve) => {
                setTimeout(() => resolve({ data: null, error: new Error('Site profile timed out') }), 6000);
            });
            const { data, error } = await Promise.race([query, timeout]);
            if (!error && data) {
                _siteProfileCache = { ...DEFAULT_SITE_PROFILE, ...data };
                if (_lastPublicFooterOpts && !_lastPublicFooterOpts.adminMode) {
                    renderSiteFooter(_lastPublicFooterOpts);
                }
            } else if (!_siteProfileCache) {
                _siteProfileCache = { ...DEFAULT_SITE_PROFILE };
            }
        } catch {
            if (!_siteProfileCache) _siteProfileCache = { ...DEFAULT_SITE_PROFILE };
        }
        return _siteProfileCache;
    })();

    try {
        return await _siteProfilePromise;
    } finally {
        _siteProfilePromise = null;
    }
}

function siteBrandInitials(name = '') {
    const brand = String(name || getSiteConfig().brandName || '').trim();
    const parts = brand.split(/\s+/).filter(Boolean);
    if (!parts.length) return '';
    if (parts.length === 1) return parts[0].slice(0, 2).toUpperCase();
    return (parts[0][0] + parts[1][0]).toUpperCase();
}

/* ===== Shared Public Navbar & Unified Site Footer ===== */
function renderPublicNav(activeHref = '') {
    const mount = document.getElementById('siteNav');
    if (!mount) return;

    const site = getSiteConfig();
    const links = [
        { href: 'index.html', label: 'Home', icon: 'bi-house-door' },
        { href: 'about.html', label: 'About Us', icon: 'bi-info-circle' },
        { href: 'competitions.html', label: 'Competitions', icon: 'bi-trophy' },
        { href: 'gallery.html', label: 'Winners & Gallery', icon: 'bi-images' },
        { href: 'lookup.html', label: 'Find Registration', icon: 'bi-search' },
        { href: 'contact.html', label: 'Contact', icon: 'bi-chat-dots' },
    ];

    mount.innerHTML = `
    <nav class="sb-navbar navbar navbar-expand-xl">
      <div class="container">
        <a class="navbar-brand" href="index.html" aria-label="${escapeHtml(site.brandName)}">
          <span class="brand-logo-pill">
            <img src="assets/img/logo.png" alt="${escapeHtml(site.brandName)}" class="brand-logo">
          </span>
        </a>
        <button class="navbar-toggler border-0" type="button" data-bs-toggle="offcanvas" data-bs-target="#navDrawer"
          aria-controls="navDrawer" aria-label="Open navigation menu">
          <i class="bi bi-list text-white fs-3"></i>
        </button>
        <div class="collapse navbar-collapse d-none d-xl-flex" id="navMenu">
          <ul class="navbar-nav ms-auto align-items-xl-center gap-1 mt-0">
            ${links.map(l => `
              <li class="nav-item">
                <a class="nav-link ${l.href === activeHref ? 'active' : ''}" href="${l.href}"${l.href === activeHref ? ' aria-current="page"' : ''}>${escapeHtml(l.label)}</a>
              </li>
            `).join('')}
          </ul>
        </div>
      </div>
    </nav>
    <div class="offcanvas offcanvas-start sb-nav-drawer d-xl-none" tabindex="-1" id="navDrawer" aria-labelledby="navDrawerLabel">
      <div class="offcanvas-header">
        <a class="navbar-brand d-inline-flex align-items-center gap-2 text-decoration-none" href="index.html" aria-label="${escapeHtml(site.brandName)}">
          <span class="brand-logo-pill">
            <img src="assets/img/logo.png" alt="${escapeHtml(site.brandName)}" class="brand-logo">
          </span>
        </a>
        <div class="sb-drawer-brand" id="navDrawerLabel">
          <div class="fw-bold text-white lh-sm">${escapeHtml(site.brandName)}</div>
          <small>Menu</small>
        </div>
        <button type="button" class="btn-close btn-close-white ms-auto" data-bs-dismiss="offcanvas" aria-label="Close navigation menu"></button>
      </div>
      <div class="offcanvas-body">
        <ul class="sb-drawer-nav" role="list">
          ${links.map(l => `
            <li>
              <a class="sb-drawer-link ${l.href === activeHref ? 'active' : ''}" href="${l.href}"${l.href === activeHref ? ' aria-current="page"' : ''}>
                <i class="bi ${l.icon}" aria-hidden="true"></i>
                <span>${escapeHtml(l.label)}</span>
              </a>
            </li>
          `).join('')}
        </ul>
      </div>
    </div>`;

    if (typeof window.matchMedia === 'function') {
        const mq = window.matchMedia('(min-width: 1200px)');
        const closeOnDesktop = () => {
            if (!mq.matches) return;
            const drawerEl = document.getElementById('navDrawer');
            const inst = drawerEl && window.bootstrap?.Offcanvas?.getInstance?.(drawerEl);
            if (inst) inst.hide();
        };
        if (typeof mq.addEventListener === 'function') {
            mq.addEventListener('change', closeOnDesktop);
        }
    }

    // Refresh footer/brand dynamically if admin updated site_profile in Supabase
    if (sb && !_siteProfileCache && !_siteProfilePromise) {
        fetchSiteProfile().catch(() => { });
    }
}

function renderSiteFooter(opts = {}) {
    const root = opts.root || '';
    const adminMode = Boolean(opts.adminMode);
    if (!adminMode) _lastPublicFooterOpts = { ...opts };

    const target = opts.target || document.getElementById('siteFooter') || document.body;
    const site = getSiteConfig();
    const brandName = site.brandName;
    const tagline = site.tagline;
    const supportPhones = site.supportPhones;
    const telHref = phone => String(phone || '').replace(/[^\d+]/g, '');

    const socialMeta = [
        { key: 'facebook', icon: 'bi-facebook', label: 'Facebook' },
        { key: 'instagram', icon: 'bi-instagram', label: 'Instagram' },
        { key: 'tiktok', icon: 'bi-tiktok', label: 'TikTok' },
        { key: 'youtube', icon: 'bi-youtube', label: 'YouTube' },
    ];
    const socialButtons = !adminMode
        ? socialMeta
            .map(s => {
                const url = site.socialLinks?.[s.key];
                return url
                    ? `<a class="sb-social-link" href="${escapeHtml(url)}" target="_blank" rel="noopener noreferrer" aria-label="${s.label}" title="${s.label}"><i class="bi ${s.icon}"></i></a>`
                    : '';
            })
            .filter(Boolean)
            .join('')
        : '';

    const footerHtml = `
    <footer class="sb-footer${adminMode ? ' sb-footer-admin' : ''}">
      <div class="sb-footer-accent"></div>
      <div class="container">
        <div class="row g-3 align-items-center justify-content-between">
          <div class="col-lg-7 col-md-7">
            <div class="d-flex flex-wrap align-items-center gap-3 mb-2">
              <span class="brand-logo-pill">
                <img src="${root}assets/img/logo.png" alt="${escapeHtml(brandName)}" class="brand-logo brand-logo-lg">
              </span>
              <div>
                <div class="fw-bold text-white">${escapeHtml(brandName)}</div>
                <div class="small text-white-50">${adminMode ? 'Competition Administration System' : 'Official Organization & Competition Portal'}</div>
              </div>
            </div>
            <p class="mb-0 small text-white-50">${escapeHtml(tagline)}</p>
          </div>
          <div class="col-lg-5 col-md-5 text-md-end small text-white-50">
            ${site.supportEmail ? `<div><a href="mailto:${escapeHtml(site.supportEmail)}"><i class="bi bi-envelope me-2 text-honey"></i>${escapeHtml(site.supportEmail)}</a></div>` : ''}
            ${supportPhones.map(phone => `<div><a href="tel:${escapeHtml(telHref(phone))}"><i class="bi bi-telephone me-2 text-honey"></i>${escapeHtml(phone)}</a></div>`).join('')}
            <div><i class="bi bi-patch-check-fill me-2 text-honey"></i>Verified Registration &amp; SMS Notifications</div>
            ${socialButtons ? `<div class="sb-footer-socials mt-2">${socialButtons}</div>` : ''}
          </div>
        </div>
        <hr>
        <div class="d-flex flex-wrap justify-content-between align-items-center gap-2 small">
          <span>© ${new Date().getFullYear()} ${escapeHtml(brandName)}. All rights reserved.</span>
          <span class="text-white-50">${adminMode ? 'Admin Portal' : (site.officeLocation ? escapeHtml(site.officeLocation) : 'Official Registration Portal')}</span>
        </div>
      </div>
    </footer>`;

    if (target.id === 'siteFooter') {
        target.innerHTML = footerHtml;
    } else {
        const existingFooter = target.querySelector('footer.sb-footer');
        if (existingFooter) existingFooter.outerHTML = footerHtml;
        else target.insertAdjacentHTML('beforeend', footerHtml);
    }
}

/* ===== Toast notifications ===== */
function showToast(msg, type = 'info') {
    let el = document.getElementById('sb-toast');
    if (!el) {
        el = document.createElement('div');
        el.id = 'sb-toast';
        el.className = 'sb-toast';
        el.setAttribute('role', 'status');
        el.setAttribute('aria-live', 'polite');
        document.body.appendChild(el);
    }
    el.textContent = msg;
    el.className = 'sb-toast toast-' + type;
    requestAnimationFrame(() => el.classList.add('show'));
    clearTimeout(el._t);
    el._t = setTimeout(() => el.classList.remove('show'), 4000);
}

/* ===== Edge Function & RPC callers ===== */
function isRpcMissingError(err) {
    if (!err) return false;
    const code = String(err.code || '').toUpperCase();
    const msg = String(err.message || '').toLowerCase();
    return code === 'PGRST202' || code === '42883' || msg.includes('could not find the function');
}

async function verifyRegistrationLookup(regNumber, phone) {
    if (!sb) throw new Error('Supabase is not configured yet.');
    const { data, error } = await sb.rpc('verify_registration', {
        p_reg_number: regNumber,
        p_phone: phone,
    });
    if (!error && data?.registration) return data;
    if (isRpcMissingError(error)) {
        return callFunction('verify-reg', { reg_number: regNumber, phone });
    }
    throw new Error(error?.message || 'No registration found.');
}

/* Ensures stage-specific date/venue are available even if the database RPC
   predates per-stage event details. Never copies Stage 1 data into other stages. */
async function hydrateRegistrationStage(reg) {
    if (!reg || !sb) return reg;
    const comp = reg.competition || {};
    if (!comp.id || !comp.has_stages) return reg;

    const currentNum = Number(reg.stage_number || 1);
    const nextNum = reg.next_stage ? Number(reg.next_stage.stage_number || currentNum + 1) : null;
    const needCurrent = !reg.stage || reg.stage.event_date === undefined || reg.stage.venue === undefined;
    const needNext = Boolean(reg.next_stage)
        && (reg.next_stage.event_date === undefined || reg.next_stage.venue === undefined);
    if (!needCurrent && !needNext) return reg;

    const stageNums = [...new Set([needCurrent ? currentNum : null, needNext ? nextNum : null].filter(Boolean))];
    if (!stageNums.length) return reg;

    const query = sb.from('competition_stages')
        .select('id, stage_number, name, fee_amount, fee_note, event_date, venue, rules, is_active')
        .eq('competition_id', comp.id)
        .in('stage_number', stageNums);
    const timeout = new Promise((resolve) => {
        setTimeout(() => resolve({ data: null, error: new Error('Stage lookup timed out') }), 7000);
    });
    let data = null;
    let error = null;
    try {
        ({ data, error } = await Promise.race([query, timeout]));
    } catch {
        return reg;
    }
    if (error || !Array.isArray(data)) return reg;

    if (needCurrent) {
        const row = data.find(s => Number(s.stage_number) === currentNum);
        if (row) reg.stage = { ...(reg.stage || {}), ...row };
    }
    if (needNext && nextNum) {
        const row = data.find(s => Number(s.stage_number) === nextNum);
        if (row) reg.next_stage = { ...(reg.next_stage || {}), ...row, already_registered: reg.next_stage.already_registered };
    }
    return reg;
}

async function callFunction(name, body, authToken = SUPABASE_ANON_KEY) {
    if (typeof isSupabaseConfigured === 'function' && !isSupabaseConfigured()) {
        throw new Error('Supabase is not configured yet. Update public/assets/js/config.js.');
    }
    const res = await fetch(`${FN_URL}/${name}`, {
        method: 'POST',
        headers: {
            'Content-Type': 'application/json',
            'Authorization': `Bearer ${authToken}`,
            'apikey': SUPABASE_ANON_KEY,
        },
        body: JSON.stringify(body),
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok) throw new Error(data.error || `Request failed (${res.status})`);
    return data;
}

/* ===== Button loading state ===== */
function setBtnLoading(btn, loading, label = null) {
    if (!btn) return;
    if (loading) {
        if (!btn.dataset.originalHtml) {
            btn.dataset.originalHtml = btn.innerHTML;
        }
        btn.disabled = true;
        btn.innerHTML = `<span class="spinner-sb spinner-sb-light" style="margin-right:.5rem;"></span>${escapeHtml(label || 'Please wait…')}`;
    } else {
        btn.disabled = false;
        if (btn.dataset.originalHtml) {
            btn.innerHTML = btn.dataset.originalHtml;
            delete btn.dataset.originalHtml;
        }
    }
}

/* ===== PDF registration form generator ===== */
function pdfSafe(val, fallback = 'N/A') {
    const raw = String(val ?? '').trim();
    if (!raw) return fallback;
    return raw
        .replace(/\r\n?/g, '\n')
        .replace(/\t/g, ' ')
        .replace(/[\u2013\u2014]/g, '-')
        .replace(/\u2022/g, '*')
        .replace(/[\u2018\u2019]/g, "'")
        .replace(/[\u201C\u201D]/g, '"')
        .replace(/\u2026/g, '...')
        .replace(/\u00A0/g, ' ');
}

/* Load the organisation logo as a data URL so it can be embedded in the PDF. */
let _pdfLogoPromise = null;
function loadPdfLogo() {
    if (_pdfLogoPromise) return _pdfLogoPromise;
    _pdfLogoPromise = new Promise((resolve) => {
        const candidates = ['assets/img/logo.png', '../assets/img/logo.png', '/assets/img/logo.png'];
        let settled = false;
        let index = 0;

        const finish = (value) => {
            if (settled) return;
            settled = true;
            resolve(value);
        };

        const tryNext = () => {
            if (index >= candidates.length) {
                finish(null);
                return;
            }
            const img = new Image();
            img.onload = () => {
                try {
                    const canvas = document.createElement('canvas');
                    canvas.width = img.naturalWidth || img.width;
                    canvas.height = img.naturalHeight || img.height;
                    canvas.getContext('2d').drawImage(img, 0, 0);
                    finish({
                        dataUrl: canvas.toDataURL('image/png'),
                        ratio: canvas.width / canvas.height,
                    });
                } catch {
                    finish(null);
                }
            };
            img.onerror = tryNext;
            img.src = candidates[index++];
        };

        setTimeout(() => finish(null), 4000);
        tryNext();
    });
    return _pdfLogoPromise;
}

/* Load the Inter font files once so the PDF uses a clean, readable typeface. */
let _pdfFontsPromise = null;
function loadPdfFonts() {
    if (_pdfFontsPromise) return _pdfFontsPromise;
    _pdfFontsPromise = (async () => {
        const files = {
            regular: 'Inter_400Regular.ttf',
            bold: 'Inter_600SemiBold.ttf',
            italic: 'Inter_400Regular_Italic.ttf',
        };
        const bases = ['assets/fonts/', '../assets/fonts/', '/assets/fonts/'];
        const toBinary = (buffer) => {
            const bytes = new Uint8Array(buffer);
            const chunk = 0x8000;
            let binary = '';
            for (let i = 0; i < bytes.length; i += chunk) {
                binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
            }
            return binary;
        };
        const loadBase = async (base) => {
            const [regularRes, boldRes, italicRes] = await Promise.all([
                fetch(base + files.regular, { cache: 'force-cache' }),
                fetch(base + files.bold, { cache: 'force-cache' }),
                fetch(base + files.italic, { cache: 'force-cache' }),
            ]);
            if (!regularRes.ok || !boldRes.ok || !italicRes.ok) {
                throw new Error('PDF fonts could not be loaded.');
            }
            const [regular, bold, italic] = await Promise.all([
                regularRes.arrayBuffer(),
                boldRes.arrayBuffer(),
                italicRes.arrayBuffer(),
            ]);
            return {
                regular: toBinary(regular),
                bold: toBinary(bold),
                italic: toBinary(italic),
            };
        };
        const fallback = new Promise((resolve) => {
            setTimeout(() => resolve(null), 9000);
        });
        const attempt = (async () => {
            for (const base of bases) {
                try {
                    return await loadBase(base);
                } catch { }
            }
            return null;
        })();
        return Promise.race([attempt, fallback]);
    })();
    return _pdfFontsPromise;
}

/* Stage rows are used to enrich the PDF with every stage's rules. */
async function fetchPdfStages(comp) {
    if (!comp?.id || typeof sb === 'undefined' || !sb) return [];
    try {
        const query = sb.from('competition_stages')
            .select('stage_number, name, rules, fee_amount, fee_note, event_date, venue, is_active')
            .eq('competition_id', comp.id)
            .order('stage_number');
        const timeout = new Promise((resolve) => {
            setTimeout(() => resolve({ data: null }), 5000);
        });
        const { data } = await Promise.race([query, timeout]);
        return Array.isArray(data) ? data : [];
    } catch {
        return [];
    }
}

async function generateRegistrationPdf(reg, options = {}) {
    if (!window.jspdf?.jsPDF) {
        showToast('PDF library failed to load. Please refresh and try again.', 'danger');
        return;
    }
    if (!reg || !reg.reg_number) {
        showToast('Registration details are still loading. Please try again.', 'warning');
        return;
    }
    if (!options.allowUnapproved && reg.status !== 'approved') {
        showToast('Download is available only after your payment is confirmed and your registration is approved.', 'warning');
        return;
    }

    const { jsPDF } = window.jspdf;
    const comp = reg.competition || {};
    const [logo, fetchedStages, fonts] = await Promise.all([
        loadPdfLogo(),
        fetchPdfStages(comp),
        loadPdfFonts(),
    ]);
    const pdfStages = fetchedStages.length
        ? fetchedStages
        : (Array.isArray(comp.stages) ? comp.stages : []);
    const doc = new jsPDF({ unit: 'mm', format: 'a4' });
    let FONT = 'helvetica';
    if (fonts) {
        try {
            doc.addFileToVFS('Inter-Regular.ttf', fonts.regular);
            doc.addFont('Inter-Regular.ttf', 'Inter', 'normal');
            doc.addFileToVFS('Inter-SemiBold.ttf', fonts.bold);
            doc.addFont('Inter-SemiBold.ttf', 'Inter', 'bold');
            doc.addFileToVFS('Inter-Italic.ttf', fonts.italic);
            doc.addFont('Inter-Italic.ttf', 'Inter', 'italic');
            doc.setFont('Inter', 'normal');
            FONT = 'Inter';
        } catch {
            FONT = 'helvetica';
        }
    }

    /* ---------- Palette & page geometry ---------- */
    const NAVY = [30, 16, 60];
    const PURPLE = [109, 40, 217];
    const PINK = [236, 72, 153];
    const HONEY = [245, 158, 11];
    const HONEY_LIGHT = [252, 211, 77];
    const INK = [15, 23, 42];
    const GRAY = [71, 85, 105];
    const MUTED = [100, 116, 139];
    const LIGHT = [248, 250, 252];
    const BORDER = [226, 232, 240];
    const WHITE = [255, 255, 255];

    const PAGE_W = 210;
    const M = 16;
    const CW = 178;
    const BOTTOM = 268;
    const CONT_TOP = 18;

    /* ---------- Registration data ---------- */
    const site = getSiteConfig();
    const brandName = pdfSafe(site.brandName, 'Official Registration');
    const brandUpper = brandName.toUpperCase();
    const regNo = pdfSafe(reg.reg_number, 'UNKNOWN');
    const stageNo = Number(reg.stage_number || 1);
    const stageRow = pdfStages.find((s) => Number(s.stage_number) === stageNo) || null;
    const showStage = Boolean(comp.has_stages || reg.stage?.name || stageNo > 1);
    const stageName = pdfSafe(reg.stage?.name || stageRow?.name || `Stage ${stageNo}`);
    const isFirstStage = stageNo === 1;
    const stageFee = reg.stage?.fee_amount ?? stageRow?.fee_amount ?? comp.fee_amount ?? 0;
    const fee = Number(stageFee) || 0;
    const eventDate = formatDate(
        reg.stage?.event_date || stageRow?.event_date || (isFirstStage ? comp.event_date : null)
    ) || 'TBA';
    const venue = pdfSafe(reg.stage?.venue || stageRow?.venue || (isFirstStage ? comp.venue : null) || 'TBA');
    const feeNote = reg.stage?.fee_note || stageRow?.fee_note || comp.fee_note || '';
    const grade = pdfSafe(getGradeDisplay(reg) === '—' ? '' : getGradeDisplay(reg), 'Not specified');
    const statusMeta = getRegistrationStatusMeta(reg.status);
    const compName = pdfSafe(comp.name, brandName);
    const host = (() => {
        try {
            const h = window.location.hostname;
            if (h && !/^(localhost|127\.0\.0\.1)$/i.test(h)) return h.replace(/^www\./i, '');
        } catch { }
        try {
            return new URL(site.website).hostname.replace(/^www\./i, '');
        } catch {
            return '';
        }
    })();
    const email = pdfSafe(site.supportEmail, '');
    const phoneLine = pdfSafe(site.supportPhones.join(' / '), '');
    const momoNumber = pdfSafe(site.momoNumber, 'N/A');
    const momoName = pdfSafe(site.momoAccountName, 'N/A');
    const whatsapp = pdfSafe(site.paymentWhatsApp, phoneLine || 'N/A');

    try {
        doc.setProperties({
            title: `Registration Form - ${regNo}`,
            subject: compName,
            author: brandName,
            creator: brandName,
        });
    } catch { }

    /* ---------- Small helpers ---------- */
    const fitOneLine = (text, maxWidth) => {
        let value = String(text ?? '');
        if (doc.getTextWidth(value) <= maxWidth) return value;
        while (value.length > 1 && doc.getTextWidth(`${value}...`) > maxWidth) {
            value = value.slice(0, -1);
        }
        return `${value}...`;
    };

    let y = 0;
    const ensure = (needed) => {
        if (y + needed > BOTTOM) {
            doc.addPage();
            y = CONT_TOP;
        }
    };

    const sectionHeading = (title) => {
        y += 4;
        ensure(16);
        doc.setFillColor(...PURPLE);
        doc.roundedRect(M, y - 2.6, 2.4, 2.4, 0.5, 0.5, 'F');
        doc.setFont(FONT, 'bold');
        doc.setFontSize(9.5);
        doc.setTextColor(...NAVY);
        doc.text(String(title).toUpperCase(), M + 5, y);
        doc.setDrawColor(...BORDER);
        doc.setLineWidth(0.25);
        doc.line(M, y + 2.3, M + CW, y + 2.3);
        y += 8;
    };

    const drawRow = (label, value) => {
        const labelW = 43;
        const lineH = 4.55;
        doc.setFont(FONT, 'bold');
        doc.setFontSize(9.4);
        const lines = doc.splitTextToSize(pdfSafe(value, 'N/A'), CW - labelW - 2);
        const rowH = Math.max(7, lines.length * lineH + 2.6);
        ensure(rowH + 1.2);

        doc.setFont(FONT, 'normal');
        doc.setFontSize(8.4);
        doc.setTextColor(...GRAY);
        doc.text(pdfSafe(label, ''), M + 1.5, y + 4.6);

        doc.setFont(FONT, 'bold');
        doc.setFontSize(9.4);
        doc.setTextColor(...INK);
        lines.forEach((line, i) => doc.text(line, M + labelW, y + 4.6 + i * lineH));

        doc.setDrawColor(...BORDER);
        doc.setLineWidth(0.2);
        doc.line(M, y + rowH, M + CW, y + rowH);
        y += rowH + 1.2;
    };

    const drawSubheading = (title, small = false) => {
        doc.setFont(FONT, 'bold');
        doc.setFontSize(small ? 8.4 : 9.3);
        const lines = doc.splitTextToSize(pdfSafe(title, ''), CW);
        ensure(lines.length * 4.3 + 10);
        doc.setTextColor(...(small ? INK : PURPLE));
        lines.forEach((line, i) => doc.text(line, M, y + 3.5 + i * 4.3));
        y += lines.length * 4.3 + 2.8;
    };

    const drawParagraph = (text, opts = {}) => {
        const size = opts.size || 9.1;
        const lineH = size * 0.52;
        const marker = opts.marker || null;
        const dot = Boolean(opts.dot);
        const indent = (marker || dot) ? 6 : 0;

        doc.setFont(FONT, opts.italic ? 'italic' : 'normal');
        doc.setFontSize(size);
        doc.setTextColor(...(opts.color || INK));
        const lines = doc.splitTextToSize(pdfSafe(text, ''), CW - indent);

        lines.forEach((line, i) => {
            ensure(lineH + 0.5);
            if (i === 0 && dot) {
                doc.setFillColor(...PURPLE);
                doc.circle(M + 2, y + 1.6, 0.85, 'F');
            }
            if (i === 0 && marker) {
                doc.setFont(FONT, 'bold');
                doc.setTextColor(...PURPLE);
                doc.text(marker, M + 0.5, y + 3.5);
                doc.setFont(FONT, opts.italic ? 'italic' : 'normal');
                doc.setTextColor(...(opts.color || INK));
            }
            doc.text(line, M + indent, y + 3.5);
            y += lineH;
        });

        y += opts.gap != null ? opts.gap : 1.7;
    };

    const drawRichText = (raw) => {
        String(raw || '')
            .replace(/\r/g, '')
            .split('\n')
            .map((line) => line.trim())
            .filter(Boolean)
            .forEach((paragraph) => {
                const numMatch = paragraph.match(/^(\d{1,3}[.)])\s+(.*)$/);
                if (numMatch) {
                    drawParagraph(numMatch[2], { marker: numMatch[1] });
                    return;
                }
                const bulletMatch = paragraph.match(/^[-*•▪◦]\s*(.+)$/);
                if (bulletMatch) {
                    drawParagraph(bulletMatch[1], { dot: true });
                    return;
                }
                drawParagraph(paragraph);
            });
    };

    /* ---------- Letterhead ---------- */
    const HEADER_H = 43;
    doc.setFillColor(...NAVY);
    doc.rect(0, 0, PAGE_W, HEADER_H, 'F');
    doc.setFillColor(43, 20, 82);
    doc.rect(132, 0, 78, HEADER_H, 'F');
    doc.setFillColor(...PURPLE);
    doc.rect(0, HEADER_H, 70, 1.4, 'F');
    doc.setFillColor(...PINK);
    doc.rect(70, HEADER_H, 70, 1.4, 'F');
    doc.setFillColor(...HONEY);
    doc.rect(140, HEADER_H, 70, 1.4, 'F');

    doc.setFillColor(...WHITE);
    doc.roundedRect(M, 8.5, 30, 25, 3.5, 3.5, 'F');

    if (logo?.dataUrl) {
        const ratio = Number(logo.ratio) || 1.8;
        let lw = 26;
        let lh = lw / ratio;
        if (lh > 19) {
            lh = 19;
            lw = lh * ratio;
        }
        doc.addImage(logo.dataUrl, 'PNG', M + (30 - lw) / 2, 8.5 + (25 - lh) / 2, lw, lh);
    } else {
        doc.setTextColor(...NAVY);
        doc.setFont(FONT, 'bold');
        doc.setFontSize(14);
        doc.text(siteBrandInitials(site.brandName) || 'R', M + 15, 23.5, { align: 'center' });
    }

    doc.setTextColor(...WHITE);
    doc.setFont(FONT, 'bold');
    doc.setFontSize(12.2);
    doc.text(fitOneLine(brandUpper, 78), M + 35, 16.5);

    doc.setFont(FONT, 'normal');
    doc.setFontSize(7.2);
    doc.setTextColor(216, 213, 226);
    doc.text('Official Competition Registration System', M + 35, 21.5);

    doc.setFont(FONT, 'bold');
    doc.setFontSize(8.7);
    doc.setTextColor(...HONEY_LIGHT);
    doc.text(fitOneLine(compName, 80), M + 35, 28.5);

    doc.setFont(FONT, 'normal');
    doc.setFontSize(7.1);
    doc.setTextColor(230, 232, 240);
    let headerLineY = 12.3;
    [email, phoneLine, host].filter(Boolean).forEach((line) => {
        doc.text(fitOneLine(line, 60), 194, headerLineY, { align: 'right' });
        headerLineY += 4.5;
    });

    doc.setDrawColor(85, 66, 125);
    doc.setLineWidth(0.25);
    doc.line(136, 24.6, 194, 24.6);
    doc.setFont(FONT, 'bold');
    doc.setFontSize(6.4);
    doc.setTextColor(...HONEY_LIGHT);
    doc.text('OFFICIAL REGISTRATION DOCUMENT', 194, 29.8, { align: 'right' });

    /* ---------- Title & registration ID ---------- */
    y = 55;
    doc.setFont(FONT, 'bold');
    doc.setFontSize(17);
    doc.setTextColor(...NAVY);
    doc.text('REGISTRATION FORM', M, y);

    doc.setFont(FONT, 'normal');
    doc.setFontSize(8.6);
    doc.setTextColor(...GRAY);
    doc.text(
        showStage ? `Official confirmation for ${stageName}` : 'Official registration confirmation',
        M,
        y + 6.4
    );

    doc.setFont(FONT, 'bold');
    doc.setFontSize(6.5);
    doc.setTextColor(...MUTED);
    doc.text('REGISTRATION ID', 194, y - 4.5, { align: 'right' });
    doc.setFontSize(14.5);
    doc.setTextColor(...NAVY);
    doc.text(regNo, 194, y + 2, { align: 'right' });

    doc.setFont(FONT, 'bold');
    doc.setFontSize(7.4);
    const pillW = Math.max(30, doc.getTextWidth(statusMeta.pdfLabel) + 12);
    doc.setFillColor(...statusMeta.color);
    doc.roundedRect(194 - pillW, y + 5.6, pillW, 7.2, 2, 2, 'F');
    doc.setTextColor(...WHITE);
    doc.text(statusMeta.pdfLabel, 194 - pillW / 2, y + 10.3, { align: 'center' });

    /* ---------- Summary card ---------- */
    const summaryY = 74;
    const summaryH = 24;
    doc.setFillColor(...LIGHT);
    doc.setDrawColor(...BORDER);
    doc.setLineWidth(0.25);
    doc.roundedRect(M, summaryY, CW, summaryH, 3, 3, 'FD');

    const cells = [
        ['STAGE', showStage ? stageName : 'Main competition'],
        ['EVENT DATE', eventDate],
        ['VENUE', venue],
        ['ENTRY FEE', `GHS ${fee}`],
    ];
    const cellW = CW / 4;
    cells.forEach(([label, value], i) => {
        const cx = M + i * cellW + 5;
        const maxW = cellW - 9;
        doc.setFont(FONT, 'bold');
        doc.setFontSize(6.2);
        doc.setTextColor(...MUTED);
        doc.text(label, cx, summaryY + 6.4);
        doc.setFontSize(8.2);
        doc.setTextColor(...NAVY);
        let lines = doc.splitTextToSize(pdfSafe(value, 'N/A'), maxW);
        if (lines.length > 2) {
            lines = lines.slice(0, 2);
            let last = lines[1];
            while (last.length > 1 && doc.getTextWidth(`${last}...`) > maxW) {
                last = last.slice(0, -1);
            }
            lines[1] = `${last}...`;
        }
        lines.forEach((line, li) => doc.text(line, cx, summaryY + 12.5 + li * 3.7));
    });
    for (let i = 1; i < 4; i++) {
        doc.setDrawColor(...BORDER);
        doc.setLineWidth(0.2);
        doc.line(M + i * cellW, summaryY + 4, M + i * cellW, summaryY + summaryH - 4);
    }

    y = summaryY + summaryH + 5;

    /* ---------- Contestant ---------- */
    sectionHeading('Contestant details');
    drawRow('Full name', reg.contestant_name);
    drawRow('Grade / class', grade);
    drawRow('Date of birth', formatDate(reg.dob) || 'N/A');
    drawRow('Gender', reg.gender || 'N/A');
    drawRow('School', reg.school_name || 'N/A');
    y += 3;

    /* ---------- Guardian ---------- */
    sectionHeading('Guardian details');
    drawRow('Name', reg.guardian_name);
    drawRow('Phone', formatPhoneDisplay(reg.guardian_phone) || 'N/A');
    drawRow('Email', reg.guardian_email || 'N/A');
    drawRow('Address', reg.address || 'N/A');
    y += 3;

    /* ---------- Competition & stage ---------- */
    sectionHeading('Competition & stage');
    drawRow('Competition', compName);
    if (showStage) drawRow('Stage', stageName);
    if (reg.parent_reg_number) drawRow('Previous stage ID', reg.parent_reg_number);
    drawRow('Event date', eventDate);
    drawRow('Venue', venue);
    drawRow('Entry fee', `GHS ${fee}`);
    if (reg.qualification_status && reg.qualification_status !== 'not_reviewed') {
        drawRow('Stage result', getQualificationStatusMeta(reg.qualification_status).label);
    }
    drawRow('Registration status', statusMeta.label);
    drawRow('Date of registration', formatDate(reg.created_at) || 'N/A');
    y += 3;

    /* ---------- Payment ---------- */
    sectionHeading('Payment details');
    const panelH = 38;
    ensure(panelH + 3);
    doc.setFillColor(255, 251, 235);
    doc.setDrawColor(252, 211, 77);
    doc.setLineWidth(0.3);
    doc.roundedRect(M, y, CW, panelH, 3, 3, 'FD');

    doc.setFont(FONT, 'normal');
    doc.setFontSize(7);
    doc.setTextColor(146, 64, 14);
    doc.text(reg.status === 'pending_review' ? 'AMOUNT DUE' : 'ENTRY FEE', M + 6, y + 7.5);

    doc.setFont(FONT, 'bold');
    doc.setFontSize(16);
    doc.setTextColor(...NAVY);
    doc.text(`GHS ${fee}`, M + 6, y + 17);

    doc.setFont(FONT, 'normal');
    doc.setFontSize(7.7);
    doc.setTextColor(146, 64, 14);
    doc.text(`Reference: ${regNo}`, M + 6, y + 23);
    doc.text(
        reg.status === 'approved' ? 'Payment: Confirmed' : 'Payment: Pending confirmation',
        M + 6,
        y + 28.5
    );

    doc.setDrawColor(253, 230, 138);
    doc.setLineWidth(0.3);
    doc.line(M + 58, y + 4, M + 58, y + panelH - 3);

    const rx = M + 66;
    doc.setFont(FONT, 'bold');
    doc.setFontSize(7);
    doc.setTextColor(146, 64, 14);
    doc.text('MOBILE MONEY PAYMENT', rx, y + 7.5);

    doc.setFontSize(10.5);
    doc.setTextColor(...NAVY);
    doc.text(fitOneLine(momoNumber, CW - 66), rx, y + 14);

    doc.setFont(FONT, 'normal');
    doc.setFontSize(8);
    doc.setTextColor(...INK);
    doc.text(fitOneLine(momoName, CW - 66), rx, y + 19);

    doc.setFontSize(7.7);
    doc.setTextColor(146, 64, 14);
    doc.text(
        reg.status === 'approved'
            ? 'Payment confirmed. Keep this form for stage day.'
            : 'Send your payment screenshot on WhatsApp',
        rx,
        y + 25
    );
    doc.text(fitOneLine(whatsapp, CW - 66), rx, y + 30.5);

    y += panelH + 3;

    if (feeNote) {
        drawParagraph(feeNote, { italic: true, size: 8.1, color: GRAY });
    }

    /* ---------- Rules ---------- */
    sectionHeading('Competition rules & guidelines');
    drawParagraph(
        'Please read these rules carefully. Participation in the competition is subject to the rules set out below.',
        { italic: true, size: 8.8, color: GRAY }
    );

    const generalRules = comp.competition_rules && String(comp.competition_rules).trim();
    if (generalRules) {
        drawSubheading('General competition rules');
        drawRichText(generalRules);
    }

    const ruleStages = pdfStages
        .filter((s) => s.rules && String(s.rules).trim())
        .sort((a, b) => Number(a.stage_number) - Number(b.stage_number));
    if (
        reg.stage?.rules
        && String(reg.stage.rules).trim()
        && !ruleStages.some((s) => Number(s.stage_number) === stageNo)
    ) {
        ruleStages.push({ stage_number: stageNo, name: reg.stage.name || stageName, rules: reg.stage.rules });
        ruleStages.sort((a, b) => Number(a.stage_number) - Number(b.stage_number));
    }

    if (ruleStages.length) {
        drawSubheading('Stage rules & qualification');
        ruleStages.forEach((s) => {
            const sNum = s.stage_number || 1;
            const sName = String(s.name || '').trim();
            const hasStagePrefix = new RegExp(`^stage\\s*${sNum}\\b`, 'i').test(sName);
            const stageLabel = !sName
                ? `Stage ${sNum}`
                : hasStagePrefix
                    ? sName
                    : `Stage ${sNum} - ${sName}`;
            drawSubheading(stageLabel, true);
            drawRichText(s.rules);
        });
    }

    if (!generalRules && !ruleStages.length) {
        drawParagraph(
            'Competition rules will be communicated by the organisers. Please contact us using the details on the letterhead for any clarification.',
            { italic: true, size: 8.8, color: GRAY }
        );
    }

    /* ---------- Important information ---------- */
    sectionHeading('Important information');
    const contactLine = [email, phoneLine].filter(Boolean).join(' or ');
    const importantNotes = [
        'Print this approved registration form and present it at the venue on the stage day. You may also keep a digital copy on your phone.',
        'Stage 1 requirement: bring a copy of the contestant\'s valid previous exam report and attach a passport photograph to this form.',
        'Bring a valid guardian identification and arrive at least 30 minutes before the session starts.',
        `Keep your Registration ID (${regNo}) safe - it is required for every stage of the competition.`,
        'This form is valid only for the contestant, competition and stage shown above.',
    ];
    if (contactLine) importantNotes.push(`For enquiries, contact ${contactLine}.`);
    importantNotes.forEach((item) => drawParagraph(item, { dot: true }));

    /* ---------- Declaration ---------- */
    sectionHeading('Declaration');
    drawParagraph(
        'I confirm that the information provided in this registration is true and correct to the best of my knowledge. I accept the competition rules and consent to the use of this information for competition administration.',
        { size: 8.9 }
    );

    ensure(26);
    const signatureY = y + 13;
    doc.setDrawColor(...MUTED);
    doc.setLineWidth(0.3);
    doc.line(M, signatureY, M + 78, signatureY);
    doc.line(M + 100, signatureY, M + 178, signatureY);
    doc.setFont(FONT, 'normal');
    doc.setFontSize(7.6);
    doc.setTextColor(...GRAY);
    doc.text('Parent / guardian signature', M, signatureY + 4);
    doc.text('Organiser stamp & signature', M + 100, signatureY + 4);

    /* ---------- Footer on every page ---------- */
    const totalPages = doc.getNumberOfPages();
    const stamp = pdfSafe(formatDateTime(new Date()), '');
    for (let p = 1; p <= totalPages; p++) {
        doc.setPage(p);
        doc.setDrawColor(...BORDER);
        doc.setLineWidth(0.3);
        doc.line(M, 277, M + CW, 277);
        doc.setFont(FONT, 'normal');
        doc.setFontSize(7);
        doc.setTextColor(...GRAY);
        doc.text([brandName, host].filter(Boolean).join('  |  '), M, 282);
        doc.text(`Generated ${stamp}  |  Page ${p} of ${totalPages}`, M + CW, 282, { align: 'right' });
    }

    /* ---------- Save ---------- */
    const suffix = showStage ? `-stage-${stageNo}` : '';
    const filename = `registration-${regNo}${suffix}.pdf`.replace(/[^\w.-]+/g, '-');
    try {
        doc.save(filename);
    } catch {
        const blobUrl = doc.output('bloburl');
        window.open(blobUrl, '_blank');
    }
}
