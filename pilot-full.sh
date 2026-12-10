#!/usr/bin/env bash
# Full RokBot pilot, self-driving (Plan B: no SSH). Runs as postCreateCommand.
# Secrets come from codespaces env secrets: PILOT_ADMIN_PW, PILOT_ZAI_KEY.
# Results are pushed to branch pilot-results (fallback: issue comment).
set -u
cd /workspaces/rokbot-pilot
exec > >(tee -a pilot-full.log) 2>&1
echo "=== pilot-full start $(date -Is) ==="
mkdir -p results
RESULT=results/summary.txt
: > "$RESULT"
note() { echo "[$(date -Is)] $*" | tee -a "$RESULT"; }

fail() { note "FAIL: $*"; finish 1; }

finish() {
  local code="${1:-0}"
  note "collecting logs (exit=$code)"
  cp -f pilot.log pilot-full.log results/ 2>/dev/null
  cp -f pilot-chat-summary.json transcript-dump.json transcript-after-restart.json results/ 2>/dev/null
  (cd rokbot-src/host && python3 deploy.py status > /workspaces/rokbot-pilot/results/deploy-status.txt 2>&1) || true
  docker ps > results/docker-ps.txt 2>&1 || true
  docker stats --no-stream > results/docker-stats.txt 2>&1 || true
  free -h > results/free.txt 2>&1 || true
  (cd rokbot-src && git log -1 --format='HEAD %H %ci %s' > ../results/rokbot-head.txt) || true
  # redact: never push secrets
  rm -f results/setup-key.txt
  git config user.name musebyforest; git config user.email muse-forest@agentmail.to
  git checkout -B pilot-results >/dev/null 2>&1
  git add results pilot-full.log 2>/dev/null
  git commit -qm "pilot results $(date -Is) exit=$code" 2>/dev/null
  if git push -f origin pilot-results 2>results/push.err; then
    note "results pushed to pilot-results branch"
  else
    note "push failed: $(tail -2 results/push.err)"
    # fallback: issue via API with GITHUB_TOKEN
    python3 - <<'PYEOF' || true
import json, os, urllib.request
tok = os.environ.get('GITHUB_TOKEN','')
body = open('results/summary.txt').read()[-60000:]
req = urllib.request.Request('https://api.github.com/repos/musebyforest/rokbot-pilot/issues',
  data=json.dumps({'title':'RokBot pilot results','body':'```\n'+body+'\n```'}).encode(),
  headers={'Authorization': f'Bearer {tok}', 'Accept':'application/vnd.github+json', 'Content-Type':'application/json'}, method='POST')
print(urllib.request.urlopen(req, timeout=30).status)
PYEOF
  fi
  echo "=== pilot-full done $(date -Is) exit=$code ==="
  exit "$code"
}

[ -n "${PILOT_ADMIN_PW:-}" ] || fail "PILOT_ADMIN_PW secret missing"
[ -n "${PILOT_ZAI_KEY:-}" ] || fail "PILOT_ZAI_KEY secret missing"
printf '%s' "$PILOT_ADMIN_PW" > /tmp/admin-pw.txt; chmod 600 /tmp/admin-pw.txt
printf '%s' "$PILOT_ZAI_KEY" > /tmp/zai-key.txt; chmod 600 /tmp/zai-key.txt

note "stage0"; bash pilot.sh stage0 || fail "stage0"
note "stage1"; bash pilot.sh stage1 || fail "stage1"
grep -q . ~/rokbot/.env || fail "no .env after stage1"
note "pre-build disk check"; df -h / /workspaces | tee -a "$RESULT"; docker system df | tee -a "$RESULT" || true
note "stage2 (build+up)"; bash pilot.sh stage2 || fail "stage2 build/up"

note "verify containers"
docker ps --format '{{.Names}} {{.Status}}' | tee -a "$RESULT"
curl -s -o results/admin-page.html -w 'admin http %{http_code}\n' http://127.0.0.1:18080/ | tee -a "$RESULT"
docker stats --no-stream | tee -a "$RESULT"; free -h | tee -a "$RESULT"

note "stage3 setup-key"
(cd rokbot-src/host && python3 deploy.py setup-key) > /tmp/setup-key.txt 2>/tmp/setup-key.err || fail "setup-key: $(cat /tmp/setup-key.err)"
chmod 600 /tmp/setup-key.txt
head -c 40 /tmp/setup-key.txt >/dev/null && note "setup key captured (len $(tr -d '\n' < /tmp/setup-key.txt | wc -c))"

note "driver: admin+model+chat rounds"
node rokbot-drive.mjs /tmp/setup-key.txt /tmp/admin-pw.txt /tmp/zai-key.txt full || fail "driver"
cp -f pilot-chat-summary.json transcript-dump.json results/ 2>/dev/null
cat pilot-chat-summary.json | tee -a "$RESULT"
AGENT_ID=$(cat pilot-agent-id.txt)

note "restart persistence"
PROJ=$(docker ps --format '{{.Label "com.docker.compose.project"}}' | head -1)
docker compose --env-file ~/rokbot/.env -p "${PROJ:-rokbot}" -f rokbot-src/host/release/compose.yaml restart || fail "compose restart"
for i in $(seq 1 30); do
  code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/admin/api/session || true)
  [ "$code" = "200" ] && break; sleep 5
done
note "host back, session http=$code"
docker ps --format '{{.Names}} {{.Status}}' | tee -a "$RESULT"
node rokbot-drive.mjs /tmp/setup-key.txt /tmp/admin-pw.txt /tmp/zai-key.txt transcript "$AGENT_ID" || fail "transcript after restart"
cp -f transcript-dump.json transcript-after-restart.json
if grep -q "PILOT-OK-20261211" transcript-after-restart.json && grep -q "42" transcript-after-restart.json; then
  note "restart readback: marker + 42 present"
else
  fail "restart readback missing marker/42"
fi

note "stage4 web bundle"
bash pilot.sh stage4 || note "stage4 returned nonzero (inspect log)"
curl -s -o results/web-page.html -w 'web http %{http_code}\n' http://127.0.0.1:18081/ | tee -a "$RESULT"
grep -oi '<title>[^<]*</title>' results/web-page.html | head -1 | tee -a "$RESULT"

note "ALL STAGES DONE"
finish 0
