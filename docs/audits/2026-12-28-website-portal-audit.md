# ONE Fitness website and portal audit

Date: 28 December 2026  
Branch: `cursor/web-portal-audit-fixes-3ef8`  
App version left at `1.1.4+19`.

This pull request does not deploy, publish, apply migrations, write to live Supabase `rivhgutksyddeckieknc`, or start a live Stripe charge.

## Where the website and portal live

| Surface | Where it actually lives | In this repo? |
|---|---|---|
| Public marketing site `https://onefitnessworkout.com` | Cloudflare Pages project `onefitness-site`. Latest production deploy `03bfd51e` on 28 December 2026, ad hoc, no commit hash. Previous deploy named commit `8f4d539`, which is not in this repository. | No. Source is not in this Flutter repo. Webflow still has two older sites, but the live domain is served by Cloudflare Pages, not Webflow. |
| Web portal `https://portal.onefitnessworkout.com` | Flutter web build of this repository, Cloudflare Pages project `onefitness-portal`. | Yes. |
| Phone app | Same Flutter codebase. | Yes. |

`WEB_PORTAL.md` still says the marketing site is on Webflow. That is out of date. The live marketing site is a separate static React build.

## Portal deployed version, separate from main

- Live portal `version.json`: **1.1.4+19**.
- Live Cloudflare deployment: `9e2d351b`, 28 December 2026 09:58 UTC, commit `f5f454148cfda1619a735edabe930352a7f7ef07` (“Web portal: latest main + PR #251 web update-gate hardening”).
- Current `main` HEAD when this branch started: `5cdf2f9` (merge of PR #253). That is **ahead of** the deployed portal.
- GitHub Actions “Deploy web portal” runs for PR #252 and PR #253 both **failed** because `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` were empty. The live portal was published by an earlier manual deploy, not by those workflow runs.

## What this branch changes in the portal

- Keeps `?plan=` and `?intent=free-assessment` through login and signup, then opens Access Hub or free-assessment booking.
- Maps the 15 marketing Buy slugs onto the live catalog by kind, session count, and price.
- Requires the free physical assessment before a regular booking in the app. A draft migration removes the live rule that a purchased plan alone skips that check. The migration is not applied.
- Client signup: birthday required; under 13 blocked; ages 13–17 need parent or guardian name and consent. Privacy and terms match that rule. Coach signup stays 18+.
- Password minimum is 8 characters with a letter and a number.
- Desktop signup and coach application forms are width-constrained.
- Program cards explain $70 / $30 / $100, one or two coaching calls, app chat, and that 10 weeks is recommended rather than required. No 10-week lock was found in app code.
- Terms now say memberships renew on the 21st unless a plan shows another billing date. Live memberships checked read-only use renewal day 21, except one $0 “Active & Fit” row on day 1.
- Production portal publishing no longer runs on every push to `main`. A manual workflow must type `deploy-production`, and the job uses the `production` environment.

## Marketing site changes that must be made outside this repo

The live site source is not in this repository, so these were not edited or published:

1. Add a prominent **Book Free Assessment** button to the homepage hero, linking to `https://portal.onefitnessworkout.com/login?intent=free-assessment`. The current hero only has Sign in / Create Portal and Contact. A Book Free Assessment control exists lower on the page and opens a contact dialog rather than online scheduling.
2. Keep all 15 Buy links pointed at the matching plan slug. The portal now honors those links after this branch is deployed. Until then, Buy still opens login and drops the plan.
3. Coach demo chat: selecting Jordan still shows Alex’s conversation. Each demo client needs a separate thread.
4. Rename the coach demo **Purchase** tab to **Payroll**.
5. Coach cards currently invent short bios and show initials. Live reviewed coaches are Coach Chris (photo on file, empty bio) and Coach Will (bio on file, no photo). Coach Nico, Coach Minilik, and Coach Jesse are on the marketing site but are not in the live reviewed trainer list. Do not invent bios, photos, qualifications, or booking links. Needed from Coach Chris: approved photo, bio, qualifications, specialties, and booking link for each public coach.
6. Explain digital programs: workout $70/month, nutrition $30/month, each with one coaching call per month plus ONE Fitness app chat; both together $100/month with two calls. Say at least 10 weeks is recommended, not required.
7. Do not describe semi-private sessions as interchangeable with one-on-one sessions. Live semi-private plans cover semi-private, outdoor, large-group, and intake. Live one-on-one packages cover one-on-one only.
8. Update public privacy and terms to: clients 13+, parent or guardian consent for ages 13–17, under 13 cannot register. Live privacy currently says under 18 needs consent. Live terms currently say accounts are for people 18 and older.
9. Sync public cancellation fees (already $15 within 12 hours and $25 within 4 hours) and membership renewal on the 21st.
10. Instagram footer is already `@onefitness.workout` (`https://www.instagram.com/onefitness.workout/`). No different current handle was found.
11. The site says “All 15 active plans.” The live catalog also has other public plans (for example 12/30/40/100 semi-private packages and gym access). Coach Chris should decide whether the marketing list stays at 15 or matches the full live catalog.

## Plan entitlements checked read-only

The 15 advertised prices and session counts match live rows:

- Semi-private monthly 8/10/12/16/20: $280 / $325 / $348 / $432 / $480, renewal day 21. Allowed types: semi-private, outdoor, large-group, intake. Not one-on-one.
- Semi-private packages 8/10/16/20/50: $360 / $440 / $672 / $800 / $1,700. Same allowed types.
- One-on-one 8/20/36: $760 / $1,540 / $2,700. Allowed type: one-on-one only.
- Personalized Program $70/month and Nutrition Program $30/month. Both stored as kind `program`; nutrition is distinguished by the $30 price.

## Security notes from live read-only checks

- Clients can select only their own `clients` row. Coaches and the owner can select client rows, which matches the current product rule that coaches can work with every client.
- `client_records` select is self, coach, or owner. A client cannot read another client’s record through that policy.
- `bookings_select_authenticated` is still `auth.role() = 'authenticated'`, so any signed-in user can read booking rows. Booking privacy RPCs exist in later migrations; the broad select policy is still live.
- `profiles_select_authenticated` is similarly broad at the row level. Private columns depend on column grants from earlier lock migrations.
- Staff MFA is optional in Settings. Sign-in is challenged only after a verified authenticator is enrolled. This branch did not change that behavior.
- No separate staging Supabase project is connected. The staging MCP listed only the live project. Signed-in end-to-end journeys were not run against live data.

## Decisions for Coach Chris

1. Should a client who has booked the assessment, but not yet attended it, be allowed to book regular sessions? This branch allows booking once the assessment is booked or completed, and still grandfathers clients who already booked a regular session.
2. Should the marketing site keep advertising 15 plans, or list every public live plan?
3. Which coaches should appear publicly, and what approved photo, bio, qualifications, specialties, and booking link should each one use?
4. Confirm the 13+ / guardian-consent policy is the text to publish on the marketing site as well as in the app.
5. After review, apply `supabase/migrations/20261228220000_assessment_before_regular_booking.sql` and deploy the portal. Do not apply it from this draft.

## Local staging used here

```bash
flutter build web --release
cd build/web && python3 -m http.server 8088
```

Open `http://127.0.0.1:8088/login?plan=semi-private-monthly-12&redirect=memberships` or `http://127.0.0.1:8088/login?intent=free-assessment`. Do not create accounts on the live project from this environment. Stripe MCP in this session is the live account only; no checkout was started.

## Follow-up: authenticated live-portal findings

Compared live portal 1.1.4+19 (`f5f4541`), current `main` (`5cdf2f9`), and this branch.

### Booking eligibility

The live portal and `main` use the same booking gate. This branch’s assessment check runs only after a plan is already held, so it was not the reason the Booking screen said “Booking needs a plan.”

Dashboard, Access Hub, and the coach profile could still show the slot plan from `membershipPlanId` after that package’s `endsAt` had passed. Booking uses `heldAccessPlans`, which drops an ended package. The client then saw sessions remaining and was sent to buy access again.

Read-only live check: 3 active enrollments on the 8 Semi-Private Package; 1 of those has an `endsAt` already in the past. No client names or contact details were read.

Fix: bookable balances use the same open-plan rule as booking. An ended package is described as no longer open. The client is not told to repurchase that package. If the free assessment is still required, Booking says so and offers assessment scheduling.

### Semi-private vs one-on-one

Live 8 Semi-Private Package allowed types: semi-private, outdoor-session, intake, large-group. One-on-one is not included. Portal plan cards now say semi-private sessions cannot be used for one-on-one personal training.

Marketing site wording to change later, out of scope for this pass:

- “Buy sessions once and book Semi-Private Coaching, One-on-One Personal Training, or outdoor sessions across the network.”
- “Semi-Private Coaching, One-on-One Personal Training, and the outdoor and studio disciplines all draw from the same session wallet.”

Replace those with wording that sessions are bought once, then booked only for the session types that plan covers. Semi-Private Coaching and One-on-One Personal Training are separate.

### Credentials

Sign-in now clears the password field before the request finishes, clears it again if sign-in fails, and ends the browser autofill context on sign-out. Passwords are not stored or logged.

### Coach permissions

The audit account was the owner, so owner reports were expected. A standard coach is limited in the reports UI. Live `charges` select is owner, the client, or a coach reading only their own charges with `see_own_revenue`. `coach_report_bookings` returns only that coach’s sessions unless the caller is the owner. Coaches can still read client roster rows, which matches the current rule that coaches are not limited to assigned clients. No new migration was required for that check.

### Workout history

A zero-volume PR and a boxing workout marked complete with zero rounds are completion-validation defects for new saves and for how history labels a log. Historical rows were not rewritten.

A data cleanup, if Coach Chris approves it later, would: list workout logs with zero completed volume or zero boxing rounds that are marked done or PR; leave the stored sets unchanged unless a separate correction is approved; and not recalculate badges until that list is reviewed.

### End-to-end

Local Supabase did not come up. Docker and the Supabase CLI were installed, but `supabase start` stopped while initializing the database (`error running container: exit 1`). Live Supabase and live Stripe were not used. Booking, cancellation, messages, checkout, and web/iOS sync against a real backend were therefore not retested here. Regression tests cover the eligibility, credential, report-scope, and workout-label rules.

## Deployment plan

1. Review this draft. Do not merge until Coach Chris accepts it.
2. Make the marketing-site edits listed above in the `onefitness-site` source, then publish that site separately.
3. Apply the assessment migration only after approval.
4. Raise the Supabase Auth password minimum to match the app, if it is still 6.
5. Deploy the portal with the manual workflow confirmation. Add Cloudflare secrets before that deploy. Require a reviewer on the `production` environment.
6. Re-test signed-in client, coach, and owner journeys on a staging Supabase project with Stripe test mode. That project does not exist in the connected accounts today.
