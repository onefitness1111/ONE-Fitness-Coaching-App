-- Two sessions update different purchases. The second write must not drop the first.
\set ON_ERROR_STOP 1

create table if not exists public.concurrency_result (note text);

-- Session A locks the client and patches buy-a. Session B waits, then patches buy-b.
-- Run with two psql processes from the runner.
