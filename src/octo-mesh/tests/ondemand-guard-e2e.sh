#!/usr/bin/env bash
# AB#10485: the operator chart's octo-ondemand guard (templates/ondemand-ingress-guard.yaml, a ValidatingAdmissionPolicy)
# against a real API server in a throwaway kind cluster: abuse cases V1-V8 of AB#10485 comment 6804110 plus the
# IngressClass and update cases. Not part of CI (needs Docker, kind, kubectl, helm). The cluster has its own kubeconfig
# file; it is deleted at the end unless KEEP=1. Usage: src/octo-mesh/tests/ondemand-guard-e2e.sh  (CLUSTER picks the
# kind cluster name, KIND_IMAGE the node image; the policy needs Kubernetes 1.30 or later).
set -uo pipefail
TESTS="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$TESTS/../.." && pwd)"
CLUSTER="${CLUSTER:-octo-ondemand-guard-e2e}"
WORK="$(mktemp -d)"
export KUBECONFIG="$WORK/kubeconfig"
cleanup() { [ "${KEEP:-0}" = 1 ] || kind delete cluster --name "$CLUSTER" >/dev/null 2>&1; rm -rf "$WORK"; }
trap cleanup EXIT
IMAGE_ARGS=(); [ -n "${KIND_IMAGE:-}" ] && IMAGE_ARGS=(--image "$KIND_IMAGE")
kind get clusters 2>/dev/null | grep -qx "$CLUSTER" || kind create cluster --name "$CLUSTER" --kubeconfig "$KUBECONFIG" "${IMAGE_ARGS[@]}" --wait 120s >/dev/null
kind get kubeconfig --name "$CLUSTER" > "$KUBECONFIG"
echo "API server: $(kubectl version -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)["serverVersion"]["gitVersion"])')"

cp -R "$SRC/octo-mesh-communication-operator" "$SRC/octo-mesh-crds" "$WORK/"
helm dependency build "$WORK/octo-mesh-communication-operator" >/dev/null || { echo "FAIL helm dependency build"; exit 1; }
guard() {
  helm template o "$WORK/octo-mesh-communication-operator" -n octo-operator --set operator.authUri=https://connect.example.test \
    --set operator.ingress.controller=traefik "$@" -s templates/ondemand-ingress-guard.yaml
}
for ns in octo octo-op-edge1 tenantx octo-operator; do kubectl create namespace "$ns" >/dev/null 2>&1; done

PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
ko() { FAIL=$((FAIL + 1)); echo "FAIL $1"; [ -n "${2:-}" ] && echo "     $2"; }
PINNED='nginx.ingress.kubernetes.io/default-backend: octo-mesh-communication
    nginx.ingress.kubernetes.io/proxy-read-timeout: "600"
    nginx.ingress.kubernetes.io/proxy-send-timeout: "600"
    nginx.ingress.kubernetes.io/proxy-body-size: 300m'
# ing <namespace> <class or -> <annotation lines> [extra spec lines] [path backend Service, default w1]
ing() {
  local class=""; [ "$2" != "-" ] && class="  ingressClassName: $2"
  cat <<YAML
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: w1
  namespace: $1
  annotations:
    $3
spec:
$class
${4:-}
  rules:
  - host: w1.example.test
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: ${5:-w1}
            port:
              number: 80
YAML
}
cls() {
  local ann='example.test/x: "1"'
  [ -n "${3:-}" ] && ann="$3"
  cat <<YAML
apiVersion: networking.k8s.io/v1
kind: IngressClass
metadata:
  name: $1
  annotations:
    $ann
spec:
  controller: $2
YAML
}
# admit <name> <yaml> / deny <name> <yaml> [message part]: server-side dry run, so the policy judges without writing
admit() {
  local out; out="$(kubectl apply --dry-run=server -f - <<<"$2" 2>&1)"
  if [ $? -eq 0 ]; then ok "$1"; else ko "$1 (expected admitted)" "$out"; fi
}
deny() {
  local out; out="$(kubectl apply --dry-run=server -f - <<<"$2" 2>&1)"
  if [ $? -ne 0 ] && grep -q "AB#10485" <<<"$out" && grep -q "${3:-AB#10485}" <<<"$out"; then ok "$1"
  else ko "$1 (expected denied by the guard)" "$out"; fi
}
# wait_active: a new policy reaches the admission chain after a few seconds
wait_active() {
  local i
  for i in $(seq 1 60); do
    kubectl apply --dry-run=server -f - >/dev/null 2>&1 <<<"$(ing tenantx octo-ondemand "example.test/x: \"1\"")" || return 0
    sleep 1
  done
  echo "FAIL the guard did not become active within 60 s"; exit 1
}

guard --set operator.ingress.onDemand.activatorService=octo-mesh-communication \
  --set 'operator.ingress.onDemand.otherOperatorNamespaces[0]=octo-op-edge1' \
  --set 'operator.ingress.onDemand.platformServices[0]=octo-mesh-communication-grpc' > "$WORK/guard.yaml" || { echo "FAIL render"; exit 1; }
kubectl apply -f "$WORK/guard.yaml" >/dev/null || { echo "FAIL apply guard"; exit 1; }
wait_active

# V8 regression: the operator's pinned Ingress and Ingresses of other classes are admitted
admit "V8 pinned octo-ondemand Ingress in deploymentSiteNamespace" "$(ing octo octo-ondemand "$PINNED")"
admit "V8 traefik class with any annotation untouched"            "$(ing tenantx traefik "nginx.ingress.kubernetes.io/auth-url: http://x.example.test")"
admit "V8 nginx class with a snippet untouched"                   "$(ing octo nginx "nginx.ingress.kubernetes.io/configuration-snippet: return 200;")"
admit "V8 Ingress without class and annotations untouched"        "$(ing tenantx - "example.test/x: \"1\"")"
admit "V8 unrelated annotation next to the pinned ones"           "$(ing octo octo-ondemand "$PINNED
    cert-manager.io/cluster-issuer: letsencrypt")"
# V1 extra nginx annotation
for a in 'auth-url: http://x.example.test' 'server-alias: evil.example.test' 'configuration-snippet: return 200;' 'custom-http-errors: "503"'; do
  deny "V1 extra nginx.ingress.kubernetes.io/${a%%:*}" "$(ing octo octo-ondemand "$PINNED
    nginx.ingress.kubernetes.io/$a")" "no other"
done
deny "V1 mixed-case nginx prefix"  "$(ing octo octo-ondemand "$PINNED
    Nginx.Ingress.Kubernetes.io/auth-url: http://x.example.test")"
# V2 default-backend to another Service
deny "V2 default-backend naming another Service" "$(ing octo octo-ondemand "${PINNED/octo-mesh-communication/octo-mesh-identity}")" "carries the activator"
# V3 timeout / body size differing or missing
deny "V3 proxy-read-timeout differs"  "$(ing octo octo-ondemand "${PINNED/\"600\"/\"60\"}")" "carries the activator"
deny "V3 proxy-body-size differs"     "$(ing octo octo-ondemand "${PINNED/300m/2g}")" "carries the activator"
deny "V3 proxy-body-size missing"     "$(ing octo octo-ondemand "$(head -3 <<<"$PINNED")")" "carries the activator"
deny "V3 no annotations at all"       "$(ing octo octo-ondemand "example.test/x: \"1\"")" "carries the activator"
# V4 legacy class annotation naming octo-ondemand
deny "V4 legacy annotation in a tenant namespace" "$(ing tenantx - "kubernetes.io/ingress.class: octo-ondemand")" "legacy\|kubernetes.io/ingress.class"
deny "V4 legacy annotation in deploymentSiteNamespace" "$(ing octo - "$PINNED
    kubernetes.io/ingress.class: Octo-OnDemand")" "kubernetes.io/ingress.class"
deny "V4 legacy annotation next to spec class"   "$(ing octo octo-ondemand "$PINNED
    kubernetes.io/ingress.class: octo-ondemand")"
# V5 traefik annotation
deny "V5 traefik router.middlewares" "$(ing octo octo-ondemand "$PINNED
    traefik.ingress.kubernetes.io/router.middlewares: kube-system-x@kubernetescrd")" "no other"
# V6 defaultBackend / resource backend
deny "V6 spec.defaultBackend" "$(ing octo octo-ondemand "$PINNED" '  defaultBackend:
    service:
      name: octo-mesh-identity
      port:
        number: 80')" "no spec.defaultBackend"
RES="apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: w1
  namespace: octo
  annotations:
    $PINNED
spec:
  ingressClassName: octo-ondemand
  rules:
  - host: w1.example.test
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          resource:
            apiGroup: example.test
            kind: Thing
            name: t"
deny "V6 resource backend" "$RES" "no spec.defaultBackend"
# V7 namespaces
deny  "V7 octo-ondemand in a tenant namespace" "$(ing tenantx octo-ondemand "$PINNED")" "reserved"
admit "V7 octo-ondemand in another operator's namespace (otherOperatorNamespaces)" "$(ing octo-op-edge1 octo-ondemand "$PINNED")"
# O3 (Tyr F1): no path backend to the activator Service or a listed platform Service; the default-backend annotation
# names the activator in every case
deny  "O3 path backend to the activator Service" "$(ing octo octo-ondemand "$PINNED" "" octo-mesh-communication)" "routes no path"
deny  "O3 path backend to a platformServices Service" "$(ing octo octo-ondemand "$PINNED" "" octo-mesh-communication-grpc)" "routes no path"
O3TWO="$(ing octo octo-ondemand "$PINNED")
  - host: w2.example.test
    http:
      paths:
      - path: /own
        pathType: Prefix
        backend:
          service:
            name: w1
            port:
              number: 80
      - path: /
        pathType: Prefix
        backend:
          service:
            name: octo-mesh-communication
            port:
              number: 80"
deny  "O3 activator path in a second rule next to own paths" "$O3TWO" "routes no path"
admit "O3 path backend to another Service is the operator's check" "$(ing octo octo-ondemand "$PINNED" "" w2)"
admit "O3 traefik class may route to the activator (not judged)" "$(ing tenantx traefik "example.test/x: \"1\"" "" octo-mesh-communication)"
# IngressClass
admit "IngressClass octo-ondemand with its controller"          "$(cls octo-ondemand meshmakers.io/octo-ondemand)"
deny  "IngressClass octo-ondemand with another controller"      "$(cls octo-ondemand traefik.io/ingress-controller)" "IngressClass"
deny  "another IngressClass with the octo-ondemand controller"  "$(cls nginx-x meshmakers.io/octo-ondemand)" "IngressClass"
deny  "IngressClass octo-ondemand as default class"             "$(cls octo-ondemand meshmakers.io/octo-ondemand 'ingressclass.kubernetes.io/is-default-class: "true"')" "default class"
admit "an unrelated IngressClass"                               "$(cls traefik-x traefik.io/ingress-controller)"
# UPDATE: an admitted Ingress cannot be changed into a forbidden one
kubectl apply -f - >/dev/null <<<"$(ing octo octo-ondemand "$PINNED")" || ko "create the pinned Ingress"
out="$(kubectl -n octo annotate ingress w1 nginx.ingress.kubernetes.io/auth-url=http://x.example.test 2>&1)"
if [ $? -ne 0 ] && grep -q "AB#10485" <<<"$out"; then ok "UPDATE adding auth-url is denied"; else ko "UPDATE adding auth-url is denied" "$out"; fi
out="$(kubectl -n octo patch ingress w1 --type=json -p '[{"op":"replace","path":"/spec/rules/0/http/paths/0/backend/service/name","value":"octo-mesh-communication"}]' 2>&1)"
if [ $? -ne 0 ] && grep -q "routes no path" <<<"$out"; then ok "O3 UPDATE routing the path to the activator is denied"; else ko "O3 UPDATE routing the path to the activator is denied" "$out"; fi
kubectl -n octo delete ingress w1 >/dev/null 2>&1

# O3 with an empty platformServices list: the activator Service is still refused as a path backend
guard --set operator.ingress.onDemand.activatorService=octo-mesh-communication > "$WORK/guard-nolist.yaml" || { echo "FAIL render without list"; exit 1; }
kubectl apply -f "$WORK/guard-nolist.yaml" >/dev/null || { echo "FAIL apply guard without list"; exit 1; }
for i in $(seq 1 60); do
  kubectl apply --dry-run=server -f - >/dev/null 2>&1 <<<"$(ing octo octo-ondemand "$PINNED" "" octo-mesh-communication-grpc)" && break
  sleep 1
done
admit "O3 empty list: a formerly listed Service is the operator's check" "$(ing octo octo-ondemand "$PINNED" "" octo-mesh-communication-grpc)"
deny  "O3 empty list: path backend to the activator Service still denied" "$(ing octo octo-ondemand "$PINNED" "" octo-mesh-communication)" "routes no path"

# Traefik without the activator: the class is closed in deploymentSiteNamespace too
guard > "$WORK/guard-off.yaml" || { echo "FAIL render without activator"; exit 1; }
kubectl apply -f "$WORK/guard-off.yaml" >/dev/null || { echo "FAIL apply guard without activator"; exit 1; }
for i in $(seq 1 60); do
  kubectl apply --dry-run=server -f - >/dev/null 2>&1 <<<"$(ing octo octo-ondemand "$PINNED")" || break
  sleep 1
done
deny  "O11/V7 without activator: pinned Ingress in deploymentSiteNamespace denied" "$(ing octo octo-ondemand "$PINNED")" "reserved"
admit "without activator: other classes untouched" "$(ing octo traefik "traefik.ingress.kubernetes.io/router.tls: \"true\"")"

echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
