# ONE Fitness | Apple Watch V1 — Secure Coach Live Viewing Backend Design (Hardened Round 4 — Final)

## 1. Accepted Owner Decisions & Architectural Summary

- **Coach start without booking**: Coach Chris explicitly decided *"starting the workout is enough"*. When a coach starts a run via `start_live_day`, the server binds the client's currently **open, recently active, unbound** Watch attempt for that same `(client_id, log_date, day_id)` (`last_activity_at >= now() - 30 min`, `started_at >= now() - 90 min`, `expires_at > now()`). It **never** binds finished, ended, backfill, stale, or already-bound attempts, and **never** creates a Watch attempt for clients without an Apple Watch. No "Share with Coach" or transfer UI is added.
- **Bookings (no unbooked substitute heuristic)**: Booking-based Watch access applies **only** to `bookings.trainer_id` for pre-existing (`b.created_at <= attempt.started_at`), counting bookings (`'no-show'`, `'early-cancel'`, `'late-cancel'`, `'cancelled'` excluded) via `watch_internal.booking_window_active(...)`:
  - Always requires `now() >= slot_start - 30 minutes` (DST- and midnight-safe `timestamptz`), even if a `session_runs` row is open (blocks forging `session_runs` hours early).
  - If an open `session_runs` row exists for `(b.trainer_id, b.date, b.slot_min)`, it **overrides** any earlier accidentally ended `session_runs` in that same slot and extends the live overtime window to `slot_end + 60 minutes`.
  - Without an open `session_runs`, an ended `session_runs` closes access; otherwise the window is `[slot_start - 30m, slot_end + 15m]`.
- **No-Watch behavior preserved 100%**: Clients without an active bound Watch attempt keep **exact** production `live_day_runs` behavior (including ordinary coach-to-coach handoffs via `start_live_day`), both before and after rollback. Takeover protection on `live_day_runs` applies **only** to runs with an open bound Watch attempt (`watch_internal.live_run_has_open_watch(id)`). `rollback_v4.sql` closes all open `watch_attempts` so no `live_day_runs` remain takeover-locked after rollback.
- **Simplified Architecture — Isolated Store + ONE Binding Function + ONE Authorization Function + Unforgeable Tx Grants**:
  - **Zero mirroring into `live_set_logs`**: Watch-shared sets live exclusively in `public.watch_live_sets` (keyed by `(attempt_id, exercise_name, set_num)`).
  - **One binding function**: `watch_internal.resolve_attempt_binding(...)` resolves either an active booking for `bookings.trainer_id` or (when `p_coach is null`) an open coach `live_day_runs` started within 3 hours. It **never** binds offline backfill (`p_at < now() - 30m`).
  - **One authorization function**: `watch_internal.authorize_attempt(p_attempt_id, p_mode)` (`p_mode in ('read', 'write', 'finish')`) is the sole source of truth for RLS, Realtime, and all Watch RPCs. Caller-supplied dates/days are never trusted.
  - **2-hour delayed finish**: `authorize_attempt(id, 'finish')` allows the exact bound `session_coach_id` within 2 hours of `finished_at` (`status = 'finished'`) **or** within 2 hours of `expires_at` (`status = 'open'`).
  - **Cascade-safe binding CHECK constraint**: `watch_attempts_binding_consistent` + `trg_watch_attempts_cascade_unbind` prevent invalid bindings while allowing coach/client/booking/`live_day_runs` deletion cascades.
  - **Unforgeable write grants + $O(N)$ silent preservation**: `watch_internal.tx_log_grants` has RLS enabled (zero policies) and zero grants for `authenticated`/`anon`. `trg_client_records_protect_watch_logs` runs a single set-based $O(N)$ SQL query (~15ms on 300 logs) that silently preserves existing Watch-protected entries against stale whole-list saves from **coaches, clients, AND owners** unless `tx_log_grants` is held.
  - **Explicit edit paths preserved**:
    - `LoggedTab` comment-only saves (coach **and** owner) are evaluated **first** in `append_workout_log` on existing finished Watch logs, patching **only** `coachComment` + `coachCommentAt` so top-level fields (`durationMin`, `swaps`, `loggedByName`) and unilateral `*At` timestamps are never dropped.
    - Client's own legitimate edits to a finished Watch log via `watch_append_own_log` / `append_watch_workout_log` / `append_workout_log` (before and after rollback) merge via `merge_workout_log` (initialized with `p_old || p_new`, preserving omitted top-level fields) and succeed via `tx_log_grants`.
  - **`is_trusted_system()` role safety**: Checks `auth.role() = 'service_role'` OR (`auth.uid() is null` AND empty `request.jwt.claim.role` AND `session_user in ('postgres', 'supabase_admin')`) with `set search_path = public, pg_temp`. Service-role edge functions and dashboard/cron SQL as `postgres`/`supabase_admin` pass cleanly; user-JWT edge functions run as `authenticated` (never trusted as system); `anon` and custom non-admin roles are never trusted.

---

## 2. Idempotent Joining Protocol & Step-by-Step Cases (Pecs Item 4)

The server holds **at most one** live `status = 'open'` attempt per client **and program day** (`watch_attempts_one_open_per_client_day_idx` on `(client_id, log_date, day_id)`), plus a server-side alias table `public.watch_attempt_aliases (alias_attempt_id -> canonical_attempt_id)`.

`watch_start_attempt` is **one atomic, idempotent "open or join" RPC** serialized per client (`watch_client:<client_id>`) and per attempt ID (`watch_attempt:<id>`, preventing cross-account collisions across both tables):
- **Same program day**: If a non-expired `status = 'open'` attempt already exists for the same `(client_id, log_date, day_id)`, `watch_start_attempt` **never ends it** and **never raises an error that strands a device**. It returns the existing canonical attempt. If the caller passed a new offline-minted `p_attempt_id`, the server records `(alias_attempt_id -> canonical_attempt_id)` in `watch_attempt_aliases` so all subsequent `watch_upsert_own_set` / `watch_append_own_log` / `watch_end_attempt` calls using the offline ID automatically resolve to the canonical attempt and return the canonical `attempt_id` for the client to adopt.
- **Different program day**: A different `(log_date, day_id)` gets its own open attempt. The first day's open attempt and its live sets are left untouched. Opening `SessionLoggerView` is a preview (`_startDay`); live marking happens on the first logged set. Session open must call read-only `watch_open_attempt`, never `watch_start_attempt`. If the app's `closeOtherDays` directly ends another day's `live_day_runs` row that still has an open Watch attempt, the guard leaves that run open. Explicit end RPCs still close it.
- **Already finished offline**: `watch_append_own_log` / `append_watch_workout_log` only resolves aliases that already exist; a workout completed entirely offline and finished with an unaliased ID inserts directly as its own separate `status = 'finished'`, unbound attempt and separate `workoutLogs` entry.

### Step-by-Step Scenarios
1. **Phone-first (client opens iPhone, then opens Watch)**:
   - iPhone (only if Watch paired) calls read-only `watch_open_attempt` at session open, and `watch_start_attempt(client, date, day, prog, null)` on the first logged set -> server creates canonical `A` (binding any active booking or open coach run) and returns `A`; iPhone pins `A` for the session (never calls `watch_open_attempt` at save time).
   - Watch opens the same day -> receives `A` via `WatchHandoff` or calls `watch_start_attempt(client, date, day, prog, null)` -> server sees open `A` for the same day, returns `A` without ending it; Watch adopts `A`. Both devices read/write `watch_live_sets` under `A` and finish `A`.
2. **Watch-first (client starts on Watch, then opens iPhone)**:
   - Watch calls `watch_start_attempt(client, date, day, prog, localUuid)` -> server creates `A = localUuid`.
   - iPhone opens the same day -> calls `watch_start_attempt(client, date, day, prog, null)` (or `watch_open_attempt` at session open) -> server returns `A`; iPhone pins `A` and loads `watch_live_sets` for `A`.
3. **Simultaneous start (Watch and iPhone start at the same millisecond)**:
   - Both call `watch_start_attempt(client, date, day, prog, ...)`. The per-client advisory lock serializes them: Device 1 creates canonical `A`; Device 2 immediately sees open `A` for the same day, receives `A` (with an alias if Device 2 passed its own UUID), and adopts `A`. Coach live view is never interrupted.
4. **Coach-first (coach calls `start_live_day`, then client starts Watch/iPhone)**:
   - Coach calls `start_live_day(client, date, day, prog, 'coach', coachId)` -> creates `live_day_runs` row (creates **zero** `watch_attempts` if client has no Watch).
   - Client later starts Watch -> `watch_start_attempt` calls `resolve_attempt_binding` -> finds the open coach `live_day_runs` (within 3h) -> creates `A` bound to `(coachId, 'coach_start', live_run_id)`. Realtime on `watch_attempts` notifies the coach immediately.
5. **Offline cases**:
   - **Offline-minted live workout still in progress**: Watch starts offline with UUID `B`, logs sets at `T`, reconnects within 30m while iPhone already opened canonical `A` for the same day. Watch calls `watch_start_attempt` or `watch_upsert_own_set(..., B)` -> server aliases `B -> A`, writes the sets into `A`, and returns `attempt_id: A`. Watch adopts `A`; finishing with `B` or `A` merges into the single log `A`.
   - **Offline backfill (>30m old, never synced live)**: Watch reconnects hours later (even during an evening coach session). `watch_start_attempt(..., p_started_at = T)` sees `T < now() - 30m` -> inserts `status = 'backfill'`, `session_coach_id = NULL` (never binds to evening coach, never disturbs any live evening attempt). Client-own late `watch_upsert_own_set` and `watch_append_own_log` always succeed.
   - **Workout already finished offline**: Watch uploads via `watch_append_own_log(entry)` with unaliased ID `C` -> inserts directly as `status = 'finished'`, `session_coach_id = NULL`, keeping it completely separate from any other workout that day.

**Why this meets Pecs Item 4**: Independent same-day workouts never collide because finishing/ending Workout 1 closes its `status`, starting a different day leaves the prior day's attempt + sets open, offline-finished workouts stay separate, phone-only workouts never look up `watch_open_attempt` at save time, and cross-account ID collisions are prevented atomically across both `watch_attempts` and `watch_attempt_aliases`.

---

## 3. Zero Extra Network Work for No-Watch Users & Coach Discovery (P2-3)

- **Client without a Watch**: Gate all Watch RPCs and queries behind `WCSession.isPaired == true` on iOS (false on Android/Web). Zero Watch RPCs, zero Realtime filters, zero extra HTTP requests.
- **Coach discovery**:
  - At session open, `start_live_day` binds any recently active unbound Watch attempt (`last_activity_at >= now() - 30m`), and the coach runs one indexed lookup via `watch_open_attempt` (which does **not** apply the 30m idle cutoff to attempts already bound to that coach — P1-2).
  - On the **existing** `LiveLogController` Realtime channel, listen to `public.watch_attempts` (`client_id=eq.<id>`). This delivers immediate notifications whenever a Watch starts mid-session or `start_live_day` binds an attempt.
  - **Bounded fallback poll (P2-3)**: Because an unbound attempt started *before* `slot_start - 30m` does not emit a Postgres `UPDATE` when the clock crosses into the 30-min grace window, keep the 20s `watch_open_attempt` fallback poll **ONLY** while `sharedAttempt.isEmpty` **AND** the coach currently has an active booking or open `live_day_runs` with that client. Never poll for clients without an active booking or run.

---

## 4. Verification Evidence (`run_all_tests.sh`)

Executed against fresh local PostgreSQL 17.6 loaded with `real_live_schema_v4.sql` + `apply_v4.sql` + PostgREST:
- `SUITE_A_PASS`, `SUITE_B_PASS`, `SUITE_C_PASS`, `SUITE_D_PASS`, `SUITE_E_PASS` (all Round 1 + Round 2 findings, including 300-log $O(N)$ guard benchmark at ~15ms).
- `POST_ROLLBACK_PASS` (0 open `watch_attempts` left after rollback, no-Watch handoff preserved, client edit to finished Watch log succeeds after rollback).
- `ALL_HARDENED_HTTP_VECTOR_CONCURRENCY_TESTS_PASS` (all 9 merge vectors, PostgREST HTTP contract + top-level response fields, 10/10 cross-account races, 10/10 start/write/finish races, concurrent rollback with 0 deadlocks).


## 5. Round 3 review

- **Shared liveness:** `watch_internal.attempt_is_live(attempt_id)` resolves aliases. An attempt is live when it is open, not expired, and either `last_activity_at` is within 30 minutes or it is bound and that booking window or coach-start run is still active. `watch_start_attempt` joins a same-day open attempt only when it is live; otherwise it ends that abandoned same-day attempt and creates a fresh one so binding runs. `watch_open_attempt` and `start_live_day` binding use the same function. Passing an existing pinned id returns that row before join logic.
- **Comments:** New builds call `public.watch_set_workout_comment(p_client, p_log_id, p_comment, p_comment_at)`. For old builds, `append_workout_log` treats a save as comment-only only when `coachCommentAt` parses and is newer than the stored `coachCommentAt`. If the incoming comment is absent, the stored comment is kept. Extra set fields are compared only when the incoming set includes them, so an old-build round trip that drops time or unilateral keys can still save a comment.
- **Aliases:** `attempt_is_watch` is true for canonical ids and alias ids. `append_workout_log` and `watch_set_workout_comment` resolve the incoming id first. The guard treats alias ids as Watch ids and keeps one copy of a repeated Watch id.
