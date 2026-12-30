# Unapplied watch session

Do not apply this to live Supabase. It is a later live step.

The watch currently receives only the phone access token. It never receives the phone refresh token, and it never refreshes. When that access token expires, the watch waits for the phone to send a new one.

A separate watch session would let the watch keep working after the access token expires without rotating the phone refresh token.

Proposed later pieces, not applied:

- `issue_watch_session`: verifies the phone access token and returns a watch-only token.
- `refresh_watch_session`: rotates only the watch token.
- Phone sign-out revokes the watch token.

Until this is approved and applied, the watch must not be given the phone refresh token.
