-- ============================================================================
-- 004: Approval requires payment confirmation; short approval SMS with
-- download/print instructions. The public site only unlocks the registration
-- form download after the registration status becomes 'approved'.
-- ============================================================================

INSERT INTO public.sms_templates (key, body, is_enabled, description)
VALUES (
    'approval',
    'Congratulations {guardian_name}! {contestant_name} ({reg_number}) is approved. Download and print your registration form for stage day.',
    true,
    'Sent when an admin confirms payment and approves a registration'
)
ON CONFLICT (key) DO UPDATE
SET
    body = EXCLUDED.body,
    description = EXCLUDED.description,
    updated_at = now();
