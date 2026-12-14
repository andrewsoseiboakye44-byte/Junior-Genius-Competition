/* ============================================================
   config.js — Supabase & Site Configuration
   ============================================================ */

const SUPABASE_URL = 'https://kiwfdxrgxhasdaaucwow.supabase.co';
const SUPABASE_ANON_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imtpd2ZkeHJneGhhc2RhYXVjd293Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTY3MzU1NTcsImV4cCI6MjExMjMxMTU1N30.Y0jJ_7Xrn4MZleVDhmLHUVWsrLjDUtWKvQQ-mPzf-vM';

const SITE_INFO = {
    brandName: 'Junior Genius Competition',
    tagline: 'Celebrating young spellers, building confidence — one word at a time.',
    supportEmail: 'juniorgeniuscompetition@gmail.com',
    supportPhone: '+233 54 727 7233 / +233 55 677 5815',
    supportPhones: ['+233 54 727 7233', '+233 55 677 5815'],
    momoNumber: '0591380741',
    momoAccountName: 'E. DARKO 77 ENTERPRISE',
    paymentWhatsApp: '+233 54 727 7233',
};

function isSupabaseConfigured() {
    return /^https?:\/\//i.test(SUPABASE_URL) &&
        !SUPABASE_URL.includes('YOUR_SUPABASE_URL') &&
        Boolean(SUPABASE_ANON_KEY) &&
        !SUPABASE_ANON_KEY.includes('YOUR_SUPABASE_ANON_KEY');
}

// Create the shared Supabase client safely
const sb = (isSupabaseConfigured() && window.supabase?.createClient)
    ? window.supabase.createClient(SUPABASE_URL, SUPABASE_ANON_KEY)
    : null;

// Base URL for all Edge Functions
const FN_URL = `${SUPABASE_URL.replace(/\/+$/, '')}/functions/v1`;
