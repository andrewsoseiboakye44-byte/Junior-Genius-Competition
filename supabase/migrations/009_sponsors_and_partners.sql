-- ============================================================================
-- 009_sponsors_and_partners.sql
-- Advertising Partners & Sponsors Showcase on Homepage (before footer):
--   1. public.site_sponsors — Admin-managed sponsor names, logos, tiers,
--                             optional advertising notes, and promo links.
--   2. Reuses `site-media` bucket (folder: sponsors/) created in 008.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.site_sponsors (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL,
    tier TEXT NOT NULL DEFAULT 'Official Sponsor',
    tagline TEXT NULL,
    logo_url TEXT NULL,
    website_url TEXT NULL,
    sort_order INTEGER NOT NULL DEFAULT 100,
    is_published BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_site_sponsors_public
    ON public.site_sponsors (is_published, sort_order ASC, created_at DESC);

DROP TRIGGER IF EXISTS trg_site_sponsors_updated_at ON public.site_sponsors;
CREATE TRIGGER trg_site_sponsors_updated_at
    BEFORE UPDATE ON public.site_sponsors
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.site_sponsors ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read published sponsors" ON public.site_sponsors;
CREATE POLICY "Public read published sponsors"
    ON public.site_sponsors FOR SELECT
    TO anon, authenticated
    USING (is_published = true OR public.is_admin());

DROP POLICY IF EXISTS "Admins manage sponsors" ON public.site_sponsors;
CREATE POLICY "Admins manage sponsors"
    ON public.site_sponsors FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

REVOKE ALL ON TABLE public.site_sponsors FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.site_sponsors TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.site_sponsors TO authenticated;
GRANT ALL ON TABLE public.site_sponsors TO service_role;

NOTIFY pgrst, 'reload schema';
