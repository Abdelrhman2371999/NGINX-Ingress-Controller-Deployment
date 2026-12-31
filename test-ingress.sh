#!/usr/bin/env bash
# Checks a running deployment and exits non-zero if any check fails.
# Usage: bash test-ingress.sh <node-ip>
# Env:   HOST (default demo.example.com), HTTP_PORT (80), HTTPS_PORT (443),
#        SKIP_K8S=1 to skip the kubectl checks
set -uo pipefail

if [[ $# -ne 1 || $1 == -* ]]; then
  sed -n '2,5s/^# \{0,1\}//p' "$0"
  exit 2
fi

ip=$1
host=${HOST:-demo.example.com}
http_port=${HTTP_PORT:-80}
https_port=${HTTPS_PORT:-443}
base="https://${host}:${https_port}"
failed=0

pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; failed=$((failed + 1)); }
check() { # name expected actual
  if [[ $2 == "$3" ]]; then pass "$1"; else fail "$1 (expected '$2', got '$3')"; fi
}

# -k because the quick start uses a self-signed certificate.
req() {
  curl -sk --max-time 10 \
    --resolve "${host}:${https_port}:${ip}" \
    --resolve "${host}:${http_port}:${ip}" "$@"
}
code() { req -o /dev/null -w '%{http_code}' "$@"; }

# Sends N parallel requests and prints how many got a 429.
count_429() { # path n
  local i
  for ((i = 0; i < $2; i++)); do
    code "${base}$1" &
    printf '\n'
  done | grep -o '429' | wc -l | tr -d ' '
}

if [[ ${SKIP_K8S:-0} != 1 ]]; then
  echo "== Kubernetes"
  if kubectl -n nginx-ingress rollout status daemonset/nginx-ingress --timeout=120s >/dev/null; then
    pass "controller is rolled out"
  else
    fail "controller is not rolled out"
  fi
  if kubectl -n demo rollout status deployment/demo-app --timeout=120s >/dev/null; then
    pass "demo app is rolled out"
  else
    fail "demo app is not rolled out"
  fi
  check "VirtualServer is Valid" Valid \
    "$(kubectl -n demo get virtualserver demo -o jsonpath='{.status.state}')"
fi

echo "== HTTP"
check "/healthz on the node IP" healthy "$(curl -s --max-time 10 "http://${ip}:${http_port}/healthz")"
check "HTTP redirects to HTTPS" 301 "$(code "http://${host}:${http_port}/")"
for path in / /api /auth; do
  check "GET ${path}" 200 "$(code "${base}${path}")"
done

echo "== Response headers"
headers=$(req -o /dev/null -D - "${base}/" | tr -d '\r')
for h in Strict-Transport-Security X-Content-Type-Options X-Frame-Options Referrer-Policy; do
  if grep -qi "^${h}: ." <<<"$headers"; then pass "$h"; else fail "$h is missing"; fi
done

echo "== Rate limits (60 parallel requests per path)"
for path in / /api /auth; do
  n=$(count_429 "$path" 60)
  if ((n > 0)); then pass "${path} returned 429 for ${n}/60"; else fail "${path} never returned 429"; fi
done
sleep 3
check "/ recovers after the burst" 200 "$(code "${base}/")"

echo
if ((failed)); then
  echo "${failed} check(s) failed"
  exit 1
fi
echo "All checks passed"
