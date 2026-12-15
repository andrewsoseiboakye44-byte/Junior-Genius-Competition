-- ============================================================================
-- 001_initial.sql — Junior Genius Competition Database Schema & RLS
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ----------------------------------------------------------------------------
-- Helper: updated_at trigger
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$;

-- ----------------------------------------------------------------------------
-- 1. Admins (linked to Supabase Auth users)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.admins (
    id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    email TEXT NOT NULL UNIQUE,
    full_name TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Security-definer helper so RLS policies never recurse on admins
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.admins WHERE id = auth.uid()
    );
$$;

-- ----------------------------------------------------------------------------
-- 2. Grade Levels
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.grade_levels (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    label TEXT NOT NULL UNIQUE,
    sort_order INTEGER NOT NULL,
    is_active BOOLEAN NOT NULL DEFAULT true,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_grade_levels_active_sort
    ON public.grade_levels (is_active, sort_order);

-- ----------------------------------------------------------------------------
-- 3. Competitions
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.competitions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name TEXT NOT NULL,
    description TEXT,
    registration_opens_at TIMESTAMPTZ NOT NULL,
    registration_closes_at TIMESTAMPTZ NOT NULL,
    event_date DATE NOT NULL,
    venue TEXT,
    fee_amount NUMERIC(10, 2) NOT NULL DEFAULT 0 CHECK (fee_amount >= 0),
    fee_note TEXT,
    flyer_url TEXT,
    min_age INTEGER CHECK (min_age IS NULL OR min_age >= 0),
    max_age INTEGER CHECK (max_age IS NULL OR max_age >= 0),
    min_grade_id UUID REFERENCES public.grade_levels(id) ON DELETE SET NULL,
    max_grade_id UUID REFERENCES public.grade_levels(id) ON DELETE SET NULL,
    eligible_grades TEXT[],
    eligibility_note TEXT,
    is_active BOOLEAN NOT NULL DEFAULT false,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT chk_registration_window CHECK (registration_closes_at > registration_opens_at),
    CONSTRAINT chk_age_range CHECK (min_age IS NULL OR max_age IS NULL OR min_age <= max_age)
);

CREATE INDEX IF NOT EXISTS idx_competitions_active_created
    ON public.competitions (is_active, created_at DESC);

DROP TRIGGER IF EXISTS trg_competitions_updated_at ON public.competitions;
CREATE TRIGGER trg_competitions_updated_at
    BEFORE UPDATE ON public.competitions
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ----------------------------------------------------------------------------
-- 4. Atomic Registration Number Counters & Function
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.reg_counters (
    year INTEGER PRIMARY KEY,
    last_seq INTEGER NOT NULL DEFAULT 0
);

CREATE OR REPLACE FUNCTION public.next_reg_number(p_year INTEGER)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_seq INTEGER;
BEGIN
    INSERT INTO public.reg_counters (year, last_seq)
    VALUES (p_year, 1)
    ON CONFLICT (year) DO UPDATE
        SET last_seq = public.reg_counters.last_seq + 1
    RETURNING last_seq INTO v_seq;

    RETURN 'JG' || p_year::TEXT || '-' || lpad(v_seq::TEXT, 4, '0');
END;
$$;

REVOKE ALL ON FUNCTION public.next_reg_number(INTEGER) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.next_reg_number(INTEGER) TO service_role;

-- ----------------------------------------------------------------------------
-- 5. Registrations
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.registrations (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    reg_number TEXT NOT NULL UNIQUE,
    competition_id UUID NOT NULL REFERENCES public.competitions(id) ON DELETE RESTRICT,
    contestant_name TEXT NOT NULL,
    dob DATE NOT NULL,
    gender TEXT CHECK (gender IS NULL OR gender IN ('Male', 'Female')),
    grade_id UUID REFERENCES public.grade_levels(id) ON DELETE SET NULL,
    grade_label TEXT,
    school_name TEXT,
    guardian_name TEXT NOT NULL,
    guardian_phone TEXT NOT NULL,
    guardian_email TEXT,
    address TEXT,
    status TEXT NOT NULL DEFAULT 'pending_review'
        CHECK (status IN ('pending_review', 'approved', 'rejected')),
    review_notes TEXT,
    reviewed_by UUID REFERENCES public.admins(id) ON DELETE SET NULL,
    reviewed_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_registrations_comp_status
    ON public.registrations (competition_id, status);
CREATE INDEX IF NOT EXISTS idx_registrations_phone
    ON public.registrations (guardian_phone);
CREATE INDEX IF NOT EXISTS idx_registrations_created
    ON public.registrations (created_at DESC);

-- Prevent accidental duplicate non-rejected registrations for the same child
CREATE UNIQUE INDEX IF NOT EXISTS idx_registrations_unique_child
    ON public.registrations (competition_id, lower(trim(contestant_name)), dob, guardian_phone)
    WHERE status <> 'rejected';

DROP TRIGGER IF EXISTS trg_registrations_updated_at ON public.registrations;
CREATE TRIGGER trg_registrations_updated_at
    BEFORE UPDATE ON public.registrations
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ----------------------------------------------------------------------------
-- 6. SMS Settings (single row, Edge Functions only)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.sms_settings (
    id INTEGER PRIMARY KEY DEFAULT 1 CHECK (id = 1),
    provider TEXT NOT NULL DEFAULT 'mnotify',
    sender_id TEXT NOT NULL DEFAULT '',
    api_key TEXT NOT NULL DEFAULT '',
    is_active BOOLEAN NOT NULL DEFAULT false,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_by UUID REFERENCES public.admins(id) ON DELETE SET NULL
);

DROP TRIGGER IF EXISTS trg_sms_settings_updated_at ON public.sms_settings;
CREATE TRIGGER trg_sms_settings_updated_at
    BEFORE UPDATE ON public.sms_settings
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ----------------------------------------------------------------------------
-- 7. SMS Templates
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.sms_templates (
    key TEXT PRIMARY KEY,
    body TEXT NOT NULL,
    is_enabled BOOLEAN NOT NULL DEFAULT true,
    description TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

DROP TRIGGER IF EXISTS trg_sms_templates_updated_at ON public.sms_templates;
CREATE TRIGGER trg_sms_templates_updated_at
    BEFORE UPDATE ON public.sms_templates
    FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ----------------------------------------------------------------------------
-- 8. SMS Logs
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.sms_logs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    registration_id UUID REFERENCES public.registrations(id) ON DELETE SET NULL,
    competition_id UUID REFERENCES public.competitions(id) ON DELETE SET NULL,
    type TEXT NOT NULL CHECK (type IN ('confirmation', 'approval', 'rejection', 'reminder', 'test')),
    phone TEXT NOT NULL,
    message TEXT NOT NULL,
    status TEXT NOT NULL CHECK (status IN ('sent', 'failed')),
    provider TEXT NOT NULL DEFAULT 'mnotify',
    provider_response JSONB,
    error_message TEXT,
    created_by UUID REFERENCES public.admins(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_sms_logs_created
    ON public.sms_logs (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_sms_logs_type_status
    ON public.sms_logs (type, status);

-- ============================================================================
-- Row Level Security (RLS)
-- ============================================================================
ALTER TABLE public.admins ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.grade_levels ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.competitions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.reg_counters ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.registrations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sms_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sms_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sms_logs ENABLE ROW LEVEL SECURITY;

-- admins: users can only read their own admin record
DROP POLICY IF EXISTS "Admins read own row" ON public.admins;
CREATE POLICY "Admins read own row"
    ON public.admins FOR SELECT
    TO authenticated
    USING (auth.uid() = id);

-- grade_levels: public reads active grades; admins manage all
DROP POLICY IF EXISTS "Public read active grades" ON public.grade_levels;
CREATE POLICY "Public read active grades"
    ON public.grade_levels FOR SELECT
    TO anon, authenticated
    USING (is_active = true OR public.is_admin());

DROP POLICY IF EXISTS "Admins manage grade levels" ON public.grade_levels;
CREATE POLICY "Admins manage grade levels"
    ON public.grade_levels FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

-- competitions: public reads active competitions; admins manage all
DROP POLICY IF EXISTS "Public read active competitions" ON public.competitions;
CREATE POLICY "Public read active competitions"
    ON public.competitions FOR SELECT
    TO anon, authenticated
    USING (is_active = true OR public.is_admin());

DROP POLICY IF EXISTS "Admins manage competitions" ON public.competitions;
CREATE POLICY "Admins manage competitions"
    ON public.competitions FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

-- registrations: NO direct anon access; admins can read/update
DROP POLICY IF EXISTS "Admins read registrations" ON public.registrations;
CREATE POLICY "Admins read registrations"
    ON public.registrations FOR SELECT
    TO authenticated
    USING (public.is_admin());

DROP POLICY IF EXISTS "Admins update registrations" ON public.registrations;
CREATE POLICY "Admins update registrations"
    ON public.registrations FOR UPDATE
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

-- sms_settings: NO direct client policies (accessed strictly via service_role in Edge Functions)
-- reg_counters: NO direct client policies (accessed strictly via next_reg_number / service_role)

-- sms_templates: admins read and update/upsert
DROP POLICY IF EXISTS "Admins manage sms templates" ON public.sms_templates;
CREATE POLICY "Admins manage sms templates"
    ON public.sms_templates FOR ALL
    TO authenticated
    USING (public.is_admin())
    WITH CHECK (public.is_admin());

-- sms_logs: admins read logs (inserts performed by service_role in Edge Functions)
DROP POLICY IF EXISTS "Admins read sms logs" ON public.sms_logs;
CREATE POLICY "Admins read sms logs"
    ON public.sms_logs FOR SELECT
    TO authenticated
    USING (public.is_admin());

-- ============================================================================
-- Role Privileges (GRANT / REVOKE) for anon, authenticated, and service_role
-- ============================================================================
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.is_admin() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_admin() TO anon, authenticated, service_role;

REVOKE ALL ON TABLE public.admins FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.admins TO authenticated;
GRANT ALL ON TABLE public.admins TO service_role;

REVOKE ALL ON TABLE public.grade_levels FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.grade_levels TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.grade_levels TO authenticated;
GRANT ALL ON TABLE public.grade_levels TO service_role;

REVOKE ALL ON TABLE public.competitions FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.competitions TO anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.competitions TO authenticated;
GRANT ALL ON TABLE public.competitions TO service_role;

REVOKE ALL ON TABLE public.registrations FROM PUBLIC, anon, authenticated;
GRANT SELECT, UPDATE ON TABLE public.registrations TO authenticated;
GRANT ALL ON TABLE public.registrations TO service_role;

REVOKE ALL ON TABLE public.reg_counters FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.reg_counters TO service_role;

REVOKE ALL ON TABLE public.sms_settings FROM PUBLIC, anon, authenticated;
GRANT ALL ON TABLE public.sms_settings TO service_role;

REVOKE ALL ON TABLE public.sms_templates FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.sms_templates TO authenticated;
GRANT ALL ON TABLE public.sms_templates TO service_role;

REVOKE ALL ON TABLE public.sms_logs FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.sms_logs TO authenticated;
GRANT ALL ON TABLE public.sms_logs TO service_role;

-- ============================================================================
-- Seed Initial Reference Data
-- ============================================================================
INSERT INTO public.grade_levels (label, sort_order, is_active) VALUES
    ('Primary 1', 1, true),
    ('Primary 2', 2, true),
    ('Primary 3', 3, true),
    ('Primary 4', 4, true),
    ('Primary 5', 5, true),
    ('Primary 6', 6, true),
    ('JHS 1', 7, true),
    ('JHS 2', 8, true),
    ('JHS 3', 9, true)
ON CONFLICT (label) DO NOTHING;

INSERT INTO public.sms_settings (id, provider, sender_id, api_key, is_active)
VALUES (1, 'mnotify', '', '', false)
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.sms_templates (key, body, is_enabled, description) VALUES
    (
        'confirmation',
        'Dear {guardian_name}, {contestant_name} has been registered for {competition_name}. Reg No: {reg_number}. Status: Pending Review.',
        true,
        'Sent immediately when a registration is submitted'
    ),
    (
        'approval',
        'Congratulations {guardian_name}! {contestant_name} ({reg_number}) is approved. Download and print your registration form for stage day.',
        true,
        'Sent when an admin confirms payment and approves a registration'
    ),
    (
        'rejection',
        'Dear {guardian_name}, registration {reg_number} for {contestant_name} was not approved for {competition_name}.',
        true,
        'Sent when an admin rejects a registration (optional reason appended if selected)'
    )
ON CONFLICT (key) DO NOTHING;

-- ============================================================================
-- Storage Bucket & Policies for Competition Flyers
-- ============================================================================
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'competition-flyers',
    'competition-flyers',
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
    DROP POLICY IF EXISTS "Public read competition flyers" ON storage.objects;
    CREATE POLICY "Public read competition flyers"
        ON storage.objects FOR SELECT
        TO anon, authenticated
        USING (bucket_id = 'competition-flyers');

    DROP POLICY IF EXISTS "Admins manage competition flyers" ON storage.objects;
    CREATE POLICY "Admins manage competition flyers"
        ON storage.objects FOR ALL
        TO authenticated
        USING (bucket_id = 'competition-flyers' AND public.is_admin())
        WITH CHECK (bucket_id = 'competition-flyers' AND public.is_admin());
EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'Skipped storage.objects policy creation due to table ownership; configure policies in Supabase Storage UI.';
END $$;
