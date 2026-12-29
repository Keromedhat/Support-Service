-- =====================================================================================================
-- SUPPORT SERVICE + COUNSELLING  |  migration 55: THE PUBLIC SITE SHOWS AND ANSWERS ONLY
--   The public site is for display and questions: a visitor browses the courses and asks the assistant.
--   Booking, payment and the transfer proof are done by staff inside the system (unchanged).
--   So the site needs ONE more thing: the centre's own contact details + the sentence that says booking is
--   with the centre. They live in the settings (managers change them, no code change), and the site reads
--   them through a tiny public view that exposes nothing else.
-- =====================================================================================================

INSERT INTO lkp.app_settings (setting_key, setting_value, description) VALUES
    ('ContactPhone',    NULL, 'The centre phone shown on the public course site (blank = hidden)'),
    ('ContactWhatsapp', NULL, 'WhatsApp number for the public site, digits with country code, e.g. 201012345678 (blank = hidden)'),
    ('ContactAddress',  NULL, 'The centre address shown on the public course site (blank = hidden)'),
    ('BookingNote',     'الحجز والدفع بيتم مع المركز مباشرة. الموقع للعرض والأسئلة بس.',
                        'The sentence the public site shows instead of a booking button')
ON CONFLICT (setting_key) DO NOTHING;

-- the only public row of settings: name + contact + the booking sentence. Nothing else leaves the database.
CREATE OR REPLACE VIEW api.public_site_info AS
SELECT coalesce(nullif(btrim((SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'OrganizationName')), ''), '') AS org_name,
       nullif(btrim((SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'ContactPhone')), '')    AS phone,
       nullif(btrim((SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'ContactWhatsapp')), '') AS whatsapp,
       nullif(btrim((SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'ContactAddress')), '')  AS address,
       coalesce(nullif(btrim((SELECT setting_value FROM lkp.app_settings WHERE setting_key = 'BookingNote')), ''),
                'الحجز والدفع بيتم مع المركز مباشرة.') AS booking_note;
GRANT SELECT ON api.public_site_info TO anon, authenticated;

COMMENT ON VIEW api.public_site_info IS
    'The public course site: the centre name, its contact details and the booking sentence. No personal data.';
