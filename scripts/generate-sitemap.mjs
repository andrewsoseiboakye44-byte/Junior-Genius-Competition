/* ============================================================
   generate-sitemap.mjs — Build-time sitemap generator
   Runs on Vercel before deploy. Reads the Supabase config from
   public/assets/js/config.js, asks the REST API for the active
   competition, and writes public/sitemap.xml with a real lastmod.

   Fail-soft: if Supabase is unreachable, the sitemap is still
   written using the build date so the deploy never breaks.

   Usage: node scripts/generate-sitemap.mjs
   ============================================================ */

import { readFile, writeFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const CONFIG_PATH = path.join(ROOT, 'public/assets/js/config.js');
const OUTPUT_PATH = path.join(ROOT, 'public/sitemap.xml');
const SITE_URL = (process.env.SITE_URL || 'https://juniorgeniuscompetition.com').replace(/\/+$/, '');

const PAGES = [
    { path: '/', changefreq: 'weekly', priority: '1.0' },
    { path: '/about.html', changefreq: 'monthly', priority: '0.8' },
    { path: '/competitions.html', changefreq: 'weekly', priority: '0.9' },
    { path: '/gallery.html', changefreq: 'weekly', priority: '0.8' },
    { path: '/register.html', changefreq: 'weekly', priority: '0.9' },
    { path: '/lookup.html', changefreq: 'monthly', priority: '0.7' },
    { path: '/contact.html', changefreq: 'monthly', priority: '0.7' },
];

const today = new Date().toISOString().slice(0, 10);

function readConfigValue(source, name) {
    const match = source.match(new RegExp(`const\\s+${name}\\s*=\\s*['"]([^'"]+)['"]`));
    return match ? match[1] : '';
}

function toDate(value) {
    if (!value) return '';
    const d = new Date(value);
    if (Number.isNaN(d.getTime())) return '';
    const iso = d.toISOString().slice(0, 10);
    // Google ignores lastmod values in the future; never emit one.
    return iso > today ? today : iso;
}

async function fetchActiveCompetition(url, key) {
    const endpoint = `${url}/rest/v1/competitions` +
        '?select=id,created_at,updated_at,is_active' +
        '&is_active=eq.true&order=created_at.desc&limit=1';

    const res = await fetch(endpoint, {
        headers: {
            apikey: key,
            Authorization: `Bearer ${key}`,
            Accept: 'application/json',
        },
        signal: AbortSignal.timeout(10000),
    });

    if (!res.ok) throw new Error(`Supabase responded ${res.status}`);
    const rows = await res.json();
    return Array.isArray(rows) && rows.length ? rows[0] : null;
}

function buildXml(homeLastmod) {
    const urls = PAGES.map((page) => {
        const lastmod = page.path === '/' ? homeLastmod : today;
        return [
            '    <url>',
            `        <loc>${SITE_URL}${page.path}</loc>`,
            `        <lastmod>${lastmod}</lastmod>`,
            `        <changefreq>${page.changefreq}</changefreq>`,
            `        <priority>${page.priority}</priority>`,
            '    </url>',
        ].join('\n');
    }).join('\n');

    return `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${urls}\n</urlset>\n`;
}

async function main() {
    let homeLastmod = today;

    try {
        const config = await readFile(CONFIG_PATH, 'utf8');
        const supabaseUrl = readConfigValue(config, 'SUPABASE_URL').replace(/\/+$/, '');
        const supabaseKey = readConfigValue(config, 'SUPABASE_ANON_KEY');

        if (!supabaseUrl || !supabaseKey) {
            console.warn('[sitemap] Supabase config missing, using build date.');
        } else {
            const comp = await fetchActiveCompetition(supabaseUrl, supabaseKey);
            if (!comp) {
                console.warn('[sitemap] No active competition, using build date.');
            } else {
                const stamps = [comp.updated_at, comp.created_at]
                    .map(toDate)
                    .filter(Boolean)
                    .sort();
                homeLastmod = stamps[stamps.length - 1] || today;
                console.log(`[sitemap] Active competition "${comp.id}" → lastmod ${homeLastmod}`);
            }
        }
    } catch (err) {
        console.warn(`[sitemap] Lookup failed (${err.message}), using build date.`);
    }

    await writeFile(OUTPUT_PATH, buildXml(homeLastmod), 'utf8');
    console.log(`[sitemap] Wrote ${OUTPUT_PATH} (${PAGES.length} URLs, home lastmod ${homeLastmod})`);
}

main().catch((err) => {
    console.error('[sitemap] Unexpected failure:', err);
    process.exitCode = 0; // never block a deploy over the sitemap
});
