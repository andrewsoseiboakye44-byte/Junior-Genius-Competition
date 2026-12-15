# Junior Genius Competition

Registration portal and admin dashboard for the Junior Genius spelling bee competition, powered by static HTML/CSS/JS, Supabase (PostgreSQL, Auth, Row-Level Security, Edge Functions), and mNotify SMS.

## Project Structure

```
junior-genius-competition/
├── README.md
├── public/
│   ├── index.html                  # Public landing page & live competition details
│   ├── register.html               # 2-step eligibility check & contestant registration
│   ├── success.html                # Registration summary & PDF slip download
│   ├── lookup.html                 # Public registration status & slip lookup
│   ├── robots.txt                  # Crawler rules (admin blocked, sitemap referenced)
│   ├── sitemap.xml                 # Public URL list for search engines
│   ├── assets/
│   │   ├── css/
│   │   │   ├── theme.css           # Shared design tokens, cards, buttons, tables, alerts
│   │   │   ├── home.css            # Landing page hero, features, FAQ accordion
│   │   │   ├── register.css        # Step indicator & registration form styles
│   │   │   ├── success.css         # Confirmation badge & summary grid
│   │   │   └── lookup.css          # Lookup card & input formatting
│   │   └── js/
│   │       ├── config.js           # Supabase URL & anon key configuration
│   │       ├── utils.js            # Phone/date helpers, Edge Function caller, PDF generator
│   │       ├── home.js
│   │       ├── register.js
│   │       ├── success.js
│   │       └── lookup.js
│   └── admin/
│       ├── login.html
│       ├── index.html              # Dashboard KPIs & active competition summary
│       ├── competitions.html       # Create & edit competitions and eligibility rules
│       ├── registrations.html      # Filter, inspect, approve/reject, bulk review
│       ├── broadcast.html          # Bulk SMS reminders by competition & audience
│       ├── sms-logs.html           # Delivery status & error audit trail
│       ├── settings.html           # mNotify credentials & SMS template management
│       └── assets/
│           ├── css/
│           │   ├── admin.css
│           │   └── login.css
│           └── js/
│               └── admin.js
├── scripts/
│   └── generate-sitemap.mjs        # Build-time sitemap generator (Vercel build)
└── supabase/
    ├── migrations/
    │   └── 001_initial.sql         # Tables, sequences, triggers, RLS policies, seeds
    └── functions/
        ├── _shared/
        │   ├── cors.ts
        │   └── sms.ts
        ├── submit-registration/index.ts
        ├── verify-reg/index.ts
        ├── review-registration/index.ts
        ├── bulk-review/index.ts
        ├── send-bulk-sms/index.ts
        ├── test-sms/index.ts
        └── admin-settings/index.ts
```

## Setup

### 1. Database Migration
Run `supabase/UPGRADE_DATABASE.sql` once in **Supabase Dashboard → SQL Editor** (safe on both fresh and existing databases — creates all tables including `competition_stages`, policies, SMS extensions/RPCs, and reloads the schema cache), **or** run the numbered migrations in order via `supabase db push`:
1. `supabase/migrations/001_initial.sql` (base schema, RLS policies, grade/template seeds, flyer storage)
2. `supabase/migrations/002_eligibility_and_sms_fix.sql` (manual eligibility columns & database-native mNotify SMS RPCs)
3. `supabase/migrations/003_stages_eligibility_and_grades.sql` (strict unguessable Registration IDs, separated Grade/Age eligibility modes, multi-stage competitions, qualification advancement, and per-grade stats)
4. `supabase/migrations/004_approval_download_restriction.sql` (short approval SMS with registration form download/print instructions)
5. `supabase/migrations/005_bulk_sms_guardian_first_name.sql` (guardian first-name personalization for bulk/qualification SMS and qualified-next-stage broadcast audience)
6. `supabase/migrations/006_registration_dob_required.sql` (require date of birth for all Stage 1 registrations, including grade-only eligibility)

### 2. Create First Admin User
1. Create a user in **Supabase Dashboard → Authentication → Users**.
2. Grant admin access in SQL:
   ```sql
   INSERT INTO public.admins (id, email, full_name)
   VALUES ('<AUTH_USER_UUID>', 'admin@example.com', 'Competition Admin');
   ```

### 3. Deploy Edge Functions
Deploy all functions in `supabase/functions/`:
- `submit-registration` (public)
- `verify-reg` (public)
- `review-registration` (admin JWT verified)
- `bulk-review` (admin JWT verified)
- `send-bulk-sms` (admin JWT verified)
- `test-sms` (admin JWT verified)
- `admin-settings` (admin JWT verified)

### 4. Configure Frontend
Edit `public/assets/js/config.js` and set `SUPABASE_URL` and `SUPABASE_ANON_KEY`.

### 5. Configure SMS & Competition
1. Sign in at `public/admin/login.html`.
2. Open **Settings** to configure your mNotify Sender ID, API key, and SMS templates, then test delivery with **Send Test SMS**.
3. Open **Competitions** to create and activate your first competition.

## SEO & Sitemap

`public/sitemap.xml` lists the public pages and `public/robots.txt` references it while blocking `/admin/`.

On Vercel the sitemap is regenerated during the build (`node scripts/generate-sitemap.mjs`): it reads `config.js`, queries the active competition, and stamps the homepage `lastmod` from `updated_at`/`created_at` (never a future date). The committed `sitemap.xml` is the fallback used for local/XAMPP previews, and it is rewritten automatically.

To point a preview or custom domain at the correct URLs, set the `SITE_URL` environment variable in Vercel, e.g. `https://juniorgeniuscompetition.com`.

After deploying, submit `https://juniorgeniuscompetition.com/sitemap.xml` in Google Search Console (and Bing Webmaster Tools).
