#!/usr/bin/env bash
# AB#10485: end-to-end check of the octo-mesh Traefik ingress objects (templates/ingress-traefik.yaml) against a
# real Traefik in a throwaway kind cluster: /metrics guard (AB#5868), CORS allowlist also on 502/503 (AB#7265),
# body size limit (AB#6174), no configuration snippet. Not part of CI (needs Docker, kind, kubectl, helm, curl,
# openssl, python3). The cluster has its own kubeconfig file and no host ports; it is deleted at the end unless
# KEEP=1. Usage: src/octo-mesh/tests/traefik-e2e.sh  (TRAEFIK_CHART_VERSION / TRAEFIK_IMAGE_TAG pick the Traefik
# under test; default chart 43.4.0 = Traefik v3.8.3; the objects need v3.6.2 or later; chart 43.4.0 needs v3.7.0+, so
# test v3.6.2 with TRAEFIK_CHART_VERSION=37.4.0 TRAEFIK_IMAGE_TAG=v3.6.2). Plain HTTP (web entry point) is checked
# too: the Traefik under test does not redirect web to websecure, as a cluster Traefik may not.
set -uo pipefail
CHART="$(cd "$(dirname "$0")/.." && pwd)"
CLUSTER="${CLUSTER:-octo-traefik-e2e}"
WORK="$(mktemp -d)"
S="$WORK"
export KUBECONFIG="$WORK/kubeconfig"
cleanup() { kill "${PF:-0}" 2>/dev/null; [ "${KEEP:-0}" = 1 ] || kind delete cluster --name "$CLUSTER" >/dev/null 2>&1; rm -rf "$WORK"; }
trap cleanup EXIT
kind get clusters 2>/dev/null | grep -qx "$CLUSTER" || kind create cluster --name "$CLUSTER" --kubeconfig "$KUBECONFIG" --wait 120s >/dev/null
kind get kubeconfig --name "$CLUSTER" > "$KUBECONFIG"
TAG_ARGS=(); [ -n "${TRAEFIK_IMAGE_TAG:-}" ] && TAG_ARGS=(--set "image.tag=$TRAEFIK_IMAGE_TAG")
helm upgrade --install traefik traefik --repo https://traefik.github.io/charts --version "${TRAEFIK_CHART_VERSION:-43.4.0}" \
  --namespace traefik --create-namespace --set-json 'service.spec={"type":"ClusterIP"}' "${TAG_ARGS[@]}" --wait --timeout 180s >/dev/null
echo "Traefik: $(kubectl -n traefik get deploy traefik -o jsonpath='{.spec.template.spec.containers[0].image}')"
cat > "$WORK/backend.yaml" <<'YAML'
apiVersion: v1
kind: Namespace
metadata:
  name: octo
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: backend-conf
  namespace: octo
data:
  default.conf: |
    server {
      listen 80;
      client_max_body_size 100m;
      location / {
        add_header Access-Control-Allow-Origin "https://app-set.example.test" always;
        add_header Vary "Accept-Encoding" always;
        return 200 "app $uri\n";
      }
    }
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: backend
  namespace: octo
spec:
  replicas: 1
  selector:
    matchLabels: {app: backend}
  template:
    metadata:
      labels: {app: backend}
    spec:
      containers:
      - name: nginx
        image: nginx:1.29-alpine
        ports: [{containerPort: 80}]
        volumeMounts: [{name: conf, mountPath: /etc/nginx/conf.d}]
      volumes: [{name: conf, configMap: {name: backend-conf}}]
---
# identity, assets, platform: served by the backend
apiVersion: v1
kind: Service
metadata: {name: t-identity-services, namespace: octo}
spec: {selector: {app: backend}, ports: [{port: 80, targetPort: 80}]}
---
apiVersion: v1
kind: Service
metadata: {name: t-asset-rep-services, namespace: octo}
spec: {selector: {app: backend}, ports: [{port: 80, targetPort: 80}]}
---
apiVersion: v1
kind: Service
metadata: {name: t-platform-services, namespace: octo}
spec: {selector: {app: backend}, ports: [{port: 80, targetPort: 80}]}
---
# bots: no endpoint (rollout / scaled to zero)
apiVersion: v1
kind: Service
metadata: {name: t-bot-services, namespace: octo}
spec: {selector: {app: nothing}, ports: [{port: 80, targetPort: 80}]}
---
# communication: endpoint without a listener (502)
apiVersion: v1
kind: Service
metadata: {name: t-communication-controller-services, namespace: octo}
spec: {selector: {app: backend}, ports: [{port: 80, targetPort: 81}]}
YAML
fail=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then echo "ok   - $d"; else echo "FAIL - $d"; fail=1; fi; }

kubectl apply -f "$S/backend.yaml" >/dev/null
kubectl -n octo rollout status deploy/backend --timeout=120s >/dev/null
if ! kubectl -n octo get secret t-octo-mesh >/dev/null 2>&1; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=example.test" \
    -addext "subjectAltName=DNS:*.example.test" -keyout "$S/tls.key" -out "$S/tls.crt" 2>/dev/null
  kubectl -n octo create secret tls t-octo-mesh --cert "$S/tls.crt" --key "$S/tls.key" >/dev/null
fi

helm template t "$CHART" -f "$CHART/tests/values-minimal.yaml" -n octo \
  --set ingress.className=traefik --set-string ingress.proxyBodySize=1k \
  --set 'ingress.cors.allowedOrigins={https://studio.example.test}' > "$S/e2e-render.yaml"
python3 -I - "$S/e2e-render.yaml" "$S/e2e-objects.yaml" <<'PY'
import sys
docs = open(sys.argv[1]).read().split("\n---\n")
keep = [d for d in docs if any(f"\nkind: {k}\n" in "\n" + d + "\n" for k in ("Ingress", "IngressRoute", "Middleware"))]
open(sys.argv[2], "w").write("\n---\n".join(keep) + "\n")
print(len(keep), "objects")
PY
kubectl -n octo apply -f "$S/e2e-objects.yaml" >/dev/null || { echo "FAIL - apply"; exit 1; }

kubectl -n traefik port-forward svc/traefik 18443:443 18080:80 >/dev/null 2>&1 &
PF=$!
for i in $(seq 1 30); do curl -sk -o /dev/null https://127.0.0.1:18443/ && break; sleep 1; done
sleep 3  # let Traefik pick up the routes

code() { curl -sk -o /dev/null -w '%{http_code}' --resolve "$1:18443:127.0.0.1" "${@:3}" "https://$1:18443$2"; }
hdrs() { curl -sk -D - -o /dev/null --resolve "$1:18443:127.0.0.1" "${@:3}" "https://$1:18443$2"; }
H=connect.example.test

echo "# AC2 /metrics guard"
check "/ reaches the app (200)"               test "$(code $H /)" = 200
for p in /metrics /metrics/ /metrics/x /Metrics /METRICS //metrics /%6Detrics /./metrics; do
  check "$p answers 404"                       test "$(code $H "$p" --path-as-is)" = 404
done
check "/metricsx is not blocked (200)"        test "$(code $H /metricsx)" = 200
check "/api/metrics is not blocked (200)"     test "$(code $H /api/metrics)" = 200
check "/metrics with allowlisted Origin: 404" test "$(code $H /metrics -H 'Origin: https://studio.example.test')" = 404
check "/metrics on assets host: 404"          test "$(code assets.example.test /metrics)" = 404

echo "# AC2 CORS allowlist"
A="$(hdrs $H /x -H 'Origin: https://studio.example.test')"
check "allowlisted: ACAO is the origin"       grep -qi '^access-control-allow-origin: https://studio.example.test' <<<"$A"
check "allowlisted: app ACAO replaced (one)"  test "$(grep -ci '^access-control-allow-origin:' <<<"$A")" = 1
check "allowlisted: Vary: Origin"             grep -qi '^vary: Origin' <<<"$A"
check "allowlisted: no credentials"           bash -c '! grep -qi "^access-control-allow-credentials" <<<"$0"' "$A"
O="$(hdrs $H /x -H 'Origin: https://evil.example.test')"
check "other origin: app header untouched"    grep -qi '^access-control-allow-origin: https://app-set.example.test' <<<"$O"
check "other origin: not reflected"           bash -c '! grep -qi "evil" <<<"$0"' "$O"
P="$(hdrs $H /x -X OPTIONS -H 'Origin: https://evil.example.test' -H 'Access-Control-Request-Method: PUT')"
check "preflight of other origin reaches app"  grep -qi '^access-control-allow-origin: https://app-set.example.test' <<<"$P"
B="$(hdrs bots.example.test /x -H 'Origin: https://studio.example.test')"
check "no endpoint: 503 with ACAO"            bash -c 'grep -q "^HTTP/[0-9.]* 503" <<<"$0" && grep -qi "^access-control-allow-origin: https://studio.example.test" <<<"$0"' "$B"
C="$(hdrs communication.example.test /x -H 'Origin: https://studio.example.test')"
check "no listener: 502 with ACAO"            bash -c 'grep -q "^HTTP/[0-9.]* 502" <<<"$0" && grep -qi "^access-control-allow-origin: https://studio.example.test" <<<"$0"' "$C"
D="$(hdrs bots.example.test /x)"
check "no endpoint, no Origin: no ACAO"       bash -c '! grep -qi "^access-control-allow-origin" <<<"$0"' "$D"

head -c 2048 /dev/zero > "$S/big.bin"
echo "# AC2 plain HTTP (web entry point, no redirect in this Traefik): the same guard and allowlist"
hcode() { curl -s -o /dev/null -w '%{http_code}' --resolve "$1:18080:127.0.0.1" "${@:3}" "http://$1:18080$2"; }
hhdrs() { curl -s -D - -o /dev/null --resolve "$1:18080:127.0.0.1" "${@:3}" "http://$1:18080$2"; }
check "http: / reaches the app (200)"         test "$(hcode $H /)" = 200
for p in /metrics /metrics/ /Metrics //metrics /%6Detrics; do
  check "http: $p answers 404"                 test "$(hcode $H "$p" --path-as-is)" = 404
done
check "http: /metrics on assets host: 404"    test "$(hcode assets.example.test /metrics)" = 404
check "http: /metrics with allowlisted Origin: 404" test "$(hcode $H /metrics -H 'Origin: https://studio.example.test')" = 404
HB="$(hhdrs bots.example.test /x -H 'Origin: https://studio.example.test')"
check "http: no endpoint: 503 with ACAO"      bash -c 'grep -q "^HTTP/[0-9.]* 503" <<<"$0" && grep -qi "^access-control-allow-origin: https://studio.example.test" <<<"$0"' "$HB"
HO="$(hhdrs $H /x -H 'Origin: https://evil.example.test')"
check "http: other origin not reflected"      bash -c '! grep -qi "evil" <<<"$0"' "$HO"
check "http: 2048 B body with allowlisted Origin: 413" test "$(hcode $H /up -X POST --data-binary @"$S/big.bin" -H 'Origin: https://studio.example.test')" = 413

echo "# AC3 body size (proxyBodySize=1k)"
head -c 1000 /dev/zero > "$S/small.bin"; head -c 2048 /dev/zero > "$S/big.bin"
check "1000 B body passes (200)"              test "$(code $H /up -X POST --data-binary @"$S/small.bin")" = 200
check "2048 B body is refused (413)"          test "$(code $H /up -X POST --data-binary @"$S/big.bin")" = 413
check "2048 B body with allowlisted Origin: 413" test "$(code $H /up -X POST --data-binary @"$S/big.bin" -H 'Origin: https://studio.example.test')" = 413

echo "# AC4 no snippet"
check "no configuration-snippet applied"      bash -c '! grep -q "snippet" "$0"' "$S/e2e-objects.yaml"
exit $fail
