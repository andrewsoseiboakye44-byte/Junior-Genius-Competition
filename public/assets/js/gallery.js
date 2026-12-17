/* ============================================================
   gallery.js — Winners Hall of Fame & Event Gallery (gallery.html)
   Depends on: config.js, utils.js, org.js
   ============================================================ */

renderPublicNav('gallery.html');
renderSiteFooter();

let allWinners = [];
let allGallery = [];
let selectedYear = 'all';
let selectedCategory = 'all';

function renderWinnersList() {
    const loadingEl = document.getElementById('winnersLoading');
    const gridEl = document.getElementById('winnersGrid');
    const emptyEl = document.getElementById('winnersEmpty');
    const filtersEl = document.getElementById('winnerYearFilters');

    loadingEl?.classList.add('d-none');

    if (!allWinners.length) {
        gridEl?.classList.add('d-none');
        filtersEl?.classList.add('d-none');
        emptyEl?.classList.remove('d-none');
        return;
    }

    const years = [...new Set(allWinners.map(w => String(w.edition_year)).filter(Boolean))]
        .sort((a, b) => Number(b) - Number(a));

    if (years.length > 1 && filtersEl) {
        filtersEl.classList.remove('d-none');
        filtersEl.innerHTML = [
            `<button type="button" class="org-filter-pill ${selectedYear === 'all' ? 'active' : ''}" data-year="all">All Editions</button>`,
            ...years.map(yr => `<button type="button" class="org-filter-pill ${selectedYear === yr ? 'active' : ''}" data-year="${escapeHtml(yr)}">${escapeHtml(yr)}</button>`),
        ].join('');

        filtersEl.querySelectorAll('button[data-year]').forEach(btn => {
            btn.addEventListener('click', () => {
                selectedYear = btn.dataset.year;
                renderWinnersList();
            });
        });
    } else if (filtersEl) {
        filtersEl.classList.add('d-none');
    }

    const filtered = selectedYear === 'all'
        ? allWinners
        : allWinners.filter(w => String(w.edition_year) === selectedYear);

    if (!filtered.length) {
        gridEl?.classList.add('d-none');
        emptyEl?.classList.remove('d-none');
        return;
    }

    emptyEl?.classList.add('d-none');
    gridEl.innerHTML = filtered.map(w => `<div class="col-md-6 col-lg-4">${renderWinnerCard(w)}</div>`).join('');
    gridEl.classList.remove('d-none');
}

function renderGalleryList(lightboxModal) {
    const loadingEl = document.getElementById('galleryLoading');
    const gridEl = document.getElementById('galleryGrid');
    const emptyEl = document.getElementById('galleryEmpty');
    const filtersEl = document.getElementById('galleryCatFilters');

    loadingEl?.classList.add('d-none');

    if (!allGallery.length) {
        gridEl?.classList.add('d-none');
        filtersEl?.classList.add('d-none');
        emptyEl?.classList.remove('d-none');
        return;
    }

    const cats = [...new Set(allGallery.map(g => String(g.category || '').trim()).filter(Boolean))];
    if (cats.length > 1 && filtersEl) {
        filtersEl.classList.remove('d-none');
        filtersEl.innerHTML = [
            `<button type="button" class="org-filter-pill ${selectedCategory === 'all' ? 'active' : ''}" data-cat="all">All Photos</button>`,
            ...cats.map(cat => `<button type="button" class="org-filter-pill ${selectedCategory === cat ? 'active' : ''}" data-cat="${escapeHtml(cat)}">${escapeHtml(cat)}</button>`),
        ].join('');

        filtersEl.querySelectorAll('button[data-cat]').forEach(btn => {
            btn.addEventListener('click', () => {
                selectedCategory = btn.dataset.cat;
                renderGalleryList(lightboxModal);
            });
        });
    } else if (filtersEl) {
        filtersEl.classList.add('d-none');
    }

    const filtered = selectedCategory === 'all'
        ? allGallery
        : allGallery.filter(g => String(g.category || '').trim() === selectedCategory);

    if (!filtered.length) {
        gridEl?.classList.add('d-none');
        emptyEl?.classList.remove('d-none');
        return;
    }

    emptyEl?.classList.add('d-none');
    gridEl.innerHTML = filtered.map(item => `<div class="col-md-6 col-lg-4">${renderGalleryCard(item)}</div>`).join('');
    gridEl.classList.remove('d-none');

    if (lightboxModal) {
        gridEl.querySelectorAll('button[data-gallery-view]').forEach(btn => {
            btn.addEventListener('click', () => {
                document.getElementById('lightboxTitle').textContent = btn.dataset.galleryTitle || 'Event Highlight';
                document.getElementById('lightboxImg').src = btn.dataset.galleryView;
                document.getElementById('lightboxCaption').textContent = btn.dataset.galleryCaption || '';
                lightboxModal.show();
            });
        });
    }
}

(async function init() {
    const modalEl = document.getElementById('galleryLightboxModal');
    const lightboxModal = (modalEl && window.bootstrap?.Modal) ? new bootstrap.Modal(modalEl) : null;

    const [winners, gallery] = await Promise.all([
        fetchPublishedWinners({ limit: 48 }),
        fetchPublishedGallery({ limit: 48 }),
    ]);

    allWinners = winners;
    allGallery = gallery;

    renderWinnersList();
    renderGalleryList(lightboxModal);
})();
