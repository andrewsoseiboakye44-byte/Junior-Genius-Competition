/* ============================================================
   utils.js — Shared utilities, layout shells, & PDF slip generator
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
    const digits = String(phone || '').replace(/\D/g, '');
    const query = message ? `?text=${encodeURIComponent(message)}` : '';
    return `https://wa.me/${digits}${query}`;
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

function formatEligibilitySummary(c) {
    if (!c) return 'Open to all';
    const mode = getCompetitionMode(c);
    const note = c.eligibility_note && String(c.eligibility_note).trim()
        ? String(c.eligibility_note).trim()
        : '';

    const parts = [];
    if (mode === 'age' || mode === 'grade_and_age') {
        if (c.min_age != null && c.max_age != null) {
            parts.push(`Age ${c.min_age}–${c.max_age}`);
        } else if (c.min_age != null) {
            parts.push(`Age ${c.min_age}+`);
        } else if (c.max_age != null) {
            parts.push(`Up to age ${c.max_age}`);
        }
    }

    if (mode === 'grade' || mode === 'grade_and_age') {
        const manualGrades = Array.isArray(c.eligible_grades)
            ? c.eligible_grades.map(g => String(g).trim()).filter(Boolean)
            : [];
        if (manualGrades.length === 1) {
            parts.push(manualGrades[0]);
        } else if (manualGrades.length > 1 && manualGrades.length <= 3) {
            parts.push(manualGrades.join(', '));
        } else if (manualGrades.length > 3) {
            parts.push(`${manualGrades[0]} to ${manualGrades[manualGrades.length - 1]}`);
        } else if (c.min_grade?.label || c.max_grade?.label) {
            if (c.min_grade?.label && c.max_grade?.label) {
                parts.push(`${c.min_grade.label} to ${c.max_grade.label}`);
            } else if (c.min_grade?.label) {
                parts.push(`From ${c.min_grade.label} up`);
            } else {
                parts.push(`Up to ${c.max_grade.label}`);
            }
        }
    }

    const baseSummary = parts.join(' • ');
    if (note && baseSummary) {
        return note.toLowerCase() === baseSummary.toLowerCase()
            ? note
            : `${baseSummary} • ${note}`;
    }
    return baseSummary || note || 'Open to all';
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

/* ===== Shared Public Navbar & Unified Site Footer ===== */
function renderPublicNav(activeHref = '') {
    const mount = document.getElementById('siteNav');
    if (!mount) return;

    const links = [
        { href: 'index.html', label: 'Home' },
        { href: 'register.html', label: 'Register' },
        { href: 'lookup.html', label: 'Find Registration' },
    ];

    mount.innerHTML = `
    <nav class="sb-navbar navbar navbar-expand-lg">
      <div class="container">
        <a class="navbar-brand" href="index.html" aria-label="${escapeHtml(SITE_INFO?.brandName || 'Junior Genius Competition')}">
          <span class="brand-logo-pill">
            <img src="assets/img/logo.png" alt="${escapeHtml(SITE_INFO?.brandName || 'Junior Genius Competition')}" class="brand-logo">
          </span>
        </a>
        <button class="navbar-toggler border-0" type="button" data-bs-toggle="collapse" data-bs-target="#navMenu"
          aria-label="Toggle navigation">
          <i class="bi bi-list text-white fs-3"></i>
        </button>
        <div class="collapse navbar-collapse" id="navMenu">
          <ul class="navbar-nav ms-auto align-items-lg-center gap-lg-1">
            ${links.map(l => `
              <li class="nav-item">
                <a class="nav-link ${l.href === activeHref ? 'active' : ''}" href="${l.href}">${escapeHtml(l.label)}</a>
              </li>
            `).join('')}
            ${activeHref !== 'register.html' ? `
              <li class="nav-item ms-lg-3 d-none d-lg-block">
                <a class="btn btn-honey btn-sm px-3 py-2" href="register.html">
                  Register Now <i class="bi bi-arrow-right ms-1"></i>
                </a>
              </li>` : ''}
          </ul>
        </div>
      </div>
    </nav>`;
}

function renderSiteFooter(opts = {}) {
    const root = opts.root || '';
    const adminMode = Boolean(opts.adminMode);
    const target = opts.target || document.getElementById('siteFooter') || document.body;
    const brandName = SITE_INFO?.brandName || 'Junior Genius Competition';
    const tagline = SITE_INFO?.tagline || 'Celebrating young spellers, building confidence — one word at a time.';
    const supportPhones = Array.isArray(SITE_INFO?.supportPhones) && SITE_INFO.supportPhones.length
        ? SITE_INFO.supportPhones
        : (SITE_INFO?.supportPhone ? [SITE_INFO.supportPhone] : []);
    const telHref = phone => String(phone || '').replace(/[^\d+]/g, '');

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
                <div class="small text-white-50">${adminMode ? 'Competition Administration System' : 'Official Competition Registration System'}</div>
              </div>
            </div>
            <p class="mb-0 small text-white-50">${escapeHtml(tagline)}</p>
          </div>
          <div class="col-lg-5 col-md-5 text-md-end small text-white-50">
            ${SITE_INFO?.supportEmail ? `<div><a href="mailto:${escapeHtml(SITE_INFO.supportEmail)}"><i class="bi bi-envelope me-2 text-honey"></i>${escapeHtml(SITE_INFO.supportEmail)}</a></div>` : ''}
            ${supportPhones.map(phone => `<div><a href="tel:${escapeHtml(telHref(phone))}"><i class="bi bi-telephone me-2 text-honey"></i>${escapeHtml(phone)}</a></div>`).join('')}
            <div><i class="bi bi-patch-check-fill me-2 text-honey"></i>Verified Slip &amp; SMS Notifications</div>
          </div>
        </div>
        <hr>
        <div class="d-flex flex-wrap justify-content-between align-items-center gap-2 small">
          <span>© ${new Date().getFullYear()} ${escapeHtml(brandName)}. All rights reserved.</span>
          <span class="text-white-50">${adminMode ? 'Admin Portal' : 'Official Registration Portal'}</span>
        </div>
      </div>
    </footer>`;

    if (target.id === 'siteFooter') {
        target.innerHTML = footerHtml;
    } else {
        target.insertAdjacentHTML('beforeend', footerHtml);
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

/* ===== PDF slip generator ===== */
function pdfSafe(val, fallback = 'N/A') {
    const raw = String(val ?? '').trim();
    if (!raw) return fallback;
    return raw
        .replace(/[\u2013\u2014]/g, '-')
        .replace(/\u2022/g, '*')
        .replace(/[\u2018\u2019]/g, "'")
        .replace(/[\u201C\u201D]/g, '"');
}

function generateRegistrationPdf(reg) {
    if (!window.jspdf?.jsPDF) {
        showToast('PDF library failed to load. Please refresh and try again.', 'danger');
        return;
    }
    if (!reg || !reg.reg_number) {
        showToast('Registration details are still loading. Please try again.', 'warning');
        return;
    }

    const { jsPDF } = window.jspdf;
    const doc = new jsPDF({ unit: 'mm', format: 'a4' });
    const comp = reg.competition || {};
    const grade = pdfSafe(getGradeDisplay(reg) === '—' ? '' : getGradeDisplay(reg), 'Not specified');
    const regNo = pdfSafe(reg.reg_number, 'UNKNOWN');
    const statusMeta = getRegistrationStatusMeta(reg.status);
    const showStage = Boolean(comp.has_stages || reg.stage?.name || (reg.stage_number && Number(reg.stage_number) > 1));
    const stageName = pdfSafe(reg.stage?.name || `Stage ${reg.stage_number || 1}`);
    const displayFee = reg.stage?.fee_amount ?? comp.fee_amount ?? 0;
    const fallbackToComp = !showStage || Number(reg.stage_number || 1) === 1;
    const effectiveEventDate = reg.stage?.event_date || (fallbackToComp ? comp.event_date : null);
    const effectiveVenue = reg.stage?.venue || (fallbackToComp ? comp.venue : null);

    /* --- Header band --- */
    doc.setFillColor(30, 16, 60);
    doc.rect(0, 0, 210, 34, 'F');
    doc.setFillColor(245, 158, 11);
    doc.rect(0, 34, 210, 3, 'F');

    doc.setTextColor(255, 255, 255);
    doc.setFontSize(20);
    doc.setFont('helvetica', 'bold');
    doc.text('JUNIOR GENIUS', 15, 15);
    doc.setFontSize(10);
    doc.setFont('helvetica', 'normal');
    doc.text(showStage ? `Official Registration Slip - ${stageName}` : 'Official Registration Slip', 15, 22);
    doc.setFontSize(9);
    const compHeaderLines = doc.splitTextToSize(pdfSafe(comp.name, ''), 175);
    doc.text(compHeaderLines[0] || '', 15, 29);

    /* --- Reg number --- */
    doc.setTextColor(30, 16, 60);
    doc.setFontSize(21);
    doc.setFont('helvetica', 'bold');
    doc.text(regNo, 195, 57, { align: 'right' });
    doc.setFontSize(8.5);
    doc.setFont('helvetica', 'normal');
    doc.setTextColor(100, 116, 139);
    doc.text('REGISTRATION ID', 195, 50, { align: 'right' });

    /* --- Status badge --- */
    doc.setFillColor(...statusMeta.color);
    doc.roundedRect(15, 48, 46, 9, 2, 2, 'F');
    doc.setTextColor(255, 255, 255);
    doc.setFontSize(9);
    doc.setFont('helvetica', 'bold');
    doc.text(statusMeta.pdfLabel, 38, 54, { align: 'center' });

    const ensureSpace = (curY, needed = 28) => {
        if (curY + needed > 268) {
            doc.addPage();
            return 22;
        }
        return curY;
    };

    const drawSection = (title, rows, startY) => {
        let curY = ensureSpace(startY, 32);
        doc.setTextColor(30, 16, 60);
        doc.setFontSize(12);
        doc.setFont('helvetica', 'bold');
        doc.text(title, 15, curY);
        doc.setDrawColor(226, 232, 240);
        doc.setLineWidth(0.3);
        doc.line(15, curY + 2, 195, curY + 2);

        curY += 10;
        doc.setFontSize(10);
        rows.forEach(([label, val]) => {
            curY = ensureSpace(curY, 10);
            doc.setTextColor(100, 116, 139);
            doc.setFont('helvetica', 'normal');
            doc.text(pdfSafe(label, ''), 15, curY);
            doc.setTextColor(15, 23, 42);
            doc.setFont('helvetica', 'bold');
            const wrapped = doc.splitTextToSize(pdfSafe(val), 126);
            doc.text(wrapped, 67, curY);
            curY += Math.max(1, wrapped.length) * 5 + 2;
        });
        doc.setFont('helvetica', 'normal');
        return curY + 4;
    };

    const contestantRows = [
        ['Full Name', reg.contestant_name],
        ['Grade / Class', grade],
    ];
    if (reg.dob) {
        contestantRows.push(['Date of Birth', formatDate(reg.dob)]);
    }
    contestantRows.push(
        ['Gender', reg.gender || 'N/A'],
        ['School', reg.school_name || 'N/A'],
    );

    let y = drawSection('Contestant Details', contestantRows, 74);

    y = drawSection('Guardian Details', [
        ['Name', reg.guardian_name],
        ['Phone', formatPhoneDisplay(reg.guardian_phone) || 'N/A'],
        ['Email', reg.guardian_email || 'N/A'],
        ['Address', reg.address || 'N/A'],
    ], y);

    const compRows = [
        ['Competition', comp.name || 'N/A'],
    ];
    if (showStage) {
        compRows.push(['Stage', stageName]);
    }
    if (reg.parent_reg_number) {
        compRows.push(['Previous Stage ID', reg.parent_reg_number]);
    }
    compRows.push(
        ['Event Date', formatDate(effectiveEventDate) || 'TBA'],
        ['Venue', effectiveVenue || 'TBA'],
        ['Fee', 'GHS ' + displayFee],
    );
    if (reg.qualification_status && reg.qualification_status !== 'not_reviewed') {
        compRows.push(['Stage Result', getQualificationStatusMeta(reg.qualification_status).label]);
    }

    y = drawSection('Competition & Stage', compRows, y);

    const effectiveFeeNote = reg.stage?.fee_note || comp.fee_note;
    if (effectiveFeeNote) {
        doc.setFontSize(9);
        const noteLines = doc.splitTextToSize(pdfSafe(effectiveFeeNote, ''), 170);
        const boxHeight = Math.max(14, 10 + noteLines.length * 4.5);
        y = ensureSpace(y, boxHeight + 6);
        doc.setFillColor(255, 251, 235);
        doc.setDrawColor(245, 158, 11);
        doc.roundedRect(15, y, 180, boxHeight, 2, 2, 'FD');
        doc.setTextColor(146, 64, 14);
        doc.setFont('helvetica', 'bold');
        doc.text('PAYMENT NOTE', 20, y + 5.5);
        doc.setFont('helvetica', 'normal');
        doc.text(noteLines, 20, y + 10.5);
        y += boxHeight + 6;
    }

    if (reg.review_notes) {
        doc.setFontSize(9);
        const revLines = doc.splitTextToSize('Review note: ' + pdfSafe(reg.review_notes, ''), 180);
        y = ensureSpace(y, revLines.length * 4.5 + 6);
        doc.setTextColor(100, 116, 139);
        doc.text(revLines, 15, y);
    }

    const totalPages = doc.getNumberOfPages();
    for (let p = 1; p <= totalPages; p++) {
        doc.setPage(p);
        doc.setDrawColor(226, 232, 240);
        doc.line(15, 275, 195, 275);
        doc.setTextColor(100, 116, 139);
        doc.setFontSize(8);
        doc.text('Generated ' + pdfSafe(formatDateTime(new Date()), ''), 15, 282);
        doc.text(`Present this slip at the venue (Page ${p}/${totalPages})`, 195, 282, { align: 'right' });
    }

    const filename = `registration-${regNo}.pdf`;
    try {
        doc.save(filename);
    } catch {
        const blobUrl = doc.output('bloburl');
        window.open(blobUrl, '_blank');
    }
}
