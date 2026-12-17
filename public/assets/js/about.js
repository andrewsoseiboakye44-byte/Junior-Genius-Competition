/* ============================================================
   about.js — Organization About page (about.html)
   Renders built-in defaults immediately, then overlays any
   admin-edited values saved in public.site_profile.
   ============================================================ */

renderPublicNav('about.html');
renderSiteFooter();

function applyAboutProfile() {
    const site = getSiteConfig();

    const setText = (id, val) => {
        const el = document.getElementById(id);
        if (el && val) el.textContent = val;
    };

    setText('aboutTagline', site.tagline);
    setText('aboutHeadline', site.aboutHeadline);
    setText('aboutStory', site.aboutStory);
    setText('aboutMissionText', site.missionText);
    setText('aboutVisionText', site.visionText);
    setText('aboutAwardsText', site.awardsSummary);
    setText('aboutFoundedYear', site.foundedYear);
    setText('aboutOfficeLocation', site.officeLocation);
}

(async function init() {
    applyAboutProfile();
    await fetchSiteProfile();
    applyAboutProfile();
})();
