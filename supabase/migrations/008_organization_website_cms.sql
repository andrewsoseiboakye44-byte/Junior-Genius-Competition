-- ============================================================================
-- 008_organization_website_cms.sql
-- Hybrid Organization Website CMS for Junior Genius Competition:
--   1. public.site_profile       — Editable About copy, mission/vision, awards,
--                                  location/hours, contacts, & social links.
--   2. public.competition_winners — Admin-managed Winners Hall of Fame (CRUD + photo).
--   3. public.site_gallery       — Admin-managed Event Gallery & Highlights.
--   4. public.get_public_past_competitions() — Safe non-PII past edition summary.
--   5. Storage bucket `site-media` for winner photos & event gallery images.
-- All public reads are fail-soft and never expose contestant/guardian PII.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Organization Website Profile & Copy (single-row id = 1)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.site_profile (
    id INTEGER PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    organization_tagline TEXT NOT NULL DEFAULT 'Celebrating young spellers, building confidence — one word at a time.',
    hero_eyebrow TEXT NOT NULL DEFAULT 'Junior Genius Organization',
    hero_announcement TEXT NULL,
    about_headline TEXT NOT NULL DEFAULT 'Nurturing Confident Young Scholars Across Ghana',
    about_story TEXT NOT NULL DEFAULT 'Junior Genius Competition was established to spark a lifelong love for literacy, vocabulary mastery, and poised public speaking among school-aged children. Through structured, stage-by-stage competitions, students gain confidence on stage while parents enjoy transparent communication and verifiable digital registration from Stage 1 to the Grand Finale.',
    mission_text TEXT NOT NULL DEFAULT 'To inspire excellence in spelling, comprehension, and public expression through fair, welcoming, stage-structured academic competitions for students across Ghana.',
    vision_text TEXT NOT NULL DEFAULT 'A generation of articulate, confident young learners across every community and school division who embrace reading and intellectual growth.',
    awards_summary TEXT NOT NULL DEFAULT 'Top performers receive merit trophies, academic scholarships or educational support packages, official certificates of excellence, books, and medals, with certificates of participation for qualifying contestants.',
    founded_year TEXT NOT NULL DEFAULT '2024',
    office_location TEXT NOT NULL DEFAULT 'Accra, Ghana (Serving Participating Schools Nationwide)',
    office_hours TEXT NOT NULL DEFAULT 'Monday – Saturday, 8:30 AM – 5:30 PM GMT',
    support_email TEXT NULL DEFAULT 'juniorgeniuscompetition@gmail.com',
    support_phones TEXT[] NOT NULL DEFAULT ARRAY['+233 547272733', '+233 55 677 5815'],
    whatsapp_number TEXT NULL DEFAULT '0547272733',
    social_links JSONB NOT NULL DEFAULT '{"facebook":"","instagram":"","tiktok":"","youtube":""}'::jsonb,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

DROP TRIGGER IF EXISTS trg_site_profile_updated_at ON public.site_profile;
CREATE TRIGGER trg_site_profile_updated_at
    BEFORE UPDATE ON public.site_profile
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.site_profile ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read site profile" ON public.site_profile;
CREATE POLICY "Public read site profile"
    ON public.site_profile FOR SELECT
    TO anon, authenticated
    USING (true);

DROP POLICY IF EXISTS "Admins manage site profile" ON public.site_profile;
CREATE POLICY "Admins manage site profile"
    ON public.site_profile FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

REVOKE ALL ON TABLE public.site_profile FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.site_profile TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.site_profile TO authenticated;
GRANT ALL ON TABLE public.site_profile TO service_role;

INSERT INTO public.site_profile (id)
VALUES (1)
ON CONFLICT (id) DO NOTHING;

-- ----------------------------------------------------------------------------
-- 2. Competition Winners / Hall of Fame
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.competition_winners (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    competition_id UUID NULL REFERENCES public.competitions(id) ON DELETE SET NULL,
    competition_name TEXT NOT NULL,
    edition_year INTEGER NOT NULL DEFAULT EXTRACT(YEAR FROM CURRENT_DATE)::INTEGER,
    winner_name TEXT NOT NULL,
    position_title TEXT NOT NULL DEFAULT '1st Place — Champion',
    grade_label TEXT NULL,
    school_name TEXT NULL,
    prize_awarded TEXT NULL,
    quote_or_note TEXT NULL,
    photo_url TEXT NULL,
    is_featured BOOLEAN NOT NULL DEFAULT true,
    sort_order INTEGER NOT NULL DEFAULT 100,
    is_published BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_competition_winners_public
    ON public.competition_winners (is_published, edition_year DESC, sort_order ASC, created_at DESC);

CREATE INDEX IF NOT EXISTS idx_competition_winners_featured
    ON public.competition_winners (is_published, is_featured, sort_order ASC);

DROP TRIGGER IF EXISTS trg_competition_winners_updated_at ON public.competition_winners;
CREATE TRIGGER trg_competition_winners_updated_at
    BEFORE UPDATE ON public.competition_winners
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.competition_winners ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read published winners" ON public.competition_winners;
CREATE POLICY "Public read published winners"
    ON public.competition_winners FOR SELECT
    TO anon, authenticated
    USING (is_published = true OR public.is_admin());

DROP POLICY IF EXISTS "Admins manage winners" ON public.competition_winners;
CREATE POLICY "Admins manage winners"
    ON public.competition_winners FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

REVOKE ALL ON TABLE public.competition_winners FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.competition_winners TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.competition_winners TO authenticated;
GRANT ALL ON TABLE public.competition_winners TO service_role;

-- ----------------------------------------------------------------------------
-- 3. Event Gallery & Organization Highlights
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.site_gallery (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    title TEXT NOT NULL,
    caption TEXT NULL,
    category TEXT NOT NULL DEFAULT 'Competition Day',
    event_date DATE NULL,
    image_url TEXT NOT NULL,
    sort_order INTEGER NOT NULL DEFAULT 100,
    is_published BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_site_gallery_public
    ON public.site_gallery (is_published, sort_order ASC, created_at DESC);

DROP TRIGGER IF EXISTS trg_site_gallery_updated_at ON public.site_gallery;
CREATE TRIGGER trg_site_gallery_updated_at
    BEFORE UPDATE ON public.site_gallery
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.site_gallery ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Public read published gallery" ON public.site_gallery;
CREATE POLICY "Public read published gallery"
    ON public.site_gallery FOR SELECT
    TO anon, authenticated
    USING (is_published = true OR public.is_admin());

DROP POLICY IF EXISTS "Admins manage gallery" ON public.site_gallery;
CREATE POLICY "Admins manage gallery"
    ON public.site_gallery FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

REVOKE ALL ON TABLE public.site_gallery FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.site_gallery TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.site_gallery TO authenticated;
GRANT ALL ON TABLE public.site_gallery TO service_role;

-- ----------------------------------------------------------------------------
-- 4. Safe Non-PII Past Competitions Reader (for Competitions Showcase)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_public_past_competitions(p_limit INTEGER DEFAULT 12)
RETURNS TABLE (
    id UUID,
    name TEXT,
    description TEXT,
    event_date DATE,
    venue TEXT,
    flyer_url TEXT,
    eligibility_mode TEXT,
    eligible_grades TEXT[],
    has_stages BOOLEAN
)
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = public, pg_temp
AS $$
    SELECT
        c.id,
        c.name,
        c.description,
        c.event_date,
        c.venue,
        c.flyer_url,
        c.eligibility_mode,
        c.eligible_grades,
        c.has_stages
    FROM public.competitions c
    WHERE c.is_active = false
    ORDER BY c.event_date DESC NULLS LAST, c.created_at DESC
    LIMIT LEAST(GREATEST(COALESCE(p_limit, 12), 1), 30);
$$;

REVOKE ALL ON FUNCTION public.get_public_past_competitions(INTEGER) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_public_past_competitions(INTEGER) TO anon, authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 5. Storage Bucket & Policies for Winner Photos & Event Gallery Images
-- ----------------------------------------------------------------------------
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'site-media',
    'site-media',
    true,
    5242880,
    ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
ON CONFLICT (id) DO UPDATE SET
    public = true,
    file_size_limit = 5242880,
    allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp', 'image/gif'];

DO $$
BEGIN
    DROP POLICY IF EXISTS "Public read site media" ON storage.objects;
    CREATE POLICY "Public read site media"
        ON storage.objects FOR SELECT
        TO anon, authenticated
        USING (bucket_id = 'site-media');

    DROP POLICY IF EXISTS "Admins manage site media" ON storage.objects;
    CREATE POLICY "Admins manage site media"
        ON storage.objects FOR ALL
        TO authenticated
        USING (bucket_id = 'site-media' AND public.is_admin())
        WITH CHECK (bucket_id = 'site-media' AND public.is_admin());
EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'Skipped site-media storage.objects policies due to table ownership; configure policies in Supabase Storage UI.';
END $$;

NOTIFY pgrst, 'reload schema';
