#!/usr/bin/env bash
# RokBot bounded pilot in GitHub Codespaces (development/testing use only).
# Stages are run one at a time by the operator; each stage logs to pilot.log.
set -u
cd "$(dirname "$0")"
LOG="$PWD/pilot.log"
log() { echo "[$(date -Is)] $*" | tee -a "$LOG"; }

stage0() {
  log "stage0: environment check"
  { uname -a; nproc; free -h; df -h / /workspaces 2>/dev/null; docker --version; docker compose version; node --version; python3 --version; } 2>&1 | tee -a "$LOG"
  if [ ! -d rokbot-src/.git ]; then
    log "cloning rokbot (depth 1)"
    git clone --depth 1 https://github.com/hongfaqiu/rokbot.git rokbot-src 2>&1 | tee -a "$LOG"
  fi
  cd rokbot-src && git log -1 --format='HEAD %H %ci %s' | tee -a "$LOG"
  log "stage0 done"
}

stage1() {
  log "stage1: deploy.py doctor + init"
  cd rokbot-src/host
  python3 deploy.py doctor 2>&1 | tee -a "$LOG"
  python3 deploy.py init 2>&1 | tee -a "$LOG"
  # timezone + box memory cap for the pilot
  sed -i 's|^TZ=.*|TZ=Asia/Shanghai|' ~/rokbot/.env 2>/dev/null || echo 'TZ=Asia/Shanghai' >> ~/rokbot/.env
  grep -q '^ROKBOT_BOX_MEM_LIMIT=' ~/rokbot/.env && sed -i 's|^ROKBOT_BOX_MEM_LIMIT=.*|ROKBOT_BOX_MEM_LIMIT=6g|' ~/rokbot/.env || echo 'ROKBOT_BOX_MEM_LIMIT=6g' >> ~/rokbot/.env
  log "env (non-secret lines):"
  grep -E '^(ROKBOT_LISTEN_ADDRESS|ROKBOT_PUBLIC_PORT|ROKBOT_WEB_PUBLIC_PORT|ROKBOT_BOX_MEM_LIMIT|ROKBOT_BOX_SHM_SIZE|TZ)=' ~/rokbot/.env | tee -a "$LOG"
  log "stage1 done"
}

stage2() {
  log "stage2: build + up (long)"
  cd rokbot-src/host
  python3 deploy.py up 2>&1 | tee -a "$LOG"
  python3 deploy.py status 2>&1 | tee -a "$LOG"
  docker ps 2>&1 | tee -a "$LOG"
  docker stats --no-stream 2>&1 | tee -a "$LOG"
  log "stage2 done"
}

stage3() {
  log "stage3: admin bootstrap key"
  cd rokbot-src/host
  python3 deploy.py setup-key 2>&1 | tee -a "$LOG"
  log "stage3 done (admin password set via rokbot CLI or admin UI next)"
}

stage4() {
  log "stage4: web bundle build + upload"
  cd rokbot-src
  node web/patchers/patch.mjs --upload http://127.0.0.1:18080 2>&1 | tee -a "$LOG"
  log "stage4 done"
}

case "${1:-}" in
  stage0) stage0 ;;
  stage1) stage1 ;;
  stage2) stage2 ;;
  stage3) stage3 ;;
  stage4) stage4 ;;
  *) echo "usage: pilot.sh stage0|stage1|stage2|stage3|stage4" ;;
esac
