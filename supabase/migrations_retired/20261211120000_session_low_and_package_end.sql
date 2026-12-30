-- NEUTRALIZED. This file is not a migration.
--
-- PR #157 merged this timestamp on Dec 11, 2026, and it was never applied
-- to live Supabase rivhgutksyddeckieknc. The original body must not run:
-- it CREATE OR REPLACE'd client_plan_allowance, sessions_consumed, and
-- enrollment_session_allowance with Dec 11 versions, which would drop
-- separate-entry summing and membership billing periods.
--
-- It also shared version 20261211120000 with
-- supabase/migrations/20261211120000_text_booking.sql. Live applied text
-- booking as 20261211233324. The colliding session-low file was removed
-- from supabase/migrations so a migration run has one 20261211120000 file.
--
-- Apply 20261230220000_session_low_and_package_end.sql instead, and only
-- after the owner says so.

select 'neutralized: do not apply 20261211120000_session_low_and_package_end' as notice;
