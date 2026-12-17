/* ============================================================
   contact.js — Organization Contact & Partnerships (contact.html)
   Supports direct WhatsApp & Email contact + structured inquiry
   sending via both WhatsApp and Email.
   Depends on: config.js, utils.js
   ============================================================ */

renderPublicNav('contact.html');
renderSiteFooter();

let lastComposedMessage = '';

function renderContactDetails() {
    const site = getSiteConfig();
    const list = document.getElementById('contactChannelsList');
    if (!list) return;

    const telHref = phone => String(phone || '').replace(/[^\d+]/g, '');
    const waNumber = site.paymentWhatsApp;
    const waLink = waNumber
        ? whatsappHref(waNumber, `Hello ${site.brandName || 'Junior Genius'}, I would like to make an inquiry.`)
        : '';

    const blocks = [];

    if (waNumber) {
        blocks.push(`
          <div class="contact-channel">
            <span class="org-icon-box org-icon-emerald m-0 flex-shrink-0"><i class="bi bi-whatsapp"></i></span>
            <div class="min-w-0">
              <small>WhatsApp Support &amp; Payment Screenshots</small>
              <strong>${escapeHtml(waNumber)}</strong>
              <a href="${escapeHtml(waLink)}" target="_blank" rel="noopener" class="btn btn-whatsapp btn-sm mt-2">
                <i class="bi bi-whatsapp me-1"></i>Chat on WhatsApp
              </a>
            </div>
          </div>`);
    }

    if (site.supportPhones.length) {
        blocks.push(`
          <div class="contact-channel">
            <span class="org-icon-box org-icon-purple m-0 flex-shrink-0"><i class="bi bi-telephone-fill"></i></span>
            <div class="min-w-0">
              <small>Call Lines</small>
              ${site.supportPhones.map(p => `
                <div><a class="fw-bold text-decoration-none" href="tel:${escapeHtml(telHref(p))}">${escapeHtml(p)}</a></div>
              `).join('')}
            </div>
          </div>`);
    }

    if (site.supportEmail) {
        blocks.push(`
          <div class="contact-channel">
            <span class="org-icon-box org-icon-sky m-0 flex-shrink-0"><i class="bi bi-envelope-fill"></i></span>
            <div class="min-w-0" style="overflow-wrap:anywhere;">
              <small>Official Email</small>
              <a class="fw-bold text-decoration-none" href="mailto:${escapeHtml(site.supportEmail)}">${escapeHtml(site.supportEmail)}</a>
            </div>
          </div>`);
    }

    blocks.push(`
      <div class="contact-channel">
        <span class="org-icon-box org-icon-honey m-0 flex-shrink-0"><i class="bi bi-geo-alt-fill"></i></span>
        <div class="min-w-0">
          <small>Location &amp; Hours</small>
          <strong>${escapeHtml(site.officeLocation)}</strong>
          <small class="mt-1">${escapeHtml(site.officeHours)}</small>
        </div>
      </div>`);

    list.innerHTML = blocks.join('');

    const socialWrap = document.getElementById('contactSocialWrap');
    const socialLinksEl = document.getElementById('contactSocialLinks');
    if (socialWrap && socialLinksEl) {
        const socials = [
            { key: 'facebook', label: 'Facebook', icon: 'bi-facebook' },
            { key: 'instagram', label: 'Instagram', icon: 'bi-instagram' },
            { key: 'tiktok', label: 'TikTok', icon: 'bi-tiktok' },
            { key: 'youtube', label: 'YouTube', icon: 'bi-youtube' },
        ];
        const items = socials
            .map(s => {
                const url = site.socialLinks?.[s.key];
                return url
                    ? `<a href="${escapeHtml(url)}" target="_blank" rel="noopener noreferrer" class="btn btn-outline-navy btn-sm">
                         <i class="bi ${s.icon} me-1"></i>${s.label}
                       </a>`
                    : '';
            })
            .filter(Boolean)
            .join('');
        socialLinksEl.innerHTML = items;
        socialWrap.classList.toggle('d-none', !items);
    }
}

function validateAndBuildInquiry() {
    const errEl = document.getElementById('contactFormErr');
    const form = document.getElementById('contactForm');
    errEl.classList.add('d-none');
    form.querySelectorAll('.is-invalid').forEach(el => el.classList.remove('is-invalid'));

    const topicEl = document.getElementById('inqTopic');
    const nameEl = document.getElementById('inqName');
    const phoneEl = document.getElementById('inqPhone');
    const orgEl = document.getElementById('inqOrg');
    const msgEl = document.getElementById('inqMessage');

    const topic = String(topicEl.value || '').trim();
    const name = String(nameEl.value || '').trim();
    const phone = String(phoneEl.value || '').trim();
    const org = String(orgEl.value || '').trim();
    const message = String(msgEl.value || '').trim();

    if (!name) nameEl.classList.add('is-invalid');
    if (!phone) phoneEl.classList.add('is-invalid');
    if (!message) msgEl.classList.add('is-invalid');

    if (!name || !phone || !message) {
        errEl.textContent = 'Please enter your full name, phone number, and message.';
        errEl.classList.remove('d-none');
        form.querySelector('.is-invalid')?.focus();
        return null;
    }

    const site = getSiteConfig();
    const lines = [
        `Hello ${site.brandName || 'Junior Genius Competition'},`,
        '',
        `Topic: ${topic}`,
        `Name: ${name}`,
        `Phone: ${phone}`,
        org ? `School / Organization: ${org}` : '',
        '',
        message,
    ].filter((line, i, arr) => !(line === '' && arr[i - 1] === ''));

    const fullBody = lines.join('\n');
    lastComposedMessage = fullBody;
    return { topic, fullBody, site };
}

function showPreparedNote(text) {
    const box = document.getElementById('contactSuccessNote');
    const label = document.getElementById('contactSuccessText');
    if (label) label.textContent = text;
    box?.classList.remove('d-none');
}

(async function init() {
    renderContactDetails();

    document.getElementById('contactForm')?.addEventListener('input', (e) => {
        e.target.classList?.remove('is-invalid');
    });

    document.getElementById('sendWhatsAppBtn')?.addEventListener('click', () => {
        const built = validateAndBuildInquiry();
        if (!built) return;
        const wa = built.site.paymentWhatsApp;
        if (!wa) {
            showToast('WhatsApp contact number is not configured.', 'warning');
            return;
        }
        window.open(whatsappHref(wa, built.fullBody), '_blank', 'noopener');
        showPreparedNote('Opened WhatsApp with your inquiry. You can also copy the message if needed.');
    });

    document.getElementById('sendEmailBtn')?.addEventListener('click', () => {
        const built = validateAndBuildInquiry();
        if (!built) return;
        const email = built.site.supportEmail;
        if (!email) {
            showToast('Support email address is not configured.', 'warning');
            return;
        }
        const subject = `[${built.site.brandName || 'Junior Genius'}] ${built.topic}`;
        const href = `mailto:${encodeURIComponent(email)}?subject=${encodeURIComponent(subject)}&body=${encodeURIComponent(built.fullBody)}`;
        window.location.href = href;
        showPreparedNote(`Email draft opened for ${email}. Use Copy Message below if using webmail.`);
    });

    document.getElementById('copyInqBtn')?.addEventListener('click', () => {
        if (lastComposedMessage) copyText(lastComposedMessage, 'Inquiry message copied');
    });

    await fetchSiteProfile();
    renderContactDetails();
})();
