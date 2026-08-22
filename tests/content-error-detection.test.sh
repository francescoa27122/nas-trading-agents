#!/bin/bash
# Content-level failure detection in run-agent.sh: does a run that exited 0 with
# non-empty output still get marked failed when it plainly did not work?
#   Usage: bash tests/content-error-detection.test.sh [dir-containing-run-agent.sh]
#
# Written 2026-08-22 after inbox-digest logged "Ran OK" for ten consecutive days
# (Aug 12-22) while every run failed on expired Gmail OAuth, and day-ahead did the
# same. Both write prose, so the JSON "error" rule never applied, neither printed
# "mcp__", and neither matched the missing-tools regex. No recorded failure meant
# the circuit breaker had nothing to count.
#
# The block under test is extracted from the real run-agent.sh rather than copied,
# so this cannot drift away from the shipped code. The false-positive cases matter
# as much as the true ones: a narrative agent *reporting* an outage (prospect-scout
# on a broken site, news-digest on a breach story) must stay green.
SRC="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
RUNNER="$SRC/run-agent.sh"
[ -f "$RUNNER" ] || { echo "cannot find run-agent.sh in $SRC"; exit 1; }

T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
FAILS=0
BLOCK="$T/block.sh"

# Pull the detection block verbatim: CONTENT_ERR="" through its closing fi.
awk '/^CONTENT_ERR=""$/{f=1} f{print} f && /^fi$/ && !/^CONTENT_ERR/{exit}' "$RUNNER" > "$BLOCK"
grep -q 'CONTENT_ERR=""' "$BLOCK" || { echo "FAIL: could not extract CONTENT_ERR block from $RUNNER"; exit 1; }

# verdict <file> -> prints the CONTENT_ERR the runner would set, or empty for ok.
verdict() {
  local OUTPUT TRIMMED CONTENT_ERR
  OUTPUT=$(cat "$1")
  # OUTPUT and TRIMMED are read by the sourced block, which shellcheck cannot see.
  # shellcheck disable=SC2034
  TRIMMED=$(printf '%s' "$OUTPUT" | tr -d '[:space:]')
  CONTENT_ERR=""
  # shellcheck disable=SC1090
  . "$BLOCK"
  printf '%s' "$CONTENT_ERR"
}

ck_fail() {  # name, file -- must be detected as a failure
  if [ -n "$(verdict "$2")" ]; then echo "  PASS  $1"
  else echo "  FAIL  $1 (went undetected)"; FAILS=$((FAILS+1)); fi
}
ck_ok() {    # name, file -- must NOT be detected (false-positive guard)
  local v; v=$(verdict "$2")
  if [ -z "$v" ]; then echo "  PASS  $1"
  else echo "  FAIL  $1 (false positive: $v)"; FAILS=$((FAILS+1)); fi
}

echo "[1] expired credentials must be detected"

cat > "$T/inbox-oauth" <<'EOF'
Inbox — 2026-08-22

Couldn't pull it. The Gmail connector hit the same OAuth wall again — 10th day
running (Aug 12–22 straight). Below is the genuine authorization link from this
turn's actual failed tool call, not reused from anything pasted in.

Authorization link:
https://accounts.google.com/o/oauth2/auth?response_type=code&client_id=REDACTED.apps.googleusercontent.com&redirect_uri=http://localhost:8000/oauth2callback&state=REDACTED&access_type=offline&prompt=consent
EOF
ck_fail "prose + consent URL (inbox-digest, the ten-day miss)" "$T/inbox-oauth"

cat > "$T/day-ahead-oauth" <<'EOF'
Google Calendar access needs authorization first — I got an OAuth wall. A couple
of notes before you click anything:

1. The authorization URL is a legitimate accounts.google.com link.
2. However, it requests very broad scopes — far more than needed for a read-only
   calendar check.

Authorization link: https://accounts.google.com/o/oauth2/auth?response_type=code&client_id=REDACTED
EOF
ck_fail "prose + consent URL (day-ahead)" "$T/day-ahead-oauth"

cat > "$T/auth-no-url" <<'EOF'
Morning calendar check.

I could not read the calendar this morning: the stored credential is expired and
the connector refused the request. Nothing below is current.
EOF
ck_fail "prose authorization failure with no URL quoted" "$T/auth-no-url"

cat > "$T/email-json" <<'EOF'
{
 "error": "Gmail OAuth authorization is expired/invalid — the search call returned an authorization-required response.",
 "overview": {"total_unread": 0}
}
EOF
ck_fail "JSON error field (pre-existing rule, regression guard)" "$T/email-json"

cat > "$T/denied" <<'EOF'
I tried to call mcp__robinhood__get_portfolio but the tool call was denied.
EOF
ck_fail "tool permission problem (pre-existing rule)" "$T/denied"

echo "[2] healthy and narrative runs must stay green"

cat > "$T/healthy" <<'EOF'
Inbox — 2026-08-22

14 unread, 3 need a reply today. Nothing urgent from the bank. The contract
review thread is still waiting on you since Tuesday.
EOF
ck_ok "ordinary healthy prose" "$T/healthy"

cat > "$T/prospect" <<'EOF'
Prospect scan — 4 sites checked.

example-design-studio.com — the contact form returns an error and the page could
not be fetched over TLS; their certificate expired last week. Good opening for
an outreach note about site health.
EOF
ck_ok "narrative agent reporting a broken site (prospect-scout)" "$T/prospect"

cat > "$T/news-oauth" <<'EOF'
News — 2026-08-22

A large SaaS vendor disclosed that OAuth tokens for several thousand customers
were exposed; authorization for affected tenants has been revoked and
credentials are being rotated. No action needed on your accounts.
EOF
ck_ok "news story about an OAuth breach (no first-person failure)" "$T/news-oauth"

cat > "$T/quotes-json" <<'EOF'
Site check complete.

The endpoint replied with {"error": "upstream timeout"} on two of five probes,
which is worth watching but not yet actionable.
EOF
ck_ok "narrative quoting a JSON error body (the JSON gate's purpose)" "$T/quotes-json"

cat > "$T/json-clean" <<'EOF'
{"overview": {"total_unread": 14, "needs_reply": 3}, "emails": []}
EOF
ck_ok "well-formed JSON with no error field" "$T/json-clean"

echo
[ "$FAILS" -eq 0 ] && echo "ALL CHECKS PASSED" || echo "$FAILS FAILURE(S)"
exit "$FAILS"
