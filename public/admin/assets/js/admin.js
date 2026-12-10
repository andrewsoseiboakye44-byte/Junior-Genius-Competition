/* ============================================================
   admin.js — Shared admin shell + helpers
   Used by all admin pages except login.html
   Depends on: config.js, utils.js
   ============================================================ */

async function requireAdmin() {
    // Prevent clickjacking by blocking embedded admin frames
    try {
        if (window.top !== window.self) {
            window.top.location = window.self.location;
            return null;
        }
    } catch {
        document.body.innerHTML = '';
        return null;
    }

    if (!sb) {
        location.href = 'login.html';
        return null;
    }

    const { data: { session }, error: sessErr } = await sb.auth.getSession();
    if (sessErr || !session) {
        location.href = 'login.html';
        return null;
    }

    // Validate JWT live against Supabase Auth server (prevents forged/revoked localStorage sessions)
    const { data: { user }, error: userErr } = await sb.auth.getUser();
    if (userErr || !user || user.id !== session.user.id) {
        await sb.auth.signOut().catch(() => {});
        location.href = 'login.html';
        return null;
    }

    const { data: admin, error: adminErr } = await sb.from('admins')
        .select('id,email,full_name')
        .eq('id', user.id)
        .maybeSingle();

    if (adminErr || !admin) {
        await sb.auth.signOut().catch(() => {});
        location.href = 'login.html';
        return null;
    }

    sb.auth.onAuthStateChange((event, nextSession) => {
        if (event === 'SIGNED_OUT' || !nextSession) {
            location.href = 'login.html';
        }
    });

    document.body.classList.remove('auth-checking');
    return { session, admin };
}

function renderShell(active, admin) {
    const sections = [
        {
            label: 'Overview',
            items: [
                { href: 'index.html', label: 'Dashboard', icon: 'speedometer2' },
            ],
        },
        {
            label: 'Operations',
            items: [
                { href: 'competitions.html', label: 'Competitions', icon: 'trophy' },
                { href: 'registrations.html', label: 'Registrations', icon: 'people', badgeId: 'navPendingBadge' },
            ],
        },
        {
            label: 'Messaging & System',
            items: [
                { href: 'broadcast.html', label: 'Broadcast SMS', icon: 'broadcast' },
                { href: 'sms-logs.html', label: 'SMS Logs', icon: 'chat-dots' },
                { href: 'settings.html', label: 'Settings', icon: 'gear' },
            ],
        },
    ];

    const allItems = sections.flatMap(s => s.items);
    const currentItem = allItems.find(n => n.href === active);
    const pageTitle = currentItem ? currentItem.label : 'Admin';
    const displayName = escapeHtml(admin.full_name || admin.email || 'Admin');
    const displayEmail = escapeHtml(admin.email || 'Administrator');
    const initial = escapeHtml((admin.full_name || admin.email || 'A').charAt(0).toUpperCase());

    const backdrop = document.createElement('div');
    backdrop.className = 'admin-backdrop';
    backdrop.id = 'sbBackdrop';
    document.body.prepend(backdrop);

    const sidebar = document.createElement('aside');
    sidebar.className = 'admin-sidebar';
    sidebar.id = 'sbSidebar';
    sidebar.innerHTML = `
    <div class="brand">
      <a href="index.html" class="brand-stack text-decoration-none" aria-label="Junior Genius Admin">
        <span class="brand-logo-wrap">
          <img src="../assets/img/logo.png" alt="Junior Genius Competition" class="brand-logo-sidebar">
        </span>
        <span class="brand-subtitle">Admin Portal</span>
      </a>
      <button type="button" class="btn-icon btn-ghost sm text-white d-lg-none" id="sidebarClose" aria-label="Close navigation">
        <i class="bi bi-x-lg"></i>
      </button>
    </div>
    <nav>
      ${sections.map(sec => `
        <div class="nav-section-label">${escapeHtml(sec.label)}</div>
        ${sec.items.map(n => `
          <a class="nav-item ${n.href === active ? 'active' : ''}" href="${n.href}">
            <i class="bi bi-${n.icon}"></i>
            <span>${n.label}</span>
            ${n.badgeId ? `<span class="nav-badge-count d-none" id="${n.badgeId}"></span>` : ''}
          </a>
        `).join('')}
      `).join('')}
      <div class="mt-auto pt-3" style="border-top:1px solid rgba(255,255,255,.1);">
        <a class="nav-item" href="../index.html" target="_blank" rel="noopener">
          <i class="bi bi-box-arrow-up-right"></i><span>View Public Site</span>
        </a>
        <a class="nav-item" href="#" id="logoutBtn">
          <i class="bi bi-box-arrow-right"></i><span>Sign Out</span>
        </a>
      </div>
    </nav>`;
    document.body.prepend(sidebar);

    if (!document.querySelector('.admin-main')) {
        const main = document.createElement('div');
        main.className = 'admin-main';
        while (document.body.lastChild && document.body.lastChild !== sidebar && document.body.lastChild !== backdrop) {
            main.prepend(document.body.lastChild);
        }
        document.body.appendChild(main);
    }

    const topbar = document.createElement('div');
    topbar.className = 'admin-topbar';
    topbar.innerHTML = `
    <div class="d-flex align-items-center gap-2">
      <button type="button" class="btn-icon btn-ghost d-lg-none" id="menuToggle" aria-label="Open navigation">
        <i class="bi bi-list fs-4"></i>
      </button>
      <div class="d-none d-lg-flex align-items-center gap-2 small">
        <span class="text-muted-sb">Junior Genius</span>
        <i class="bi bi-chevron-right text-muted-sb" style="font-size:.7rem;"></i>
        <span class="fw-bold" style="color:var(--sb-ink);">${escapeHtml(pageTitle)}</span>
      </div>
    </div>
    <div class="ms-auto d-flex align-items-center gap-3">
      <a href="../register.html" target="_blank" rel="noopener" class="btn btn-ghost btn-sm d-none d-md-inline-flex align-items-center gap-1">
        <i class="bi bi-box-arrow-up-right"></i> Registration Form
      </a>
      <div class="d-flex align-items-center gap-2 ps-2 border-start">
        <div class="text-end d-none d-sm-block">
          <div class="small fw-semibold lh-sm">${displayName}</div>
          <div class="text-muted-sb" style="font-size:.72rem;">${displayEmail}</div>
        </div>
        <div style="width:38px;height:38px;border-radius:50%;background:linear-gradient(135deg, var(--sb-purple), var(--sb-navy));
                    border:2px solid var(--sb-honey);display:flex;align-items:center;justify-content:center;
                    font-weight:800;color:var(--sb-white);font-size:.9rem;">
          ${initial}
        </div>
      </div>
    </div>`;
    const mainEl = document.querySelector('.admin-main');
    mainEl.prepend(topbar);
    renderSiteFooter({ root: '../', target: mainEl, adminMode: true });

    const closeSidebar = () => {
        sidebar.classList.remove('show');
        backdrop.classList.remove('show');
    };

    document.getElementById('logoutBtn').addEventListener('click', async (e) => {
        e.preventDefault();
        await sb.auth.signOut();
        location.href = 'login.html';
    });

    document.getElementById('menuToggle')?.addEventListener('click', () => {
        sidebar.classList.add('show');
        backdrop.classList.add('show');
    });
    document.getElementById('sidebarClose')?.addEventListener('click', closeSidebar);
    backdrop.addEventListener('click', closeSidebar);

    refreshPendingBadge();
}

async function refreshPendingBadge() {
    if (!sb) return;
    const badge = document.getElementById('navPendingBadge');
    if (!badge) return;
    const { count, error } = await sb.from('registrations')
        .select('*', { count: 'exact', head: true })
        .eq('status', 'pending_review');
    if (!error && count > 0) {
        badge.textContent = count > 99 ? '99+' : String(count);
        badge.classList.remove('d-none');
    } else {
        badge.classList.add('d-none');
    }
}

async function adminCall(fn, body) {
    const { data: { session } } = await sb.auth.getSession();
    if (!session) { location.href = 'login.html'; throw new Error('Not signed in'); }
    return callFunction(fn, body, session.access_token);
}

function statusBadge(s) {
    const meta = getRegistrationStatusMeta(s);
    const shortLabel = meta.label === 'Pending Review' ? 'Pending' : meta.label;
    return `<span class="${meta.badgeClass}">${shortLabel}</span>`;
}

function initialsFromName(name) {
    const parts = String(name || '?').trim().split(/\s+/).filter(Boolean);
    if (!parts.length) return '?';
    if (parts.length === 1) return parts[0].slice(0, 2).toUpperCase();
    return (parts[0][0] + parts[parts.length - 1][0]).toUpperCase();
}

// Strips characters that break PostgREST .or() filter syntax
function sanitizeSearchTerm(raw) {
    return String(raw || '').replace(/[,()*%]/g, ' ').trim();
}

// If search looks like a local Ghana phone fragment (0XX...), also return 233XX...
function phoneSearchVariants(clean) {
    const digits = clean.replace(/\D/g, '');
    const variants = [];
    if (digits.length >= 3) {
        if (digits.startsWith('0')) variants.push('233' + digits.slice(1));
        else if (!digits.startsWith('233')) variants.push('233' + digits);
    }
    return variants;
}

function isSchemaMissingError(err) {
    if (!err) return false;
    const code = String(err.code || '').toUpperCase();
    const msg = String(err.message || '').toLowerCase();
    return ['42703', '42P01', '42883', 'PGRST200', 'PGRST202', 'PGRST204', 'PGRST205'].includes(code)
        || msg.includes('does not exist')
        || msg.includes('schema cache');
}

function showSchemaUpgradeNotice(detail = '') {
    const host = document.querySelector('.admin-content');
    if (!host || document.getElementById('schemaUpgradeAlert')) return;
    const div = document.createElement('div');
    div.id = 'schemaUpgradeAlert';
    div.className = 'sb-alert sb-alert-warning mb-3';
    div.innerHTML = `
      <div class="fw-bold mb-1"><i class="bi bi-database-exclamation me-1"></i>Database Upgrade Required</div>
      <div class="small">
        Some database tables or columns (such as stages, grade links, or SMS RPCs) are not created in Supabase yet.
        Open <strong>Supabase Dashboard → SQL Editor</strong> and run <code>supabase/UPGRADE_DATABASE.sql</code> (or migrations <code>002</code> &amp; <code>003</code>) once, then refresh.
        ${detail ? `<div class="mt-1 text-muted-sb"><code>${escapeHtml(detail)}</code></div>` : ''}
      </div>`;
    const header = host.querySelector('.sb-page-banner, .admin-page-header, .admin-hero-banner');
    if (header) header.insertAdjacentElement('afterend', div);
    else host.prepend(div);
}
