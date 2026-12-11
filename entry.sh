#!/usr/bin/env bash
# RokBot phone-entry deployment (Codespaces, temporary until Enzonic VPS lands).
# Secrets: PILOT_ADMIN_PW, PILOT_GEMINI_KEY (codespaces secrets).
set -u
cd /workspaces/rokbot-pilot
exec > >(tee -a entry.log) 2>&1
echo "=== entry start $(date -Is) ==="
mkdir -p results
RESULT=results/entry-summary.txt
: > "$RESULT"
note() { echo "[$(date -Is)] $*" | tee -a "$RESULT"; }
finish() {
  local code="${1:-0}"
  note "collecting (exit=$code)"
  cp -f entry.log entry-ready.json results/ 2>/dev/null
  docker ps > results/docker-ps.txt 2>&1 || true
  docker stats --no-stream > results/docker-stats.txt 2>&1 || true
  curl -s -o results/web-login.html -w 'web-login http %{http_code}\n' http://127.0.0.1:18081/web/login | tee -a "$RESULT" || true
  grep -oi '<title>[^<]*</title>' results/web-login.html 2>/dev/null | head -1 | tee -a "$RESULT" || true
  git config user.name musebyforest; git config user.email muse-forest@agentmail.to
  git checkout -B pilot-results >/dev/null 2>&1
  git add results entry.log 2>/dev/null
  git commit -qm "entry results $(date -Is) exit=$code" 2>/dev/null
  git push -f origin pilot-results 2>/dev/null && note "results pushed" || note "push failed"
  echo "=== entry done $(date -Is) exit=$code ==="
  exit "$code"
}
fail() { note "FAIL: $*"; finish 1; }

[ -n "${PILOT_ADMIN_PW:-}" ] || fail "PILOT_ADMIN_PW missing"
[ -n "${PILOT_GEMINI_KEY:-}" ] || fail "PILOT_GEMINI_KEY missing"
printf '%s' "$PILOT_ADMIN_PW" > /tmp/admin-pw.txt; chmod 600 /tmp/admin-pw.txt
printf '%s' "$PILOT_GEMINI_KEY" > /tmp/gemini-key.txt; chmod 600 /tmp/gemini-key.txt

# idempotent: if host already healthy (codespace restart), skip build stages
if curl -s -o /dev/null http://127.0.0.1:18080/admin/api/session 2>/dev/null; then
  note "host already up, skipping build"
else
  note "stage0"; bash pilot.sh stage0 || fail "stage0"
  note "stage1"; bash pilot.sh stage1 || fail "stage1"
  note "stage2 build+up"; bash pilot.sh stage2 || fail "stage2"
  note "stage3 setup-key"
  (cd rokbot-src/host && python3 deploy.py setup-key) > /tmp/setup-key.txt 2>/tmp/setup-key.err || fail "setup-key"
  chmod 600 /tmp/setup-key.txt
fi
[ -f /tmp/setup-key.txt ] || (cd rokbot-src/host && python3 deploy.py setup-key > /tmp/setup-key.txt 2>/dev/null) || true
chmod 600 /tmp/setup-key.txt 2>/dev/null || true

note "entry driver"
node entry-drive.mjs /tmp/setup-key.txt /tmp/admin-pw.txt /tmp/gemini-key.txt || { note "driver failed, still installing web bundle"; bash pilot.sh stage4 || true; fail "entry driver"; }

note "stage4 web bundle"
printf '%s\n' "$PILOT_ADMIN_PW" | bash pilot.sh stage4 || note "stage4 nonzero (inspect)"
curl -s -o /dev/null -w 'web http %{http_code}\n' http://127.0.0.1:18081/web/login | tee -a "$RESULT"

note "ports public (from inside codespace)"
gh codespace ports visibility 18080:public 18081:public > results/ports.txt 2>&1; echo "ports-exit=$?" >> results/ports.txt
cat results/ports.txt | tee -a "$RESULT"
note "ENTRY-READY"
finish 0
