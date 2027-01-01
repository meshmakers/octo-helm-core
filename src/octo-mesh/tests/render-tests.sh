#!/usr/bin/env bash
# Render tests for the octo-mesh and communication operator charts: image pre-pull and probe timing (AB#6592),
# hub authorization and operator credentials (AB#5930), SECRET missing-key guard (AB#5934),
# /metrics never routed through an ingress (AB#5868), removed identity license keys (AB#6726), user-token tenant gate mode (AB#6834), operator.forceClassicWatch (AB#6901),
# removed files migration settings (AB#7033), identity SecretManagement enforcement and Data Protection key encryption (AB#8093), identity admin role migration (AB#8165), CK method idempotency fingerprint key (AB#8280),
# REST deprecation wave dates (AB#8415), identity password methods switch (AB#8603), tenant-database prefix (AB#8797),
# identity tenant authorization modes (AB#9017), tenant generation check mode (AB#9027), stream-data read gate mode (AB#9295), bot index upgrade schedule (AB#9319) and limit (AB#11695),
# adapter pool hub mode (AB#9309), GraphQL mutation scope gate (AB#9310),
# runtime query time limit (AB#8897), operator LLM gateway default (AB#8452), operator workload allow-list (AB#10274 C),
# studio Azure DevOps base URL (AB#10170), studio assistant mode (AB#9576),
# platform-services URL for workloads and the demo app's DEFAULT_TENANT (AB#10273), workload allow-list (AB#10274),
# default writer mode of the runtime engine, operator node read guard mode and caps.
# Blueprint catalog variables on the communication controller (AB#6550).
# Unbounded runtime query guard mode and page limit of the asset repository (AB#10746).
# Bot fixup scripts switch (AB#10868).
# Backups of blueprint updates (AB#11302).
# Deployment progress deadline per service (AB#11825). Traefik ingress variant (AB#10485).
# Needs only `helm` (no cluster). Run from anywhere: src/octo-mesh/tests/render-tests.sh
set -euo pipefail
CHART="$(cd "$(dirname "$0")/.." && pwd)"
VALUES="$CHART/tests/values-minimal.yaml"
fail=0
render() { helm template t "$CHART" -f "$VALUES" "$@"; }
check() { # check <description> <command...>  (command must succeed)
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "ok   - $d"; else echo "FAIL - $d"; fail=1; fi
}

renders_fail() { # renders_fail <description> <expected error text> <helm args...>  (render must fail with that text)
  local d="$1" msg="$2"; shift 2
  local err; err="$("$@" 2>&1 >/dev/null)" && { echo "FAIL - $d (render succeeded)"; fail=1; return; }
  if grep -qF -- "$msg" <<<"$err"; then echo "ok   - $d"; else echo "FAIL - $d (wrong error: $(head -c 200 <<<"$err"))"; fail=1; fi
}

# 1. Default: no pre-pull DaemonSet at all (off by default for every service)
check "default renders no DaemonSet"            bash -c "! helm template t '$CHART' -f '$VALUES' | grep -q '^kind: DaemonSet'"

# 2. Opt-in for identity only: exactly one DaemonSet, named <fullname>-pre-pull, with the service image
OUT="$(render --set services.identity.prePull.enabled=true --set imageDefaults.privateRegistry=registry.example.test --set appVersion=main-latest)"
check "identity prePull renders one DaemonSet"  test "$(grep -c '^kind: DaemonSet' <<<"$OUT")" = 1
check "DaemonSet is named *-identity-services-pre-pull" grep -q 'name: .*identity-services-pre-pull' <<<"$OUT"
check "pre-pull init image equals the Deployment image (2 occurrences)" test "$(grep -c 'image: "\?registry.example.test/meshmakers/octo-mesh-identity-services:main-latest"\?$' <<<"$OUT")" = 2
check "pre-pull rolls all nodes at once (maxUnavailable 100%)" grep -q 'maxUnavailable: 100%' <<<"$OUT"
check "pre-pull command is /bin/true"           grep -q 'command: \["/bin/true"\]' <<<"$OUT"

# 3. A digest-pinned image tag (test-2 CD) is carried over
OUT="$(render --set services.identity.prePull.enabled=true --set 'services.identity.image.tag=main-latest@sha256:abc')"
check "digest-pinned tag is used by the pre-pull" grep -q 'octo-mesh-identity-services:main-latest@sha256:abc' <<<"$OUT"

# 4. deploy=false suppresses the DaemonSet
OUT="$(render --set services.identity.prePull.enabled=true --set services.identity.deploy=false)"
check "deploy=false renders no DaemonSet"       test "$(grep -c '^kind: DaemonSet' <<<"$OUT")" = 0

# 5. All five Recreate services can opt in independently
OUT="$(render --set services.identity.prePull.enabled=true --set services.assetRepository.prePull.enabled=true \
  --set services.bot.prePull.enabled=true --set services.communication.prePull.enabled=true \
  --set services.platformServices.prePull.enabled=true)"
check "five opt-ins render five DaemonSets"     test "$(grep -c '^kind: DaemonSet' <<<"$OUT")" = 5

# 5a. AB#5114: ALLOWSECRETCLEARING is rendered only on the communication controller and only when enabled
check "default renders no ALLOWSECRETCLEARING"  bash -c "! helm template t '$CHART' -f '$VALUES' | grep -q 'ALLOWSECRETCLEARING'"
OUT="$(render --set services.communication.serviceAccountImpersonation.allowSecretClearing=true)"
check "enabled renders ALLOWSECRETCLEARING=true" test "$(grep -A1 'name: OCTO_SERVICEACCOUNTIMPERSONATION__ALLOWSECRETCLEARING' <<<"$OUT" | grep -c 'value: "true"')" = 1
check "enabled renders it exactly once"         test "$(grep -c 'ALLOWSECRETCLEARING' <<<"$OUT")" = 1

# 5b. Regression (test-2 2026-10-12): pre-pull pods must never match a workload Service selector, otherwise
#     they become Ready endpoints that answer nothing (502). The DaemonSet carries its own
#     app.kubernetes.io/service value, so no value used by a pre-pull doc may be used by another document.
OUT="$(render --set services.identity.prePull.enabled=true --set services.assetRepository.prePull.enabled=true \
  --set services.bot.prePull.enabled=true --set services.communication.prePull.enabled=true \
  --set services.platformServices.prePull.enabled=true)"
DS_VALUES="$(awk 'BEGIN{RS="\n---\n"} /\nkind: DaemonSet/ {n=split($0,l,"\n"); for(i=1;i<=n;i++) if(l[i] ~ /app.kubernetes.io\/service:/) {sub(/.*service: */,"",l[i]); print l[i]}}' <<<"$OUT" | sort -u)"
OTHER_VALUES="$(awk 'BEGIN{RS="\n---\n"} !/\nkind: DaemonSet/ {n=split($0,l,"\n"); for(i=1;i<=n;i++) if(l[i] ~ /app.kubernetes.io\/service:/) {sub(/.*service: */,"",l[i]); print l[i]}}' <<<"$OUT" | sort -u)"
check "pre-pull pods carry their own service label (5 values)" test "$(wc -l <<<"$DS_VALUES" | tr -d ' ')" = 5
check "no pre-pull label value is selected by a Service/Deployment" test -z "$(comm -12 <(echo "$DS_VALUES") <(echo "$OTHER_VALUES"))"

# 6. Recreate strategy is untouched, probe timing (AB#6592)
OUT="$(render)"
check "services keep strategy Recreate (5x)"    test "$(grep -c 'type: Recreate' <<<"$OUT")" = 5
check "startupProbe polls every 2s, 300 tries (600s budget)" test "$(grep -A5 'startupProbe' <<<"$OUT" | grep -c 'failureThreshold: 300')" = 5
check "readinessProbe polls every 3s, tolerates 30s" test "$(grep -A7 'readinessProbe' <<<"$OUT" | grep -c 'periodSeconds: 3')" -ge 5

# 7. AB#5930: hub authorization mode per hub (controller env), default LogOnly, anything else fails the render
mode() { grep -A1 "name: OCTO_$1HUBAUTHORIZATION__MODE" <<<"$OUT" | grep -o 'value: "[A-Za-z]*"'; }
OUT="$(render)"
check "hub mode defaults to LogOnly (adapter)"  test "$(mode ADAPTER)" = 'value: "LogOnly"'
check "hub mode defaults to LogOnly (operator)" test "$(mode OPERATOR)" = 'value: "LogOnly"'
OUT="$(render --set services.communication.hubAuthorization.adapterMode=Enforce)"
check "adapterMode=Enforce renders, operator stays LogOnly" test "$(mode ADAPTER) $(mode OPERATOR)" = 'value: "Enforce" value: "LogOnly"'
OUT="$(render --set services.communication.hubAuthorization.operatorMode=Enforce)"
check "operatorMode=Enforce renders, adapter stays LogOnly" test "$(mode ADAPTER) $(mode OPERATOR)" = 'value: "LogOnly" value: "Enforce"'
renders_fail "invalid adapterMode fails the render"  "adapterMode must be LogOnly or Enforce" render --set services.communication.hubAuthorization.adapterMode=Bogus
renders_fail "invalid operatorMode fails the render" "operatorMode must be LogOnly or Enforce" render --set services.communication.hubAuthorization.operatorMode=enforce

# 8. AB#5930/AB#5934: opt-in SECRET missing-key guard of the octo-mesh chart (secrets.secretEncryptionRequired)
KEY="$(printf '0123456789abcdef0123456789abcdef' | base64)"   # 32 bytes, dummy
check "guard is off by default: no key ring renders" render
check "guard=false without key renders"         render --set secrets.secretEncryptionRequired=false
renders_fail "guard=true without key fails the render" "SECRET key ring is empty" render --set secrets.secretEncryptionRequired=true
renders_fail "guard=true with unresolved Vault macro fails" "base64-encoded 32-byte key" render --set secrets.secretEncryptionRequired=true --set 'secrets.communicationInstanceSecretKey=$(VAULT_instance_secret_key)'
renders_fail "guard=\"yes\" is rejected"        "must be true or false" render --set secrets.secretEncryptionRequired=yes
check "guard=true with a valid key renders"     render --set secrets.secretEncryptionRequired=true --set "secrets.communicationInstanceSecretKey=$KEY"

# 9. AB#5930/AB#5934: communication operator chart (operator.authentication, clusterSecrets.secretEncryptionRequired).
#    The chart depends on file://../octo-mesh-crds, so it is rendered from a temp copy with the dependency built.
OPSRC="$CHART/../octo-mesh-communication-operator"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cp -R "$OPSRC" "$CHART/../octo-mesh-crds" "$TMP/"
helm dependency build "$TMP/octo-mesh-communication-operator" >/dev/null
op() { helm template o "$TMP/octo-mesh-communication-operator" --set operator.authUri=https://connect.example.test "$@"; }
AUTH=(--set operator.authentication.tenantId=octosystem --set operator.authentication.clientId=cid-render-test)

check "operator renders without authentication" op
check "no authentication => no OPERATOR__AUTHENTICATION env" bash -c "! helm template o '$TMP/octo-mesh-communication-operator' --set operator.authUri=https://connect.example.test | grep -q 'OPERATOR__AUTHENTICATION'"
OUT="$(op "${AUTH[@]}" --set operator.authentication.clientSecret=secret-render-A)"
check "client id/secret are referenced via secretKeyRef (2x)" test "$(grep -A4 -E 'name: OPERATOR__AUTHENTICATION__CLIENT(ID|SECRET)$' <<<"$OUT" | grep -c 'secretKeyRef:')" = 2
check "no literal value for the client id/secret env" test "$(grep -A1 -E 'name: OPERATOR__AUTHENTICATION__CLIENT(ID|SECRET)$' <<<"$OUT" | grep -c 'value:')" = 0
check "credential never appears in clear text"  bash -c '! grep -q -- "$1" <<<"$0"' "$OUT" secret-render-A
SUM_A="$(grep 'checksum/operator-authentication' <<<"$OUT")"
SUM_B="$(op "${AUTH[@]}" --set operator.authentication.clientSecret=secret-render-B | grep 'checksum/operator-authentication')"
check "checksum annotation is rendered"         test -n "$SUM_A"
check "checksum changes when the credential changes" test "$SUM_A" != "$SUM_B"
check "checksum is stable for the same credential" test "$SUM_A" = "$(op "${AUTH[@]}" --set operator.authentication.clientSecret=secret-render-A | grep 'checksum/operator-authentication')"
OUT="$(op --set operator.authentication.tenantId=octosystem --set operator.authentication.existingSecret=my-operator-auth)"
check "existingSecret is referenced by name"    grep -q 'name: "my-operator-auth"' <<<"$OUT"
check "existingSecret renders no chart-owned Secret" bash -c '! grep -q -- "-operator-auth$" <<<"$0"' "$OUT"
renders_fail "clientId without clientSecret fails"  "clientSecret is empty" op "${AUTH[@]}"
renders_fail "clientSecret without clientId fails"  "clientId is empty" op --set operator.authentication.clientSecret=x
renders_fail "existingSecret together with clientId fails" "not both" op "${AUTH[@]}" --set operator.authentication.existingSecret=s
renders_fail "credentials without tenantId fail"    "tenantId is required" op --set operator.authentication.clientId=c --set operator.authentication.clientSecret=s

check "operator guard off by default: no key ring renders" op
renders_fail "operator guard=true without key fails" "SECRET key ring is empty" op --set operator.clusterSecrets.secretEncryptionRequired=true
renders_fail "operator guard=true with unresolved Vault macro fails" "base64-encoded 32-byte key" op --set operator.clusterSecrets.secretEncryptionRequired=true --set 'operator.clusterSecrets.instanceSecretKey=$(VAULT_instance_secret_key)'
check "operator guard=true with a valid key renders" op --set operator.clusterSecrets.secretEncryptionRequired=true --set "operator.clusterSecrets.instanceSecretKey=$KEY"

# 9a. AB#6901: operator.forceClassicWatch -> OPERATOR__FORCECLASSICWATCH (operator AB#6898). Off by default.
check "forceClassicWatch default: no env rendered" bash -c "! helm template o '$TMP/octo-mesh-communication-operator' --set operator.authUri=https://connect.example.test | grep -q 'FORCECLASSICWATCH'"
check "forceClassicWatch=false: no env rendered"   bash -c "! helm template o '$TMP/octo-mesh-communication-operator' --set operator.authUri=https://connect.example.test --set operator.forceClassicWatch=false | grep -q 'FORCECLASSICWATCH'"
OUT="$(op --set operator.forceClassicWatch=true)"
check "forceClassicWatch=true renders OPERATOR__FORCECLASSICWATCH=true once" test "$(grep -A1 'name: OPERATOR__FORCECLASSICWATCH$' <<<"$OUT" | grep -c 'value: "true"')" = 1
check "forceClassicWatch=true renders the env exactly once" test "$(grep -c 'FORCECLASSICWATCH' <<<"$OUT")" = 1
check "forceClassicWatch string \"false\" stays off (not truthy)" bash -c "! helm template o '$TMP/octo-mesh-communication-operator' --set operator.authUri=https://connect.example.test --set-string operator.forceClassicWatch=false | grep -q 'FORCECLASSICWATCH'"
renders_fail "forceClassicWatch garbage value fails" "must be true or false" op --set operator.forceClassicWatch=yes

# 9a2. AB#10423: operator.workloadCommandConcurrency -> OPERATOR__WORKLOADCOMMANDCONCURRENCY. Default 4; 1 is the rollback lever.
OUT="$(op)"
check "workloadCommandConcurrency default renders 4 once" test "$(grep -A1 'name: OPERATOR__WORKLOADCOMMANDCONCURRENCY$' <<<"$OUT" | grep -c 'value: "4"')" = 1
check "workloadCommandConcurrency default renders the env exactly once" test "$(grep -c 'WORKLOADCOMMANDCONCURRENCY' <<<"$OUT")" = 1
OUT="$(op --set operator.workloadCommandConcurrency=1)"
check "workloadCommandConcurrency=1 renders 1" test "$(grep -A1 'name: OPERATOR__WORKLOADCOMMANDCONCURRENCY$' <<<"$OUT" | grep -c 'value: "1"')" = 1
OUT="$(op -f /dev/stdin <<<'operator: {workloadCommandConcurrency: 1}')"
check "workloadCommandConcurrency=1 from a values file renders 1" test "$(grep -A1 'name: OPERATOR__WORKLOADCOMMANDCONCURRENCY$' <<<"$OUT" | grep -c 'value: "1"')" = 1
OUT="$(op --set operator.workloadCommandConcurrency=null)"
check "workloadCommandConcurrency=null renders (no render error)" test -n "$OUT"
check "workloadCommandConcurrency=null renders nothing (operator default)" test "$(grep -c 'WORKLOADCOMMANDCONCURRENCY' <<<"$OUT")" = 0
OUT="$(op -f /dev/stdin <<<'operator: {workloadCommandConcurrency: null}')"
check "workloadCommandConcurrency null in a values file renders nothing" test "$(grep -c 'WORKLOADCOMMANDCONCURRENCY' <<<"$OUT")" = 0
OUT="$(op --set-string operator.workloadCommandConcurrency=4)"
check "workloadCommandConcurrency --set-string 4 renders 4" test "$(grep -A1 'name: OPERATOR__WORKLOADCOMMANDCONCURRENCY$' <<<"$OUT" | grep -c 'value: "4"')" = 1
OUT="$(op --set operator.workloadCommandConcurrency=64)"
check "workloadCommandConcurrency=64 renders 64" test "$(grep -A1 'name: OPERATOR__WORKLOADCOMMANDCONCURRENCY$' <<<"$OUT" | grep -c 'value: "64"')" = 1
renders_fail "workloadCommandConcurrency=0 fails" "must be a whole number from 1 to 64" op --set operator.workloadCommandConcurrency=0
renders_fail "workloadCommandConcurrency=-1 fails" "must be a whole number from 1 to 64" op --set operator.workloadCommandConcurrency=-1
renders_fail "workloadCommandConcurrency=2.5 fails" "must be a whole number from 1 to 64" op --set operator.workloadCommandConcurrency=2.5
renders_fail "workloadCommandConcurrency=four fails" "must be a whole number from 1 to 64" op --set operator.workloadCommandConcurrency=four
renders_fail "workloadCommandConcurrency=65 fails" "must be a whole number from 1 to 64" op --set operator.workloadCommandConcurrency=65
renders_fail "workloadCommandConcurrency=3000000000 fails" "must be a whole number from 1 to 64" op --set operator.workloadCommandConcurrency=3000000000
renders_fail "workloadCommandConcurrency=04 fails" "must be a whole number from 1 to 64" op --set-string operator.workloadCommandConcurrency=04
renders_fail "workloadCommandConcurrency 2.5 from a values file fails" "must be a whole number from 1 to 64" op -f /dev/stdin <<<'operator: {workloadCommandConcurrency: 2.5}'

# 9b. AB#8452: operator.llmGatewayUrl -> OPERATOR__LLMGATEWAYURL (cluster default of the LLM gateway). Empty by default.
OUT="$(op)"
check "llmGatewayUrl default: no env rendered" bash -c "! grep -q 'LLMGATEWAYURL' <<<\"\$1\"" _ "$OUT"
OUT="$(op --set operator.llmGatewayUrl=https://ai.test-2.mm.cloud)"
check "llmGatewayUrl renders OPERATOR__LLMGATEWAYURL with the value once" test "$(grep -A1 'name: OPERATOR__LLMGATEWAYURL$' <<<"$OUT" | grep -c 'value: "https://ai.test-2.mm.cloud"')" = 1
check "llmGatewayUrl with port and path renders" op --set operator.llmGatewayUrl=http://octo-ai.octo.svc.cluster.local:5019/base
renders_fail "llmGatewayUrl without scheme fails" "must be an absolute http(s) URL" op --set operator.llmGatewayUrl=ai.test-2.mm.cloud
renders_fail "llmGatewayUrl with another scheme fails" "must be an absolute http(s) URL" op --set operator.llmGatewayUrl=ftp://ai.test-2.mm.cloud
renders_fail "llmGatewayUrl with user info fails" "must be an absolute http(s) URL" op --set 'operator.llmGatewayUrl=https://user:pw@ai.test-2.mm.cloud'
renders_fail "llmGatewayUrl with a query fails" "must be an absolute http(s) URL" op --set-string 'operator.llmGatewayUrl=https://ai.test-2.mm.cloud?x=1'
renders_fail "llmGatewayUrl with a fragment fails" "must be an absolute http(s) URL" op --set-string 'operator.llmGatewayUrl=https://ai.test-2.mm.cloud#f'
renders_fail "llmGatewayUrl with only blanks fails" "must be an absolute http(s) URL" op --set-string 'operator.llmGatewayUrl= '

# 9c. AB#9563: operator.assetRepositoryServiceUri -> OPERATOR__ASSETREPOSITORYSERVICEURI, set per cluster from the
# cluster's asset repository URL. Empty by default (the adapters keep the REST call of DeployPipeline@1).
OUT="$(op)"
check "assetRepositoryServiceUri default: no env rendered" bash -c "! grep -q 'ASSETREPOSITORYSERVICEURI' <<<\"\$1\"" _ "$OUT"
OUT="$(op --set-string operator.assetRepositoryServiceUri=)"
check "assetRepositoryServiceUri set empty: no env rendered (REST path stays)" bash -c "! grep -q 'ASSETREPOSITORYSERVICEURI' <<<\"\$1\"" _ "$OUT"
OUT="$(op --set operator.assetRepositoryServiceUri=http://octo-mesh-asset-rep-services.octo.svc.cluster.local/)"
check "assetRepositoryServiceUri renders OPERATOR__ASSETREPOSITORYSERVICEURI with the value once" test "$(grep -A1 'name: OPERATOR__ASSETREPOSITORYSERVICEURI$' <<<"$OUT" | grep -c 'value: "http://octo-mesh-asset-rep-services.octo.svc.cluster.local/"')" = 1
check "assetRepositoryServiceUri with port and path renders" op --set operator.assetRepositoryServiceUri=https://assets.test-2.mm.cloud:8443/base
renders_fail "assetRepositoryServiceUri without scheme fails" "must be an absolute http(s) URL" op --set operator.assetRepositoryServiceUri=assets.test-2.mm.cloud
renders_fail "assetRepositoryServiceUri with another scheme fails" "must be an absolute http(s) URL" op --set operator.assetRepositoryServiceUri=ftp://assets.test-2.mm.cloud
renders_fail "assetRepositoryServiceUri with user info fails" "must be an absolute http(s) URL" op --set 'operator.assetRepositoryServiceUri=https://user:pw@assets.test-2.mm.cloud'
ERR="$(op --set 'operator.assetRepositoryServiceUri=https://render-user:render-pw-9563@assets.test-2.mm.cloud' 2>&1 >/dev/null || true)"
check "assetRepositoryServiceUri with user info: the error does not print the value" bash -c "grep -q 'value not shown' <<<\"\$1\" && ! grep -q -e 'render-pw-9563' -e 'render-user' <<<\"\$1\"" _ "$ERR"
# Invariant (6-tyr finding on PR #55): the adapter sends its service-account token to this URL, so plain http only to a
# cluster-internal host (<svc>.<ns>.svc.cluster.local); the error never prints the value.
renders_fail "assetRepositoryServiceUri http to a public host fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://public.example.com
renders_fail "assetRepositoryServiceUri http to a public host with port and path fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://public.example.com:80/base
renders_fail "assetRepositoryServiceUri upper-case HTTP scheme fails" "must be an absolute http(s) URL" op --set operator.assetRepositoryServiceUri=HTTP://public.example.com
renders_fail "assetRepositoryServiceUri upper-case HTTP scheme to a .svc host fails" "must be an absolute http(s) URL" op --set operator.assetRepositoryServiceUri=HTTP://svc-name.ns.svc
renders_fail "assetRepositoryServiceUri http to a host ending in svc.example.com fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://a.svc.example.com
renders_fail "assetRepositoryServiceUri http to a host ending in .svc.cluster.local.evil.io fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://a.svc.cluster.local.evil.io/
renders_fail "assetRepositoryServiceUri http to a dotted IPv4 address fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://203.0.113.7/
renders_fail "assetRepositoryServiceUri http to an integer IPv4 literal fails" "must use https unless the host is cluster-internal" op --set-string operator.assetRepositoryServiceUri=http://3405803783/
renders_fail "assetRepositoryServiceUri http to a hex IPv4 literal fails" "must use https unless the host is cluster-internal" op --set-string operator.assetRepositoryServiceUri=http://0xcb007107/
renders_fail "assetRepositoryServiceUri http to an IPv6 literal fails" "must be an absolute http(s) URL" op --set-string 'operator.assetRepositoryServiceUri=http://[fd00::1]/'
renders_fail "assetRepositoryServiceUri http with a non-numeric port fails" "must be an absolute http(s) URL" op --set-string 'operator.assetRepositoryServiceUri=http://svc-name:x/'
renders_fail "assetRepositoryServiceUri https with a backslash in the host fails" "must be an absolute http(s) URL" op --set-string 'operator.assetRepositoryServiceUri=https://evil\\example.com/'
renders_fail "assetRepositoryServiceUri https with an empty host and a port fails" "must be an absolute http(s) URL" op --set-string 'operator.assetRepositoryServiceUri=https://:443/'
renders_fail "assetRepositoryServiceUri https with a control character in the host fails" "must be an absolute http(s) URL" op --set-string "operator.assetRepositoryServiceUri=https://evil$(printf '\x01').example.com/"
renders_fail "assetRepositoryServiceUri https with a percent-encoded host fails" "must be an absolute http(s) URL" op --set-string 'operator.assetRepositoryServiceUri=https://evil%2eexample.com/'
renders_fail "assetRepositoryServiceUri https with a non-numeric port fails" "must be an absolute http(s) URL" op --set-string 'operator.assetRepositoryServiceUri=https://assets.example.com:x/'
ERR="$(op --set operator.assetRepositoryServiceUri=http://leak-check-9563.example.com/ 2>&1 >/dev/null || true)"
check "assetRepositoryServiceUri http to a public host: the error does not print the value" bash -c "grep -q 'value not shown' <<<\"\$1\" && ! grep -q 'leak-check-9563' <<<\"\$1\"" _ "$ERR"
check "assetRepositoryServiceUri http to <svc>.<ns>.svc.cluster.local with port and path renders" op --set operator.assetRepositoryServiceUri=http://svc-name.ns.svc.cluster.local:8080/base/
# A bare service name and a short *.svc name resolve through the DNS search domains and can reach an
# off-cluster host; no namespace label is refused too.
renders_fail "assetRepositoryServiceUri http to <svc>.<ns>.svc fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://svc-name.ns.svc
renders_fail "assetRepositoryServiceUri http to a bare service name fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://octo-mesh-asset-rep-services/
renders_fail "assetRepositoryServiceUri http to a bare service name with port fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://asset-repo:8080/
renders_fail "assetRepositoryServiceUri http to <svc>.svc.cluster.local without namespace fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://svc-name.svc.cluster.local/
renders_fail "assetRepositoryServiceUri http to <svc>..svc.cluster.local with an empty label fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://svc-name..svc.cluster.local/
renders_fail "assetRepositoryServiceUri http to an upper-case <svc>.<ns>.svc.cluster.local fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://Svc-Name.ns.svc.cluster.local/
renders_fail "assetRepositoryServiceUri http to an upper-case cluster suffix fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://svc-name.ns.svc.Cluster.Local/
renders_fail "assetRepositoryServiceUri http to an extended cluster suffix fails" "must use https unless the host is cluster-internal" op --set operator.assetRepositoryServiceUri=http://svc-name.ns.svc.cluster.local.evil.com/
renders_fail "assetRepositoryServiceUri http to <svc>.<ns>.svc.cluster.local with a trailing dot fails" "must be an absolute http(s) URL" op --set operator.assetRepositoryServiceUri=http://svc-name.ns.svc.cluster.local./
check "assetRepositoryServiceUri https to a public host renders" op --set operator.assetRepositoryServiceUri=https://public.example.com
renders_fail "assetRepositoryServiceUri with a query fails" "must be an absolute http(s) URL" op --set-string 'operator.assetRepositoryServiceUri=https://assets.test-2.mm.cloud?x=1'
renders_fail "assetRepositoryServiceUri with a fragment fails" "must be an absolute http(s) URL" op --set-string 'operator.assetRepositoryServiceUri=https://assets.test-2.mm.cloud#f'
renders_fail "assetRepositoryServiceUri with only blanks fails" "must be an absolute http(s) URL" op --set-string 'operator.assetRepositoryServiceUri= '

# 10. AB#5868: /metrics must not be reachable through the public ingress.
#     Layer 1 (services): /metrics only on a dedicated listener that no Service port and no Ingress backend names.
#     Layer 2 (ingress): nginx answers 404 for /metrics even if a service served it on the routed port.
ing()  { awk 'BEGIN{RS="\n---\n"} /\nkind: Ingress\n/' <<<"$OUT"; }
svc()  { awk 'BEGIN{RS="\n---\n"} /\nkind: Service\n/' <<<"$OUT"; }
OUT="$(render)"
check "ingress answers 404 for /metrics"        grep -qF 'if ($uri ~* "^/+metrics(/.*)?$") { return 404; }' <<<"$(ing)"
# AB#7265: the ingress must never reflect the Origin nor allow credentials
check "default ingress: no \$http_origin reflection"      bash -c '! grep -q "Access-Control-Allow-Origin: .*http_origin" <<<"$0"' "$(ing)"
check "default ingress: no Access-Control-Allow-Credentials" bash -c '! grep -qi "Access-Control-Allow-Credentials" <<<"$0"' "$(ing)"
check "default ingress: no Access-Control-Allow-Origin at all" bash -c '! grep -q "Access-Control-Allow-Origin" <<<"$0"' "$(ing)"
check "no ingress rule names a /metrics path"   bash -c '! grep -qi "path: /*metrics" <<<"$0"' "$(ing)"
check "every ingress backend uses the service port (80)" test "$(grep -c 'number: 80$' <<<"$(ing)")" = "$(grep -c 'number: ' <<<"$(ing)")"
check "default: no Prometheus env or listener"  bash -c '! grep -qE "Observability__PrometheusPort|http://\+:80;|name: metrics$" <<<"$0"' "$OUT"
check "default: ASPNETCORE_URLS is port 80 only (5x)" test "$(grep -A1 'name: ASPNETCORE_URLS' <<<"$OUT" | grep -c 'value: "http://+:80"')" = 5

# 10a. A cluster overlay that replaces the configuration-snippet cannot drop the guard
OUT="$(render --set-string 'ingress.annotations.nginx\.ingress\.kubernetes\.io/configuration-snippet=more_set_headers "X-Test: 1";')"
check "overridden snippet is kept"              grep -qF 'more_set_headers "X-Test: 1";' <<<"$(ing)"
check "overridden snippet still gets the guard" grep -qF 'return 404; }' <<<"$(ing)"
# ... and an overlay that sets no snippet at all (annotations without it) gets the guard as well
OUT="$(render --set ingress.annotations=null)"
check "no snippet in values: guard still rendered" grep -qF 'return 404; }' <<<"$(ing)"

# 10c. AB#7265: optional exact-match origin allowlist; never reflection, never credentials
OUT="$(render --set 'ingress.cors.allowedOrigins={https://studio.example.test,https://admin.example.test:8443}')"
check "allowlist: exact-match if for studio"    grep -qF 'if ($http_origin = "https://studio.example.test") {' <<<"$(ing)"
check "allowlist: ACAO is the literal origin"   grep -qF 'more_set_headers "Access-Control-Allow-Origin: https://studio.example.test" always;' <<<"$(ing)"
check "allowlist: second origin with port"      grep -qF 'more_set_headers "Access-Control-Allow-Origin: https://admin.example.test:8443" always;' <<<"$(ing)"
check "allowlist: Vary: Origin set via more_set_headers" test "$(grep -c 'more_set_headers "Vary: Origin" always;' <<<"$(ing)")" = 2
check "allowlist: no add_header (keeps inherited headers)" bash -c '! grep -q "add_header" <<<"$0"' "$(ing)"
check "allowlist: still no reflection"          bash -c '! grep -q "Access-Control-Allow-Origin: .*http_origin" <<<"$0"' "$(ing)"
check "allowlist: still no credentials"         bash -c '! grep -qi "Access-Control-Allow-Credentials" <<<"$0"' "$(ing)"
check "allowlist: metrics guard kept"           grep -qF 'return 404; }' <<<"$(ing)"
for bad in '*' 'https://*.example.test' 'https://a.example.test/path' 'http://x";}' 'studio.example.test'; do
  renders_fail "allowlist rejects '$bad'" "must be an exact origin" render --set-string "ingress.cors.allowedOrigins[0]=$bad"
done

# 10d. AB#10485: Traefik variant. No configuration snippet; the /metrics guard (AB#5868), the CORS allowlist (AB#7265)
#      and the body size limit (AB#6174) are Traefik Middleware/IngressRoute objects. tests/traefik-e2e.sh checks the
#      same objects against a real Traefik in kind.
kd()   { awk -v k="$1" -v n="$2" 'BEGIN{RS="\n---\n"} $0 ~ ("\nkind: " k "\n") && $0 ~ ("\n  name: " n "\n")' <<<"$OUT"; }
TOUT="$(render -n octo --set ingress.className=traefik)"
OUT="$TOUT"
check "traefik: default renders the Ingress with class traefik" grep -q 'ingressClassName: traefik' <<<"$(ing)"
check "traefik: no configuration-snippet anywhere"           bash -c '! grep -q "configuration-snippet" <<<"$0"' "$OUT"
check "traefik: no nginx annotation on the Ingress"          bash -c '! grep -q "nginx.ingress.kubernetes.io" <<<"$0"' "$(ing)"
check "traefik: Ingress uses the body-size middleware"       grep -qF 'traefik.ingress.kubernetes.io/router.middlewares: octo-t-octo-mesh-body-size@kubernetescrd' <<<"$(ing)"
check "traefik: body size 110m = 115343360 bytes"            grep -qF 'maxRequestBodyBytes: 115343360' <<<"$(kd Middleware t-octo-mesh-body-size)"
check "traefik: guard middleware answers 404"                grep -qF 'rejectStatusCode: 404' <<<"$(kd Middleware t-octo-mesh-metrics-guard)"
check "traefik: guard middleware admits no client"           grep -qF -- '- 255.255.255.255/32' <<<"$(kd Middleware t-octo-mesh-metrics-guard)"
check "traefik: guard route per host (5x)"                   test "$(grep -cF 'PathRegexp(`(?i)^/+metrics(/.*)?$`)' <<<"$(kd IngressRoute t-octo-mesh-metrics-guard)")" = 5
check "traefik: guard route for the identity host"           grep -qF 'Host(`connect.example.test`) && PathRegexp(`(?i)^/+metrics(/.*)?$`)' <<<"$OUT"
check "traefik: guard priority above the CORS routes"        grep -qF 'priority: 100000' <<<"$(kd IngressRoute t-octo-mesh-metrics-guard)"
check "traefik: guard uses TLS secret of the release"        grep -qF 'secretName: t-octo-mesh' <<<"$(kd IngressRoute t-octo-mesh-metrics-guard)"
# Plain HTTP: the Ingress router also serves the web entry point, a route with tls only TLS. The guard exists a
# second time without tls, so http://<host>/metrics is refused as well (must-fix of octo-helm-core#80).
check "traefik: plain-HTTP guard route per host (5x)"        test "$(grep -cF 'PathRegexp(`(?i)^/+metrics(/.*)?$`)' <<<"$(kd IngressRoute t-octo-mesh-metrics-guard-http)")" = 5
check "traefik: plain-HTTP guard has no tls block"           bash -c '! grep -q "tls:" <<<"$0"' "$(kd IngressRoute t-octo-mesh-metrics-guard-http)"
check "traefik: plain-HTTP guard uses the 404 middleware (5x)" test "$(grep -cF -- '- name: t-octo-mesh-metrics-guard' <<<"$(kd IngressRoute t-octo-mesh-metrics-guard-http)")" = 5
check "traefik: plain-HTTP guard has the guard priority"     grep -qF 'priority: 100000' <<<"$(kd IngressRoute t-octo-mesh-metrics-guard-http)"
check "traefik: plain-HTTP guard for the identity host"      grep -qF 'Host(`connect.example.test`) && PathRegexp' <<<"$(kd IngressRoute t-octo-mesh-metrics-guard-http)"
check "traefik: every guard host has an HTTPS and an HTTP route" test "$(grep -cF 'PathRegexp(`(?i)^/+metrics(/.*)?$`)' <<<"$OUT")" = 10
check "traefik: Traefik objects carry the ingress class"     test "$(grep -c 'kubernetes.io/ingress.class: traefik' <<<"$OUT")" = 4
check "traefik: default renders no CORS route or header"     bash -c '! grep -qE "Access-Control-Allow|t-octo-mesh-cors" <<<"$0"' "$OUT"
check "traefik: no Traefik CORS fields (they answer every preflight)" bash -c '! grep -q "accessControl" <<<"$0"' "$OUT"
OUT="$(render -n octo --set ingress.controller=traefik --set ingress.className=public)"
check "traefik: ingress.controller=traefik with another class" grep -q 'name: t-octo-mesh-metrics-guard' <<<"$OUT"
check "traefik: Traefik objects carry class public" grep -q 'kubernetes.io/ingress.class: public' <<<"$OUT"
OUT="$(render --set ingress.controller=nginx --set ingress.className=traefik-old)"
check "traefik: ingress.controller=nginx wins over the class name" grep -qF 'return 404; }' <<<"$(ing)"
check "traefik: nginx renders no Traefik object"             bash -c '! grep -q "traefik.io/v1alpha1" <<<"$0"' "$OUT"
check "nginx default renders no Traefik object"              bash -c '! grep -q "traefik.io/v1alpha1" <<<"$0"' "$(render)"
renders_fail "traefik: unknown controller fails"             "must be nginx or traefik" render --set ingress.controller=haproxy
# Body size: an explicit nginx proxy-body-size annotation wins, 0 or empty = no limit, invalid sizes fail
OUT="$(render -n octo --set ingress.className=traefik --set-string 'ingress.annotations.nginx\.ingress\.kubernetes\.io/proxy-body-size=4m')"
check "traefik: nginx proxy-body-size annotation sets the limit (4m)" grep -qF 'maxRequestBodyBytes: 4194304' <<<"$OUT"
check "traefik: ... and is not copied to the Ingress"        bash -c '! grep -q "proxy-body-size" <<<"$0"' "$(ing)"
for z in 0 ""; do
  OUT="$(render -n octo --set ingress.className=traefik --set-string "ingress.proxyBodySize=$z")"
  check "traefik: proxyBodySize='$z' renders no body-size middleware" bash -c '! grep -q "body-size" <<<"$0"' "$OUT"
done
OUT="$(render -n octo --set ingress.className=traefik --set-string ingress.proxyBodySize=512k)"
check "traefik: 512k = 524288 bytes"                         grep -qF 'maxRequestBodyBytes: 524288' <<<"$OUT"
for bad in 10mb 1.5m -1 1t '1m;'; do
  renders_fail "traefik: body size '$bad' fails"              "nginx size syntax" render --set ingress.className=traefik --set-string "ingress.proxyBodySize=$bad"
done
# AB#10485 (Tyr F2): the body-size Middleware buffers the request only, with a bounded memory spool, and streams every
# response as ingress-nginx did (downloads, SSE, SignalR). ingress.traefik.memRequestBodySize, default 1m.
BS() { kd Middleware t-octo-mesh-body-size; }
OUT="$TOUT"
check "traefik: body-size Middleware streams responses (disableResponseBuffer)" grep -qxF '    disableResponseBuffer: true' <<<"$(BS)"
check "traefik: body-size Middleware keeps request buffering on" bash -c '! grep -q "disableRequestBuffer" <<<"$0"' "$(BS)"
check "traefik: default request memory spool 1m = 1048576 bytes" grep -qxF '    memRequestBodyBytes: 1048576' <<<"$(BS)"
check "traefik: no response body limit or spool"            bash -c '! grep -qE "maxResponseBodyBytes|memResponseBodyBytes" <<<"$0"' "$OUT"
check "traefik: every buffering block streams responses"    test "$(grep -c '^  buffering:$' <<<"$OUT")" = "$(grep -cxF '    disableResponseBuffer: true' <<<"$OUT")"
check "traefik: exactly one buffering block"                test "$(grep -c '^  buffering:$' <<<"$OUT")" = 1
for mem in 512k:524288 8m:8388608 4096:4096 2M:2097152; do
  OUT="$(render -n octo --set ingress.className=traefik --set-string "ingress.traefik.memRequestBodySize=${mem%%:*}")"
  check "traefik: memRequestBodySize ${mem%%:*} = ${mem##*:} bytes" grep -qxF "    memRequestBodyBytes: ${mem##*:}" <<<"$(BS)"
  check "traefik: memRequestBodySize ${mem%%:*} keeps the body limit" grep -qxF '    maxRequestBodyBytes: 115343360' <<<"$(BS)"
done
OUT="$(render -n octo --set ingress.className=traefik --set ingress.traefik.memRequestBodySize=65536)"
check "traefik: memRequestBodySize as a number (65536)"     grep -qxF '    memRequestBodyBytes: 65536' <<<"$(BS)"
MEMF="$TMP/traefik-mem-request.yaml"
printf 'ingress:\n  traefik:\n    memRequestBodySize: 2097152\n' >"$MEMF"
OUT="$(render -n octo --set ingress.className=traefik -f "$MEMF")"
check "traefik: memRequestBodySize as a number in a values file" grep -qxF '    memRequestBodyBytes: 2097152' <<<"$(BS)"
for unset in 'ingress.traefik.memRequestBodySize=null' 'ingress.traefik=null'; do
  OUT="$(render -n octo --set ingress.className=traefik --set "$unset")"
  check "traefik: $unset keeps the 1m spool"               grep -qxF '    memRequestBodyBytes: 1048576' <<<"$(BS)"
done
OUT="$(render -n octo --set ingress.className=traefik --set-string ingress.traefik.memRequestBodySize=)"
check "traefik: empty memRequestBodySize keeps the 1m spool" grep -qxF '    memRequestBodyBytes: 1048576' <<<"$(BS)"
OUT="$(render -n octo --set ingress.className=traefik --set-string 'ingress.annotations.nginx\.ingress\.kubernetes\.io/proxy-body-size=4m' --set-string ingress.traefik.memRequestBodySize=256k \
  --set 'ingress.cors.allowedOrigins={https://studio.example.test}')"
check "traefik: annotation limit 4m with 256k spool"         test "$(grep -cxE '    (maxRequestBodyBytes: 4194304|memRequestBodyBytes: 262144|disableResponseBuffer: true)' <<<"$(BS)")" = 3
check "traefik: CORS routes use the same streaming Middleware" test "$(grep -cF 'name: t-octo-mesh-body-size' <<<"$(kd IngressRoute t-octo-mesh-cors)")" = 5
for bad in 0 0k 10mb 1.5m -1 1t '1m;' 9999999999; do
  renders_fail "traefik: memRequestBodySize '$bad' fails"  "ingress.traefik.memRequestBodySize" render --set ingress.className=traefik --set-string "ingress.traefik.memRequestBodySize=$bad"
done
renders_fail "traefik: fractional memRequestBodySize via --set fails" "nginx size syntax" render --set ingress.className=traefik --set ingress.traefik.memRequestBodySize=1.5
printf 'ingress:\n  traefik:\n    memRequestBodySize: 1048576.5\n' >"$MEMF"
renders_fail "traefik: fractional memRequestBodySize number in a values file fails" "must be a whole number" render --set ingress.className=traefik -f "$MEMF"
printf 'ingress:\n  traefik:\n    memRequestBodySize: 0\n' >"$MEMF"
renders_fail "traefik: memRequestBodySize number 0 in a values file fails" "must be more than 0 bytes" render --set ingress.className=traefik -f "$MEMF"
renders_fail "traefik: non-map ingress.traefik fails"       "ingress.traefik must be a map" render --set ingress.className=traefik --set-string ingress.traefik=1m
OUT="$(render -n octo --set ingress.className=traefik --set-string ingress.proxyBodySize=0)"
check "traefik: proxyBodySize 0: no buffering at all (request and response stream)" bash -c '! grep -q "buffering:" <<<"$0"' "$OUT"
# Tyr abuse case "memRequestBodySize set far above maxRequestBodyBytes (e.g. 999999999g) effectively removes the memory
# bound": more than 64m fails the render, and the spool never exceeds the body limit (Kassandra minor 1).
for huge in 999999999g 65m 67108865 1g; do
  renders_fail "traefik: memRequestBodySize '$huge' above the 64m ceiling fails" "must be at most 64m" render --set ingress.className=traefik --set-string "ingress.traefik.memRequestBodySize=$huge"
done
OUT="$(render -n octo --set ingress.className=traefik --set-string ingress.traefik.memRequestBodySize=64m)"
check "traefik: memRequestBodySize 64m (the ceiling) renders 67108864" grep -qxF '    memRequestBodyBytes: 67108864' <<<"$(BS)"
OUT="$(render -n octo --set ingress.className=traefik --set-string ingress.proxyBodySize=512k)"
check "traefik: default 1m spool above a 512k limit renders the limit" test "$(grep -cxE '    (maxRequestBodyBytes|memRequestBodyBytes): 524288' <<<"$(BS)")" = 2
OUT="$(render -n octo --set ingress.className=traefik --set-string 'ingress.annotations.nginx\.ingress\.kubernetes\.io/proxy-body-size=256k' --set-string ingress.traefik.memRequestBodySize=64m)"
check "traefik: 64m spool above a 256k annotation limit renders the limit" test "$(grep -cxE '    (maxRequestBodyBytes|memRequestBodyBytes): 262144' <<<"$(BS)")" = 2
renders_fail "traefik: an oversized spool fails even without a body limit" "must be at most 64m" render --set ingress.className=traefik --set-string ingress.proxyBodySize=0 --set-string ingress.traefik.memRequestBodySize=999999999g
# Tyr abuse case "Concurrent large uploads exhaust the Traefik pod's ephemeral storage through the request spool file":
# the chart's part is that no route spools more than maxRequestBodyBytes per request. Every router of the release
# (Ingress and every CORS route, HTTPS and plain HTTP) carries the body-size Middleware, whose limit is finite and whose
# memory part is bounded. Sizing the Traefik pod's ephemeral storage is the Traefik deployment's (Known limitations).
OUT="$(render -n octo --set ingress.className=traefik --set 'ingress.cors.allowedOrigins={https://studio.example.test,https://admin.example.test:8443}')"
check "traefik spool bound: the Ingress router carries the body-size Middleware" grep -qF 'router.middlewares: octo-t-octo-mesh-body-size@kubernetescrd' <<<"$(ing)"
check "traefik spool bound: every CORS route (HTTPS and HTTP) carries it" \
  test "$(grep -c '^  - kind: Rule$' <<<"$(kd IngressRoute t-octo-mesh-cors; kd IngressRoute t-octo-mesh-cors-http)")" = "$(grep -cF -- '- name: t-octo-mesh-body-size' <<<"$(kd IngressRoute t-octo-mesh-cors; kd IngressRoute t-octo-mesh-cors-http)")"
check "traefik spool bound: the limit is finite (110m) and the spool 1m" test "$(grep -cxE '    (maxRequestBodyBytes: 115343360|memRequestBodyBytes: 1048576)' <<<"$(BS)")" = 2
# Tyr abuse case "ingress-nginx core (octo-mesh) render stays byte-identical to main, so no Traefik config leaks into
# nginx clusters": the nginx Ingress equals tests/golden/ingress-nginx.yaml (rendered from main before this change,
# CORS allowlist set), no Traefik object or field is rendered, and ingress.traefik changes nothing under nginx.
NGOLD="$CHART/tests/golden/ingress-nginx.yaml"
ngx_ing() { render -n octo --set 'ingress.cors.allowedOrigins={https://studio.example.test}' "$@" | awk 'BEGIN{RS="\n---\n"} /\nkind: Ingress\n/ {print}'; }
check "nginx: Ingress byte-identical to the pre-Traefik golden" test "$(ngx_ing)" = "$(cat "$NGOLD")"
check "nginx: Ingress byte-identical with memRequestBodySize set" test "$(ngx_ing --set-string ingress.traefik.memRequestBodySize=8m)" = "$(cat "$NGOLD")"
NOUT="$(render -n octo)"
check "nginx: ingress.traefik changes nothing in the whole render" test "$(render -n octo --set-string ingress.traefik.memRequestBodySize=64m)" = "$NOUT"
check "nginx: ingress.traefik=null changes nothing in the whole render" test "$(render -n octo --set ingress.traefik=null)" = "$NOUT"
check "nginx: no Traefik object or buffering field anywhere" bash -c '! grep -qE "traefik.io/v1alpha1|memRequestBodyBytes|disableResponseBuffer|maxRequestBodyBytes" <<<"$0"' "$NOUT"
# Own router middlewares stay on the Ingress (after the body size) and are carried over to the CORS routes
OUT="$(render -n octo --set ingress.className=traefik --set-string 'ingress.annotations.traefik\.ingress\.kubernetes\.io/router\.middlewares=octo-auth@kubernetescrd' \
  --set 'ingress.cors.allowedOrigins={https://studio.example.test,https://admin.example.test:8443}')"
check "traefik: own middleware kept after the body size"     grep -qF 'router.middlewares: octo-t-octo-mesh-body-size@kubernetescrd,octo-auth@kubernetescrd' <<<"$(ing)"
check "traefik: CORS route per host and origin (10x)"        test "$(grep -cF 'Header(`Origin`' <<<"$(kd IngressRoute t-octo-mesh-cors)")" = 10
check "traefik: CORS route matches the exact origin"         grep -qF 'Host(`connect.example.test`) && Header(`Origin`, `https://admin.example.test:8443`)' <<<"$OUT"
check "traefik: CORS routes carry the own middleware (10x)"  test "$(grep -cF 'name: "octo-auth@kubernetescrd"' <<<"$(kd IngressRoute t-octo-mesh-cors)")" = 10
check "traefik: CORS routes carry the body size (10x)"       test "$(grep -cF 'name: t-octo-mesh-body-size' <<<"$(kd IngressRoute t-octo-mesh-cors)")" = 10
check "traefik: ACAO is the literal origin"                  grep -qF 'Access-Control-Allow-Origin: "https://studio.example.test"' <<<"$(kd Middleware t-octo-mesh-cors-0)"
check "traefik: Vary: Origin"                                grep -qF 'Vary: "Origin"' <<<"$(kd Middleware t-octo-mesh-cors-1)"
check "traefik: second origin with port"                     grep -qF 'Access-Control-Allow-Origin: "https://admin.example.test:8443"' <<<"$(kd Middleware t-octo-mesh-cors-1)"
check "traefik: allowlist never reflects or allows credentials" bash -c '! grep -qiE "http_origin|Allow-Credentials|accessControl" <<<"$0"' "$OUT"
check "traefik: guard outranks the CORS routes"              grep -qF 'priority: 50000' <<<"$(kd IngressRoute t-octo-mesh-cors)"
check "traefik: plain-HTTP CORS route per host and origin (10x)" test "$(grep -cF 'Header(`Origin`' <<<"$(kd IngressRoute t-octo-mesh-cors-http)")" = 10
check "traefik: plain-HTTP CORS routes have no tls block"    bash -c '! grep -q "tls:" <<<"$0"' "$(kd IngressRoute t-octo-mesh-cors-http)"
check "traefik: plain-HTTP CORS routes carry body size and own middleware (10x each)" \
  test "$(grep -cF 'name: t-octo-mesh-body-size' <<<"$(kd IngressRoute t-octo-mesh-cors-http)")/$(grep -cF 'name: "octo-auth@kubernetescrd"' <<<"$(kd IngressRoute t-octo-mesh-cors-http)")" = 10/10
# router.tls makes the Ingress TLS-only: no plain-HTTP CORS route may serve an allowlisted Origin over HTTP (AB#10485,
# Kassandra round 1); the plain-HTTP /metrics guard (404 only) stays.
for tlsval in true True TRUE 1 t; do
  OUT="$(render -n octo --set ingress.className=traefik --set-string "ingress.annotations.traefik\.ingress\.kubernetes\.io/router\.tls=$tlsval" --set "ingress.cors.allowedOrigins={https://studio.example.test,https://admin.example.test:8443}")"
  check "traefik: router.tls=$tlsval renders"                   grep -qF 'kind: IngressRoute' <<<"$OUT"
  check "traefik: router.tls=$tlsval: no plain-HTTP CORS route"  test -z "$(kd IngressRoute t-octo-mesh-cors-http)"
  check "traefik: router.tls=$tlsval: TLS CORS route kept (10x)" test "$(grep -cF 'Header(`Origin`' <<<"$(kd IngressRoute t-octo-mesh-cors)")" = 10
  check "traefik: router.tls=$tlsval: plain-HTTP guard kept"     grep -qF 'priority: 100000' <<<"$(kd IngressRoute t-octo-mesh-metrics-guard-http)"
done
# Any router.tls.* sub-key also makes Traefik's Ingress router TLS-only (Tyr medium on 9f790e15): certresolver alone,
# options alone, domains.* alone - each leaves the plain-HTTP CORS copy out (fail closed).
for tlskey in 'router\.tls\.certresolver=le' 'router\.tls\.options=octo-tls@kubernetescrd' 'router\.tls\.domains\.0\.main=example\.test' 'router\.tls\.domains\.0\.sans=a\.example\.test'; do
  OUT="$(render -n octo --set ingress.className=traefik --set-string "ingress.annotations.traefik\.ingress\.kubernetes\.io/$tlskey" --set "ingress.cors.allowedOrigins={https://studio.example.test,https://admin.example.test:8443}")"
  check "traefik: $tlskey alone: no plain-HTTP CORS route"      test -z "$(kd IngressRoute t-octo-mesh-cors-http)"
  check "traefik: $tlskey alone: TLS CORS route kept (10x)"     test "$(grep -cF 'Header(`Origin`' <<<"$(kd IngressRoute t-octo-mesh-cors)")" = 10
  check "traefik: $tlskey alone: plain-HTTP guard kept"         grep -qF 'priority: 100000' <<<"$(kd IngressRoute t-octo-mesh-metrics-guard-http)"
done
for tlsval in tRuE T; do
  OUT="$(render -n octo --set ingress.className=traefik --set-string "ingress.annotations.traefik\.ingress\.kubernetes\.io/router\.tls=$tlsval" --set "ingress.cors.allowedOrigins={https://studio.example.test}")"
  check "traefik: router.tls=$tlsval (mixed case, fail closed): no plain-HTTP CORS route" test -z "$(kd IngressRoute t-octo-mesh-cors-http)"
done
# Traefik matches the annotation key after its prefix case-insensitively (Ariadne run 14, Traefik v3.8.3 on kind:
# Router.TLS=true makes the Ingress TLS-only), so a mixed-case key also leaves the plain-HTTP CORS copy out.
for tlskey in 'Router\.TLS=true' 'router\.TLS\.certResolver=x' 'ROUTER\.TLS\.CERTRESOLVER=x'; do
  OUT="$(render -n octo --set ingress.className=traefik --set-string "ingress.annotations.traefik\.ingress\.kubernetes\.io/$tlskey" --set "ingress.cors.allowedOrigins={https://studio.example.test}")"
  check "traefik: key $tlskey renders"                          grep -qF 'kind: IngressRoute' <<<"$OUT"
  check "traefik: key $tlskey (mixed case): no plain-HTTP CORS route" test -z "$(kd IngressRoute t-octo-mesh-cors-http)"
  check "traefik: key $tlskey: TLS CORS route kept (5x)"        test "$(grep -cF 'Header(`Origin`' <<<"$(kd IngressRoute t-octo-mesh-cors)")" = 5
done
for tlskey in 'router\.TLS\.certResolver=x' 'ROUTER\.TLS\.CERTRESOLVER=x'; do
  OUT="$(render -n octo --set ingress.className=traefik --set-string "ingress.annotations.traefik\.ingress\.kubernetes\.io/$tlskey" --set "ingress.cors.allowedOrigins={https://studio.example.test}")"
  check "traefik: key $tlskey: TLS CORS route uses the cert resolver" grep -qF 'certResolver: x' <<<"$(kd IngressRoute t-octo-mesh-cors)"
done
OUT="$(render -n octo --set ingress.className=traefik --set-string 'ingress.annotations.traefik\.ingress\.kubernetes\.io/router\.tls\.certresolver=' --set "ingress.cors.allowedOrigins={https://studio.example.test}")"
check "traefik: empty router.tls.certresolver keeps the plain-HTTP CORS route" test "$(grep -cF 'Header(`Origin`' <<<"$(kd IngressRoute t-octo-mesh-cors-http)")" = 5
# AB#11834 frozen case "server-alias or *-snippet at any depth": under Traefik no such annotation reaches any rendered
# object of octo-mesh (the nginx keys are dropped). The controller refuses them in workload values:
# ServerAliasOrSnippet_AtAnyDepth_InValuesYaml_IsRefused / _ByOverridePath_IsRefused (WorkloadHostnameClaimGuardTests).
for ann in server-snippet configuration-snippet auth-snippet stream-snippet server-alias; do
  OUT="$(render -n octo --set ingress.className=traefik --set-string "ingress.annotations.nginx\.ingress\.kubernetes\.io/$ann=evil.example.test")"
  check "traefik: nginx $ann annotation reaches no rendered object" bash -c '! grep -qE "(snippet|server-alias)" <<<"$0"' "$OUT"
done
for tlsval in false 0; do
  OUT="$(render -n octo --set ingress.className=traefik --set-string "ingress.annotations.traefik\.ingress\.kubernetes\.io/router\.tls=$tlsval" --set "ingress.cors.allowedOrigins={https://studio.example.test,https://admin.example.test:8443}")"
  check "traefik: router.tls=$tlsval keeps the plain-HTTP CORS route" test "$(grep -cF 'Header(`Origin`' <<<"$(kd IngressRoute t-octo-mesh-cors-http)")" = 10
done
OUT="$TOUT"
for bad in '*' 'https://*.example.test' 'https://a.example.test/path' 'https://x`)||Host(`y' 'studio.example.test'; do
  renders_fail "traefik: allowlist rejects '$bad'"            "must be an exact origin" render --set ingress.className=traefik --set-string "ingress.cors.allowedOrigins[0]=$bad"
done
# Entry points and cert resolver of the Ingress are carried over to the IngressRoutes; tlsExtra leaves the store's certs
OUT="$(render -n octo --set ingress.className=traefik --set-string 'ingress.annotations.traefik\.ingress\.kubernetes\.io/router\.entrypoints=websecure' \
  --set-string 'ingress.annotations.traefik\.ingress\.kubernetes\.io/router\.tls\.certresolver=le' \
  --set 'ingress.tlsExtra[0].hosts[0]=*.example.test' --set 'ingress.tlsExtra[0].secretName=wild')"
check "traefik: entry points carried over"                   grep -qF -- '- websecure' <<<"$(kd IngressRoute t-octo-mesh-metrics-guard)"
check "traefik: cert resolver carried over"                  grep -qF 'certResolver: le' <<<"$(kd IngressRoute t-octo-mesh-metrics-guard)"
check "traefik: tlsExtra: no release secret on the route"    bash -c '! grep -q "secretName: t-octo-mesh" <<<"$0"' "$(kd IngressRoute t-octo-mesh-metrics-guard)"
check "traefik: entry points carried over to the plain-HTTP guard" grep -qF -- '- websecure' <<<"$(kd IngressRoute t-octo-mesh-metrics-guard-http)"
check "traefik: tlsExtra kept on the Ingress"                grep -qF 'secretName: wild' <<<"$(ing)"
# Traefik reads router.* keys case-insensitively after the prefix (AB#10485, Ariadne run 14): a camelCase
# router.EntryPoints puts the plain-HTTP CORS copy on websecure only, never on web; Router.Middlewares is carried to
# the CORS routes and joined into the one lower-case key on the Ingress.
for epkey in 'router\.EntryPoints' 'ROUTER\.ENTRYPOINTS'; do
  OUT="$(render -n octo --set ingress.className=traefik --set-string "ingress.annotations.traefik\.ingress\.kubernetes\.io/$epkey=websecure" --set "ingress.cors.allowedOrigins={https://studio.example.test}")"
  check "traefik: $epkey renders a plain-HTTP CORS copy to check"  grep -qF 'Header(`Origin`' <<<"$(kd IngressRoute t-octo-mesh-cors-http)"
  check "traefik: $epkey: plain-HTTP CORS copy on websecure only"  grep -qF -- '- websecure' <<<"$(kd IngressRoute t-octo-mesh-cors-http)"
  check "traefik: $epkey: no CORS route on web"                    bash -c '! grep -qE "^    - web$" <<<"$0"' "$(kd IngressRoute t-octo-mesh-cors-http)$(kd IngressRoute t-octo-mesh-cors)"
done
for mwkey in 'Router\.Middlewares' 'router\.MIDDLEWARES'; do
  OUT="$(render -n octo --set ingress.className=traefik --set-string "ingress.annotations.traefik\.ingress\.kubernetes\.io/$mwkey=octo-auth@kubernetescrd" --set "ingress.cors.allowedOrigins={https://studio.example.test,https://admin.example.test:8443}")"
  check "traefik: $mwkey: CORS routes carry the own middleware (10x)"       test "$(grep -cF 'name: "octo-auth@kubernetescrd"' <<<"$(kd IngressRoute t-octo-mesh-cors)")" = 10
  check "traefik: $mwkey: plain-HTTP CORS routes carry it too (10x)"        test "$(grep -cF 'name: "octo-auth@kubernetescrd"' <<<"$(kd IngressRoute t-octo-mesh-cors-http)")" = 10
  check "traefik: $mwkey: one lower-case key on the Ingress, after the body size" grep -qF 'router.middlewares: octo-t-octo-mesh-body-size@kubernetescrd,octo-auth@kubernetescrd' <<<"$(ing)"
  check "traefik: $mwkey: the mixed-case key is not left on the Ingress"    bash -c '! grep -qiE "router\.middlewares" <<<"$0" || test "$(grep -ciE "router\.middlewares" <<<"$0")" = 1' "$(ing)"
done
# HTTP activator (AB#4923): under Traefik the operator runs it on the class octo-ondemand (operator.ingress.onDemand),
# so the flag renders under both controllers (the render no longer fails under Traefik)
check "traefik: activatorEnabled renders the flag"           grep -qF 'OCTO_COMMUNICATIONCONTROLLER__ACTIVATORENABLED' <<<"$(render --set ingress.className=traefik --set services.communication.activatorEnabled=true)"
check "traefik: activatorEnabled renders with ingress.controller=traefik" grep -qF 'OCTO_COMMUNICATIONCONTROLLER__ACTIVATORENABLED' <<<"$(render --set ingress.controller=traefik --set ingress.className=public --set services.communication.activatorEnabled=true)"
check "nginx: activatorEnabled still renders the flag"       grep -qF 'OCTO_COMMUNICATIONCONTROLLER__ACTIVATORENABLED' <<<"$(render --set services.communication.activatorEnabled=true)"
check "traefik: activator off renders no flag"               bash -c '! grep -q "ACTIVATORENABLED" <<<"$0"' "$TOUT"
OUT="$(render --set ingress.className=traefik --set ingress.enabled=false)"
check "traefik: ingress disabled renders no Traefik object"  bash -c '! grep -q "traefik.io/v1alpha1" <<<"$0"' "$OUT"

# 10b. Opt-in internal listener: container port + env only, never a Service port or an ingress backend
OUT="$(render --set observability.prometheusPort=9464)"
check "prometheusPort adds the internal listener to ASPNETCORE_URLS (5x)" test "$(grep -c 'value: "http://+:80;http://+:9464"' <<<"$OUT")" = 5
check "prometheusPort sets Observability__PrometheusPort (5x)" test "$(grep -A1 'name: Observability__PrometheusPort' <<<"$OUT" | grep -c 'value: "9464"')" = 5
check "prometheusPort renders a metrics container port (5x)" test "$(grep -c 'containerPort: 9464' <<<"$OUT")" = 5
check "no Service exposes the metrics port"     bash -c '! grep -q 9464 <<<"$0"' "$(svc)"
check "no ingress backend uses the metrics port" bash -c '! grep -q 9464 <<<"$0"' "$(ing)"
check "ingress guard is still rendered with the listener on" grep -qF 'return 404; }' <<<"$(ing)"

# 11. AB#6726: the identity service no longer reads IdentityServerLicenseKey / AutoMapperLicenseKey
OUT="$(render)"
check "identity renders no license key env vars" bash -c '! grep -qiE "IdentityServerLicenseKey|AutoMapperLicenseKey" <<<"$0"' "$OUT"
check "identity env block is still rendered (INSTANCEPREFIX)" grep -q 'name: OCTO_IDENTITY__INSTANCEPREFIX' <<<"$OUT"
# A pipeline that still passes the removed values must not break the render, and must not bring the env vars back
OUT="$(render --set services.identity.identityServerLicenseKey=x --set services.identity.autoMapperLicenseKey=y)"
check "old --set license values render without error" test -n "$OUT"
check "old --set license values are ignored"     bash -c '! grep -qiE "LicenseKey" <<<"$0"' "$OUT"

# 12. AB#6834: user-token tenant gate mode on assetRepository and communication (identity: section 12a), default LogOnly
V=OCTO_TENANTAUTHORIZATION__USERTOKENENFORCEMENT
dep() { awk -v n="$1" 'BEGIN{RS="\n---\n"} /\nkind: Deployment\n/ && $0 ~ ("name: [^\n]*" n "\n")' <<<"$OUT"; }
gate() { grep -A1 "name: $V" <<<"$(dep "$1")" | grep -o 'value: "[A-Za-z]*"' | tr '\n' ' '; }
OUT="$(render)"
check "gate mode defaults to LogOnly (asset repository)" test "$(gate asset-rep-services)" = 'value: "LogOnly" '
check "gate mode defaults to LogOnly (communication)"    test "$(gate communication-controller-services)" = 'value: "LogOnly" '
check "default renders the variable three times (with identity)" test "$(grep -c "name: $V" <<<"$OUT")" = 3
OUT="$(render --set services.assetRepository.userTokenEnforcement=Enforce)"
check "assetRepository=Enforce renders, communication stays LogOnly" test "$(gate asset-rep-services)$(gate communication-controller-services)" = 'value: "Enforce" value: "LogOnly" '
OUT="$(render --set services.communication.userTokenEnforcement=Enforce)"
check "communication=Enforce renders, asset repository stays LogOnly" test "$(gate asset-rep-services)$(gate communication-controller-services)" = 'value: "LogOnly" value: "Enforce" '
OUT="$(render --set services.assetRepository.userTokenEnforcement=LogOnly --set services.communication.userTokenEnforcement=LogOnly)"
check "explicit LogOnly: asset, communication and identity default LogOnly" test "$(grep -A1 "name: $V" <<<"$OUT" | grep -c 'value: "LogOnly"')" = 3
OUT="$(render --set services.assetRepository.userTokenEnforcement=Enforce --set services.communication.userTokenEnforcement=Enforce)"
check "asset+communication Enforce render Enforce, identity stays LogOnly" test "$(grep -A1 "name: $V" <<<"$OUT" | grep -c 'value: "Enforce"')$(gate identity)" = '2value: "LogOnly" '
for svc in bot platform; do
  check "$svc deployment carries no gate variable" bash -c '! grep -q "$1" <<<"$0"' "$(dep "$svc")" "$V"
done
check "identity deployment was found (test is not vacuous)" test -n "$(dep identity)"
check "variable only inside the three deployments"       test "$(grep -c "name: $V" <<<"$(dep asset-rep-services)$(dep communication-controller-services)$(dep identity)")" = 3
renders_fail "invalid asset repository value fails the render" "services.assetRepository.userTokenEnforcement must be LogOnly or Enforce" render --set services.assetRepository.userTokenEnforcement=Bogus
renders_fail "invalid communication value fails the render"    "services.communication.userTokenEnforcement must be LogOnly or Enforce" render --set services.communication.userTokenEnforcement=enforce

# 12a. AB#9017 (AB#9000): identity renders both tenant authorization modes, chart default LogOnly
S=OCTO_TENANTAUTHORIZATION__SERVICETOKENENFORCEMENT
mode() { grep -A1 "name: $1" <<<"$(dep identity)" | grep -o 'value: "[A-Za-z]*"' | tr '\n' ' '; }
OUT="$(render)"
check "identity user-token mode defaults to LogOnly"     test "$(mode $V)" = 'value: "LogOnly" '
check "identity service-token mode defaults to LogOnly"  test "$(mode $S)" = 'value: "LogOnly" '
check "service-token mode is rendered only on identity"  test "$(grep -c "name: $S" <<<"$OUT")" = 1
OUT="$(render --set services.identity.userTokenEnforcement=Enforce --set services.identity.serviceTokenEnforcement=Enforce)"
check "identity Enforce/Enforce renders both"            test "$(mode $V)$(mode $S)" = 'value: "Enforce" value: "Enforce" '
check "identity Enforce leaves asset repository LogOnly" test "$(gate asset-rep-services)" = 'value: "LogOnly" '
OUT="$(render --set services.identity.userTokenEnforcement=LogOnly --set services.identity.serviceTokenEnforcement=LogOnly)"
check "identity explicit LogOnly/LogOnly renders both"   test "$(mode $V)$(mode $S)" = 'value: "LogOnly" value: "LogOnly" '
OUT="$(render --set services.identity.serviceTokenEnforcement=Disabled)"
check "identity service-token Disabled renders"          test "$(mode $S)" = 'value: "Disabled" '
renders_fail "invalid identity user-token value fails the render"    "services.identity.userTokenEnforcement must be LogOnly or Enforce" render --set services.identity.userTokenEnforcement=Disabled
renders_fail "invalid identity service-token value fails the render" "services.identity.serviceTokenEnforcement must be LogOnly, Enforce or Disabled" render --set services.identity.serviceTokenEnforcement=enforce
# A YAML boolean or number must fail instead of silently becoming LogOnly; "" or null keep the chart default
renders_fail "identity user-token false fails the render"     "services.identity.userTokenEnforcement must be LogOnly or Enforce, got 'false'" render --set services.identity.userTokenEnforcement=false
renders_fail "identity service-token 0 fails the render"      "services.identity.serviceTokenEnforcement must be LogOnly, Enforce or Disabled, got '0'" render --set services.identity.serviceTokenEnforcement=0
renders_fail "asset repository user-token false fails the render" "services.assetRepository.userTokenEnforcement must be LogOnly or Enforce, got 'false'" render --set services.assetRepository.userTokenEnforcement=false
OUT="$(render --set services.identity.userTokenEnforcement= --set services.identity.serviceTokenEnforcement=null)"
check "identity empty/null values fall back to LogOnly"  test "$(mode $V)$(mode $S)" = 'value: "LogOnly" value: "LogOnly" '

# 13. Bot artifact store S3: the CrateDB-side endpoint is rendered only when set
S3="--set services.bot.artifactStorage.provider=S3 --set services.bot.artifactStorage.s3.bucket=b --set services.bot.artifactStorage.s3.serviceUrl=http://store.example.test:8333"
OUT="$(render $S3)"
check "S3 without crateDbServiceUrl renders the service URL"  grep -q 'name: OCTO_ARTIFACTSTORAGE__S3__SERVICEURL' <<<"$OUT"
check "S3 without crateDbServiceUrl renders no CRATEDBSERVICEURL" bash -c '! grep -q "OCTO_ARTIFACTSTORAGE__S3__CRATEDBSERVICEURL" <<<"$0"' "$OUT"
OUT="$(render $S3 --set services.bot.artifactStorage.s3.crateDbServiceUrl=http://store.crate.test:8333)"
check "S3 with crateDbServiceUrl renders CRATEDBSERVICEURL once" test "$(grep -c 'name: OCTO_ARTIFACTSTORAGE__S3__CRATEDBSERVICEURL' <<<"$OUT")" = 1
check "CRATEDBSERVICEURL carries the value"                   test "$(grep -A1 'name: OCTO_ARTIFACTSTORAGE__S3__CRATEDBSERVICEURL' <<<"$OUT" | grep -c 'value: "http://store.crate.test:8333"')" = 1
check "the bot's own SERVICEURL is unchanged"                 grep -q 'value: "http://store.example.test:8333"' <<<"$OUT"
OUT="$(render --set services.bot.artifactStorage.provider=FileSystem --set services.bot.artifactStorage.fileSystem.rootPath=/data/a --set services.bot.artifactStorage.s3.crateDbServiceUrl=http://store.crate.test:8333)"
check "FileSystem provider ignores crateDbServiceUrl"          bash -c '! grep -q "OCTO_ARTIFACTSTORAGE__S3__CRATEDBSERVICEURL" <<<"$0"' "$OUT"

# 14. Removed files migration (AB#7033): a cluster value left over from the rollout renders nothing
OUT="$(render --set services.assetRepository.filesMigration.sweepEnabled=true --set 'services.assetRepository.filesMigration.sweepTenants[0]=t1')"
check "asset repository deployment was found (test is not vacuous)" grep -q 'asset-rep-services' <<<"$OUT"
check "leftover filesMigration value renders no OCTO_FilesMigration variable" bash -c '! grep -qi "OCTO_FilesMigration" <<<"$0"' "$OUT"

# 15. AB#8093: identity SecretManagement enforcement (AB#5861) and Data Protection key encryption (AB#5530),
#     rendered on the identity deployment only when set
SM=OCTO_IDENTITYAPIAUTHORIZATION__SECRETMANAGEMENTROLEENFORCEMENT
DPK=OCTO_IDENTITY__DATAPROTECTION__ENCRYPTEXISTINGKEYS
idval() { grep -A1 "name: $1" <<<"$(dep identity)" | grep -o 'value: "[A-Za-z]*"' | tr '\n' ' '; }
OUT="$(render)"
check "identity deployment was found (AB#8093 test is not vacuous)" test -n "$(dep identity)"
check "unset secretManagementRoleEnforcement renders no variable" bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$SM"
check "unset encryptExistingKeys renders no variable"             bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$DPK"
OUT="$(render --set services.identity.secretManagementRoleEnforcement=Enforce)"
check "secretManagementRoleEnforcement=Enforce renders Enforce on identity" test "$(idval $SM)" = 'value: "Enforce" '
check "secretManagementRoleEnforcement renders exactly once"      test "$(grep -c "name: $SM" <<<"$OUT")" = 1
OUT="$(render --set services.identity.secretManagementRoleEnforcement=Warn)"
check "secretManagementRoleEnforcement=Warn renders Warn"         test "$(idval $SM)" = 'value: "Warn" '
OUT="$(render --set services.identity.dataProtection.encryptExistingKeys=true)"
check "encryptExistingKeys=true renders true on identity"         test "$(idval $DPK)" = 'value: "true" '
check "encryptExistingKeys renders exactly once"                  test "$(grep -c "name: $DPK" <<<"$OUT")" = 1
OUT="$(render --set services.identity.dataProtection.encryptExistingKeys=false)"
check "encryptExistingKeys=false renders false (explicit value)"  test "$(idval $DPK)" = 'value: "false" '
renders_fail "invalid secretManagementRoleEnforcement fails the render" "services.identity.secretManagementRoleEnforcement must be Warn or Enforce" render --set services.identity.secretManagementRoleEnforcement=enforce
renders_fail "secretManagementRoleEnforcement=false fails the render" "services.identity.secretManagementRoleEnforcement must be Warn or Enforce" render --set services.identity.secretManagementRoleEnforcement=false
renders_fail "secretManagementRoleEnforcement=0 fails the render"     "services.identity.secretManagementRoleEnforcement must be Warn or Enforce" render --set services.identity.secretManagementRoleEnforcement=0
OUT="$(render --set-string services.identity.secretManagementRoleEnforcement=)"
check "explicit empty secretManagementRoleEnforcement renders no variable" bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$SM"
renders_fail "non-boolean encryptExistingKeys fails the render"  "services.identity.dataProtection.encryptExistingKeys must be true or false" render --set-string services.identity.dataProtection.encryptExistingKeys=yes

# 16. AB#8165: identity admin role migration mode, rendered on the identity deployment only when set
AM=OCTO_IDENTITYAPIAUTHORIZATION__ADMINROLEMIGRATION
OUT="$(render)"
check "unset adminRoleMigration renders no variable"              bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$AM"
for MODE in Off DryRun Apply; do
  OUT="$(render --set services.identity.adminRoleMigration=$MODE)"
  check "adminRoleMigration=$MODE renders $MODE on identity"      test "$(idval $AM)" = "value: \"$MODE\" "
  check "adminRoleMigration=$MODE renders exactly once"           test "$(grep -c "name: $AM" <<<"$OUT")" = 1
done
renders_fail "invalid adminRoleMigration fails the render"  "services.identity.adminRoleMigration must be Off, DryRun or Apply" render --set services.identity.adminRoleMigration=apply
renders_fail "adminRoleMigration=false fails the render"    "services.identity.adminRoleMigration must be Off, DryRun or Apply" render --set services.identity.adminRoleMigration=false
OUT="$(render --set-string services.identity.adminRoleMigration=)"
check "explicit empty adminRoleMigration renders no variable"     bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$AM"
# YAML 1.1 reads an unquoted Off as boolean false: a values file must quote it
AMFILE="$(mktemp)"
printf 'services:\n  identity:\n    adminRoleMigration: "Off"\n' > "$AMFILE"
OUT="$(render -f "$AMFILE")"
check "values file with adminRoleMigration: \"Off\" renders Off"  test "$(idval $AM)" = 'value: "Off" '
printf 'services:\n  identity:\n    adminRoleMigration: Off\n' > "$AMFILE"
renders_fail "unquoted Off in a values file (YAML boolean) fails the render" "services.identity.adminRoleMigration must be Off, DryRun or Apply" render -f "$AMFILE"
rm -f "$AMFILE"

# 17. AB#8305: identity shadow user cleanup mode, rendered on the identity deployment only when set
SU=OCTO_IDENTITYAPIAUTHORIZATION__SHADOWUSERCLEANUP
OUT="$(render)"
check "unset shadowUserCleanup renders no variable"               bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$SU"
for MODE in Off DryRun Apply; do
  OUT="$(render --set services.identity.shadowUserCleanup=$MODE)"
  check "shadowUserCleanup=$MODE renders $MODE on identity"       test "$(idval $SU)" = "value: \"$MODE\" "
  check "shadowUserCleanup=$MODE renders exactly once"            test "$(grep -c "name: $SU" <<<"$OUT")" = 1
done
renders_fail "invalid shadowUserCleanup fails the render"   "services.identity.shadowUserCleanup must be Off, DryRun or Apply" render --set services.identity.shadowUserCleanup=apply
renders_fail "shadowUserCleanup=false fails the render"     "services.identity.shadowUserCleanup must be Off, DryRun or Apply" render --set services.identity.shadowUserCleanup=false
OUT="$(render --set-string services.identity.shadowUserCleanup=)"
check "explicit empty shadowUserCleanup renders no variable"      bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$SU"
SUFILE="$(mktemp)"
printf 'services:\n  identity:\n    shadowUserCleanup: "Off"\n' > "$SUFILE"
OUT="$(render -f "$SUFILE")"
check "values file with shadowUserCleanup: \"Off\" renders Off"   test "$(idval $SU)" = 'value: "Off" '
printf 'services:\n  identity:\n    shadowUserCleanup: Off\n' > "$SUFILE"
renders_fail "unquoted shadowUserCleanup Off (YAML boolean) fails the render" "services.identity.shadowUserCleanup must be Off, DryRun or Apply" render -f "$SUFILE"
rm -f "$SUFILE"

# 13. AB#8280: CK method idempotency fingerprint key, asset repository only, id + secret together or not at all
FPID=services.assetRepository.methods.idempotency.fingerprint.currentId
FPS=secrets.methodsFingerprintCurrentSecret
FPKEY="$(printf '0123456789abcdef0123456789abcdef' | base64)"   # 32 bytes, dummy
OUT="$(render)"
check "default renders no fingerprint variable"  bash -c '! grep -q "METHODS__IDEMPOTENCY" <<<"$0"' "$OUT"
check "default renders no fingerprint secret key" bash -c '! grep -q "methodsFingerprintCurrentSecret" <<<"$0"' "$OUT"
renders_fail "id without secret fails the render"  "currentId is set but secrets.methodsFingerprintCurrentSecret is empty" render --set "$FPID=t2-2026-11"
renders_fail "secret without id fails the render"  "methodsFingerprintCurrentSecret is set but" render --set "$FPS=$FPKEY"
renders_fail "malformed id fails the render"       "must be 1-64 characters of A-Za-z0-9._-" render --set "$FPID=bad id!" --set "$FPS=$FPKEY"
renders_fail "unresolved Vault macro fails the render" "must be base64 of at least 32 random bytes" render --set "$FPID=t2-2026-11" --set "$FPS"='$(VAULT_methods_fingerprint_current_secret)'
renders_fail "secret shorter than 32 bytes fails the render" "must be base64 of at least 32 random bytes" render --set "$FPID=t2-2026-11" --set "$FPS=$(printf 'short' | base64)"
renders_fail "malformed base64 'a' fails the render" "must be base64 of at least 32 random bytes" render --set "$FPID=t2-2026-11" --set "$FPS=a"
renders_fail "non-canonical base64 (long, bad padding) fails the render" "must be base64 of at least 32 random bytes" render --set "$FPID=t2-2026-11" --set "$FPS=$(printf 'A%.0s' {1..45})"
OUT="$(render --set "$FPID=t2-2026-11" --set "$FPS=$FPKEY")"
check "id and secret render the id variable once (asset repository only)" test "$(grep -c 'name: OCTO_METHODS__IDEMPOTENCY__FINGERPRINT__CURRENT__ID' <<<"$OUT")" = 1
check "id variable carries the key id"           bash -c 'grep -A1 "name: OCTO_METHODS__IDEMPOTENCY__FINGERPRINT__CURRENT__ID" <<<"$0" | grep -q "value: \"t2-2026-11\""' "$OUT"
check "secret variable comes from secretKeyRef"  bash -c 'grep -A4 "name: OCTO_METHODS__IDEMPOTENCY__FINGERPRINT__CURRENT__SECRET" <<<"$0" | grep -q "key: methodsFingerprintCurrentSecret"' "$OUT"
check "backend Secret carries the secret key"    grep -q '^  methodsFingerprintCurrentSecret: ' <<<"$OUT"
check "the secret value never appears in clear"  bash -c '! grep -qF "$1" <<<"$0"' "$OUT" "$FPKEY"
FPDEP="$(awk 'BEGIN{RS="\n---\n"} /\nkind: Deployment\n/ && $0 ~ /name: [^\n]*asset-rep-services\n/' <<<"$OUT")"
check "the variable is on the asset repository deployment" grep -q 'METHODS__IDEMPOTENCY__FINGERPRINT__CURRENT__ID' <<<"$FPDEP"
OUT="$(render --set "$FPID=t2-2026-11" --set "$FPS=$FPKEY" --set services.assetRepository.replicaCount=2)"
check "replicaCount 2 renders 2 replicas on the asset repository" bash -c 'awk "BEGIN{RS=\"\\n---\\n\"} /asset-rep-services/ && /kind: Deployment/" <<<"$0" | grep -q "replicas: 2"' "$OUT"

# 18. AB#8339: identity cross-tenant ancestry mode, rendered on the identity deployment only when set
CA=OCTO_IDENTITYAPIAUTHORIZATION__CROSSTENANTANCESTRY
OUT="$(render)"
check "unset crossTenantAncestry renders no variable"              bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$CA"
for MODE in Warn Enforce; do
  OUT="$(render --set services.identity.crossTenantAncestry=$MODE)"
  check "crossTenantAncestry=$MODE renders $MODE on identity"      test "$(idval $CA)" = "value: \"$MODE\" "
  check "crossTenantAncestry=$MODE renders exactly once"           test "$(grep -c "name: $CA" <<<"$OUT")" = 1
done
renders_fail "invalid crossTenantAncestry fails the render"  "services.identity.crossTenantAncestry must be Warn or Enforce" render --set services.identity.crossTenantAncestry=enforce
renders_fail "crossTenantAncestry=true fails the render"     "services.identity.crossTenantAncestry must be Warn or Enforce" render --set services.identity.crossTenantAncestry=true
OUT="$(render --set-string services.identity.crossTenantAncestry=)"
check "explicit empty crossTenantAncestry renders no variable"     bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$CA"

# 19. AB#8415: REST deprecation wave dates, rendered on every service only when set
RD=OCTO_RestDeprecation__Waves__IdentityUsers1
OUT="$(render)"
check "no wave dates render no RestDeprecation variable"           bash -c '! grep -q "OCTO_RestDeprecation__" <<<"$0"' "$OUT"
OUT="$(render --set-string restDeprecation.waves.IdentityUsers1.since=2026-12-01)"
check "since only renders Since on every deployment"               test "$(grep -c "name: ${RD}__Since" <<<"$OUT")" = "$(grep -c '^kind: Deployment' <<<"$OUT")"
check "since only renders no Sunset"                               bash -c '! grep -q "$1__Sunset" <<<"$0"' "$OUT" "$RD"
check "Since carries the date"                                     bash -c 'grep -A1 "name: $1__Since" <<<"$0" | grep -q "value: \"2026-12-01\""' "$OUT" "$RD"
OUT="$(render --set-string restDeprecation.waves.IdentityUsers1.since=2026-12-01 --set-string restDeprecation.waves.IdentityUsers1.sunset=2027-01-15)"
check "sunset renders Sunset with the date"                        bash -c 'grep -A1 "name: $1__Sunset" <<<"$0" | grep -q "value: \"2027-01-15\""' "$OUT" "$RD"
OUT="$(render --set-string restDeprecation.waves.IdentityUsers1.since=)"
check "explicit empty date renders no variable"                    bash -c '! grep -q "OCTO_RestDeprecation__" <<<"$0"' "$OUT"
renders_fail "wave name with a dash fails the render"  "wave name 'identity-users-1' must consist of letters and digits" render --set-string restDeprecation.waves.identity-users-1.since=2026-12-01
renders_fail "malformed date fails the render"         "restDeprecation.waves.IdentityUsers1.sunset must be a date yyyy-MM-dd, got '15.01.2027'" render --set-string restDeprecation.waves.IdentityUsers1.sunset=15.01.2027

# 20. AB#8603: identity password methods on the bus, rendered on the identity deployment only when set
PM=OCTO_Methods__Identity__EnablePasswordMethods
OUT="$(render)"
check "identity deployment was found (AB#8603 test is not vacuous)" test -n "$(dep identity)"
check "unset enablePasswordMethods renders no variable"            bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$PM"
OUT="$(render --set services.identity.methods.enablePasswordMethods=true)"
check "enablePasswordMethods=true renders true on identity"        test "$(idval $PM)" = 'value: "true" '
check "enablePasswordMethods renders exactly once"                 test "$(grep -c "name: $PM" <<<"$OUT")" = 1
OUT="$(render --set services.identity.methods.enablePasswordMethods=false)"
check "enablePasswordMethods=false renders false (explicit value)" test "$(idval $PM)" = 'value: "false" '
renders_fail "non-boolean enablePasswordMethods fails the render"  "services.identity.methods.enablePasswordMethods must be true or false" render --set-string services.identity.methods.enablePasswordMethods=yes
renders_fail "enablePasswordMethods=1 fails the render"            "services.identity.methods.enablePasswordMethods must be true or false" render --set services.identity.methods.enablePasswordMethods=1
PMFILE="$(mktemp)"
printf 'services:\n  identity:\n    methods:\n      enablePasswordMethods: true\n' > "$PMFILE"
OUT="$(render -f "$PMFILE")"
check "values file with enablePasswordMethods: true renders true"  test "$(idval $PM)" = 'value: "true" '
printf 'services:\n  identity:\n    methods:\n      enablePasswordMethods: "true"\n' > "$PMFILE"
renders_fail "quoted \"true\" in a values file fails the render"     "services.identity.methods.enablePasswordMethods must be true or false" render -f "$PMFILE"
rm -f "$PMFILE"

# 21. AB#8797: MongoDB tenant-database prefix on every core service and on the operator, only when set
TP=OCTO_SYSTEM__TENANTDATABASEPREFIX
OUT="$(render)"
check "asset repository deployment was found (AB#8797 test is not vacuous)" test -n "$(dep asset-rep-services)"
check "unset tenantDatabasePrefix renders no variable"             bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$TP"
OUT="$(render --set clusterDependencies.tenantDatabasePrefix=dev_)"
check "tenantDatabasePrefix renders on the asset repository"       bash -c 'grep -A1 "name: $1" <<<"$0" | grep -q "value: \"dev_\""' "$(dep asset-rep-services)" "$TP"
check "tenantDatabasePrefix renders on identity"                    bash -c 'grep -A1 "name: $1" <<<"$0" | grep -q "value: \"dev_\""' "$(dep identity)" "$TP"
check "tenantDatabasePrefix renders on every system-env service"    test "$(grep -c "name: $TP" <<<"$OUT")" = "$(grep -c 'name: OCTO_SYSTEM__SYSTEMDATABASENAME' <<<"$OUT")"
OP_TP=OPERATOR__CLUSTERDEPENDENCIES__TENANTDATABASEPREFIX
check "operator: unset tenantDatabasePrefix renders no variable"   bash -c '! grep -q "$1" <<<"$0"' "$(op)" "$OP_TP"
check "operator: tenantDatabasePrefix renders the variable"         bash -c 'grep -A1 "name: $1" <<<"$0" | grep -q "value: \"dev_\""' "$(op --set operator.clusterDependencies.tenantDatabasePrefix=dev_)" "$OP_TP"

# 22. AB#9027 (AB#9000 switch S2): tenant generation check mode on every service that runs the check
G=OCTO_TENANTAUTHORIZATION__TENANTGENERATIONENFORCEMENT
AI=(--set services.aiServices.deploy=true --set services.aiServices.publicUri=https://ai.example.test)
gen() { grep -A1 "name: $G" <<<"$(dep "$1")" | grep -o 'value: "[A-Za-z]*"' | tr '\n' ' '; }
gens() { echo "$(gen identity)$(gen asset-rep-services)$(gen bot-services)$(gen communication-controller-services)$(gen ai-services)"; }
all() { local i; for i in 1 2 3 4 5; do printf 'value: "%s" ' "$1"; done; }
OUT="$(render "${AI[@]}")"
check "AB#9027 deployments were found (test is not vacuous)"     test -n "$(dep identity)" -a -n "$(dep ai-services)" -a -n "$(dep bot-services)"
check "default renders LogOnly on the five services"           test "$(gens)" = "$(all LogOnly)"
check "rendered exactly five times (not on platform/studio)"   test "$(grep -c "name: $G" <<<"$OUT")" = 5
check "platform services renders no generation mode"           test -z "$(gen platform-services)"
OUT="$(render "${AI[@]}" --set tenantAuthorization.tenantGenerationEnforcement=Enforce)"
check "global Enforce renders Enforce on the five services"    test "$(gens)" = "$(all Enforce)"
OUT="$(render "${AI[@]}" --set tenantAuthorization.tenantGenerationEnforcement=LogOnly)"
check "global explicit LogOnly renders LogOnly"                test "$(gens)" = "$(all LogOnly)"
OUT="$(render "${AI[@]}" --set tenantAuthorization.tenantGenerationEnforcement=Disabled)"
check "global Disabled renders Disabled"                       test "$(gens)" = "$(all Disabled)"
OUT="$(render "${AI[@]}" --set 'tenantAuthorization.tenantGenerationEnforcement=')"
check "global empty renders LogOnly"                           test "$(gens)" = "$(all LogOnly)"
OUT="$(render "${AI[@]}" --set tenantAuthorization.tenantGenerationEnforcement=Enforce --set services.bot.tenantGenerationEnforcement=LogOnly)"
check "per-service override wins (bot LogOnly, rest Enforce)"  test "$(gens)" = 'value: "Enforce" value: "Enforce" value: "LogOnly" value: "Enforce" value: "Enforce" '
OUT="$(render "${AI[@]}" --set services.identity.tenantGenerationEnforcement=Enforce)"
check "identity override Enforce, rest default LogOnly"        test "$(gens)" = 'value: "Enforce" value: "LogOnly" value: "LogOnly" value: "LogOnly" value: "LogOnly" '
OUT="$(render "${AI[@]}" --set tenantAuthorization.tenantGenerationEnforcement=Enforce --set 'services.communication.tenantGenerationEnforcement=')"
check "empty override takes the global value"                  test "$(gen communication-controller-services)" = 'value: "Enforce" '
renders_fail "invalid global value fails the render"           "tenantAuthorization.tenantGenerationEnforcement must be LogOnly, Enforce or Disabled, got 'enforce'" render --set tenantAuthorization.tenantGenerationEnforcement=enforce
renders_fail "global boolean fails the render"                 "tenantAuthorization.tenantGenerationEnforcement must be LogOnly, Enforce or Disabled, got 'false'" render --set tenantAuthorization.tenantGenerationEnforcement=false
renders_fail "invalid override fails the render"               "services.assetRepository.tenantGenerationEnforcement must be LogOnly, Enforce or Disabled, got 'On'" render --set services.assetRepository.tenantGenerationEnforcement=On
renders_fail "invalid global fails even when overridden"       "tenantAuthorization.tenantGenerationEnforcement must be LogOnly, Enforce or Disabled, got 'Yes'" render --set tenantAuthorization.tenantGenerationEnforcement=Yes --set services.identity.tenantGenerationEnforcement=Enforce
renders_fail "override on platform services fails the render"  "services.platformServices.tenantGenerationEnforcement is not supported" render --set services.platformServices.tenantGenerationEnforcement=Enforce
renders_fail "override on studio fails the render"            "services.studio.tenantGenerationEnforcement is not supported" render --set services.studio.tenantGenerationEnforcement=Enforce
renders_fail "invalid override on a service not deployed fails" "services.aiServices.tenantGenerationEnforcement must be LogOnly, Enforce or Disabled, got 'bogus'" render --set services.aiServices.tenantGenerationEnforcement=bogus
renders_fail "invalid global fails with every check service off" "tenantAuthorization.tenantGenerationEnforcement must be LogOnly, Enforce or Disabled, got 'nope'" render --set tenantAuthorization.tenantGenerationEnforcement=nope --set services.identity.deploy=false --set services.assetRepository.deploy=false --set services.bot.deploy=false --set services.communication.deploy=false

# 23. AB#9295 (AB#9199): stream-data read gate mode, asset repository only, chart default Warn (= code default)
R=OCTO_STREAMDATAREADAUTHORIZATION__ROLEENFORCEMENT
rmode() { grep -A1 "name: $R" <<<"$(dep asset-rep-services)" | grep -o 'value: "[A-Za-z]*"' | tr '\n' ' '; }
OUT="$(render)"
check "AB#9295 asset repository deployment was found (test is not vacuous)" test -n "$(dep asset-rep-services)"
check "read gate mode defaults to Warn"                         test "$(rmode)" = 'value: "Warn" '
check "read gate mode rendered exactly once in the whole chart" test "$(grep -c "name: $R" <<<"$OUT")" = 1
for svc in identity bot-services communication-controller-services platform-services; do
  check "$svc deployment was found (test is not vacuous)" test -n "$(dep "$svc")"
  check "$svc deployment carries no read gate variable" bash -c '! grep -q "$1" <<<"$0"' "$(dep "$svc")" "$R"
done
for m in Off Warn Enforce; do
  OUT="$(render --set services.assetRepository.streamDataReadEnforcement=$m)"
  check "read gate mode $m renders $m on the asset repository only" test "$(rmode)$(grep -c "name: $R" <<<"$OUT")" = "value: \"$m\" 1"
done
OUT="$(render --set services.assetRepository.streamDataReadEnforcement= )"
check "empty read gate mode falls back to Warn"                 test "$(rmode)" = 'value: "Warn" '
OUT="$(render --set services.assetRepository.streamDataReadEnforcement=null)"
check "null read gate mode falls back to Warn"                  test "$(rmode)" = 'value: "Warn" '
renders_fail "invalid read gate mode fails the render"          "services.assetRepository.streamDataReadEnforcement must be Off, Warn or Enforce, got 'Bogus'" render --set services.assetRepository.streamDataReadEnforcement=Bogus
renders_fail "lower-case read gate mode fails the render"       "services.assetRepository.streamDataReadEnforcement must be Off, Warn or Enforce, got 'enforce'" render --set services.assetRepository.streamDataReadEnforcement=enforce
renders_fail "boolean read gate mode fails the render"          "services.assetRepository.streamDataReadEnforcement must be Off, Warn or Enforce, got 'false'" render --set services.assetRepository.streamDataReadEnforcement=false
renders_fail "invalid read gate mode fails with deploy false"   "services.assetRepository.streamDataReadEnforcement must be Off, Warn or Enforce, got 'LogOnly'" render --set services.assetRepository.streamDataReadEnforcement=LogOnly --set services.assetRepository.deploy=false
# YAML 1.1 reads an unquoted Off as boolean false: a values file must quote it
RFILE="$(mktemp)"
printf 'services:\n  assetRepository:\n    streamDataReadEnforcement: "Off"\n' > "$RFILE"
OUT="$(render -f "$RFILE")"
check "values file with streamDataReadEnforcement: \"Off\" renders Off" test "$(rmode)" = 'value: "Off" '
printf 'services:\n  assetRepository:\n    streamDataReadEnforcement: Off\n' > "$RFILE"
renders_fail "unquoted Off in a values file (YAML boolean) fails the render" "services.assetRepository.streamDataReadEnforcement must be Off, Warn or Enforce, got 'false'" render -f "$RFILE"
rm -f "$RFILE"
renders_fail "misspelled read gate key fails the render"        "services.assetRepository.streamDataReadEnforcment is not a known value" render --set services.assetRepository.streamDataReadEnforcment=Enforce
renders_fail "wrongly cased read gate key fails the render"     "services.assetRepository.StreamDataReadEnforcement is not a known value" render --set services.assetRepository.StreamDataReadEnforcement=Enforce
renders_fail "read gate mode on another service fails the render" "services.communication.streamDataReadEnforcement is not supported" render --set services.communication.streamDataReadEnforcement=Enforce

# 24. AB#9319: bot index upgrade schedule (services.bot.indexUpgrade.*, OCTO_INDEXUPGRADE__*), bot container only
iu() { tr -d '\r' <<<"$OUT" | grep -A1 "name: OCTO_INDEXUPGRADE__$1\$" | grep -o 'value: .*'; }
BASE="$(render)"
check "unset renders no OCTO_INDEXUPGRADE variable" bash -c "! grep -q OCTO_INDEXUPGRADE <<<\"\$1\"" _ "$BASE"
OUT="$(render --set services.bot.indexUpgrade.schedule=Immediate)"
check "schedule=Immediate renders exactly OCTO_INDEXUPGRADE__SCHEDULE" test "$(grep -c 'OCTO_INDEXUPGRADE' <<<"$OUT") $(iu SCHEDULE)" = '1 value: "Immediate"'
# Without the variable (its name line and the value line after it) the render is byte-identical to the unset one.
# (Carriage returns are dropped on both sides: helm on Windows ends lines with CRLF.)
check "schedule adds only its two lines to the rendered chart" test "$(tr -d '\r' <<<"$OUT" | awk '/name: OCTO_INDEXUPGRADE__SCHEDULE$/ {skip=1; next} skip {skip=0; next} {print}')" = "$(tr -d '\r' <<<"$BASE")"
check "schedule is rendered in the bot Deployment only" test "$(tr -d '\r' <<<"$OUT" | awk 'BEGIN{RS="\n---\n"} /OCTO_INDEXUPGRADE__SCHEDULE/' | grep -E '^kind:|^  name:' | tr '\n' ' ')" = 'kind: Deployment   name: t-bot-services '
OUT="$(render --set services.bot.indexUpgrade.schedule=Window)"
check "schedule=Window renders" test "$(iu SCHEDULE)" = 'value: "Window"'
OUT="$(render --set services.bot.indexUpgrade.window.enabled=true)"
check "window.enabled=true renders exactly __WINDOW__ENABLED \"true\"" test "$(grep -c 'OCTO_INDEXUPGRADE' <<<"$OUT") $(iu WINDOW__ENABLED)" = '1 value: "true"'
OUT="$(render --set services.bot.indexUpgrade.window.enabled=false)"
check "window.enabled=false renders \"false\"" test "$(iu WINDOW__ENABLED)" = 'value: "false"'
OUT="$(render --set-string 'services.bot.indexUpgrade.window.cron=0 2 * * *')"
check "window.cron renders exactly __WINDOW__CRON, quoted" test "$(grep -c 'OCTO_INDEXUPGRADE' <<<"$OUT") $(iu WINDOW__CRON)" = '1 value: "0 2 * * *"'
OUT="$(render --set-string services.bot.indexUpgrade.window.maxDuration=04:00:00)"
check "window.maxDuration renders exactly __WINDOW__MAXDURATION, quoted" test "$(grep -c 'OCTO_INDEXUPGRADE' <<<"$OUT") $(iu WINDOW__MAXDURATION)" = '1 value: "04:00:00"'
OUT="$(render --set-string services.bot.indexUpgrade.window.maxDuration=1.12:30:00.5)"
check "window.maxDuration with days and fraction renders" test "$(iu WINDOW__MAXDURATION)" = 'value: "1.12:30:00.5"'
renders_fail "invalid schedule fails the render"          "services.bot.indexUpgrade.schedule must be Immediate or Window, got 'Bogus'" render --set services.bot.indexUpgrade.schedule=Bogus
renders_fail "lower-case schedule fails the render"       "services.bot.indexUpgrade.schedule must be Immediate or Window, got 'immediate'" render --set services.bot.indexUpgrade.schedule=immediate
renders_fail "empty schedule fails the render"            "services.bot.indexUpgrade.schedule must be Immediate or Window, got ''" render --set-string services.bot.indexUpgrade.schedule=
renders_fail "string window.enabled fails the render"     "services.bot.indexUpgrade.window.enabled must be true or false, got 'yes'" render --set-string services.bot.indexUpgrade.window.enabled=yes
renders_fail "quoted \"true\" window.enabled fails"       "services.bot.indexUpgrade.window.enabled must be true or false, got 'true'" render --set-string services.bot.indexUpgrade.window.enabled=true
renders_fail "invalid window.maxDuration fails the render" "services.bot.indexUpgrade.window.maxDuration must be a .NET TimeSpan" render --set-string services.bot.indexUpgrade.window.maxDuration=4h
renders_fail "window.maxDuration 25:00:00 fails the render" "services.bot.indexUpgrade.window.maxDuration must be a .NET TimeSpan" render --set-string services.bot.indexUpgrade.window.maxDuration=25:00:00
OUT="$(render --set-string services.bot.indexUpgrade.window.maxDuration=9999999.00:00:00)"
check "window.maxDuration with 7 day digits renders" test "$(iu WINDOW__MAXDURATION)" = 'value: "9999999.00:00:00"'
renders_fail "window.maxDuration above the TimeSpan maximum fails" "services.bot.indexUpgrade.window.maxDuration must be a .NET TimeSpan longer than zero with at most 7 day digits" render --set-string services.bot.indexUpgrade.window.maxDuration=99999999.00:00:00
renders_fail "empty window.cron fails the render"         "services.bot.indexUpgrade.window.cron must be a non-empty cron expression" render --set-string services.bot.indexUpgrade.window.cron=
renders_fail "blank window.cron fails the render"         "services.bot.indexUpgrade.window.cron must be a non-empty cron expression" render --set-string 'services.bot.indexUpgrade.window.cron=  '
renders_fail "zero window.maxDuration fails the render"   "services.bot.indexUpgrade.window.maxDuration must be a .NET TimeSpan longer than zero" render --set-string services.bot.indexUpgrade.window.maxDuration=00:00
# Validated once per render, also when bot is not deployed; misspelled, unknown and misplaced keys fail.
renders_fail "invalid value fails also with bot deploy=false" "services.bot.indexUpgrade.schedule must be Immediate or Window, got 'Bogus'" render --set services.bot.deploy=false --set services.bot.indexUpgrade.schedule=Bogus
renders_fail "miscased indexupgrade key fails the render" "services.bot.indexupgrade is not a known value: did you mean services.bot.indexUpgrade?" render --set services.bot.indexupgrade.schedule=Immediate
renders_fail "unknown key under indexUpgrade fails"       "services.bot.indexUpgrade.scedule is not a known value (schedule, window, maxConcurrent)" render --set services.bot.indexUpgrade.scedule=Immediate
renders_fail "unknown key under window fails"             "services.bot.indexUpgrade.window.enable is not a known value (enabled, cron, maxDuration)" render --set services.bot.indexUpgrade.window.enable=true
renders_fail "indexUpgrade on another service fails"      "services.identity.indexUpgrade is not supported: only services.bot runs the index upgrade" render --set services.identity.indexUpgrade.schedule=Immediate
renders_fail "non-map indexUpgrade fails the render"      "services.bot.indexUpgrade must be a map (schedule, window, maxConcurrent), got 'Immediate'" render --set services.bot.indexUpgrade=Immediate
renders_fail "non-map window fails the render"            "services.bot.indexUpgrade.window must be a map (enabled, cron, maxDuration), got 'true'" render --set services.bot.indexUpgrade.window=true
# 24a. AB#11695: services.bot.indexUpgrade.maxConcurrent, the emergency stop (0). A values file delivers a float64, --set an
# int64; 0 is empty for helm (`with`, `default`, `if`) and must be rendered all the same.
IUV="$(mktemp)"
iufile() { printf 'services:\n  bot:\n    indexUpgrade:\n      maxConcurrent: %s\n' "$1" > "$IUV"; render -f "$IUV"; }
MC=services.bot.indexUpgrade.maxConcurrent
MCMSG="$MC must be a whole number from 0 to 2147483647 (not quoted), got"
for v in 0 1 3 2147483647; do
OUT="$(render --set $MC=$v)"
check "maxConcurrent=$v (--set) renders exactly __MAXCONCURRENT \"$v\"" test "$(grep -c 'OCTO_INDEXUPGRADE' <<<"$OUT") $(iu MAXCONCURRENT)" = "1 value: \"$v\""
OUT="$(iufile $v)"
check "maxConcurrent: $v (values file) renders exactly __MAXCONCURRENT \"$v\"" test "$(grep -c 'OCTO_INDEXUPGRADE' <<<"$OUT") $(iu MAXCONCURRENT)" = "1 value: \"$v\""
done
OUT="$(iufile 0)"
check "maxConcurrent: 0 adds only its two lines to the rendered chart" test "$(tr -d '\r' <<<"$OUT" | awk '/name: OCTO_INDEXUPGRADE__MAXCONCURRENT$/ {skip=1; next} skip {skip=0; next} {print}')" = "$(tr -d '\r' <<<"$BASE")"
check "maxConcurrent is rendered in the bot Deployment only" test "$(tr -d '\r' <<<"$OUT" | awk 'BEGIN{RS="\n---\n"} /OCTO_INDEXUPGRADE__MAXCONCURRENT/' | grep -E '^kind:|^  name:' | tr '\n' ' ')" = 'kind: Deployment   name: t-bot-services '
OUT="$(iufile null)"
check "maxConcurrent: null renders the same chart as unset" test "$(tr -d '\r' <<<"$OUT")" = "$(tr -d '\r' <<<"$BASE")"
OUT="$(render --set services.bot.indexUpgrade.schedule=Immediate --set services.bot.indexUpgrade.window.enabled=false --set $MC=0)"
check "maxConcurrent=0 renders next to schedule and window" test "$(grep -c 'OCTO_INDEXUPGRADE' <<<"$OUT") $(iu SCHEDULE) $(iu WINDOW__ENABLED) $(iu MAXCONCURRENT)" = '3 value: "Immediate" value: "false" value: "0"'
renders_fail "maxConcurrent=-1 (--set) fails the render"  "$MCMSG '-1'" render --set $MC=-1
renders_fail "maxConcurrent: -1 (values file) fails"      "$MCMSG '-1'" iufile -1
renders_fail "maxConcurrent: -0.5 (values file) fails"    "$MCMSG '-0.5'" iufile -0.5
renders_fail "maxConcurrent: 0.5 (values file) fails, not cut to 0" "$MCMSG '0.5'" iufile 0.5
renders_fail "maxConcurrent=1.5 (--set) fails the render" "$MCMSG '1.5'" render --set $MC=1.5
renders_fail "maxConcurrent above int32 fails (--set)"    "$MCMSG '2147483648'" render --set $MC=2147483648
renders_fail "maxConcurrent above int32 fails (values file)" "$MCMSG '" iufile 2147483648
renders_fail "text maxConcurrent fails the render"        "$MCMSG 'none'" render --set $MC=none
renders_fail "quoted \"0\" maxConcurrent fails (--set-string)" "$MCMSG '0'" render --set-string $MC=0
renders_fail "quoted \"0\" maxConcurrent fails (values file)" "$MCMSG '0'" iufile '"0"'
renders_fail "empty maxConcurrent fails the render"       "$MCMSG ''" render --set-string $MC=
renders_fail "boolean maxConcurrent fails the render"     "$MCMSG 'false'" render --set $MC=false
renders_fail "maxConcurrent as a list fails the render"   "$MCMSG '[0]'" iufile '[0]'
renders_fail "maxConcurrent as an empty map fails"        "$MCMSG 'map[]'" iufile '{}'
renders_fail "invalid maxConcurrent fails also with bot deploy=false" "$MCMSG '-1'" render --set services.bot.deploy=false --set $MC=-1
renders_fail "miscased maxconcurrent key fails the render" "services.bot.indexUpgrade.maxconcurrent is not a known value (schedule, window, maxConcurrent)" render --set services.bot.indexUpgrade.maxconcurrent=0
renders_fail "maxConcurrent under window fails the render" "services.bot.indexUpgrade.window.maxConcurrent is not a known value (enabled, cron, maxDuration)" render --set services.bot.indexUpgrade.window.maxConcurrent=0
# The stop at a wrong level fails instead of being ignored (the upgrade would go on while the render succeeds).
MISPLACED="is not a known value: the index upgrade is set at services.bot.indexUpgrade (schedule, window, maxConcurrent)"
renders_fail "maxConcurrent directly under bot fails"     "services.bot.maxConcurrent $MISPLACED" render --set services.bot.maxConcurrent=0
renders_fail "miscased maxconcurrent directly under bot fails" "services.bot.maxconcurrent $MISPLACED" render --set services.bot.maxconcurrent=0
renders_fail "indexUpgrade at the values root fails"      "indexUpgrade $MISPLACED" render --set indexUpgrade.maxConcurrent=0
renders_fail "miscased indexupgrade at the values root fails" "indexupgrade $MISPLACED" render --set indexupgrade.maxConcurrent=0
renders_fail "maxConcurrent at the values root fails"     "maxConcurrent $MISPLACED" render --set maxConcurrent=0
renders_fail "miscased maxconcurrent at the values root fails" "maxconcurrent $MISPLACED" render --set maxconcurrent=0
renders_fail "indexUpgrade as a sibling of bot fails"     "services.indexUpgrade $MISPLACED" render --set services.indexUpgrade.maxConcurrent=0
renders_fail "miscased indexupgrade as a sibling of bot fails" "services.indexupgrade $MISPLACED" render --set services.indexupgrade.maxConcurrent=0
renders_fail "maxConcurrent under a miscased bot fails"   "services.Bot.maxConcurrent $MISPLACED" render --set services.Bot.maxConcurrent=0
renders_fail "indexUpgrade under a miscased bot fails"    "services.Bot.indexUpgrade is not supported: only services.bot runs the index upgrade" render --set services.Bot.indexUpgrade.maxConcurrent=0
renders_fail "maxConcurrent below indexUpgrade of another service fails" "services.identity.indexUpgrade is not supported: only services.bot runs the index upgrade" render --set services.identity.indexUpgrade.maxConcurrent=0
OUT="$(render --set services.identity.maxConcurrent=5 --set services.bot.maxConcurrentUploads=5)"
check "a maxConcurrent of another service and longer key names stay allowed" test "$(tr -d '\r' <<<"$OUT")" = "$(tr -d '\r' <<<"$BASE")"
# Non-finite YAML floats never reach the chart: helm refuses them while it reads the values file.
renders_fail "maxConcurrent: .nan (values file) fails"    "unsupported value: NaN" iufile .nan
renders_fail "maxConcurrent: .inf (values file) fails"    "unsupported value: +Inf" iufile .inf
renders_fail "maxConcurrent: -.inf (values file) fails"   "unsupported value: -Inf" iufile -.inf
rm -f "$IUV"
# 25. AB#9309 (AB#9199): /adapterPoolHub gate mode, communication controller only, chart default LogOnly (= code default)
P=OCTO_ADAPTERPOOLHUBAUTHORIZATION__MODE
pmode() { grep -A1 "name: $P" <<<"$(dep communication-controller-services)" | grep -o 'value: "[A-Za-z]*"' | tr '\n' ' '; }
hmode() { grep -A1 "name: OCTO_$1HUBAUTHORIZATION__MODE" <<<"$(dep communication-controller-services)" | grep -o 'value: "[A-Za-z]*"'; }
OUT="$(render)"
check "AB#9309 communication controller deployment was found (test is not vacuous)" test -n "$(dep communication-controller-services)"
check "pool hub mode defaults to LogOnly"                        test "$(pmode)" = 'value: "LogOnly" '
check "pool hub mode rendered exactly once in the whole chart"   test "$(grep -c "name: $P" <<<"$OUT")" = 1
for svc in identity asset-rep-services bot-services platform-services; do
  check "$svc deployment was found (test is not vacuous)" test -n "$(dep "$svc")"
  check "$svc deployment carries no pool hub variable" bash -c '! grep -q "$1" <<<"$0"' "$(dep "$svc")" "$P"
done
for m in LogOnly Enforce; do
  OUT="$(render --set services.communication.hubAuthorization.adapterPoolMode=$m)"
  check "pool hub mode $m renders $m on the communication controller only" test "$(pmode)$(grep -c "name: $P" <<<"$OUT")" = "value: \"$m\" 1"
  check "pool hub mode $m leaves adapter and operator hub on LogOnly" test "$(hmode ADAPTER) $(hmode OPERATOR)" = 'value: "LogOnly" value: "LogOnly"'
done
OUT="$(render --set services.communication.hubAuthorization.adapterMode=Enforce --set services.communication.hubAuthorization.operatorMode=Enforce)"
check "adapter and operator hub on Enforce leave the pool hub on LogOnly" test "$(pmode)" = 'value: "LogOnly" '
OUT="$(render --set services.communication.hubAuthorization.adapterPoolMode= )"
check "empty pool hub mode falls back to LogOnly"                test "$(pmode)" = 'value: "LogOnly" '
OUT="$(render --set services.communication.hubAuthorization.adapterPoolMode=null)"
check "null pool hub mode falls back to LogOnly"                 test "$(pmode)" = 'value: "LogOnly" '
renders_fail "invalid pool hub mode fails the render"            "services.communication.hubAuthorization.adapterPoolMode must be LogOnly or Enforce, got 'Bogus'" render --set services.communication.hubAuthorization.adapterPoolMode=Bogus
renders_fail "lower-case pool hub mode fails the render"         "services.communication.hubAuthorization.adapterPoolMode must be LogOnly or Enforce, got 'enforce'" render --set services.communication.hubAuthorization.adapterPoolMode=enforce
renders_fail "boolean pool hub mode fails the render"            "services.communication.hubAuthorization.adapterPoolMode must be LogOnly or Enforce, got 'true'" render --set services.communication.hubAuthorization.adapterPoolMode=true
renders_fail "invalid pool hub mode fails with deploy false"     "services.communication.hubAuthorization.adapterPoolMode must be LogOnly or Enforce, got 'Warn'" render --set services.communication.hubAuthorization.adapterPoolMode=Warn --set services.communication.deploy=false
PFILE="$(mktemp)"
printf 'services:\n  communication:\n    hubAuthorization:\n      adapterPoolMode: Enforce\n' > "$PFILE"
OUT="$(render -f "$PFILE")"
check "values file with adapterPoolMode: Enforce renders Enforce" test "$(pmode)" = 'value: "Enforce" '
# YAML 1.1 reads an unquoted On/Off/yes/no as a boolean: it must fail, never fall back to LogOnly
printf 'services:\n  communication:\n    hubAuthorization:\n      adapterPoolMode: On\n' > "$PFILE"
renders_fail "unquoted On in a values file (YAML boolean) fails the render" "services.communication.hubAuthorization.adapterPoolMode must be LogOnly or Enforce, got 'true'" render -f "$PFILE"
printf 'services:\n  communication:\n    hubAuthorization:\n      adapterPoolMode: Off\n' > "$PFILE"
renders_fail "unquoted Off in a values file (YAML boolean) fails the render" "services.communication.hubAuthorization.adapterPoolMode must be LogOnly or Enforce, got 'false'" render -f "$PFILE"
rm -f "$PFILE"
renders_fail "misspelled pool hub key fails the render"          "services.communication.hubAuthorization.adapterPoolMod is not a known value" render --set services.communication.hubAuthorization.adapterPoolMod=Enforce
renders_fail "wrongly cased pool hub key fails the render"       "services.communication.hubAuthorization.AdapterPoolMode is not a known value" render --set services.communication.hubAuthorization.AdapterPoolMode=Enforce
renders_fail "misspelled adapter hub key fails the render"       "services.communication.hubAuthorization.adapterHubMode is not a known value" render --set services.communication.hubAuthorization.adapterHubMode=Enforce
renders_fail "pool hub mode outside hubAuthorization fails"      "services.communication.adapterPoolMode is not a known value" render --set services.communication.adapterPoolMode=Enforce
renders_fail "misspelled hubAuthorization block fails"           "services.communication.hubAuthorisation is not a known value" render --set services.communication.hubAuthorisation.adapterPoolMode=Enforce
renders_fail "pool hub mode on another service fails the render" "services.assetRepository.hubAuthorization is not a known value" render --set services.assetRepository.hubAuthorization.adapterPoolMode=Enforce
renders_fail "pool hub key on another service with deploy false fails" "services.identity.adapterPoolMode is not a known value" render --set services.identity.adapterPoolMode=Enforce --set services.identity.deploy=false
renders_fail "pool hub key with separators fails the render"     "services.communication.adapter_pool_mode is not a known value" render --set services.communication.adapter_pool_mode=Enforce
renders_fail "pool hub key nested below another block fails"     "services.communication.signalr.adapterPoolMode is not a known value" render --set services.communication.signalr.adapterPoolMode=Enforce
renders_fail "pool hub key in the root tenantAuthorization section fails" "): tenantAuthorization.adapterPoolMode is not a known value" render --set tenantAuthorization.adapterPoolMode=Enforce
renders_fail "hubAuthorization block at the root fails"          "): hubAuthorization is not a known value" render --set hubAuthorization.adapterPoolMode=Enforce
renders_fail "pool hub key on a misspelled service fails"        "services.comunication.hubAuthorization is not a known value" render --set services.comunication.hubAuthorization.adapterPoolMode=Enforce
renders_fail "pool hub key inside a list fails"                  "services.identity.extra[0].adapterPoolMode is not a known value" render --set 'services.identity.extra[0].adapterPoolMode=Enforce'
for bad in false 0; do
  renders_fail "hubAuthorization: $bad (not a map) fails the render" "services.communication.hubAuthorization must be a map, got '$bad'" render --set services.communication.hubAuthorization=$bad
done
renders_fail "hubAuthorization: \"\" (not a map) fails the render" "services.communication.hubAuthorization must be a map, got ''" render --set-string services.communication.hubAuthorization=

# 26. AB#9310 (AB#9199): GraphQL mutation scope gate, asset repository only, chart default false (= service default)
M=OCTO_GRAPHQL__ENFORCEMUTATIONSCOPE
mscope() { grep -A1 "name: $M" <<<"$(dep asset-rep-services)" | grep -o 'value: "[a-z]*"' | tr '\n' ' '; }
OUT="$(render)"
check "AB#9310 asset repository deployment was found (test is not vacuous)" test -n "$(dep asset-rep-services)"
check "mutation scope defaults to false"                         test "$(mscope)" = 'value: "false" '
check "mutation scope rendered exactly once in the whole chart"  test "$(grep -c "name: $M" <<<"$OUT")" = 1
for svc in identity bot-services communication-controller-services platform-services; do
  check "$svc deployment was found (test is not vacuous)" test -n "$(dep "$svc")"
  check "$svc deployment carries no mutation scope variable" bash -c '! grep -q "$1" <<<"$0"' "$(dep "$svc")" "$M"
done
for b in true false; do
  OUT="$(render --set services.assetRepository.enforceMutationScope=$b)"
  check "mutation scope $b renders $b on the asset repository only" test "$(mscope)$(grep -c "name: $M" <<<"$OUT")" = "value: \"$b\" 1"
done
OUT="$(render --set services.assetRepository.enforceMutationScope= )"
check "empty mutation scope falls back to false"                 test "$(mscope)" = 'value: "false" '
OUT="$(render --set services.assetRepository.enforceMutationScope=null)"
check "null mutation scope falls back to false"                  test "$(mscope)" = 'value: "false" '
renders_fail "non-boolean mutation scope fails the render"       "services.assetRepository.enforceMutationScope must be true or false (a YAML boolean), got 'Enforce'" render --set services.assetRepository.enforceMutationScope=Enforce
renders_fail "string \"true\" mutation scope fails the render"   "services.assetRepository.enforceMutationScope must be true or false (a YAML boolean), got 'true'" render --set-string services.assetRepository.enforceMutationScope=true
renders_fail "number mutation scope fails the render"            "services.assetRepository.enforceMutationScope must be true or false (a YAML boolean), got '1'" render --set services.assetRepository.enforceMutationScope=1
renders_fail "non-boolean mutation scope fails with deploy false" "services.assetRepository.enforceMutationScope must be true or false (a YAML boolean), got 'yes please'" render --set "services.assetRepository.enforceMutationScope=yes please" --set services.assetRepository.deploy=false
MFILE="$(mktemp)"
printf 'services:\n  assetRepository:\n    enforceMutationScope: true\n' > "$MFILE"
OUT="$(render -f "$MFILE")"
check "values file with enforceMutationScope: true renders true" test "$(mscope)" = 'value: "true" '
printf 'services:\n  assetRepository:\n    enforceMutationScope: "true"\n' > "$MFILE"
renders_fail "quoted \"true\" in a values file fails the render" "services.assetRepository.enforceMutationScope must be true or false (a YAML boolean), got 'true'" render -f "$MFILE"
rm -f "$MFILE"
renders_fail "misspelled mutation scope key fails the render"    "services.assetRepository.enforceMutationScop is not a known value" render --set services.assetRepository.enforceMutationScop=true
renders_fail "wrongly cased mutation scope key fails the render" "services.assetRepository.EnforceMutationScope is not a known value" render --set services.assetRepository.EnforceMutationScope=true
renders_fail "mutation scope on another service fails the render" "services.communication.enforceMutationScope is not a known value" render --set services.communication.enforceMutationScope=true
renders_fail "mutation scope on a service not deployed fails"    "services.bot.enforceMutationScope is not a known value" render --set services.bot.enforceMutationScope=true --set services.bot.deploy=false
renders_fail "mutation scope at the config key path (graphQl block) fails" "services.assetRepository.graphQl.enforceMutationScope is not a known value" render --set services.assetRepository.graphQl.enforceMutationScope=true
renders_fail "plural mutation scope key fails the render"        "services.assetRepository.enforceMutationsScope is not a known value" render --set services.assetRepository.enforceMutationsScope=true
renders_fail "mutation scope key with separators fails the render" "services.assetRepository.enforce_mutation_scope is not a known value" render --set services.assetRepository.enforce_mutation_scope=true
renders_fail "mutation scope in serviceDefaults fails the render" "): serviceDefaults.enforceMutationScope is not a known value" render --set serviceDefaults.enforceMutationScope=true
MFILE="$(mktemp)"
printf 'assetRepository:\n  enforceMutationScope: true\n' > "$MFILE"
renders_fail "assetRepository block at the root (indentation slip) fails" "): assetRepository.enforceMutationScope is not a known value" render -f "$MFILE"
# a single key containing dots must never pass as the legal nested path
printf 'services.assetRepository.enforceMutationScope: true\n' > "$MFILE"
renders_fail "dotted root key services.assetRepository.enforceMutationScope fails" '): ["services.assetRepository.enforceMutationScope"] is not a known value' render -f "$MFILE"
printf 'services.communication.hubAuthorization.adapterPoolMode: Enforce\n' > "$MFILE"
renders_fail "dotted root key services.communication.hubAuthorization.adapterPoolMode fails" '): ["services.communication.hubAuthorization.adapterPoolMode"] is not a known value' render -f "$MFILE"
printf 'services:\n  communication.hubAuthorization:\n    adapterPoolMode: Enforce\n' > "$MFILE"
renders_fail "dotted service key communication.hubAuthorization fails" '): services.["communication.hubAuthorization"] is not a known value' render -f "$MFILE"
rm -f "$MFILE"
# an escaped dot in --set makes a scalar entry in services, which serviceaccount.yaml already refuses before the scan runs:
# only the failure matters here (never a render with the default)
renders_fail "escaped dot in --set (services.assetRepository\\.enforceMutationScope) fails" "Error:" render --set 'services.assetRepository\.enforceMutationScope=true'

# 27. AB#8897: runtime query time limit on the asset repository only (OCTO_RuntimeQuery__MaxTimeMs)
RQ=OCTO_RuntimeQuery__MaxTimeMs
rq() { grep -A1 "name: $RQ" <<<"$(dep asset-rep-services)" | grep -o 'value: "[0-9]*"'; }
OUT="$(render)"
check "default renders 120000 on the asset repository"         test "$(rq)" = 'value: "120000"'
check "rendered on the asset repository only"                  test "$(grep -c "name: $RQ" <<<"$OUT")" = 1
OUT="$(render --set services.assetRepository.runtimeQuery.maxTimeMs=300000)"
check "a cluster value is rendered"                            test "$(rq)" = 'value: "300000"'
OUT="$(render --set services.assetRepository.runtimeQuery.maxTimeMs=0)"
check "0 (off) is rendered"                                    test "$(rq)" = 'value: "0"'
RQ_FILE="$(mktemp)"; printf 'services:
  assetRepository:
    runtimeQuery:
      maxTimeMs: 1800000
' >"$RQ_FILE"
OUT="$(render -f "$RQ_FILE")"; rm -f "$RQ_FILE"
check "a values-file number renders without float notation"    test "$(rq)" = 'value: "1800000"'
OUT="$(render --set services.assetRepository.runtimeQuery.maxTimeMs=null)"
check "null renders no variable (service default applies)"     test -z "$(rq)"
renders_fail "negative value fails the render"                 "services.assetRepository.runtimeQuery.maxTimeMs must be a whole number of milliseconds from 0 (off) to 2147483647, got '-1'" render --set services.assetRepository.runtimeQuery.maxTimeMs=-1
# --set reads 1.5 as text (strvals parses only integers); the whole-number check needs a values-file float.
renders_fail "fraction via --set (text) fails the render"      "got '1.5'" render --set services.assetRepository.runtimeQuery.maxTimeMs=1.5
RQ_FILE="$(mktemp)"; printf 'services:\n  assetRepository:\n    runtimeQuery:\n      maxTimeMs: 1.5\n' >"$RQ_FILE"
renders_fail "values-file fraction fails the whole-number check" "got '1.5'" render -f "$RQ_FILE"
rm -f "$RQ_FILE"
renders_fail "MongoDB spelling maxTimeMS fails the render"     "services.assetRepository.runtimeQuery.maxTimeMS is not a known value: did you mean services.assetRepository.runtimeQuery.maxTimeMs?" render --set services.assetRepository.runtimeQuery.maxTimeMS=0
renders_fail "unknown key under runtimeQuery fails with deploy false" "services.assetRepository.runtimeQuery.limit is not a known value" render --set services.assetRepository.runtimeQuery.limit=5 --set services.assetRepository.deploy=false
renders_fail "runtimeQuery false fails the render"             "services.assetRepository.runtimeQuery must be a map with the key maxTimeMs, got 'false'" render --set services.assetRepository.runtimeQuery=false
renders_fail "runtimeQuery 0 fails the render"                 "services.assetRepository.runtimeQuery must be a map with the key maxTimeMs, got '0'" render --set services.assetRepository.runtimeQuery=0
renders_fail "runtimeQuery empty string fails the render"      "services.assetRepository.runtimeQuery must be a map with the key maxTimeMs, got ''" render --set-string services.assetRepository.runtimeQuery=
renders_fail "runtimeQuery text fails the render"              "services.assetRepository.runtimeQuery must be a map with the key maxTimeMs, got 'foo'" render --set services.assetRepository.runtimeQuery=foo
RQ_FILE="$(mktemp)"; printf 'services:\n  assetRepository:\n    runtimeQuery: false\n' >"$RQ_FILE"
renders_fail "values-file runtimeQuery false fails also with deploy false" "got 'false'" render -f "$RQ_FILE" --set services.assetRepository.deploy=false
rm -f "$RQ_FILE"
renders_fail "text fails the render"                           "got '2m'" render --set-string services.assetRepository.runtimeQuery.maxTimeMs=2m
renders_fail "value above int32 fails the render"              "got '3000000000'" render --set services.assetRepository.runtimeQuery.maxTimeMs=3000000000
renders_fail "invalid value fails also with deploy false"      "got '-5'" render --set services.assetRepository.runtimeQuery.maxTimeMs=-5 --set services.assetRepository.deploy=false
OUT="$(render --set services.assetRepository.deploy=false)"
check "deploy false renders no runtime query variable"         bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$RQ"

# 28. AB#10133: operator identities of /operatorHub (OCTO_OPERATORHUBIDENTITY__*), communication controller only
OH=OCTO_OPERATORHUBIDENTITY__
OHV="$(mktemp)"; printf 'services:\n  communication:\n    operatorHubIdentity:\n      mode: Enforce\n      centralClientIds: [central-a]\n      edgeOperators:\n        - clientId: edge-a\n          sites:\n            - tenantId: t1\n              deploymentSiteRtId: s1\n            - tenantId: t2\n              deploymentSiteRtId: s2\n' >"$OHV"
OUT="$(render)"
check "default renders mode LogOnly and no id"                 test "$(grep -A1 "name: ${OH}MODE" <<<"$(dep communication)" | grep -o 'value: "[A-Za-z]*"')" = 'value: "LogOnly"'
check "default renders no client id variable"                  bash -c '! grep -q "$1" <<<"$0"' "$OUT" "${OH}CENTRALCLIENTIDS"
check "default renders no edge operator variable"              bash -c '! grep -q "$1" <<<"$0"' "$OUT" "${OH}EDGEOPERATORS"
OUT="$(render -f "$OHV")"
ohv() { grep -A1 "name: ${OH}$1\$" <<<"$OUT" | grep -o 'value: ".*"'; } # value of one rendered variable
check "Enforce is rendered with its value"                     test "$(ohv MODE)" = 'value: "Enforce"'
check "central client id is rendered with its value"           test "$(ohv CENTRALCLIENTIDS__0)" = 'value: "central-a"'
check "edge client id is rendered with its value"              test "$(ohv EDGEOPERATORS__0__CLIENTID)" = 'value: "edge-a"'
check "site 0 tenant and rtId are rendered, not swapped"       test "$(ohv EDGEOPERATORS__0__SITES__0__TENANTID) $(ohv EDGEOPERATORS__0__SITES__0__DEPLOYMENTSITERTID)" = 'value: "t1" value: "s1"'
check "site 1 tenant and rtId are rendered, not swapped"       test "$(ohv EDGEOPERATORS__0__SITES__1__TENANTID) $(ohv EDGEOPERATORS__0__SITES__1__DEPLOYMENTSITERTID)" = 'value: "t2" value: "s2"'
check "no other operator identity variable is rendered"        test "$(grep -c "name: ${OH}" <<<"$OUT")" = 7
check "rendered on the communication controller only"          test "$(grep -c "name: ${OH}MODE" <<<"$OUT")" = 1
renders_fail "invalid mode fails the render"                   "services.communication.operatorHubIdentity.mode must be LogOnly or Enforce, got 'Bogus'" render --set services.communication.operatorHubIdentity.mode=Bogus
renders_fail "Enforce without central client id fails"         "mode Enforce needs at least one entry in centralClientIds" render --set services.communication.operatorHubIdentity.mode=Enforce
renders_fail "unknown key fails the render"                    "services.communication.operatorHubIdentity.centralClientId is not a known value" render --set services.communication.operatorHubIdentity.centralClientId=x
renders_fail "unknown key fails with deploy false"             "operatorHubIdentity.edgeOperator is not a known value" render --set services.communication.operatorHubIdentity.edgeOperator=x --set services.communication.deploy=false
renders_fail "empty central client id fails"                   "centralClientIds[0] must be a non-empty client id string" render --set 'services.communication.operatorHubIdentity.centralClientIds[0]='
renders_fail "duplicate central client id fails"               "client id 'a' is listed twice" render --set 'services.communication.operatorHubIdentity.centralClientIds={a,a}'
renders_fail "edge without sites fails"                        "edgeOperators[0].sites must be a non-empty list" render --set 'services.communication.operatorHubIdentity.edgeOperators[0].clientId=e'
renders_fail "client both central and edge fails"              "client id 'a' is already listed as a central operator" render --set 'services.communication.operatorHubIdentity.centralClientIds={a}' --set 'services.communication.operatorHubIdentity.edgeOperators[0].clientId=a' --set 'services.communication.operatorHubIdentity.edgeOperators[0].sites[0].tenantId=t' --set 'services.communication.operatorHubIdentity.edgeOperators[0].sites[0].deploymentSiteRtId=s'
renders_fail "site without rtId fails"                         "sites[0].deploymentSiteRtId must be a non-empty string" render --set 'services.communication.operatorHubIdentity.edgeOperators[0].clientId=e' --set 'services.communication.operatorHubIdentity.edgeOperators[0].sites[0].tenantId=t'
renders_fail "operatorHubIdentity false fails"                 "services.communication.operatorHubIdentity must be a map, got 'false'" render --set services.communication.operatorHubIdentity=false
renders_fail "numeric central client id fails"                 "centralClientIds[0] must be a non-empty client id string, got '123'" render --set 'services.communication.operatorHubIdentity.centralClientIds={123}'
renders_fail "ids that differ only by whitespace are duplicates" "is listed twice" render --set-string 'services.communication.operatorHubIdentity.centralClientIds[0]=op' --set-string 'services.communication.operatorHubIdentity.centralClientIds[1]=op '
renders_fail "central and edge id differing by whitespace fails" "is already listed as a central operator" render --set-string 'services.communication.operatorHubIdentity.centralClientIds[0]=op' --set-string 'services.communication.operatorHubIdentity.edgeOperators[0].clientId=op ' --set 'services.communication.operatorHubIdentity.edgeOperators[0].sites[0].tenantId=t' --set 'services.communication.operatorHubIdentity.edgeOperators[0].sites[0].deploymentSiteRtId=s'
renders_fail "misspelled section fails the render"             "services.communication.operatorHubIdentiy is not a known value" render --set services.communication.operatorHubIdentiy.mode=Enforce
renders_fail "section under hubAuthorization fails"            "is not a known value" render --set services.communication.hubAuthorization.operatorHubIdentity.mode=Enforce
renders_fail "section at the root fails"                       "operatorHubIdentity is not a known value: the operator hub identity is set only by services.communication.operatorHubIdentity" render --set operatorHubIdentity.mode=Enforce
renders_fail "section on another service fails"                "services.assetRepository.operatorHubIdentity is not a known value" render --set services.assetRepository.operatorHubIdentity.mode=Enforce
rm -f "$OHV"

# 29. AB#10274: workload allow-list of the communication controller (OCTO_WORKLOADALLOWLIST__*)
WA=OCTO_WORKLOADALLOWLIST__
WAV="$(mktemp)"; printf 'services:\n  communication:\n    workloadAllowList:\n      mode: Enforce\n      helmRepositories: [https://meshmakers.github.io/charts, " https://meshmakers.github.io/apps/ "]\n      imageRegistries: [docker.io/meshmakers, docker.mm.cloud, "localhost:5000"]\n      clusterSecretCharts:\n        - repositoryUrl: https://meshmakers.github.io/apps\n          chartName: energy-community\n' >"$WAV"
OUT="$(render)"
check "default renders mode Audit"                             test "$(grep -A1 "name: ${WA}MODE" <<<"$(dep communication)" | grep -o 'value: "[A-Za-z]*"')" = 'value: "Audit"'
check "default renders no list variable"                       test "$(grep -c "name: ${WA}" <<<"$OUT")" = 1
OUT="$(render -f "$WAV")"
wav() { grep -A1 "name: ${WA}$1\$" <<<"$OUT" | grep -o 'value: ".*"'; } # value of one rendered variable
check "Enforce is rendered with its value"                     test "$(wav MODE)" = 'value: "Enforce"'
check "helm repository 0 is rendered"                          test "$(wav HELMREPOSITORIES__0)" = 'value: "https://meshmakers.github.io/charts"'
check "helm repository 1 is rendered trimmed"                  test "$(wav HELMREPOSITORIES__1)" = 'value: "https://meshmakers.github.io/apps/"'
check "image registries are rendered"                          test "$(wav IMAGEREGISTRIES__0) $(wav IMAGEREGISTRIES__1) $(wav IMAGEREGISTRIES__2)" = 'value: "docker.io/meshmakers" value: "docker.mm.cloud" value: "localhost:5000"'
check "cluster secret chart is rendered, not swapped"          test "$(wav CLUSTERSECRETCHARTS__0__REPOSITORYURL) $(wav CLUSTERSECRETCHARTS__0__CHARTNAME)" = 'value: "https://meshmakers.github.io/apps" value: "energy-community"'
check "no other allow-list variable is rendered"               test "$(grep -c "name: ${WA}" <<<"$OUT")" = 8
check "rendered on the communication controller only"          test "$(grep -c "name: ${WA}MODE" <<<"$OUT")" = 1
renders_fail "invalid mode fails the render"                   "services.communication.workloadAllowList.mode must be Audit or Enforce, got 'LogOnly'" render --set services.communication.workloadAllowList.mode=LogOnly
renders_fail "Enforce without helm repository fails"           "mode Enforce needs at least one entry in helmRepositories" render --set services.communication.workloadAllowList.mode=Enforce
renders_fail "unknown key fails the render"                    "services.communication.workloadAllowList.helmRepository is not a known value" render --set 'services.communication.workloadAllowList.helmRepository=x'
renders_fail "unknown key fails with deploy false"             "workloadAllowList.registries is not a known value" render --set 'services.communication.workloadAllowList.registries=x' --set services.communication.deploy=false
renders_fail "relative helm repository fails"                  "helmRepositories[0] must be an absolute URL" render --set 'services.communication.workloadAllowList.helmRepositories[0]=meshmakers.github.io/charts'
renders_fail "helm repository with user info fails"            "helmRepositories[0] must be an absolute URL" render --set 'services.communication.workloadAllowList.helmRepositories[0]=https://u:p@example.test/charts'
renders_fail "helm repository with query fails"                "helmRepositories[0] must be an absolute URL" render --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/charts?x=1'
renders_fail "duplicate helm repository fails"                 "is listed twice" render --set 'services.communication.workloadAllowList.helmRepositories={https://example.test/c,https://EXAMPLE.test/c/}'
renders_fail "registry without host fails"                     "imageRegistries[0] must be a registry host" render --set 'services.communication.workloadAllowList.imageRegistries[0]=meshmakers'
renders_fail "registry with scheme fails"                      "imageRegistries[0] must be a registry host" render --set 'services.communication.workloadAllowList.imageRegistries[0]=https://docker.io'
renders_fail "duplicate registry fails"                        "is listed twice" render --set 'services.communication.workloadAllowList.imageRegistries={docker.io/meshmakers,docker.io/meshmakers/}'
renders_fail "cluster secret chart without name fails"         "clusterSecretCharts[0].chartName must be a non-empty string" render --set 'services.communication.workloadAllowList.clusterSecretCharts[0].repositoryUrl=https://example.test/c'
renders_fail "cluster secret chart unknown key fails"          "clusterSecretCharts[0].chart is not a known value" render --set 'services.communication.workloadAllowList.clusterSecretCharts[0].chart=x'
renders_fail "cluster secret chart as text fails"              "clusterSecretCharts[0] must be a map" render --set 'services.communication.workloadAllowList.clusterSecretCharts[0]=x'
renders_fail "list as text fails"                              "services.communication.workloadAllowList.imageRegistries must be a list" render --set 'services.communication.workloadAllowList.imageRegistries=docker.io'
renders_fail "workloadAllowList false fails"                   "services.communication.workloadAllowList must be a map, got 'false'" render --set services.communication.workloadAllowList=false
renders_fail "misspelled section fails the render"             "services.communication.workloadAllowlists is not a known value" render --set services.communication.workloadAllowlists.mode=Enforce
renders_fail "section at the root fails"                       "workloadAllowList is not a known value: the workload allow-list is set only by services.communication.workloadAllowList" render --set workloadAllowList.mode=Enforce
renders_fail "section on another service fails"                "services.assetRepository.workloadAllowList is not a known value" render --set services.assetRepository.workloadAllowList.mode=Enforce
renders_fail "plural section name fails the render"            "services.communication.workloadsAllowList is not a known value" render --set services.communication.workloadsAllowList.mode=Enforce
renders_fail "bare allowList section fails the render"         "services.communication.allowList is not a known value" render --set services.communication.allowList.mode=Enforce
renders_fail "section inside a list fails the render"          "is not a known value: the workload allow-list" render --set 'services.communication.extra[0].workloadAllowList.mode=Enforce'
renders_fail "mode false fails instead of becoming Audit"      "services.communication.workloadAllowList.mode must be Audit or Enforce, got 'false'" render --set services.communication.workloadAllowList.mode=false
renders_fail "mode 0 fails instead of becoming Audit"          "services.communication.workloadAllowList.mode must be Audit or Enforce, got '0'" render --set services.communication.workloadAllowList.mode=0
renders_fail "helm repository with fragment fails"             "helmRepositories[0] must be an absolute URL" render --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/charts#x'
renders_fail "helm repository with bad port fails"             "helmRepositories[0] must be an absolute URL" render --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test:8443x/charts'
renders_fail "helm repository with empty host fails"           "helmRepositories[0] must be an absolute URL" render --set 'services.communication.workloadAllowList.helmRepositories[0]=https://:443/charts'
renders_fail "numeric registry entry fails"                    "imageRegistries[0] must be a registry host" render --set 'services.communication.workloadAllowList.imageRegistries={123}'
renders_fail "duplicate cluster secret chart fails"            "clusterSecretCharts[1]: chart 'a' of 'https://EXAMPLE.test/c/' is listed twice" render --set 'services.communication.workloadAllowList.clusterSecretCharts[0].repositoryUrl=https://example.test/c' --set 'services.communication.workloadAllowList.clusterSecretCharts[0].chartName=a' --set 'services.communication.workloadAllowList.clusterSecretCharts[1].repositoryUrl=https://EXAMPLE.test/c/' --set 'services.communication.workloadAllowList.clusterSecretCharts[1].chartName=a'
renders_fail "helm repository with port above 65535 fails"     "helmRepositories[0] must be an absolute URL" render --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test:65536/charts'
renders_fail "misspelled workload part fails the render"        "services.communication.worklodAllowList is not a known value" render --set services.communication.worklodAllowList.mode=Enforce
renders_fail "other allowList-suffixed section fails"           "services.communication.helmAllowList is not a known value" render --set services.communication.helmAllowList.mode=Enforce
check "a prefixed allowlist annotation still renders"           bash -c 'helm template t "$0" -f "$1" --set-string "ingress.annotations.haproxy\.org/allowlist=10.0.0.0/8" >/dev/null' "$CHART" "$VALUES"
check "an allowlist ingress annotation still renders"          bash -c 'helm template t "$0" -f "$1" --set-string "ingress.annotations.nginx\.ingress\.kubernetes\.io/allowlist-source-range=10.0.0.0/8" >/dev/null' "$CHART" "$VALUES"
OUT="$(render --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test:65535/charts')"
check "repository with port 65535 renders"                     test "$(grep -A1 "name: ${WA}HELMREPOSITORIES__0\$" <<<"$OUT" | grep -o 'value: ".*"')" = 'value: "https://example.test:65535/charts"'
OUT="$(render --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test:8443/charts')"
check "repository with numeric port renders"                   test "$(grep -A1 "name: ${WA}HELMREPOSITORIES__0\$" <<<"$OUT" | grep -o 'value: ".*"')" = 'value: "https://example.test:8443/charts"'
rm -f "$WAV"

# 30. AB#10274 piece C: the communication operator reads the SAME workload allow-list values as the controller
#     (services.communication.workloadAllowList, OCTO_WORKLOADALLOWLIST__*), so one values file per cluster feeds both
#     releases; clusterScopedCharts is the operator's, clusterSecretCharts the controller's.
WAC="$(mktemp)"; printf 'services:\n  communication:\n    workloadAllowList:\n      mode: Enforce\n      helmRepositories: [https://meshmakers.github.io/charts, " https://meshmakers.github.io/apps/ "]\n      imageRegistries: [docker.io/meshmakers, "localhost:5000"]\n      clusterSecretCharts:\n        - repositoryUrl: https://meshmakers.github.io/apps\n          chartName: energy-community\n      clusterScopedCharts:\n        - repositoryUrl: https://meshmakers.github.io/charts\n          chartName: platform-crds\n' >"$WAC"
OUT="$(op)"
check "operator: default renders mode Audit"                   test "$(grep -A1 "name: ${WA}MODE" <<<"$OUT" | grep -o 'value: "[A-Za-z]*"')" = 'value: "Audit"'
check "operator: default renders no list variable"             test "$(grep -c "name: ${WA}" <<<"$OUT")" = 1
OUT="$(op -f "$WAC")"
check "operator: Enforce is rendered with its value"           test "$(wav MODE)" = 'value: "Enforce"'
check "operator: helm repositories are rendered trimmed"       test "$(wav HELMREPOSITORIES__0) $(wav HELMREPOSITORIES__1)" = 'value: "https://meshmakers.github.io/charts" value: "https://meshmakers.github.io/apps/"'
check "operator: image registries are rendered"                test "$(wav IMAGEREGISTRIES__0) $(wav IMAGEREGISTRIES__1)" = 'value: "docker.io/meshmakers" value: "localhost:5000"'
check "operator: cluster-scoped chart is rendered"             test "$(wav CLUSTERSCOPEDCHARTS__0__REPOSITORYURL) $(wav CLUSTERSCOPEDCHARTS__0__CHARTNAME)" = 'value: "https://meshmakers.github.io/charts" value: "platform-crds"'
check "operator: cluster secret charts are not rendered"       test "$(grep -c "CLUSTERSECRETCHARTS" <<<"$OUT")" = 0
check "operator: no other allow-list variable is rendered"     test "$(grep -c "name: ${WA}" <<<"$OUT")" = 7
OUT="$(render -f "$WAC")"
check "octo-mesh: the same file renders, cluster-scoped list not for the controller" test "$(grep -c "CLUSTERSCOPEDCHARTS" <<<"$OUT") $(wav CLUSTERSECRETCHARTS__0__CHARTNAME)" = '0 value: "energy-community"'
renders_fail "octo-mesh: cluster-scoped chart without name fails" "clusterScopedCharts[0].chartName must be a non-empty string" render --set 'services.communication.workloadAllowList.clusterScopedCharts[0].repositoryUrl=https://example.test/c'
renders_fail "operator: invalid mode fails the render"         "services.communication.workloadAllowList.mode must be Audit or Enforce, got 'LogOnly'" op --set services.communication.workloadAllowList.mode=LogOnly
renders_fail "operator: mode false fails instead of Audit"     "services.communication.workloadAllowList.mode must be Audit or Enforce, got 'false'" op --set services.communication.workloadAllowList.mode=false
renders_fail "operator: Enforce without helm repository fails" "mode Enforce needs at least one entry in helmRepositories" op --set services.communication.workloadAllowList.mode=Enforce
renders_fail "operator: unknown key fails the render"          "services.communication.workloadAllowList.helmRepository is not a known value" op --set 'services.communication.workloadAllowList.helmRepository=x'
renders_fail "operator: misspelled section fails the render"   "services.communication.workloadAllowlists is not a known value" op --set services.communication.workloadAllowlists.mode=Enforce
renders_fail "operator: section at the root fails"             "workloadAllowList is not a known value" op --set workloadAllowList.mode=Enforce
renders_fail "operator: section on another service fails"     "services.assetRepository.workloadAllowList is not a known value" op --set services.assetRepository.workloadAllowList.mode=Enforce
renders_fail "operator: another services key fails"            "services.assetRepository is not a known value" op --set services.assetRepository.deploy=true
renders_fail "operator: another communication key fails"       "services.communication.hubAuthorization is not a known value" op --set services.communication.hubAuthorization.adapterMode=Enforce
renders_fail "operator: registry without host fails"           "imageRegistries[0] must be a registry host" op --set 'services.communication.workloadAllowList.imageRegistries[0]=meshmakers'
renders_fail "operator: helm repository with user info fails"  "helmRepositories[0] must be an absolute URL" op --set 'services.communication.workloadAllowList.helmRepositories[0]=https://u:p@example.test/charts'
renders_fail "operator: duplicate registry fails"              "is listed twice" op --set 'services.communication.workloadAllowList.imageRegistries={docker.io/meshmakers,docker.io/meshmakers/}'
renders_fail "operator: cluster-scoped chart as text fails"    "clusterScopedCharts[0] must be a map" op --set 'services.communication.workloadAllowList.clusterScopedCharts[0]=x'
renders_fail "operator: cluster-scoped chart unknown key fails" "clusterScopedCharts[0].chart is not a known value" op --set 'services.communication.workloadAllowList.clusterScopedCharts[0].chart=x'
renders_fail "operator: duplicate cluster-scoped chart fails"  "is listed twice" op --set 'services.communication.workloadAllowList.clusterScopedCharts[0].repositoryUrl=https://example.test/c' --set 'services.communication.workloadAllowList.clusterScopedCharts[0].chartName=a' --set 'services.communication.workloadAllowList.clusterScopedCharts[1].repositoryUrl=https://EXAMPLE.test/c/' --set 'services.communication.workloadAllowList.clusterScopedCharts[1].chartName=a'
renders_fail "operator: cluster secret chart is still checked" "clusterSecretCharts[0].chartName must be a non-empty string" op --set 'services.communication.workloadAllowList.clusterSecretCharts[0].repositoryUrl=https://example.test/c'
renders_fail "operator: workloadAllowList false fails"         "services.communication.workloadAllowList must be a map, got 'false'" op --set services.communication.workloadAllowList=false
renders_fail "operator: section under another root key fails"  "service.communication.workloadAllowList is not a known value" op --set service.communication.workloadAllowList.mode=Enforce
renders_fail "operator: section under operator fails"          "operator.workloadAllowList is not a known value" op --set operator.workloadAllowList.mode=Enforce
renders_fail "operator: mis-cased services fails"              "Services.communication.workloadAllowList is not a known value" op --set Services.communication.workloadAllowList.mode=Enforce
renders_fail "operator: other AllowList root key fails"        "helmAllowList is not a known value" op --set helmAllowList.mode=Enforce
renders_fail "operator: list as text fails"                    "services.communication.workloadAllowList.imageRegistries must be a list" op --set 'services.communication.workloadAllowList.imageRegistries=docker.io'
renders_fail "operator: services as text fails"                "services must be a map" op --set services=x
renders_fail "operator: services.communication as text fails"  "services.communication must be a map" op --set services.communication=x
renders_fail "operator: Enforce without image registry fails"  "mode Enforce needs at least one entry in imageRegistries" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c'
# AB#10485: OPERATOR__INGRESS__CONTROLLER is always rendered, explicit or derived from className like the octo-mesh chart
opctl() { op "$@" | grep -A1 'name: OPERATOR__INGRESS__CONTROLLER$' | grep -F 'value:'; }
check "operator: controller default nginx (no class)"          grep -qF 'value: "nginx"' <<<"$(opctl)"
check "operator: class nginx => controller nginx"              grep -qF 'value: "nginx"' <<<"$(opctl --set operator.ingress.className=nginx)"
check "operator: class traefik => controller traefik"          grep -qF 'value: "traefik"' <<<"$(opctl --set operator.ingress.className=traefik)"
check "operator: class traefik-canary => controller traefik"   grep -qF 'value: "traefik"' <<<"$(opctl --set operator.ingress.className=traefik-canary)"
check "operator: explicit traefik with another class"          grep -qF 'value: "traefik"' <<<"$(opctl --set operator.ingress.className=public --set operator.ingress.controller=traefik)"
check "operator: explicit nginx wins over a Traefik class"     grep -qF 'value: "nginx"' <<<"$(opctl --set operator.ingress.className=traefik-old --set operator.ingress.controller=nginx)"
check "operator: explicit value is normalised (' Traefik ')"   grep -qF 'value: "traefik"' <<<"$(opctl --set-string 'operator.ingress.controller= Traefik ')"
check "operator: controller rendered exactly once"             test "$(op | grep -c 'name: OPERATOR__INGRESS__CONTROLLER$')" = 1
# Tyr (low, abuse case on 9f790e15): operator.ingress {} or null must not skip the variable (the operator would guess)
check "operator: operator.ingress={} still renders controller nginx"   grep -qF 'value: "nginx"' <<<"$(opctl --set-json 'operator.ingress={}')"
check "operator: operator.ingress=null still renders controller nginx" grep -qF 'value: "nginx"' <<<"$(opctl --set-json 'operator.ingress=null')"
check "operator: operator.ingress=null renders it exactly once"        test "$(op --set-json 'operator.ingress=null' | grep -c 'name: OPERATOR__INGRESS__CONTROLLER$')" = 1
# Tyr (abuse case on 9f790e15): both charts must derive the same controller from the same class name (any case), so a
# cluster that sets the class name in both charts cannot end up with the operator on Traefik and octo-mesh on nginx.
for cls in traefik Traefik TRAEFIK-canary my-traefik nginx public ""; do
  mesh="$(render --set-string "ingress.className=$cls" | grep -q 'traefik.io/v1alpha1' && echo traefik || echo nginx)"
  oper="$(opctl --set-string "operator.ingress.className=$cls" | sed 's/.*value: "\(.*\)"/\1/' | tr -d ' ')"
  check "operator and octo-mesh derive the same controller for class '$cls' ($mesh)" test "$mesh" = "$oper"
  if [ "$mesh" = traefik ]; then
    check "traefik: class '$cls' renders the octo-ondemand guard in the operator chart" grep -q 'kind: ValidatingAdmissionPolicy$' <<<"$(op --set-string "operator.ingress.className=$cls")"
  else
    check "nginx: class '$cls' renders no octo-ondemand guard" bash -c '! grep -q "ValidatingAdmissionPolicy" <<<"$0"' "$(op --set-string "operator.ingress.className=$cls")"
  fi
done

# AB#10485 must-fix A: HTTP activator under Traefik (operator.ingress.onDemand) and its server-side guard
# (templates/ondemand-ingress-guard.yaml). The guard's behaviour against a real API server: ondemand-guard-e2e.sh.
OD=(--set operator.ingress.controller=traefik --set operator.ingress.onDemand.activatorService=octo-mesh-communication)
odenv() { local k="$1"; shift; op "$@" | grep -A1 "name: OPERATOR__INGRESS__ONDEMAND__$k$" | grep -F 'value:' | sed 's/.*value: //'; }
guardOf() { op "$@" -s templates/ondemand-ingress-guard.yaml; }
OUT="$(op "${OD[@]}")"
check "onDemand: activatorService renders the four env values"  test "$(grep -c 'name: OPERATOR__INGRESS__ONDEMAND__' <<<"$OUT")" = 4
check "onDemand: activator Service"                             test "$(odenv ACTIVATORSERVICE "${OD[@]}")" = '"octo-mesh-communication"'
check "onDemand: defaults 600 / 600 / 300m"                     test "$(odenv PROXYREADTIMEOUT "${OD[@]}") $(odenv PROXYSENDTIMEOUT "${OD[@]}") $(odenv PROXYBODYSIZE "${OD[@]}")" = '"600" "600" "300m"'
check "onDemand: own values (number values too)"               test "$(odenv PROXYREADTIMEOUT "${OD[@]}" --set operator.ingress.onDemand.proxyReadTimeout=900) $(odenv PROXYBODYSIZE "${OD[@]}" --set operator.ingress.onDemand.proxyBodySize=1g)" = '"900" "1g"'
check "onDemand: values are trimmed"                            test "$(odenv ACTIVATORSERVICE "${OD[@]}" --set-string 'operator.ingress.onDemand.activatorService= octo-mesh-communication ')" = '"octo-mesh-communication"'
check "onDemand: traefik without activatorService renders no env" bash -c '! grep -q "ONDEMAND" <<<"$0"' "$(op --set operator.ingress.controller=traefik)"
check "onDemand: nginx default renders no env"                  bash -c '! grep -q "ONDEMAND" <<<"$0"' "$(op)"
check "onDemand: operator.ingress=null renders no env and no guard" bash -c '! grep -q "ONDEMAND\|ValidatingAdmissionPolicy" <<<"$0"' "$(op --set-json 'operator.ingress=null')"
renders_fail "onDemand: activatorService under nginx fails"     "the ingress controller is nginx" op --set operator.ingress.onDemand.activatorService=octo-mesh-communication
renders_fail "onDemand: activatorService under a derived nginx class fails" "the ingress controller is nginx" op --set operator.ingress.className=public --set operator.ingress.onDemand.activatorService=octo-mesh-communication
for bad in 'Octo-Mesh' '1svc' 'svc.octo' "svc'x" 'a-' "$(printf 'a%.0s' $(seq 1 64))"; do
renders_fail "onDemand: activatorService '$bad' fails"           "must be a Service name" op --set operator.ingress.controller=traefik --set-string "operator.ingress.onDemand.activatorService=$bad"
done
for bad in 0 060 100000 1.5 '60s' "6'0" '-1'; do
renders_fail "onDemand: proxyReadTimeout '$bad' fails"           "proxyReadTimeout must be a whole number" op "${OD[@]}" --set-string "operator.ingress.onDemand.proxyReadTimeout=$bad"
renders_fail "onDemand: proxySendTimeout '$bad' fails"           "proxySendTimeout must be a whole number" op "${OD[@]}" --set-string "operator.ingress.onDemand.proxySendTimeout=$bad"
done
for bad in 0 300M 300mb 1t "3'00m" '1000000m' ' '; do
renders_fail "onDemand: proxyBodySize '$bad' fails"              "proxyBodySize must be a size" op "${OD[@]}" --set-string "operator.ingress.onDemand.proxyBodySize=$bad"
done
G="$(guardOf "${OD[@]}" -n default --set 'operator.ingress.onDemand.otherOperatorNamespaces[0]=octo-op-edge1')"
check "guard: one policy and one binding"                       test "$(grep -c '^kind: ValidatingAdmissionPolicy$' <<<"$G") $(grep -c '^kind: ValidatingAdmissionPolicyBinding$' <<<"$G")" = "1 1"
check "guard: cluster-scoped name carries the release namespace" test "$(grep -c '^  name: communication-operator-default-ondemand-ingress$' <<<"$G")" = 2
check "guard: name follows the release namespace"               grep -q '^  name: communication-operator-octo-op-ondemand-ingress$' <<<"$(guardOf "${OD[@]}" -n octo-op)"
check "guard: failurePolicy Fail and Deny"                      bash -c 'grep -q "failurePolicy: Fail" <<<"$0" && grep -q "validationActions: \[Deny\]" <<<"$0"' "$G"
check "guard: CREATE and UPDATE of ingresses and ingressclasses" grep -qF 'resources: ["ingresses", "ingressclasses"]' <<<"$G"
check "guard: octo-ondemand allowed in own and listed namespaces" grep -qF "request.namespace in ['octo', 'octo-op-edge1']" <<<"$G"
check "guard: content pinned in deploymentSiteNamespace"        grep -qF "request.namespace == 'octo'" <<<"$G"
check "guard: pinned default-backend literal"                   grep -qF "variables.ann['nginx.ingress.kubernetes.io/default-backend'] == 'octo-mesh-communication'" <<<"$G"
check "guard: pinned timeouts and body size literals"           test "$(grep -cF "variables.ann['nginx.ingress.kubernetes.io/proxy-read-timeout'] == '600'" <<<"$G")$(grep -cF "variables.ann['nginx.ingress.kubernetes.io/proxy-body-size'] == '300m'" <<<"$G")" = 11
check "guard: own values become the literals"                   grep -qF "proxy-read-timeout'] == '900'" <<<"$(guardOf "${OD[@]}" --set operator.ingress.onDemand.proxyReadTimeout=900)"
check "guard: other deploymentSiteNamespace"                    grep -qF "request.namespace in ['edge-a']" <<<"$(guardOf "${OD[@]}" --set operator.deploymentSiteNamespace=edge-a)"
# O3 (Tyr F1): no path backend to the activator Service or to operator.ingress.onDemand.platformServices.
check "guard: path backends never name the activator (empty list)" grep -qF "p.backend.service.name in ['octo-mesh-communication']" <<<"$G"
check "guard: platformServices join the activator, trimmed, once" grep -qF "p.backend.service.name in ['octo-mesh-communication', 'octo-mesh-communication-grpc']" <<<"$(guardOf "${OD[@]}" --set-string 'operator.ingress.onDemand.platformServices[0]= octo-mesh-communication-grpc ' --set 'operator.ingress.onDemand.platformServices[1]=octo-mesh-communication')"
check "guard without activator: no path backend rule"           bash -c '! grep -q "p.backend.service.name" <<<"$0"' "$(guardOf --set operator.ingress.controller=traefik --set 'operator.ingress.onDemand.platformServices[0]=octo-mesh-communication-grpc')"
for bad in "x'" "Octo-Mesh" "a b" "1svc" "svc-" "a.b"; do
renders_fail "guard: platformServices entry '$bad' fails"         "platformServices[0] must be a Service name" op "${OD[@]}" --set-string "operator.ingress.onDemand.platformServices[0]=$bad"
done
G="$(guardOf --set operator.ingress.controller=traefik --set 'operator.ingress.onDemand.otherOperatorNamespaces[0]=octo-op-edge1')"
check "guard without activator: own namespace closed"           grep -qF "request.namespace in ['octo-op-edge1']" <<<"$G"
check "guard without activator: no pinned content rules"        bash -c '! grep -q "default-backend" <<<"$0"' "$G"
check "guard without activator and list: class closed everywhere" grep -qF "request.namespace in []" <<<"$(guardOf --set operator.ingress.controller=traefik)"
check "guard without activator: IngressClass and legacy rules stay" bash -c 'grep -q "meshmakers.io/octo-ondemand" <<<"$0" && grep -q "kubernetes.io/ingress.class" <<<"$0"' "$G"
renders_fail "guard: otherOperatorNamespaces entry no DNS label fails" "otherOperatorNamespaces[0] must be a namespace name" op "${OD[@]}" --set-string "operator.ingress.onDemand.otherOperatorNamespaces[0]=octo'x"
renders_fail "guard: otherOperatorNamespaces naming the own namespace fails" "is deploymentSiteNamespace itself" op "${OD[@]}" --set 'operator.ingress.onDemand.otherOperatorNamespaces[0]=octo'
renders_fail "guard: deploymentSiteNamespace no DNS label fails under traefik" "deploymentSiteNamespace must be a namespace name" op --set operator.ingress.controller=traefik --set-string "operator.deploymentSiteNamespace=oc'to"
check "nginx: deploymentSiteNamespace is not judged (no guard)"  op --set-string "operator.deploymentSiteNamespace=Octo"
check "nginx: operator chart renders no guard"                  bash -c '! grep -q "ValidatingAdmissionPolicy" <<<"$0"' "$(op)"
for bad in traefk haproxy 'nginx traefik'; do
  renders_fail "operator: controller '$bad' fails"            "operator.ingress.controller" op --set-string "operator.ingress.controller=$bad"
done
check "operator: a prefixed allowlist annotation key still renders" bash -c 'helm template o "$0" --set operator.authUri=https://connect.example.test --set-string "podAnnotations.haproxy\.org/allowlist=10.0.0.0/8" >/dev/null' "$TMP/octo-mesh-communication-operator"
renders_fail "operator: http helm repository fails"            "helmRepositories[0] must be an absolute URL with https" op --set 'services.communication.workloadAllowList.helmRepositories[0]=http://example.test/charts'
renders_fail "octo-mesh: http helm repository fails"           "helmRepositories[0] must be an absolute URL with https" render --set 'services.communication.workloadAllowList.helmRepositories[0]=http://example.test/charts'
renders_fail "operator: oci or other scheme fails"             "helmRepositories[0] must be an absolute URL with https" op --set 'services.communication.workloadAllowList.helmRepositories[0]=oci://example.test/charts'
renders_fail "operator: cluster-scoped chart over http fails"  "clusterScopedCharts[0].repositoryUrl must be an absolute URL with https" op --set 'services.communication.workloadAllowList.clusterScopedCharts[0].repositoryUrl=http://example.test/c' --set 'services.communication.workloadAllowList.clusterScopedCharts[0].chartName=a'
renders_fail "operator: helm repository with query fails"      "helmRepositories[0] must be an absolute URL with https" op --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/charts?x=1'
renders_fail "operator: helm repository with fragment fails"   "helmRepositories[0] must be an absolute URL with https" op --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/charts#x'
renders_fail "operator: bare docker.io registry fails"         "'docker.io' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=docker.io'
renders_fail "operator: bare ghcr.io registry fails"           "'GHCR.io/' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=GHCR.io/'
renders_fail "octo-mesh: bare quay.io registry fails"          "'quay.io' is a public registry" render --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=quay.io'
renders_fail "operator: bare index.docker.io registry fails" "'index.docker.io' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=index.docker.io'
renders_fail "operator: bare registry-1.docker.io registry fails" "'registry-1.docker.io' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=registry-1.docker.io'
renders_fail "operator: bare registry.hub.docker.com registry fails" "'registry.hub.docker.com' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=registry.hub.docker.com'
renders_fail "operator: bare gcr.io registry fails" "'gcr.io' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=gcr.io'
renders_fail "operator: bare public.ecr.aws registry fails" "'public.ecr.aws' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=public.ecr.aws'
renders_fail "operator: bare ghcr.io:443 registry fails" "'ghcr.io:443' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=ghcr.io:443'
renders_fail "operator: bare quay.io:443 registry fails" "'quay.io:443' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=quay.io:443'
renders_fail "operator: bare eu.gcr.io registry fails" "'eu.gcr.io' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=eu.gcr.io'
renders_fail "operator: bare mirror.gcr.io registry fails" "'mirror.gcr.io' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=mirror.gcr.io'
renders_fail "operator: bare europe-docker.pkg.dev registry fails" "'europe-docker.pkg.dev' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=europe-docker.pkg.dev'
renders_fail "operator: bare registry.gitlab.com registry fails" "'registry.gitlab.com' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=registry.gitlab.com'
check "operator: bare docker.io renders in Audit"              bash -c 'helm template o "$0" --set operator.authUri=https://connect.example.test --set "services.communication.workloadAllowList.imageRegistries[0]=docker.io" >/dev/null' "$TMP/octo-mesh-communication-operator"
check "octo-mesh: bare docker.io renders in Audit"             bash -c 'helm template t "$0" -f "$1" --set "services.communication.workloadAllowList.imageRegistries[0]=docker.io" >/dev/null' "$CHART" "$VALUES"
check "octo-mesh: Audit with bare docker.io warns in NOTES"    bash -c 'helm install t "$0" -f "$1" --dry-run=client --set "services.communication.workloadAllowList.imageRegistries[0]=docker.io" | grep -q "WARNING (AB#10274).*'"'"'docker.io'"'"'"' "$CHART" "$VALUES"
check "operator: Audit with bare docker.io warns in NOTES"     bash -c 'helm install o "$0" --dry-run=client --set operator.authUri=https://connect.example.test --set "services.communication.workloadAllowList.imageRegistries[0]=docker.io" | grep -q "WARNING (AB#10274)"' "$TMP/octo-mesh-communication-operator"
check "operator: no NOTES warning for a namespaced registry"   bash -c '! helm install o "$0" --dry-run=client --set operator.authUri=https://connect.example.test --set "services.communication.workloadAllowList.imageRegistries[0]=docker.io/meshmakers" | grep -q "WARNING (AB#10274)"' "$TMP/octo-mesh-communication-operator"
renders_fail "octo-mesh: eu.gcr.io in Enforce fails" "'eu.gcr.io' is a public registry" render --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=eu.gcr.io'
renders_fail "octo-mesh: europe-docker.pkg.dev in Enforce fails" "'europe-docker.pkg.dev' is a public registry" render --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=europe-docker.pkg.dev'
renders_fail "octo-mesh: registry.gitlab.com in Enforce fails" "'registry.gitlab.com' is a public registry" render --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=registry.gitlab.com'
renders_fail "octo-mesh: registry-1.docker.io in Enforce fails" "'registry-1.docker.io' is a public registry" render --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=registry-1.docker.io'
renders_fail "octo-mesh: ttl.sh/meshmakers in Enforce fails" "'ttl.sh/meshmakers' is a public registry" render --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=ttl.sh/meshmakers'
renders_fail "octo-mesh: codeberg.org in Enforce fails" "'codeberg.org' is a public registry" render --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=codeberg.org'
renders_fail "operator: ttl.sh/meshmakers in Enforce fails" "'ttl.sh/meshmakers' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=ttl.sh/meshmakers'
renders_fail "operator: gitea.com in Enforce fails" "'gitea.com' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=gitea.com'
renders_fail "operator: docker.pkg.github.com in Enforce fails" "'docker.pkg.github.com' is a public registry" op --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=docker.pkg.github.com'
renders_fail "octo-mesh: bare ghcr.io:443 registry fails"      "'ghcr.io:443' is a public registry" render --set services.communication.workloadAllowList.mode=Enforce --set 'services.communication.workloadAllowList.helmRepositories[0]=https://example.test/c' --set 'services.communication.workloadAllowList.imageRegistries[0]=ghcr.io:443'
check "operator: a private registry with a port renders"       bash -c 'helm template o "$0" --set operator.authUri=https://connect.example.test --set "services.communication.workloadAllowList.imageRegistries[0]=localhost:5000" >/dev/null' "$TMP/octo-mesh-communication-operator"
check "operator: europe-docker.pkg.dev with a project renders" bash -c 'helm template o "$0" --set operator.authUri=https://connect.example.test --set "services.communication.workloadAllowList.imageRegistries[0]=europe-docker.pkg.dev/meshmakers" >/dev/null' "$TMP/octo-mesh-communication-operator"
renders_fail "octo-mesh: cluster secret chart over http fails" "clusterSecretCharts[0].repositoryUrl must be an absolute URL with https" render --set 'services.communication.workloadAllowList.clusterSecretCharts[0].repositoryUrl=http://example.test/c' --set 'services.communication.workloadAllowList.clusterSecretCharts[0].chartName=a'
renders_fail "operator: cluster secret chart over http fails"  "clusterSecretCharts[0].repositoryUrl must be an absolute URL with https" op --set 'services.communication.workloadAllowList.clusterSecretCharts[0].repositoryUrl=http://example.test/c' --set 'services.communication.workloadAllowList.clusterSecretCharts[0].chartName=a'
check "operator: a public registry with a namespace path renders" bash -c 'helm template o "$0" --set operator.authUri=https://connect.example.test --set "services.communication.workloadAllowList.imageRegistries[0]=ghcr.io/meshmakers" >/dev/null' "$TMP/octo-mesh-communication-operator"
check "operator: an allow-list env name is rendered exactly once" test "$(op -f "$WAC" | grep -c "name: ${WA}MODE")" = 1
rm -f "$WAC"

# AB#10170: services.studio.adoBaseUrl -> ADO_BASE_URL on the studio only, omitted when empty, https URL only
ST=(--set services.studio.deploy=true --set services.studio.publicUri=https://studio.example.test)
OUT="$(render "${ST[@]}")"
check "default renders no ADO_BASE_URL"                       bash -c '! grep -q "ADO_BASE_URL" <<<"$0"' "$OUT"
check "studio block is active (APP_URI rendered)"             grep -q 'name: APP_URI' <<<"$OUT"
OUT="$(render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=  ')"
check "blank adoBaseUrl renders no ADO_BASE_URL"              bash -c '! grep -q "ADO_BASE_URL" <<<"$0"' "$OUT"
OUT="$(render "${ST[@]}" --set services.studio.adoBaseUrl=https://dev.azure.com/meshmakers/OctoMesh)"
check "adoBaseUrl is rendered with its value"                 test "$(grep -A1 'name: ADO_BASE_URL$' <<<"$OUT" | grep -o 'value: ".*"')" = 'value: "https://dev.azure.com/meshmakers/OctoMesh"'
check "ADO_BASE_URL is rendered exactly once"                 test "$(grep -c 'name: ADO_BASE_URL$' <<<"$OUT")" = 1
check "ADO_BASE_URL sits in the refinery-studio Deployment"   test "$(awk '/^kind: /{k=$2} /^  name: /{n=$2} /name: ADO_BASE_URL$/{print k" "n}' <<<"$OUT" | grep -c '^Deployment .*refinery-studio')" = 1
OUT="$(render "${ST[@]}" --set-string 'services.studio.adoBaseUrl= https://dev.azure.com/meshmakers/OctoMesh ')"
check "adoBaseUrl is trimmed"                                 test "$(grep -A1 'name: ADO_BASE_URL$' <<<"$OUT" | grep -o 'value: ".*"')" = 'value: "https://dev.azure.com/meshmakers/OctoMesh"'
OUT="$(render --set services.studio.adoBaseUrl=https://dev.azure.com/meshmakers/OctoMesh)"
check "studio deploy false renders no ADO_BASE_URL"           bash -c '! grep -q "ADO_BASE_URL" <<<"$0"' "$OUT"
renders_fail "http adoBaseUrl fails the render"               "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set services.studio.adoBaseUrl=http://dev.azure.com/meshmakers/OctoMesh
renders_fail "javascript adoBaseUrl fails the render"         "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set 'services.studio.adoBaseUrl=javascript:alert(1)'
renders_fail "adoBaseUrl with user info fails the render"     "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set 'services.studio.adoBaseUrl=https://u@dev.azure.com/x'
renders_fail "adoBaseUrl with query fails the render"         "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set 'services.studio.adoBaseUrl=https://dev.azure.com/x?y=1'
renders_fail "adoBaseUrl with fragment fails the render"      "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://dev.azure.com/x#y'
renders_fail "adoBaseUrl with a stray quote fails the render" "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://dev.azure.com/meshmakers/OctoMesh"'
renders_fail "adoBaseUrl with a JSON key injection fails"     "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://x"\,"platformUri":"https://other'
renders_fail "adoBaseUrl with a backslash fails the render"   "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://dev.azure.com/x\\y'
renders_fail "adoBaseUrl with an inner blank fails the render" "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://dev.azure.com/a b'
renders_fail "adoBaseUrl with an empty host fails the render" "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://:443'
renders_fail "adoBaseUrl with a percent host fails the render" "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://%'
renders_fail "adoBaseUrl with a dot host fails the render"    "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://.'
renders_fail "upper-case scheme fails the render"             "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=HTTPS://dev.azure.com/x'
renders_fail "adoBaseUrl with a Kubernetes VAR reference fails" "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://dev.azure.com/$(PLATFORM_URI)'
renders_fail "adoBaseUrl with port 0 fails the render"        "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://dev.azure.com:0/x'
renders_fail "adoBaseUrl with port 65536 fails the render"    "services.studio.adoBaseUrl must be an absolute https:// URL" render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://dev.azure.com:65536/x'
OUT="$(render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://ado.example.test:65535/x')"
check "adoBaseUrl with port 65535 renders"                 grep -q 'value: "https://ado.example.test:65535/x"' <<<"$OUT"
OUT="$(render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://ado.example.test:8443/org/Project%20One/')"
check "adoBaseUrl with port, encoded path and trailing slash renders" test "$(grep -A1 'name: ADO_BASE_URL$' <<<"$OUT" | grep -o 'value: ".*"')" = 'value: "https://ado.example.test:8443/org/Project%20One/"'
OUT="$(render "${ST[@]}" --set-string 'services.studio.adoBaseUrl=https://dev.azure.com')"
check "adoBaseUrl without a path renders"                  test "$(grep -A1 'name: ADO_BASE_URL$' <<<"$OUT" | grep -o 'value: ".*"')" = 'value: "https://dev.azure.com"'

# AB#9576: services.studio.assistantMode -> ASSISTANT_MODE on the studio only; off (default) renders nothing, only agent renders
OUT="$(render "${ST[@]}")"
check "default assistantMode renders no ASSISTANT_MODE"        bash -c '! grep -q "ASSISTANT_MODE" <<<"$0"' "$OUT"
OUT="$(render "${ST[@]}" --set services.studio.assistantMode=off)"
check "assistantMode off renders no ASSISTANT_MODE"            bash -c '! grep -q "ASSISTANT_MODE" <<<"$0"' "$OUT"
OUT="$(render "${ST[@]}" --set services.studio.assistantMode=false)"
check "assistantMode false (YAML 1.1 reading of an unquoted off) renders nothing" bash -c '! grep -q "ASSISTANT_MODE" <<<"$0"' "$OUT"
OUT="$(render "${ST[@]}" --set services.studio.assistantMode=agent)"
check "assistantMode agent renders ASSISTANT_MODE=agent"       test "$(grep -A1 'name: ASSISTANT_MODE$' <<<"$OUT" | grep -o 'value: ".*"')" = 'value: "agent"'
check "ASSISTANT_MODE is rendered exactly once"                test "$(grep -c 'name: ASSISTANT_MODE$' <<<"$OUT")" = 1
check "ASSISTANT_MODE sits in the refinery-studio Deployment"  test "$(awk '/^kind: /{k=$2} /^  name: /{n=$2} /name: ASSISTANT_MODE$/{print k" "n}' <<<"$OUT" | grep -c '^Deployment .*refinery-studio')" = 1
OUT="$(render "${ST[@]}" --set-string 'services.studio.assistantMode= agent ')"
check "assistantMode is trimmed"                               test "$(grep -A1 'name: ASSISTANT_MODE$' <<<"$OUT" | grep -o 'value: ".*"')" = 'value: "agent"'
OUT="$(render --set services.studio.assistantMode=agent)"
check "studio deploy false renders no ASSISTANT_MODE"          bash -c '! grep -q "ASSISTANT_MODE" <<<"$0"' "$OUT"
renders_fail "assistantMode fake fails the render"             "services.studio.assistantMode must be off or agent" render "${ST[@]}" --set services.studio.assistantMode=fake
renders_fail "assistantMode with another value fails"          "services.studio.assistantMode must be off or agent" render "${ST[@]}" --set services.studio.assistantMode=on
renders_fail "assistantMode in upper case fails"               "services.studio.assistantMode must be off or agent" render "${ST[@]}" --set services.studio.assistantMode=Agent
renders_fail "assistantMode with a quote fails"                "services.studio.assistantMode must be off or agent" render "${ST[@]}" --set-string 'services.studio.assistantMode=agent"'

# AB#10273: services.platformServices.publicUri -> {{service.platformServices}} on the communication controller only
OUT="$(render --set services.platformServices.publicUri=https://platform-set.example.test)"
check "platformServices publicUri renders SERVICEURLS__PLATFORMSERVICES from --set" test "$(grep -A1 'name: OCTO_COMMUNICATIONCONTROLLER__SERVICEURLS__PLATFORMSERVICES$' <<<"$OUT" | grep -o 'value: ".*"')" = 'value: "https://platform-set.example.test"'
check "SERVICEURLS__PLATFORMSERVICES is rendered exactly once"        test "$(grep -c 'name: OCTO_COMMUNICATIONCONTROLLER__SERVICEURLS__PLATFORMSERVICES$' <<<"$OUT")" = 1
check "SERVICEURLS__PLATFORMSERVICES sits in the communication-controller Deployment" test "$(awk '/^kind: /{k=$2} /^  name: /{n=$2} /name: OCTO_COMMUNICATIONCONTROLLER__SERVICEURLS__PLATFORMSERVICES$/{print k" "n}' <<<"$OUT" | grep -c '^Deployment .*communication')" = 1
OUT="$(render --set services.platformServices.deploy=false --set services.platformServices.publicUri=)"
check "platformServices with an empty publicUri renders no SERVICEURLS__PLATFORMSERVICES" bash -c '! grep -q "SERVICEURLS__PLATFORMSERVICES" <<<"$0"' "$OUT"
renders_fail "platformServices deploy true with an empty publicUri fails" "services.platformServices.publicUri does not exist" render --set services.platformServices.deploy=true --set services.platformServices.publicUri=

# AB#10273: octo-mesh-demo-app DEFAULT_TENANT: defaultTenant, else the operator-injected tenantId, else empty
DEMO="$CHART/../octo-mesh-demo-app"
demo_env() { helm template t "$DEMO" "$@" | grep -A1 'name: DEFAULT_TENANT$' | grep -o 'value: ".*"'; }
check "demo app without tenant renders DEFAULT_TENANT empty"          test "$(demo_env)" = 'value: ""'
check "demo app takes the operator's tenantId"                        test "$(demo_env --set tenantId=starter-1)" = 'value: "starter-1"'
check "demo app defaultTenant wins over tenantId"                     test "$(demo_env --set tenantId=starter-1 --set defaultTenant=other)" = 'value: "other"'
check "demo app empty defaultTenant falls back to tenantId"           test "$(demo_env --set tenantId=starter-1 --set-string defaultTenant=)" = 'value: "starter-1"'
check "demo app useWorkloadTenant=false ignores tenantId"             test "$(demo_env --set tenantId=starter-1 --set useWorkloadTenant=false)" = 'value: ""'
check "demo app useWorkloadTenant=false keeps defaultTenant"          test "$(demo_env --set tenantId=starter-1 --set useWorkloadTenant=false --set defaultTenant=other)" = 'value: "other"'
check "demo app useWorkloadTenant as the string false ignores tenantId" test "$(demo_env --set tenantId=starter-1 --set-string useWorkloadTenant=false)" = 'value: ""'
check "demo app useWorkloadTenant as the string True uses tenantId"   test "$(demo_env --set tenantId=starter-1 --set-string useWorkloadTenant=True)" = 'value: "starter-1"'
check "demo app useWorkloadTenant null uses tenantId"                  test "$(demo_env --set tenantId=starter-1 --set useWorkloadTenant=null)" = 'value: "starter-1"'
renders_fail "demo app useWorkloadTenant other than true or false fails" "useWorkloadTenant must be true or false" helm template t "$DEMO" --set-string useWorkloadTenant=no
check "demo app trims and lower-cases the tenant"                     test "$(demo_env --set-string 'tenantId= Starter-1 ')" = 'value: "starter-1"'
renders_fail "demo app tenantId with a quote fails"                   "must be a tenant id" helm template t "$DEMO" --set-string 'tenantId=x"\,"platformUri":"https://evil'
renders_fail "demo app defaultTenant with a quote fails"              "must be a tenant id" helm template t "$DEMO" --set-string 'defaultTenant=a"b'
renders_fail "demo app tenantId with a placeholder fails"             "must be a tenant id" helm template t "$DEMO" --set-string 'tenantId=${X}'
renders_fail "demo app tenantId with a slash fails"                   "must be a tenant id" helm template t "$DEMO" --set-string 'tenantId=a/b'


# 31. AB#10093: default writer mode of the runtime engine, on every service that hosts the engine, chart default AuditOnly
W=OCTO_DATAPERMISSIONS__DEFAULTWRITERS__MODE
AI=(--set services.aiServices.deploy=true --set services.aiServices.publicUri=https://ai.example.test)
wmode() { grep -A1 "name: $W" <<<"$(dep "$1")" | grep -o 'value: "[A-Za-z]*"' | tr '\n' ' '; }
wmodes() { echo "$(wmode asset-rep-services)$(wmode bot-services)$(wmode communication-controller-services)$(wmode ai-services)"; }
wall() { local i; for i in 1 2 3 4; do printf 'value: "%s" ' "$1"; done; }
OUT="$(render "${AI[@]}")"
check "AB#10093 engine host deployments were found (test is not vacuous)" test -n "$(dep asset-rep-services)" -a -n "$(dep bot-services)" -a -n "$(dep communication-controller-services)" -a -n "$(dep ai-services)"
check "default writer mode defaults to AuditOnly on the four engine hosts" test "$(wmodes)" = "$(wall AuditOnly)"
check "default writer mode rendered exactly four times"          test "$(grep -c "name: $W" <<<"$OUT")" = 4
for svc in identity platform-services; do
  check "$svc deployment was found (test is not vacuous)"        test -n "$(dep "$svc")"
  check "$svc deployment carries no default writer mode"          test -z "$(wmode "$svc")"
done
for m in Off AuditOnly Enforce; do
  OUT="$(render "${AI[@]}" --set dataPermissions.defaultWriteMode=$m)"
  check "global $m renders $m on the four engine hosts"          test "$(wmodes)" = "$(wall $m)"
done
OUT="$(render "${AI[@]}" --set-string 'dataPermissions.defaultWriteMode=')"
check "global empty renders AuditOnly"                           test "$(wmodes)" = "$(wall AuditOnly)"
OUT="$(render "${AI[@]}" --set dataPermissions.defaultWriteMode=null)"
check "global null renders AuditOnly"                            test "$(wmodes)" = "$(wall AuditOnly)"
OUT="$(render "${AI[@]}" --set dataPermissions.defaultWriteMode=Enforce --set services.communication.defaultWriteMode=AuditOnly)"
check "per-service override wins (communication AuditOnly, rest Enforce)" test "$(wmodes)" = 'value: "Enforce" value: "Enforce" value: "AuditOnly" value: "Enforce" '
OUT="$(render "${AI[@]}" --set services.assetRepository.defaultWriteMode=Enforce)"
check "asset repository override Enforce, rest default AuditOnly" test "$(wmodes)" = 'value: "Enforce" value: "AuditOnly" value: "AuditOnly" value: "AuditOnly" '
OUT="$(render "${AI[@]}" --set dataPermissions.defaultWriteMode=Enforce --set-string 'services.bot.defaultWriteMode=')"
check "empty override takes the global value"                    test "$(wmode bot-services)" = 'value: "Enforce" '
renders_fail "lower-case global value fails the render"          "dataPermissions.defaultWriteMode must be Off, AuditOnly or Enforce, got 'enforce'" render --set dataPermissions.defaultWriteMode=enforce
renders_fail "boolean global value fails the render"             "dataPermissions.defaultWriteMode must be Off, AuditOnly or Enforce as a string, got the YAML boolean 'true'" render --set dataPermissions.defaultWriteMode=true
WFILE="$(mktemp)"
printf 'dataPermissions:\n  defaultWriteMode: Off\n' > "$WFILE"
renders_fail "unquoted Off in a values file fails with the quote hint" "got the YAML boolean 'false' (write \"Off\" in quotes)" render -f "$WFILE"
printf 'services:\n  bot:\n    defaultWriteMode: Off\n' > "$WFILE"
renders_fail "unquoted Off as an override fails with the quote hint" "services.bot.defaultWriteMode must be Off, AuditOnly or Enforce as a string" render -f "$WFILE"
printf 'dataPermissions:\n  defaultWriteMode: "Off"\n' > "$WFILE"
OUT="$(render "${AI[@]}" -f "$WFILE")"
check "quoted Off in a values file renders Off"                  test "$(wmodes)" = "$(wall Off)"
rm -f "$WFILE"
renders_fail "number global value fails the render"              "dataPermissions.defaultWriteMode must be Off, AuditOnly or Enforce, got '1'" render --set dataPermissions.defaultWriteMode=1
renders_fail "LogOnly (another gate's word) fails the render"    "dataPermissions.defaultWriteMode must be Off, AuditOnly or Enforce, got 'LogOnly'" render --set dataPermissions.defaultWriteMode=LogOnly
renders_fail "dataPermissions not a map fails the render"        "dataPermissions must be a map with the key defaultWriteMode" render --set dataPermissions=Enforce
renders_fail "invalid override fails the render"                 "services.bot.defaultWriteMode must be Off, AuditOnly or Enforce, got 'On'" render --set services.bot.defaultWriteMode=On
renders_fail "invalid override on a service not deployed fails"  "services.aiServices.defaultWriteMode must be Off, AuditOnly or Enforce, got 'bogus'" render --set services.aiServices.defaultWriteMode=bogus
renders_fail "invalid global fails with every engine host off"   "dataPermissions.defaultWriteMode must be Off, AuditOnly or Enforce, got 'nope'" render --set dataPermissions.defaultWriteMode=nope --set services.assetRepository.deploy=false --set services.bot.deploy=false --set services.communication.deploy=false
renders_fail "override on identity fails the render"             "services.identity.defaultWriteMode is not supported: identity runs no write the default writer rule judges" render --set services.identity.defaultWriteMode=Enforce
renders_fail "override on platform services fails the render"    "services.platformServices.defaultWriteMode is not supported" render --set services.platformServices.defaultWriteMode=Enforce
renders_fail "misspelled override key fails the render"          "services.assetRepository.defaultWritesMode is not a known value" render --set services.assetRepository.defaultWritesMode=Enforce
renders_fail "wrongly cased global key fails the render"         "dataPermissions.DefaultWriteMode is not a known value" render --set dataPermissions.DefaultWriteMode=Enforce
renders_fail "config key path (defaultWriters.mode) fails the render" "dataPermissions.defaultWriters is not a known value" render --set dataPermissions.defaultWriters.mode=Enforce
renders_fail "root-level defaultWriteMode fails the render"      "defaultWriteMode is not a known value" render --set defaultWriteMode=Enforce
renders_fail "mode under tenantAuthorization fails the render"   "tenantAuthorization.defaultWriteMode is not a known value" render --set tenantAuthorization.defaultWriteMode=Enforce
renders_fail "another key under dataPermissions fails the render" "dataPermissions.mode is not a known value" render --set dataPermissions.mode=Enforce
renders_fail "dataPermissions.enforce fails the render"         "dataPermissions.enforce is not a known value" render --set dataPermissions.enforce=true
renders_fail "dataPermissions false fails the render"           "dataPermissions must be a map with the key defaultWriteMode" render --set dataPermissions=false
renders_fail "dataPermissions 0 fails the render"               "dataPermissions must be a map with the key defaultWriteMode" render --set dataPermissions=0
OUT="$(render "${AI[@]}" --set dataPermissions=null)"
check "dataPermissions null renders AuditOnly"                   test "$(wmodes)" = "$(wall AuditOnly)"
WFILE="$(mktemp)"
printf 'dataPermissions:\n  defaultWriteMode: Enforce\nservices:\n  aiServices:\n    defaultWriteMode: AuditOnly\n' > "$WFILE"
OUT="$(render "${AI[@]}" -f "$WFILE")"
check "values file: global Enforce with an aiServices override"  test "$(wmodes)" = 'value: "Enforce" value: "Enforce" value: "Enforce" value: "AuditOnly" '
rm -f "$WFILE"


# 31b. AB#10093: operator.defaultWriteMode -> OPERATOR__DEFAULTWRITEMODE (projected into every workload as
# dataPermissions.defaultWriteMode). Empty by default: nothing rendered, the adapters keep the engine default.
OD=OPERATOR__DEFAULTWRITEMODE
OUT="$(op)"
check "operator renders (defaultWriteMode test is not vacuous)"  grep -q '^kind: Deployment' <<<"$OUT"
check "operator defaultWriteMode default: no env rendered"       bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$OD"
OUT="$(op --set-string operator.defaultWriteMode=)"
check "operator defaultWriteMode empty: no env rendered"         bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$OD"
OUT="$(op --set operator.defaultWriteMode=null)"
check "operator defaultWriteMode null: no env rendered"          bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$OD"
for m in Off AuditOnly Enforce; do
  OUT="$(op --set operator.defaultWriteMode=$m)"
  check "operator defaultWriteMode $m renders $m once"           test "$(grep -A1 "name: $OD\$" <<<"$OUT" | grep -c "value: \"$m\"")" = 1
done
renders_fail "operator defaultWriteMode lower case fails"        "operator.defaultWriteMode must be Off, AuditOnly or Enforce, got 'enforce'" op --set operator.defaultWriteMode=enforce
renders_fail "operator defaultWriteMode boolean fails"           "operator.defaultWriteMode must be Off, AuditOnly or Enforce as a string, got the YAML boolean 'true'" op --set operator.defaultWriteMode=true
renders_fail "operator defaultWriteMode unquoted Off fails with the hint" "got the YAML boolean 'false' (write \"Off\" in quotes)" op -f /dev/stdin <<<'operator: {defaultWriteMode: Off}'
OUT="$(op -f /dev/stdin <<<'operator: {defaultWriteMode: "Off"}')"
check "operator defaultWriteMode quoted Off renders Off"         test "$(grep -A1 "name: $OD\$" <<<"$OUT" | grep -c 'value: "Off"')" = 1
renders_fail "operator defaultWriteMode LogOnly fails"           "operator.defaultWriteMode must be Off, AuditOnly or Enforce, got 'LogOnly'" op --set operator.defaultWriteMode=LogOnly
renders_fail "operator defaultWriteMode blank fails"             "operator.defaultWriteMode must be Off, AuditOnly or Enforce, got ' '" op --set-string 'operator.defaultWriteMode= '
renders_fail "operator misspelled defaultWritemode fails"        "operator.defaultWritemode is not a known value" op --set operator.defaultWritemode=Enforce
renders_fail "operator default_write_mode fails"                 "operator.default_write_mode is not a known value" op --set operator.default_write_mode=Enforce
renders_fail "operator: root dataPermissions.defaultWriteMode (copied from octo-mesh) fails" "dataPermissions.defaultWriteMode is not a known value" op --set dataPermissions.defaultWriteMode=Enforce
renders_fail "operator: root defaultWriteMode fails"             "defaultWriteMode is not a known value" op --set defaultWriteMode=Enforce
renders_fail "operator: mode nested below an operator child fails" "operator.clusterSecrets.defaultWriteMode is not a known value" op --set operator.clusterSecrets.defaultWriteMode=Enforce
renders_fail "operator: mode inside a list item fails"           "extraItems[0].defaultWriteMode is not a known value" op -f /dev/stdin <<<'extraItems: [{defaultWriteMode: Enforce}]'


# 32. AB#10577: mode of the per-type writer sets (OCTO_DATAPERMISSIONS__DEFAULTWRITERS__TYPEROLESMODE) on the engine hosts
# and the communication write authorization (OCTO_COMMUNICATIONWRITEAUTHORIZATION__MODE) on asset repository and
# communication controller. Unset renders nothing (engine default AuditOnly, service default LogOnly).
T=OCTO_DATAPERMISSIONS__DEFAULTWRITERS__TYPEROLESMODE
C=OCTO_COMMUNICATIONWRITEAUTHORIZATION__MODE
tmode() { grep -A1 "name: $T" <<<"$(dep "$1")" | grep -o 'value: "[A-Za-z]*"' | tr '\n' ' '; }
tmodes() { echo "$(tmode asset-rep-services)|$(tmode bot-services)|$(tmode communication-controller-services)|$(tmode ai-services)"; }
tall() { local i; for i in 1 2 3; do printf 'value: "%s" |' "$1"; done; printf 'value: "%s" ' "$1"; }
cmode() { grep -A1 "name: $C" <<<"$(dep "$1")" | grep -o 'value: "[A-Za-z]*"' | tr '\n' ' '; }
OUT="$(render "${AI[@]}")"
check "AB#10577 engine host deployments were found (test is not vacuous)" test -n "$(dep asset-rep-services)" -a -n "$(dep bot-services)" -a -n "$(dep communication-controller-services)" -a -n "$(dep ai-services)"
check "type roles mode default: no variable anywhere"             bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$T"
check "communication write authorization default: no variable"   bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$C"
check "AB#10093 default writer mode still rendered four times"    test "$(grep -c "name: $W" <<<"$OUT")" = 4
for m in Off AuditOnly Enforce; do
  OUT="$(render "${AI[@]}" --set dataPermissions.typeRolesMode=$m)"
  check "type roles global $m renders $m on the four engine hosts" test "$(tmodes)" = "$(tall $m)"
  check "type roles global $m rendered exactly four times"        test "$(grep -c "name: $T" <<<"$OUT")" = 4
done
OUT="$(render "${AI[@]}" --set dataPermissions.typeRolesMode=Enforce)"
for svc in identity platform-services; do
  check "$svc deployment carries no type roles mode"               test -z "$(tmode "$svc")"
done
check "type roles Enforce leaves the default writer mode AuditOnly" test "$(wmodes)" = "$(wall AuditOnly)"
OUT="$(render "${AI[@]}" --set-string 'dataPermissions.typeRolesMode=')"
check "type roles global empty renders nothing"                   bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$T"
OUT="$(render "${AI[@]}" --set dataPermissions.typeRolesMode=null)"
check "type roles global null renders nothing"                    bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$T"
OUT="$(render "${AI[@]}" --set dataPermissions.typeRolesMode=Enforce --set services.communication.typeRolesMode=AuditOnly)"
check "type roles per-service override wins (communication AuditOnly)" test "$(tmodes)" = 'value: "Enforce" |value: "Enforce" |value: "AuditOnly" |value: "Enforce" '
OUT="$(render "${AI[@]}" --set services.assetRepository.typeRolesMode=Enforce)"
check "type roles override without global: only the asset repository" test "$(tmodes)" = 'value: "Enforce" |||'
OUT="$(render "${AI[@]}" --set dataPermissions.typeRolesMode=Enforce --set-string 'services.bot.typeRolesMode=')"
check "type roles empty override takes the global value"          test "$(tmode bot-services)" = 'value: "Enforce" '
WFILE="$(mktemp)"
printf 'dataPermissions:\n  typeRolesMode: "Off"\n' > "$WFILE"
OUT="$(render "${AI[@]}" -f "$WFILE")"
check "type roles quoted Off in a values file renders Off"        test "$(tmodes)" = "$(tall Off)"
printf 'dataPermissions:\n  typeRolesMode: Off\n' > "$WFILE"
renders_fail "type roles unquoted Off fails with the quote hint"  "dataPermissions.typeRolesMode must be Off, AuditOnly or Enforce as a string, got the YAML boolean 'false' (write \"Off\" in quotes)" render -f "$WFILE"
printf 'services:\n  bot:\n    typeRolesMode: Off\n' > "$WFILE"
renders_fail "type roles unquoted Off as an override fails"       "services.bot.typeRolesMode must be Off, AuditOnly or Enforce as a string" render -f "$WFILE"
rm -f "$WFILE"
renders_fail "type roles lower-case global fails"                 "dataPermissions.typeRolesMode must be Off, AuditOnly or Enforce, got 'enforce'" render --set dataPermissions.typeRolesMode=enforce
renders_fail "type roles boolean global fails"                    "dataPermissions.typeRolesMode must be Off, AuditOnly or Enforce as a string, got the YAML boolean 'true'" render --set dataPermissions.typeRolesMode=true
renders_fail "type roles number global fails"                     "dataPermissions.typeRolesMode must be Off, AuditOnly or Enforce, got '2'" render --set dataPermissions.typeRolesMode=2
renders_fail "type roles LogOnly (another gate's word) fails"     "dataPermissions.typeRolesMode must be Off, AuditOnly or Enforce, got 'LogOnly'" render --set dataPermissions.typeRolesMode=LogOnly
renders_fail "type roles blank global fails"                      "dataPermissions.typeRolesMode must be Off, AuditOnly or Enforce, got ' '" render --set-string 'dataPermissions.typeRolesMode= '
renders_fail "type roles invalid override fails"                  "services.bot.typeRolesMode must be Off, AuditOnly or Enforce, got 'On'" render --set services.bot.typeRolesMode=On
renders_fail "type roles invalid global fails with every engine host off" "dataPermissions.typeRolesMode must be Off, AuditOnly or Enforce, got 'nope'" render --set dataPermissions.typeRolesMode=nope --set services.assetRepository.deploy=false --set services.bot.deploy=false --set services.communication.deploy=false
renders_fail "type roles invalid override on a service not deployed fails" "services.aiServices.typeRolesMode must be Off, AuditOnly or Enforce, got 'bogus'" render --set services.aiServices.typeRolesMode=bogus
renders_fail "type roles override on identity fails"              "services.identity.typeRolesMode is not supported: identity runs no write the per-type writer sets judge" render --set services.identity.typeRolesMode=Enforce
renders_fail "type roles override on platform services fails"     "services.platformServices.typeRolesMode is not supported" render --set services.platformServices.typeRolesMode=Enforce
renders_fail "type roles misspelled override key fails"           "services.assetRepository.typeRoleMode is not a known value" render --set services.assetRepository.typeRoleMode=Enforce
renders_fail "type roles wrongly cased global key fails"          "dataPermissions.TypeRolesMode is not a known value" render --set dataPermissions.TypeRolesMode=Enforce
renders_fail "type roles config key path (defaultWriters.typeRolesMode) fails" "dataPermissions.defaultWriters is not a known value" render --set dataPermissions.defaultWriters.typeRolesMode=Enforce
renders_fail "type roles at the root fails"                       "typeRolesMode is not a known value" render --set typeRolesMode=Enforce
renders_fail "type roles under tenantAuthorization fails"         "tenantAuthorization.typeRolesMode is not a known value" render --set tenantAuthorization.typeRolesMode=Enforce
renders_fail "type roles inside a list item fails"                "extraItems[0].typeRolesMode is not a known value" render -f /dev/stdin <<<'extraItems: [{typeRolesMode: Enforce}]'
renders_fail "type roles shortened key (typeRoles) fails"          "services.assetRepository.typeRoles is not a known value" render --set services.assetRepository.typeRoles=Enforce

OUT="$(render "${AI[@]}" --set communicationWriteAuthorization.mode=Enforce)"
check "communication write authorization Enforce on the asset repository" test "$(cmode asset-rep-services)" = 'value: "Enforce" '
check "communication write authorization Enforce on the communication controller" test "$(cmode communication-controller-services)" = 'value: "Enforce" '
check "communication write authorization rendered exactly twice"  test "$(grep -c "name: $C" <<<"$OUT")" = 2
for svc in bot-services ai-services identity platform-services; do
  check "$svc carries no communication write authorization"       test -z "$(cmode "$svc")"
done
check "communication Enforce leaves the type roles mode unset"    bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$T"
OUT="$(render "${AI[@]}" --set communicationWriteAuthorization.mode=LogOnly)"
check "communication write authorization LogOnly renders LogOnly twice" test "$(cmode asset-rep-services)$(cmode communication-controller-services)" = 'value: "LogOnly" value: "LogOnly" '
OUT="$(render "${AI[@]}" --set-string 'communicationWriteAuthorization.mode=')"
check "communication write authorization empty renders nothing"  bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$C"
OUT="$(render "${AI[@]}" --set communicationWriteAuthorization=null)"
check "communication write authorization null renders nothing"   bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$C"
renders_fail "communication mode lower-case fails"                "communicationWriteAuthorization.mode must be LogOnly or Enforce, got 'enforce'" render --set communicationWriteAuthorization.mode=enforce
renders_fail "communication mode AuditOnly (another gate's word) fails" "communicationWriteAuthorization.mode must be LogOnly or Enforce, got 'AuditOnly'" render --set communicationWriteAuthorization.mode=AuditOnly
renders_fail "communication mode boolean fails"                   "communicationWriteAuthorization.mode must be LogOnly or Enforce as a string, got the YAML boolean 'true'" render --set communicationWriteAuthorization.mode=true
renders_fail "communication mode number fails"                    "communicationWriteAuthorization.mode must be LogOnly or Enforce, got '1'" render --set communicationWriteAuthorization.mode=1
renders_fail "communication mode fails with both readers off"     "communicationWriteAuthorization.mode must be LogOnly or Enforce, got 'nope'" render --set communicationWriteAuthorization.mode=nope --set services.assetRepository.deploy=false --set services.communication.deploy=false
renders_fail "communicationWriteAuthorization not a map fails"    "communicationWriteAuthorization must be a map with the key mode" render --set communicationWriteAuthorization=Enforce
renders_fail "communicationWriteAuthorization false fails"        "communicationWriteAuthorization must be a map with the key mode" render --set communicationWriteAuthorization=false
renders_fail "another key under communicationWriteAuthorization fails" "communicationWriteAuthorization.enforce is not a known value" render --set communicationWriteAuthorization.enforce=true
renders_fail "wrongly cased communication key fails"              "communicationWriteAuthorization.Mode is not a known value" render --set communicationWriteAuthorization.Mode=Enforce
renders_fail "communication key below a service fails"            "services.communication.communicationWriteAuthorization is not a known value" render --set services.communication.communicationWriteAuthorization.mode=Enforce
renders_fail "config key spelling at the root (CommunicationWriteAuthorization) fails" "CommunicationWriteAuthorization is not a known value" render --set CommunicationWriteAuthorization.mode=Enforce
renders_fail "misspelled communication section fails"             "communicationWriteAuthorisation is not a known value" render --set communicationWriteAuthorisation.mode=Enforce
renders_fail "writeAuthorization below the asset repository fails" "services.assetRepository.writeAuthorization is not a known value" render --set services.assetRepository.writeAuthorization.mode=Enforce
renders_fail "shortened communication section (communicationWriteAuth) fails" "communicationWriteAuth is not a known value" render --set communicationWriteAuth.mode=Enforce
WFILE="$(mktemp)"
printf 'dataPermissions:\n  typeRolesMode: Enforce\nservices:\n  aiServices:\n    typeRolesMode: AuditOnly\ncommunicationWriteAuthorization:\n  mode: Enforce\n' > "$WFILE"
OUT="$(render "${AI[@]}" -f "$WFILE")"
check "values file: type roles Enforce with an aiServices override" test "$(tmodes)" = 'value: "Enforce" |value: "Enforce" |value: "Enforce" |value: "AuditOnly" '
check "values file: communication write authorization Enforce"  test "$(cmode asset-rep-services)$(cmode communication-controller-services)" = 'value: "Enforce" value: "Enforce" '
rm -f "$WFILE"


# 32b. AB#10577: operator.typeRolesMode -> OPERATOR__TYPEROLESMODE (projected into every workload as
# dataPermissions.typeRolesMode, lower bound dataPermissions.minimumTypeRolesMode). Empty by default: nothing rendered.
OT=OPERATOR__TYPEROLESMODE
OUT="$(op)"
check "operator renders (typeRolesMode test is not vacuous)"      grep -q '^kind: Deployment' <<<"$OUT"
check "operator typeRolesMode default: no env rendered"           bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$OT"
OUT="$(op --set-string operator.typeRolesMode=)"
check "operator typeRolesMode empty: no env rendered"             bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$OT"
OUT="$(op --set operator.typeRolesMode=null)"
check "operator typeRolesMode null: no env rendered"              bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$OT"
for m in Off AuditOnly Enforce; do
  OUT="$(op --set operator.typeRolesMode=$m)"
  check "operator typeRolesMode $m renders $m once"               test "$(grep -A1 "name: $OT\$" <<<"$OUT" | grep -c "value: \"$m\"")" = 1
done
OUT="$(op --set operator.typeRolesMode=Enforce)"
check "operator typeRolesMode Enforce leaves defaultWriteMode unset" bash -c '! grep -q "$1" <<<"$0"' "$OUT" "OPERATOR__DEFAULTWRITEMODE"
renders_fail "operator typeRolesMode lower case fails"            "operator.typeRolesMode must be Off, AuditOnly or Enforce, got 'enforce'" op --set operator.typeRolesMode=enforce
renders_fail "operator typeRolesMode boolean fails"               "operator.typeRolesMode must be Off, AuditOnly or Enforce as a string, got the YAML boolean 'true'" op --set operator.typeRolesMode=true
renders_fail "operator typeRolesMode unquoted Off fails with the hint" "got the YAML boolean 'false' (write \"Off\" in quotes)" op -f /dev/stdin <<<'operator: {typeRolesMode: Off}'
OUT="$(op -f /dev/stdin <<<'operator: {typeRolesMode: "Off"}')"
check "operator typeRolesMode quoted Off renders Off"             test "$(grep -A1 "name: $OT\$" <<<"$OUT" | grep -c 'value: "Off"')" = 1
renders_fail "operator typeRolesMode LogOnly fails"               "operator.typeRolesMode must be Off, AuditOnly or Enforce, got 'LogOnly'" op --set operator.typeRolesMode=LogOnly
renders_fail "operator typeRolesMode blank fails"                 "operator.typeRolesMode must be Off, AuditOnly or Enforce, got ' '" op --set-string 'operator.typeRolesMode= '
renders_fail "operator typeRolesMode number fails"                "operator.typeRolesMode must be Off, AuditOnly or Enforce, got '2'" op --set operator.typeRolesMode=2
renders_fail "operator misspelled typeRoleMode fails"             "operator.typeRoleMode is not a known value" op --set operator.typeRoleMode=Enforce
renders_fail "operator shortened typeRoles fails"                 "operator.typeRoles is not a known value" op --set operator.typeRoles=Enforce
renders_fail "operator type_roles_mode fails"                     "operator.type_roles_mode is not a known value" op --set operator.type_roles_mode=Enforce
renders_fail "operator: root dataPermissions.typeRolesMode (copied from octo-mesh) fails" "dataPermissions.typeRolesMode is not a known value" op --set dataPermissions.typeRolesMode=Enforce
renders_fail "operator: root typeRolesMode fails"                 "typeRolesMode is not a known value" op --set typeRolesMode=Enforce
renders_fail "operator: typeRolesMode nested below an operator child fails" "operator.clusterSecrets.typeRolesMode is not a known value" op --set operator.clusterSecrets.typeRolesMode=Enforce
renders_fail "operator: typeRolesMode inside a list item fails"   "extraItems[0].typeRolesMode is not a known value" op -f /dev/stdin <<<'extraItems: [{typeRolesMode: Enforce}]'

# 32c. operator.runtimeReadGuardMode / runtimeReadGuardDefaultTake / runtimeReadGuardMaxResultTake ->
# OPERATOR__RUNTIMEREADGUARD* (projected into every workload as runtimeReadGuard.*, lower bound
# runtimeReadGuard.minimumMode for the adapter charts). Empty by default: nothing rendered.
ORG=OPERATOR__RUNTIMEREADGUARD
OUT="$(op)"
check "operator renders (read guard test is not vacuous)"          grep -q '^kind: Deployment' <<<"$OUT"
check "operator read guard default: no env rendered"               bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$ORG"
OUT="$(op --set-string operator.runtimeReadGuardMode= --set-string operator.runtimeReadGuardDefaultTake= --set-string operator.runtimeReadGuardMaxResultTake=)"
check "operator read guard empty: no env rendered"                 bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$ORG"
OUT="$(op --set operator.runtimeReadGuardMode=null --set operator.runtimeReadGuardDefaultTake=null --set operator.runtimeReadGuardMaxResultTake=null)"
check "operator read guard null: no env rendered"                  bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$ORG"
for m in Off Warn Enforce; do
  OUT="$(op --set operator.runtimeReadGuardMode=$m)"
  check "operator runtimeReadGuardMode $m renders $m once"         test "$(grep -A1 "name: ${ORG}MODE\$" <<<"$OUT" | grep -c "value: \"$m\"")" = 1
  check "operator runtimeReadGuardMode $m renders no cap"          bash -c '! grep -q "$1" <<<"$0"' "$OUT" "${ORG}DEFAULTTAKE"
done
OUT="$(op -f /dev/stdin <<<'operator: {runtimeReadGuardMode: "Off"}')"
check "operator runtimeReadGuardMode quoted Off renders Off"       test "$(grep -A1 "name: ${ORG}MODE\$" <<<"$OUT" | grep -c 'value: "Off"')" = 1
renders_fail "operator runtimeReadGuardMode unquoted Off fails with the hint" "got the YAML boolean 'false' (write \"Off\" in quotes)" op -f /dev/stdin <<<'operator: {runtimeReadGuardMode: Off}'
renders_fail "operator runtimeReadGuardMode boolean fails"         "operator.runtimeReadGuardMode must be Off, Warn or Enforce as a string, got the YAML boolean 'true'" op --set operator.runtimeReadGuardMode=true
renders_fail "operator runtimeReadGuardMode lower case fails"      "operator.runtimeReadGuardMode must be Off, Warn or Enforce, got 'enforce'" op --set operator.runtimeReadGuardMode=enforce
renders_fail "operator runtimeReadGuardMode AuditOnly fails"       "operator.runtimeReadGuardMode must be Off, Warn or Enforce, got 'AuditOnly'" op --set operator.runtimeReadGuardMode=AuditOnly
renders_fail "operator runtimeReadGuardMode blank fails"           "operator.runtimeReadGuardMode must be Off, Warn or Enforce, got ' '" op --set-string 'operator.runtimeReadGuardMode= '
renders_fail "operator runtimeReadGuardMode number fails"          "operator.runtimeReadGuardMode must be Off, Warn or Enforce, got '2'" op --set operator.runtimeReadGuardMode=2
OUT="$(op --set operator.runtimeReadGuardMode=Enforce --set operator.runtimeReadGuardDefaultTake=1000 --set operator.runtimeReadGuardMaxResultTake=5000)"
check "decided cluster values render mode Enforce"                 test "$(grep -A1 "name: ${ORG}MODE\$" <<<"$OUT" | grep -c 'value: "Enforce"')" = 1
check "decided cluster values render defaultTake 1000"             test "$(grep -A1 "name: ${ORG}DEFAULTTAKE\$" <<<"$OUT" | grep -c 'value: "1000"')" = 1
check "decided cluster values render maxResultTake 5000"           test "$(grep -A1 "name: ${ORG}MAXRESULTTAKE\$" <<<"$OUT" | grep -c 'value: "5000"')" = 1
OUT="$(op -f /dev/stdin <<<'operator: {runtimeReadGuardDefaultTake: 1000, runtimeReadGuardMaxResultTake: 2147483647}')"
check "caps from a values file render as whole numbers"            test "$(grep -A1 "name: ${ORG}DEFAULTTAKE\$" <<<"$OUT" | grep -c 'value: "1000"') $(grep -A1 "name: ${ORG}MAXRESULTTAKE\$" <<<"$OUT" | grep -c 'value: "2147483647"')" = "1 1"
check "caps without a mode render no mode"                         bash -c '! grep -q "$1" <<<"$0"' "$OUT" "${ORG}MODE"
OUT="$(op --set-string operator.runtimeReadGuardMaxResultTake=5000)"
check "cap as a digit string renders"                              test "$(grep -A1 "name: ${ORG}MAXRESULTTAKE\$" <<<"$OUT" | grep -c 'value: "5000"')" = 1
for k in runtimeReadGuardDefaultTake runtimeReadGuardMaxResultTake; do
  renders_fail "operator $k 0 fails"                               "operator.$k must be a whole number from 1 to 2147483647, got '0'" op --set operator.$k=0
  renders_fail "operator $k -5 fails"                              "operator.$k must be a whole number from 1 to 2147483647, got '-5'" op --set operator.$k=-5
  renders_fail "operator $k above Int32 fails"                     "operator.$k must be a whole number from 1 to 2147483647" op --set operator.$k=2147483648
  renders_fail "operator $k fraction fails"                        "operator.$k must be a whole number from 1 to 2147483647" op -f /dev/stdin <<<"operator: {$k: 10.5}"
  renders_fail "operator $k text fails"                            "operator.$k must be a whole number from 1 to 2147483647, got 'abc'" op --set operator.$k=abc
  renders_fail "operator $k boolean fails"                         "operator.$k must be a whole number from 1 to 2147483647, got 'true'" op --set operator.$k=true
done
renders_fail "operator: root runtimeReadGuard.mode (copied from octo-mesh) fails" "runtimeReadGuard is not a known value" op --set runtimeReadGuard.mode=Enforce
renders_fail "operator: misspelled runtimeReadguardMode fails"     "operator.runtimeReadguardMode is not a known value" op --set operator.runtimeReadguardMode=Enforce
renders_fail "operator: readGuardMode without runtime fails"       "operator.readGuardMode is not a known value" op --set operator.readGuardMode=Enforce

# 32d. operator.mcpServerAllowList -> OPERATOR__MCPSERVERALLOWLIST (passed by the operator to every mesh adapter as
# --set mcpServerAllowList, also when empty). Empty by default: nothing rendered, the adapters send no MCP token.
OMA=OPERATOR__MCPSERVERALLOWLIST
OUT="$(op)"
check "operator renders (MCP allow-list test is not vacuous)"     grep -q '^kind: Deployment' <<<"$OUT"
check "operator MCP allow-list default: no env rendered"           bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$OMA"
OUT="$(op --set-string operator.mcpServerAllowList=)"
check "operator MCP allow-list empty: no env rendered"             bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$OMA"
OUT="$(op --set operator.mcpServerAllowList=null)"
check "operator MCP allow-list null: no env rendered"              bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$OMA"
OUT="$(op --set-string operator.mcpServerAllowList=https://mcp.example.test)"
check "operator MCP allow-list renders the value once"            test "$(grep -A1 "name: ${OMA}\$" <<<"$OUT" | grep -c 'value: "https://mcp.example.test"')" = 1
OUT="$(op -f /dev/stdin <<<'operator: {mcpServerAllowList: "https://mcp.example.test, https://mcp.other.test"}')"
check "operator MCP allow-list keeps a list as written"           test "$(grep -A1 "name: ${OMA}\$" <<<"$OUT" | grep -c 'value: "https://mcp.example.test, https://mcp.other.test"')" = 1
renders_fail "operator MCP allow-list as a YAML list fails"        "operator.mcpServerAllowList must be a string of base URLs separated by comma, semicolon or space" op -f /dev/stdin <<<'operator: {mcpServerAllowList: [https://mcp.example.test]}'
renders_fail "operator: mcpServersAllowed (caught only by the MCP rule) fails" "operator.mcpServersAllowed is not a known value: the MCP server allow-list of the mesh adapters is set only by operator.mcpServerAllowList" op --set-string operator.mcpServersAllowed=https://mcp.example.test
renders_fail "operator MCP allow-list number fails"                "operator.mcpServerAllowList must be a string of base URLs separated by comma, semicolon or space" op --set operator.mcpServerAllowList=1
OUT="$(op --set-string 'operator.mcpServerAllowList= ')"
check "operator MCP allow-list whitespace: no env rendered"       bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$OMA"
renders_fail "operator MCP allow-list boolean fails"               "operator.mcpServerAllowList must be a string of base URLs separated by comma, semicolon or space" op --set operator.mcpServerAllowList=true
renders_fail "operator: root mcpServerAllowList (copied from the adapter chart) fails" "mcpServerAllowList is not a known value: the MCP server allow-list of the mesh adapters is set only by operator.mcpServerAllowList" op --set-string mcpServerAllowList=https://mcp.example.test
renders_fail "operator: misspelled mcpServersAllowList fails"      "operator.mcpServersAllowList is not a known value: the MCP server allow-list of the mesh adapters is set only by operator.mcpServerAllowList" op --set-string operator.mcpServersAllowList=https://mcp.example.test
renders_fail "operator: allow-list nested below an operator child fails" "operator.clusterSecrets.mcpServerAllowList is not a known value: the MCP server allow-list of the mesh adapters is set only by operator.mcpServerAllowList" op --set-string operator.clusterSecrets.mcpServerAllowList=https://mcp.example.test

# 33. AB#10427 / AB#10089: services.identity.clientProvisioning.allowedClientIdPrefixes -> OCTO_IDENTITY__CLIENTPROVISIONING__ALLOWEDCLIENTIDPREFIXES__<i>, identity only, closed by default
CP='OCTO_IDENTITY__CLIENTPROVISIONING__'
OUT="$(render)"
check "clientProvisioning default: nothing rendered"              bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$CP"
OUT="$(render --set 'services.identity.clientProvisioning.allowedClientIdPrefixes=null')"
check "clientProvisioning null list: nothing rendered"            bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$CP"
OUT="$(render --set 'services.identity.clientProvisioning.allowedClientIdPrefixes[0]=agent-host-')"
check "clientProvisioning agent-host-: rendered once"             test "$(grep -c "name: ${CP}ALLOWEDCLIENTIDPREFIXES__0\$" <<<"$OUT")" = 1
check "clientProvisioning agent-host-: value"                     test "$(grep -A1 "name: ${CP}ALLOWEDCLIENTIDPREFIXES__0\$" <<<"$OUT" | grep -c 'value: "agent-host-"')" = 1
check "clientProvisioning: on identity only (one rendering)"      test "$(grep -c "$CP" <<<"$OUT")" = 1
OUT="$(render --set 'services.identity.clientProvisioning.allowedClientIdPrefixes[0]=agent-host-' --set 'services.identity.clientProvisioning.allowedClientIdPrefixes[1]=lab-host-')"
check "clientProvisioning two prefixes: indexes 0 and 1"          test "$(grep -c "name: ${CP}ALLOWEDCLIENTIDPREFIXES__[01]\$" <<<"$OUT")" = 2
renders_fail "clientProvisioning not a list"          "allowedClientIdPrefixes must be a list" render --set 'services.identity.clientProvisioning.allowedClientIdPrefixes=agent-host-'
renders_fail "clientProvisioning too short"           "allowedClientIdPrefixes[0] must be a prefix" render --set 'services.identity.clientProvisioning.allowedClientIdPrefixes[0]=ag'
renders_fail "clientProvisioning blank inside"        "allowedClientIdPrefixes[0] must be a prefix" render --set 'services.identity.clientProvisioning.allowedClientIdPrefixes[0]=agent host-'
renders_fail "clientProvisioning reserved xt_"        "covers the reserved client id family 'xt_'" render --set 'services.identity.clientProvisioning.allowedClientIdPrefixes[0]=xt_abc'
renders_fail "clientProvisioning reserved octo-"      "covers the reserved client id family 'octo-'" render --set 'services.identity.clientProvisioning.allowedClientIdPrefixes[0]=octo-x'
renders_fail "clientProvisioning prefix of octo-"     "covers the reserved client id family 'octo-'" render --set 'services.identity.clientProvisioning.allowedClientIdPrefixes[0]=oct'
renders_fail "clientProvisioning upper-case reserved" "covers the reserved client id family 'octo-'" render --set 'services.identity.clientProvisioning.allowedClientIdPrefixes[0]=OCTO-x'
renders_fail "clientProvisioning unknown key"         "services.identity.clientProvisioning.allowedPrefixes is not a known value" render --set 'services.identity.clientProvisioning.allowedPrefixes[0]=agent-host-'
# AB#10818: allowedRoleNames -> OCTO_IDENTITY__CLIENTPROVISIONING__ALLOWEDROLENAMES__<i>, identity only, closed by default
check "allowedRoleNames default: no ALLOWEDROLENAMES"             bash -c '! grep -q "$1" <<<"$0"' "$(render)" "${CP}ALLOWEDROLENAMES"
OUT="$(render --set 'services.identity.clientProvisioning.allowedRoleNames=null')"
check "allowedRoleNames null: nothing rendered"                   bash -c '! grep -q "$1" <<<"$0"' "$OUT" "${CP}ALLOWEDROLENAMES"
OUT="$(render --set 'services.identity.clientProvisioning.allowedRoleNames[0]=AgentSessionReporter')"
check "allowedRoleNames: rendered once"                           test "$(grep -c "name: ${CP}ALLOWEDROLENAMES__0\$" <<<"$OUT")" = 1
check "allowedRoleNames: value"                                   test "$(grep -A1 "name: ${CP}ALLOWEDROLENAMES__0\$" <<<"$OUT" | grep -c 'value: "AgentSessionReporter"')" = 1
check "allowedRoleNames: identity only (one rendering)"           test "$(grep -c "$CP" <<<"$OUT")" = 1
check "allowedRoleNames: no prefix rendered"                      bash -c '! grep -q "$1" <<<"$0"' "$OUT" "${CP}ALLOWEDCLIENTIDPREFIXES"
OUT="$(render --set 'services.identity.clientProvisioning.allowedClientIdPrefixes[0]=agent-host-' --set 'services.identity.clientProvisioning.allowedRoleNames[0]=AgentSessionReporter')"
check "prefix and role name together: both rendered"              test "$(grep -cE "name: ${CP}(ALLOWEDCLIENTIDPREFIXES|ALLOWEDROLENAMES)__0\$" <<<"$OUT")" = 2
renders_fail "allowedRoleNames not a list"           "allowedRoleNames must be a list" render --set 'services.identity.clientProvisioning.allowedRoleNames=AgentSessionReporter'
renders_fail "allowedRoleNames blank inside"         "allowedRoleNames[0] must be a role name" render --set 'services.identity.clientProvisioning.allowedRoleNames[0]=Agent Session'
renders_fail "allowedRoleNames platform role"        "allowedRoleNames[0] 'TenantManagement' is a platform role" render --set 'services.identity.clientProvisioning.allowedRoleNames[0]=TenantManagement'
renders_fail "allowedRoleNames platform role, case"  "'clientprovisioning' is a platform role" render --set 'services.identity.clientProvisioning.allowedRoleNames[0]=clientprovisioning'

# 34. AB#6550: the blueprint catalog variables reach the communication controller from the same values as the asset
#     repository (services.assetRepository.blueprintCatalog), so the controller reads installed seeds (pipeline role
#     grants) from the catalogs the asset repository installed from. No other deployment gets them, and no token.
BC='OCTO_PrivateOctoGitHubBlueprints__'
bcval() { grep -A1 "name: ${BC}$2\$" <<<"$(dep "$1")" | grep -o 'value: .*'; }
OUT="$(render)"
check "blueprintCatalog default: nothing rendered anywhere"          bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$BC"
OUT="$(render --set services.assetRepository.blueprintCatalog.privateGitHubEnabled=false)"
check "blueprintCatalog off: asset repository gets IsEnabled=false"  test "$(bcval asset-rep-services IsEnabled)" = 'value: "false"'
check "blueprintCatalog off: controller gets IsEnabled=false"        test "$(bcval communication-controller-services IsEnabled)" = 'value: "false"'
check "blueprintCatalog off: on these two deployments only"          test "$(grep -c "name: ${BC}IsEnabled\$" <<<"$OUT")" = 2
OUT="$(render --set services.assetRepository.blueprintCatalog.privateGitHubEnabled=true \
  --set services.assetRepository.blueprintCatalog.privateGitHub.repositoryOwner=lane-owner \
  --set services.assetRepository.blueprintCatalog.privateGitHub.repositoryName=lane-catalog \
  --set services.assetRepository.blueprintCatalog.privateGitHub.repositoryBranch=lane-branch \
  --set services.assetRepository.blueprintCatalog.privateGitHub.pagesUri=https://pages.example.test/lane-catalog/)"
for k in IsEnabled GitHubRepositoryOwner GitHubRepositoryName GitHubRepositoryBranch GitHubPagesUri; do
  check "blueprintCatalog lane: $k equal on asset repository and controller" \
    bash -c 'test -n "$0" && test "$0" = "$1"' "$(bcval asset-rep-services $k)" "$(bcval communication-controller-services $k)"
done
check "blueprintCatalog lane: controller owner value"                test "$(bcval communication-controller-services GitHubRepositoryOwner)" = 'value: "lane-owner"'
check "blueprintCatalog lane: no API token rendered"                 bash -c '! grep -q "${1}GitHubApiToken" <<<"$0"' "$OUT" "$BC"
check "blueprintCatalog lane: 10 variables in total (5 per service)" test "$(grep -c "name: ${BC}" <<<"$OUT")" = 10

# 35. AB#10746: unbounded runtime query guard of the asset repository (services.assetRepository.runtimeQueryGuard,
#     OCTO_RUNTIMEQUERYGUARD__MODE / __MAXPAGESIZE), rendered on the asset repository only, validated independent of deploy.
QG=OCTO_RUNTIMEQUERYGUARD__
qg() { grep -A1 "name: ${QG}$1\$" <<<"$(dep asset-rep-services)" | grep -o 'value: .*'; }
QGM='services.assetRepository.runtimeQueryGuard.mode must be Off, Warn or Enforce'
QGP='services.assetRepository.runtimeQueryGuard.maxPageSize must be a whole number from 1 to 2147483647'
QGF="$(mktemp)"
OUT="$(render)"
check "guard: asset repository deployment was found (test is not vacuous)" test -n "$(dep asset-rep-services)"
check "guard: default mode Warn"                                 test "$(qg MODE)" = 'value: "Warn"'
check "guard: default maxPageSize 1000"                          test "$(qg MAXPAGESIZE)" = 'value: "1000"'
check "guard: mode rendered exactly once in the whole chart"     test "$(grep -c "name: ${QG}MODE\$" <<<"$OUT")" = 1
check "guard: maxPageSize rendered exactly once in the whole chart" test "$(grep -c "name: ${QG}MAXPAGESIZE\$" <<<"$OUT")" = 1
for svc in identity bot-services communication-controller-services platform-services; do
  check "guard: $svc deployment was found (test is not vacuous)" test -n "$(dep "$svc")"
  check "guard: $svc deployment carries no guard variable" bash -c '! grep -q "$1" <<<"$0"' "$(dep "$svc")" "$QG"
done
for m in Off Warn Enforce; do
  OUT="$(render --set services.assetRepository.runtimeQueryGuard.mode=$m)"
  check "guard: mode $m renders $m on the asset repository only" test "$(qg MODE) $(grep -c "name: ${QG}MODE\$" <<<"$OUT")" = "value: \"$m\" 1"
done
OUT="$(render --set services.assetRepository.runtimeQueryGuard.mode= )"
check "guard: empty mode falls back to Warn"                     test "$(qg MODE)" = 'value: "Warn"'
OUT="$(render --set services.assetRepository.runtimeQueryGuard.mode=null)"
check "guard: null mode falls back to Warn"                      test "$(qg MODE)" = 'value: "Warn"'
OUT="$(render --set services.assetRepository.runtimeQueryGuard=null)"
check "guard: null runtimeQueryGuard renders Warn"               test "$(qg MODE)" = 'value: "Warn"'
check "guard: null runtimeQueryGuard renders 1000"               test "$(qg MAXPAGESIZE)" = 'value: "1000"'
printf 'services:\n  assetRepository:\n    runtimeQueryGuard:\n      mode: "Off"\n' >"$QGF"
OUT="$(render -f "$QGF")"
check "guard: values file with quoted \"Off\" renders Off"        test "$(qg MODE)" = 'value: "Off"'
printf 'services:\n  assetRepository:\n    runtimeQueryGuard:\n      mode: Off\n' >"$QGF"
renders_fail "guard: unquoted Off in a values file (YAML boolean) fails" "$QGM, got 'false'" render -f "$QGF"
renders_fail "guard: invalid mode fails the render"              "$QGM, got 'Bogus'" render --set services.assetRepository.runtimeQueryGuard.mode=Bogus
renders_fail "guard: lower-case mode fails the render"           "$QGM, got 'enforce'" render --set services.assetRepository.runtimeQueryGuard.mode=enforce
renders_fail "guard: boolean mode fails the render"              "$QGM, got 'false'" render --set services.assetRepository.runtimeQueryGuard.mode=false
renders_fail "guard: numeric mode fails the render"              "$QGM, got '1'" render --set services.assetRepository.runtimeQueryGuard.mode=1
renders_fail "guard: invalid mode fails with deploy false"       "$QGM, got 'LogOnly'" render --set services.assetRepository.runtimeQueryGuard.mode=LogOnly --set services.assetRepository.deploy=false
OUT="$(render --set services.assetRepository.runtimeQueryGuard.maxPageSize=250)"
check "guard: maxPageSize 250 is rendered"                       test "$(qg MAXPAGESIZE)" = 'value: "250"'
OUT="$(render --set services.assetRepository.runtimeQueryGuard.maxPageSize=1)"
check "guard: maxPageSize 1 (lower bound) is rendered"           test "$(qg MAXPAGESIZE)" = 'value: "1"'
OUT="$(render --set services.assetRepository.runtimeQueryGuard.maxPageSize=2147483647)"
check "guard: maxPageSize 2147483647 (upper bound) is rendered"  test "$(qg MAXPAGESIZE)" = 'value: "2147483647"'
printf 'services:\n  assetRepository:\n    runtimeQueryGuard:\n      maxPageSize: 5000000\n' >"$QGF"
OUT="$(render -f "$QGF")"
check "guard: values-file number renders without float notation" test "$(qg MAXPAGESIZE)" = 'value: "5000000"'
OUT="$(render --set services.assetRepository.runtimeQueryGuard.maxPageSize=null)"
check "guard: null maxPageSize falls back to 1000"               test "$(qg MAXPAGESIZE)" = 'value: "1000"'
renders_fail "guard: maxPageSize 0 fails the render"             "$QGP, got '0'" render --set services.assetRepository.runtimeQueryGuard.maxPageSize=0
renders_fail "guard: negative maxPageSize fails the render"      "$QGP, got '-1'" render --set services.assetRepository.runtimeQueryGuard.maxPageSize=-1
renders_fail "guard: maxPageSize above int32 fails the render"   "$QGP, got '2147483648'" render --set services.assetRepository.runtimeQueryGuard.maxPageSize=2147483648
renders_fail "guard: text maxPageSize fails the render"          "$QGP, got 'many'" render --set-string services.assetRepository.runtimeQueryGuard.maxPageSize=many
renders_fail "guard: empty maxPageSize fails the render"         "$QGP, got ''" render --set-string services.assetRepository.runtimeQueryGuard.maxPageSize=
renders_fail "guard: boolean maxPageSize fails the render"       "$QGP, got 'true'" render --set services.assetRepository.runtimeQueryGuard.maxPageSize=true
printf 'services:\n  assetRepository:\n    runtimeQueryGuard:\n      maxPageSize: 10.5\n' >"$QGF"
renders_fail "guard: values-file fraction fails the whole-number check" "$QGP, got '10.5'" render -f "$QGF"
renders_fail "guard: invalid maxPageSize fails with deploy false" "$QGP, got '0'" render --set services.assetRepository.runtimeQueryGuard.maxPageSize=0 --set services.assetRepository.deploy=false
renders_fail "guard: unknown key fails the render"               "services.assetRepository.runtimeQueryGuard.maxTake is not a known value" render --set services.assetRepository.runtimeQueryGuard.maxTake=5
renders_fail "guard: wrongly cased key fails the render"         "services.assetRepository.runtimeQueryGuard.Mode is not a known value" render --set services.assetRepository.runtimeQueryGuard.Mode=Enforce
renders_fail "guard: unknown key fails with deploy false"        "services.assetRepository.runtimeQueryGuard.limit is not a known value" render --set services.assetRepository.runtimeQueryGuard.limit=5 --set services.assetRepository.deploy=false
renders_fail "guard: runtimeQueryGuard false fails the render"   "services.assetRepository.runtimeQueryGuard must be a map with the keys mode and maxPageSize, got 'false'" render --set services.assetRepository.runtimeQueryGuard=false
renders_fail "guard: runtimeQueryGuard text fails the render"    "services.assetRepository.runtimeQueryGuard must be a map with the keys mode and maxPageSize, got 'Enforce'" render --set services.assetRepository.runtimeQueryGuard=Enforce
renders_fail "guard: runtimeQueryGuard empty string fails"       "services.assetRepository.runtimeQueryGuard must be a map with the keys mode and maxPageSize, got ''" render --set-string services.assetRepository.runtimeQueryGuard=
printf 'services:\n  assetRepository:\n    runtimeQueryGuard: [Enforce]\n' >"$QGF"
renders_fail "guard: values-file list fails also with deploy false" "services.assetRepository.runtimeQueryGuard must be a map" render -f "$QGF" --set services.assetRepository.deploy=false
renders_fail "guard: misspelled key under assetRepository fails" "services.assetRepository.runtimeQueryGaurd" render --set services.assetRepository.runtimeQueryGaurd.mode=Enforce
renders_fail "guard: wrongly cased key under assetRepository fails" "services.assetRepository.RuntimeQueryGuard is not a known value" render --set services.assetRepository.RuntimeQueryGuard.mode=Enforce
renders_fail "guard: separated key under assetRepository fails"  "services.assetRepository.runtime_query_guard is not a known value" render --set services.assetRepository.runtime_query_guard.mode=Enforce
renders_fail "guard: value on another service fails the render"  "services.communication.runtimeQueryGuard is not supported" render --set services.communication.runtimeQueryGuard.mode=Enforce
OUT="$(render --set services.assetRepository.deploy=false)"
check "guard: deploy false renders no guard variable"            bash -c '! grep -q "$1" <<<"$0"' "$OUT" "$QG"
rm -f "$QGF"


# 36. AB#10868: bot fixup scripts switch (services.bot.fixupScripts.enabled, OCTO_BOT__FIXUPSCRIPTS__ENABLED), bot only,
# always rendered and "false" unless the value is the YAML boolean true (fail closed).
fs() { tr -d '\r' <<<"$OUT" | grep -A1 "name: OCTO_BOT__FIXUPSCRIPTS__ENABLED\$" | grep -o 'value: .*'; }
FSF="$(mktemp)"
OUT="$(render)"
check "fixup: default renders exactly one switch, \"false\""        test "$(grep -c 'OCTO_BOT__FIXUPSCRIPTS__ENABLED' <<<"$OUT") $(fs)" = '1 value: "false"'
check "fixup: switch is rendered in the bot Deployment only"       test "$(tr -d '\r' <<<"$OUT" | awk 'BEGIN{RS="\n---\n"} /OCTO_BOT__FIXUPSCRIPTS__ENABLED/' | grep -E '^kind:|^  name:' | tr '\n' ' ')" = 'kind: Deployment   name: t-bot-services '
OUT="$(render --set services.bot.fixupScripts.enabled=true)"
check "fixup: enabled=true renders \"true\""                        test "$(fs)" = 'value: "true"'
OUT="$(render --set services.bot.fixupScripts.enabled=false)"
check "fixup: enabled=false renders \"false\""                      test "$(fs)" = 'value: "false"'
OUT="$(render --set services.bot.fixupScripts.enabled=null)"
check "fixup: null enabled renders \"false\""                       test "$(fs)" = 'value: "false"'
OUT="$(render --set services.bot.fixupScripts=null)"
check "fixup: null fixupScripts renders \"false\""                  test "$(fs)" = 'value: "false"'
printf 'services:\n  bot:\n    fixupScripts:\n      enabled: true\n' >"$FSF"
OUT="$(render -f "$FSF")"
check "fixup: values file with enabled: true renders \"true\""      test "$(fs)" = 'value: "true"'
OUT="$(render --set services.bot.deploy=false --set services.bot.fixupScripts.enabled=true)"
check "fixup: deploy false renders no switch"                      bash -c '! grep -q OCTO_BOT__FIXUPSCRIPTS <<<"$0"' "$OUT"
renders_fail "fixup: quoted \"true\" fails the render"              "services.bot.fixupScripts.enabled must be true or false (a YAML boolean), got 'true'" render --set-string services.bot.fixupScripts.enabled=true
renders_fail "fixup: text enabled fails the render"                "services.bot.fixupScripts.enabled must be true or false (a YAML boolean), got 'yes'" render --set-string services.bot.fixupScripts.enabled=yes
renders_fail "fixup: numeric enabled fails the render"             "services.bot.fixupScripts.enabled must be true or false (a YAML boolean), got '1'" render --set services.bot.fixupScripts.enabled=1
renders_fail "fixup: invalid enabled fails with deploy false"      "services.bot.fixupScripts.enabled must be true or false" render --set-string services.bot.fixupScripts.enabled=on --set services.bot.deploy=false
renders_fail "fixup: fixupScripts true fails the render"           "services.bot.fixupScripts must be a map with the key enabled, got 'true'" render --set services.bot.fixupScripts=true
renders_fail "fixup: unknown key under fixupScripts fails"         "services.bot.fixupScripts.Enabled is not a known value (enabled)" render --set services.bot.fixupScripts.Enabled=true
renders_fail "fixup: wrongly cased key under bot fails"            "services.bot.FixupScripts is not a known value" render --set services.bot.FixupScripts.enabled=true
renders_fail "fixup: separated key under bot fails"                "services.bot.fixup_scripts is not a known value" render --set services.bot.fixup_scripts.enabled=true
renders_fail "fixup: singular key under bot fails"                 "services.bot.fixupScript is not a known value" render --set services.bot.fixupScript.enabled=true
renders_fail "fixup: value on another service fails"               "services.assetRepository.fixupScripts is not supported" render --set services.assetRepository.fixupScripts.enabled=true
renders_fail "fixup: value at the root fails"                      "fixupScripts is not supported" render --set fixupScripts.enabled=true
rm -f "$FSF"

# 37. The communication operator runs under a ServiceAccount of its own, and only that account gets its rights. Pods of
# workloads can share the operator's namespace and run as `default`, so `default` is never bound.
documents_of_kind() { tr -d '\r' <<<"$OUT" | awk -v kind="$1" 'BEGIN{RS="\n---\n"} $0 ~ ("(^|\n)kind: " kind "(\n|$)")'; }
binding_subjects() { documents_of_kind "$1" | sed -n '/^subjects:/,$p'; }
subject_of() { printf 'subjects:\n- kind: ServiceAccount\n  name: "%s"\n  namespace: %s' "$1" "$2"; }
account_names() { documents_of_kind ServiceAccount | grep -E '^  (name|namespace):' | tr '\n' ' ' | tr -s ' '; }
pod_account() { documents_of_kind Deployment | grep -E '^      serviceAccount(Name)?:' | tr '\n' ' ' | tr -s ' '; }
pod_names_twice() { printf ' serviceAccountName: "%s" serviceAccount: "%s" ' "$1" "$1"; }
granted_api_groups() { documents_of_kind "$1" | sed -n '/apiGroups:/,/resources:/p'; }
# AB#10485: the operator's Middleware Role or RoleBinding documents, and the documents of a kind that are not one of them.
mw_doc() { tr -d '\r' <<<"$OUT" | awk -v kind="$1" 'BEGIN{RS="\n---\n"} $0 ~ ("(^|\n)kind: " kind "(\n|$)") && /\n  name: [^\n]*-operator-middlewares\n/ {print}'; }
non_mw_doc() { tr -d '\r' <<<"$OUT" | awk -v kind="$1" 'BEGIN{RS="\n---\n"} $0 ~ ("(^|\n)kind: " kind "(\n|$)") && !/\n  name: [^\n]*-operator-middlewares\n/ {print}'; }
# The verbs of every rule that reaches the given resource, also through a wildcard resource; one line per rule.
verbs_on() {
  documents_of_kind "$1" | tr -d "\"'" | awk -v resource="$2" '
    function finish_rule() { if (reached) print verbs; reached = 0; verbs = ""; list = "" }
    /^- / { finish_rule(); sub(/^- /, "  ") }
    /^  [a-zA-Z]+:/ { list = $1; next }
    /^  - / { if (list == "resources:" && ($2 == resource || $2 == "*")) reached = 1
              if (list == "verbs:") verbs = verbs (verbs == "" ? "" : " ") $2 }
    END { finish_rule() }'
}
for rbac_scope in cluster namespace; do
  if [ "$rbac_scope" = cluster ]; then role_kind=ClusterRole; foreign_role_kind=Role
  else role_kind=Role; foreign_role_kind=ClusterRole; fi
  OUT="$(op --namespace octo --set rbac.scope=$rbac_scope)"
  check "operator account ($rbac_scope): one ServiceAccount, named like the operator" test "$(account_names)" = " name: \"communication-operator\" namespace: octo "
  check "operator account ($rbac_scope): the operator pod names it in both fields" test "$(pod_account)" = "$(pod_names_twice communication-operator)"
  check "operator account ($rbac_scope): the binding names only it"      test "$(binding_subjects ${role_kind}Binding)" = "$(subject_of communication-operator octo)"
  check "operator account ($rbac_scope): one binding, none of the other scope" \
    test "$(grep -c "^kind: ${role_kind}Binding$" <<<"$OUT") $(grep -c "^kind: ${foreign_role_kind}Binding$" <<<"$OUT" || true)" = "1 0"
  check "operator account ($rbac_scope): the role grants nothing on roles and bindings" \
    bash -c '[ -n "$0" ] && ! grep -qE "rbac\.|[*]" <<<"$0"' "$(granted_api_groups $role_kind)"
  check "operator account ($rbac_scope): exactly the verbs a deploy needs on ServiceAccounts, no impersonation" \
    test "$(verbs_on $role_kind serviceaccounts)" = "get list watch create update patch delete"
  check "operator account ($rbac_scope): the role names no users or groups" \
    test "$(verbs_on $role_kind secrets)|$(verbs_on $role_kind users)|$(verbs_on $role_kind groups)" = "*||"
  check "operator PVCs ($rbac_scope): named verbs on persistentvolumeclaims for the octo-mesh-app chart" \
    test "$(verbs_on $role_kind persistentvolumeclaims)" = "get list watch create update patch delete"
  check "operator jobs ($rbac_scope): named verbs on jobs for the octo-mesh-app validator hook" \
    test "$(verbs_on $role_kind jobs)" = "get list watch create update patch delete"
  check "operator PVCs ($rbac_scope): no right on namespaces" \
    test -z "$(verbs_on $role_kind namespaces)"
  # AB#10485: under ingress-nginx the operator gets nothing on traefik.io: no rule, no Middleware Role or binding.
  check "operator middlewares ($rbac_scope): nginx renders no traefik.io right anywhere" \
    test "$(verbs_on $role_kind middlewares)|$(grep -c 'traefik.io' <<<"$OUT" || true)|$(grep -c 'operator-middlewares' <<<"$OUT" || true)" = "|0|0"
  # AB#10485 (Tyr, abuse case "Operator uses its cluster-wide middlewares right to patch or delete Middlewares it does
  # not own"): the right is a Role plus RoleBinding in the workload namespaces only, never in the ClusterRole or the
  # operator role, also with rbac.scope cluster; named verbs, Middlewares only.
  for tctl in '--set operator.ingress.controller=traefik' '--set operator.ingress.className=traefik'; do
    # shellcheck disable=SC2086
    OUT="$(op --namespace octo --set rbac.scope=$rbac_scope --set operator.deploymentSiteNamespace=octo $tctl)"
    check "operator middlewares ($rbac_scope, $tctl): the operator role itself has no traefik.io rule" \
      bash -c '[ -n "$0" ] && ! grep -q "traefik.io" <<<"$0"' "$(non_mw_doc $role_kind)"
    check "operator middlewares ($rbac_scope, $tctl): no ClusterRole or ClusterRoleBinding grants a Middleware right" \
      test -z "$(documents_of_kind ClusterRole | grep -E 'traefik.io|middlewares')$(documents_of_kind ClusterRoleBinding | grep -F 'operator-middlewares')"
    check "operator middlewares ($rbac_scope, $tctl): one Middleware Role, in the deployment site namespace octo" \
      test "$(mw_doc Role | grep -E '^  (name|namespace):' | tr -d ' ' | tr '\n' ' ')" = "name:communication-operator-operator-middlewares namespace:octo "
    check "operator middlewares ($rbac_scope, $tctl): named verbs on traefik.io middlewares only" \
      test "$(mw_doc Role | tr -d "\"'" | sed -n '/^rules:/,$p' | tr '\n' ' ' | tr -s ' ')" = "rules: - apiGroups: - traefik.io resources: - middlewares verbs: - get - list - watch - create - patch - update - delete "
    # Kassandra minor 2 / Tyr abuse case "A wildcard apiGroup ('*') in the Traefik operator role would pass the 'still
    # no right on roles and bindings' check": every role of the Traefik render, the same check as under nginx.
    check "operator middlewares ($rbac_scope, $tctl): no wildcard and no RBAC group in any role" \
      bash -c '[ -n "$0" ] && ! grep -qE "rbac\.|[*]" <<<"$0"' "$(granted_api_groups Role; granted_api_groups ClusterRole)"
    check "operator middlewares ($rbac_scope, $tctl): the binding names the Middleware Role and only the operator account" \
      test "$(mw_doc RoleBinding | sed -n '/^roleRef:/,$p' | tr -d "\"'" | tr '\n' ' ' | tr -s ' ')" = "roleRef: apiGroup: rbac.authorization.k8s.io kind: Role name: communication-operator-operator-middlewares subjects: - kind: ServiceAccount name: communication-operator namespace: octo "
    check "operator middlewares ($rbac_scope, $tctl): the binding lives in the Role's namespace" \
      test "$(mw_doc RoleBinding | sed -n '/^metadata:/,/^roleRef:/p' | grep -E '^  namespace:')" = "  namespace: octo"
  done
  OUT="$(op --namespace platform --set rbac.scope=$rbac_scope --set operator.ingress.controller=traefik --set operator.deploymentSiteNamespace=sites \
    --set 'operator.ingress.middlewareNamespaces={pool-a,sites, pool-b}')"
  check "operator middlewares ($rbac_scope): Roles only in the site namespace and the listed ones, duplicates once" \
    test "$(mw_doc Role | grep -E '^  namespace:' | tr -d ' ' | tr '\n' ' ')" = "namespace:sites namespace:pool-a namespace:pool-b "
  check "operator middlewares ($rbac_scope): a binding per Role, subject in the release namespace" \
    test "$(mw_doc RoleBinding | sed -n '/^metadata:/,/^roleRef:/p' | grep -E '^  namespace:' | tr -d ' ' | tr '\n' ' ')|$(mw_doc RoleBinding | sed -n '/^subjects:/,$p' | grep -c '^  namespace: platform$' || true)" = "namespace:sites namespace:pool-a namespace:pool-b |3"
  check "operator middlewares ($rbac_scope): no Middleware Role in the release namespace unless listed" \
    test "$(mw_doc Role | grep -c '^  namespace: platform$' || true)" = 0
  for bad in 'Octo' 'a_b' '-x' ''; do
    renders_fail "operator middlewares ($rbac_scope): namespace '$bad' fails" "must be namespace names" op --set rbac.scope=$rbac_scope --set operator.ingress.controller=traefik --set-string "operator.ingress.middlewareNamespaces[0]=$bad"
  done
  renders_fail "operator middlewares ($rbac_scope): a non-list middlewareNamespaces fails" "must be a list of namespace names" op --set rbac.scope=$rbac_scope --set operator.ingress.controller=traefik --set-string operator.ingress.middlewareNamespaces=octo
done
OUT="$(op --namespace octo --set fullnameOverride=edge-operator)"
check "operator account: fullnameOverride names account, pod and binding alike" \
  test "$(account_names)|$(pod_account)|$(binding_subjects ClusterRoleBinding)" = " name: \"edge-operator\" namespace: octo |$(pod_names_twice edge-operator)|$(subject_of edge-operator octo)"
WEBHOOK_CERTIFICATES=(--set serviceHooks.caKey=a --set serviceHooks.caCrt=b --set serviceHooks.svcKey=c --set serviceHooks.svcCrt=d)
DEFAULT_RENDER="$(op --namespace octo "${WEBHOOK_CERTIFICATES[@]}")"
OUT="$(op --namespace octo "${WEBHOOK_CERTIFICATES[@]}" --set serviceAccount=null)"
check "operator account: renders without account values (--reuse-values)" test "$(pod_account)|$OUT" = "$(pod_names_twice communication-operator)|$DEFAULT_RENDER"
OUT="$(op --namespace octo "${WEBHOOK_CERTIFICATES[@]}" --set serviceAccount.create=false --set serviceAccount.name=default)"
check "operator account: no value moves the operator back to default"    test "$(pod_account)|$OUT" = "$(pod_names_twice communication-operator)|$DEFAULT_RENDER"
renders_fail "operator account: an operator named default fails the render" "must not be 'default'" op --set fullnameOverride=default
for padded_default in "default " " default" $'default\t'; do
  renders_fail "operator account: '$padded_default' with white space fails the render" "must not be 'default'" op --set-string "fullnameOverride=$padded_default"
done

# 40. AB#11227: default reader mode of the runtime engine (DataPermissions:DefaultReaders:Mode) on every engine host and
# the communication controller's read authorization (CommunicationReadAuthorization:Mode), both chart default AuditOnly
RM=OCTO_DATAPERMISSIONS__DEFAULTREADERS__MODE
CR=OCTO_COMMUNICATIONREADAUTHORIZATION__MODE
rmd() { grep -A1 "name: $RM" <<<"$(dep "$1")" | grep -o 'value: "[A-Za-z]*"' | tr '\n' ' '; }
rmds() { echo "$(rmd asset-rep-services)$(rmd bot-services)$(rmd communication-controller-services)$(rmd ai-services)"; }
crm() { grep -A1 "name: $CR" <<<"$(dep "$1")" | grep -o 'value: "[A-Za-z]*"' | tr '\n' ' '; }
OUT="$(render "${AI[@]}")"
check "AB#11227 engine host deployments were found (test is not vacuous)" test -n "$(dep asset-rep-services)" -a -n "$(dep bot-services)" -a -n "$(dep communication-controller-services)" -a -n "$(dep ai-services)"
check "default reader mode defaults to AuditOnly on the four engine hosts" test "$(rmds)" = "$(wall AuditOnly)"
check "default reader mode rendered exactly four times"          test "$(grep -c "name: $RM" <<<"$OUT")" = 4
check "communication read authorization defaults to AuditOnly"   test "$(crm communication-controller-services)" = 'value: "AuditOnly" '
check "communication read authorization rendered exactly once"   test "$(grep -c "name: $CR" <<<"$OUT")" = 1
for svc in identity platform-services; do
  check "$svc carries no default reader mode"                    test -z "$(rmd "$svc")"
  check "$svc carries no communication read authorization"       test -z "$(crm "$svc")"
done
for m in Off AuditOnly Enforce; do
  OUT="$(render "${AI[@]}" --set dataPermissions.defaultReadMode=$m)"
  check "reader global $m renders $m on the four engine hosts"   test "$(rmds)" = "$(wall $m)"
  check "reader global $m leaves the writer mode alone"          test "$(wmodes)" = "$(wall AuditOnly)"
  OUT="$(render "${AI[@]}" --set communicationReadAuthorization.mode=$m)"
  check "communication read authorization $m renders $m"         test "$(crm communication-controller-services)" = "value: \"$m\" "
done
OUT="$(render "${AI[@]}" --set-string 'dataPermissions.defaultReadMode=' --set-string 'communicationReadAuthorization.mode=')"
check "reader global empty renders AuditOnly"                    test "$(rmds)" = "$(wall AuditOnly)"
check "communication read authorization empty renders AuditOnly" test "$(crm communication-controller-services)" = 'value: "AuditOnly" '
OUT="$(render "${AI[@]}" --set communicationReadAuthorization=null --set dataPermissions.defaultReadMode=null)"
check "reader global null renders AuditOnly"                     test "$(rmds)" = "$(wall AuditOnly)"
check "communication read authorization null renders AuditOnly"  test "$(crm communication-controller-services)" = 'value: "AuditOnly" '
OUT="$(render "${AI[@]}" --set dataPermissions.defaultReadMode=Enforce --set services.communication.defaultReadMode=AuditOnly)"
check "reader per-service override wins (communication AuditOnly)" test "$(rmds)" = 'value: "Enforce" value: "Enforce" value: "AuditOnly" value: "Enforce" '
OUT="$(render "${AI[@]}" --set dataPermissions.defaultReadMode=Enforce --set-string 'services.bot.defaultReadMode=')"
check "reader empty override takes the global value"             test "$(rmd bot-services)" = 'value: "Enforce" '
renders_fail "reader lower-case global fails"                    "dataPermissions.defaultReadMode must be Off, AuditOnly or Enforce, got 'enforce'" render --set dataPermissions.defaultReadMode=enforce
renders_fail "reader boolean global fails with the quote hint"   "dataPermissions.defaultReadMode must be Off, AuditOnly or Enforce as a string, got the YAML boolean 'true'" render --set dataPermissions.defaultReadMode=true
renders_fail "reader LogOnly fails"                              "dataPermissions.defaultReadMode must be Off, AuditOnly or Enforce, got 'LogOnly'" render --set dataPermissions.defaultReadMode=LogOnly
renders_fail "reader invalid override fails"                     "services.bot.defaultReadMode must be Off, AuditOnly or Enforce, got 'On'" render --set services.bot.defaultReadMode=On
renders_fail "reader invalid override on a service not deployed fails" "services.aiServices.defaultReadMode must be Off, AuditOnly or Enforce, got 'x'" render --set services.aiServices.defaultReadMode=x
renders_fail "reader override on identity fails"                 "services.identity.defaultReadMode is not supported" render --set services.identity.defaultReadMode=Enforce
renders_fail "reader root-level key fails"                       "defaultReadMode is not a known value" render --set defaultReadMode=Enforce
renders_fail "reader key under tenantAuthorization fails"        "tenantAuthorization.defaultReadMode is not a known value" render --set tenantAuthorization.defaultReadMode=Enforce
renders_fail "reader misspelled key under dataPermissions fails" "dataPermissions.defaultReadmode is not a known value" render --set dataPermissions.defaultReadmode=Enforce
renders_fail "read authorization LogOnly (the write word) fails" "communicationReadAuthorization.mode must be Off, AuditOnly or Enforce, got 'LogOnly'" render --set communicationReadAuthorization.mode=LogOnly
renders_fail "read authorization boolean fails"                  "communicationReadAuthorization.mode must be Off, AuditOnly or Enforce as a string" render --set communicationReadAuthorization.mode=false
renders_fail "read authorization not a map fails"                "communicationReadAuthorization must be a map with the key mode" render --set communicationReadAuthorization=Enforce
renders_fail "read authorization unknown key fails"              "communicationReadAuthorization.Mode is not a known value" render --set communicationReadAuthorization.Mode=Enforce
renders_fail "read authorization under a service fails"          "services.communication.readAuthorization is not a known value" render --set services.communication.readAuthorization.mode=Enforce
renders_fail "read authorization invalid with communication off fails" "communicationReadAuthorization.mode must be Off, AuditOnly or Enforce, got 'nope'" render --set communicationReadAuthorization.mode=nope --set services.communication.deploy=false
RFILE="$(mktemp)"
printf 'dataPermissions:\n  defaultReadMode: Off\n' > "$RFILE"
renders_fail "values file: unquoted Off fails with the quote hint" "dataPermissions.defaultReadMode must be Off, AuditOnly or Enforce as a string" render -f "$RFILE"
printf 'dataPermissions:\n  defaultReadMode: Enforce\ncommunicationReadAuthorization:\n  mode: Enforce\n' > "$RFILE"
OUT="$(render "${AI[@]}" -f "$RFILE")"
check "values file: both read modes Enforce"                     test "$(rmds)$(crm communication-controller-services)" = "$(wall Enforce)value: \"Enforce\" "
rm -f "$RFILE"

# 41. AB#10774: per tenant the one image repository its workloads with cluster secrets may name
#     (services.communication.workloadAllowList.clusterSecretTenantImages), rendered for the operator only
#     (OCTO_WORKLOADALLOWLIST__CLUSTERSECRETTENANTIMAGES__<i>__TENANTID / __REPOSITORY); the controller ignores it.
TIV="$(mktemp)"; printf 'services:\n  communication:\n    workloadAllowList:\n      clusterSecretTenantImages:\n        - tenantId: fda-seen\n          repository: meshmakers/fda-seen-adapter\n        - tenantId: " other_tenant "\n          repository: " meshmakers/other-adapter "\n' >"$TIV"
OUT="$(op -f "$TIV")"
check "operator: tenant image 0 is rendered"                   test "$(wav CLUSTERSECRETTENANTIMAGES__0__TENANTID) $(wav CLUSTERSECRETTENANTIMAGES__0__REPOSITORY)" = 'value: "fda-seen" value: "meshmakers/fda-seen-adapter"'
check "operator: tenant image 1 is rendered trimmed"           test "$(wav CLUSTERSECRETTENANTIMAGES__1__TENANTID) $(wav CLUSTERSECRETTENANTIMAGES__1__REPOSITORY)" = 'value: "other_tenant" value: "meshmakers/other-adapter"'
check "operator: mode plus four tenant image variables"        test "$(grep -c "name: ${WA}" <<<"$OUT")" = 5
OUT="$(op)"
check "operator: no tenant image variable by default"          test "$(grep -c "CLUSTERSECRETTENANTIMAGES" <<<"$OUT")" = 0
OUT="$(render -f "$TIV")"
check "octo-mesh: the same file renders, no tenant image variable for the controller" test "$(grep -c "CLUSTERSECRETTENANTIMAGES" <<<"$OUT")" = 0
for c in op render; do
renders_fail "$c: tenant image with a registry host fails"     "clusterSecretTenantImages[0].repository must be an image repository path" $c --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].tenantId=fda-seen' --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].repository=docker.io/meshmakers/fda-seen-adapter'
renders_fail "$c: tenant image with a port fails"              "clusterSecretTenantImages[0].repository must be an image repository path" $c --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].tenantId=fda-seen' --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].repository=localhost:5000/meshmakers/x'
renders_fail "$c: tenant image with a tag fails"               "clusterSecretTenantImages[0].repository must be an image repository path" $c --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].tenantId=fda-seen' --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].repository=meshmakers/x:latest'
renders_fail "$c: tenant image with a digest fails"            "clusterSecretTenantImages[0].repository must be an image repository path" $c --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].tenantId=fda-seen' --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].repository=meshmakers/x@sha256'
renders_fail "$c: tenant image with one component fails"       "clusterSecretTenantImages[0].repository must be an image repository path" $c --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].tenantId=fda-seen' --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].repository=fda-seen-adapter'
renders_fail "$c: tenant image without tenant fails"           "clusterSecretTenantImages[0].tenantId must be a non-empty string" $c --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].repository=meshmakers/x'
renders_fail "$c: tenant image with a wildcard tenant fails"   "clusterSecretTenantImages[0].tenantId must be a tenant id" $c --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].tenantId=*' --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].repository=meshmakers/x'
renders_fail "$c: tenant image with an unknown key fails"      "clusterSecretTenantImages[0].registry is not a known value" $c --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].tenantId=a' --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].repository=meshmakers/x' --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].registry=docker.io'
renders_fail "$c: tenant images as a map fails"                "clusterSecretTenantImages must be a list" $c --set 'services.communication.workloadAllowList.clusterSecretTenantImages.tenantId=a'
renders_fail "$c: duplicate tenant image fails"                "is listed twice" $c --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].tenantId=a' --set 'services.communication.workloadAllowList.clusterSecretTenantImages[0].repository=meshmakers/x' --set 'services.communication.workloadAllowList.clusterSecretTenantImages[1].tenantId=A' --set 'services.communication.workloadAllowList.clusterSecretTenantImages[1].repository=meshmakers/x'
done
rm -f "$TIV"

# 42. AB#11745: a tenant image repository with a registry host (a workload of a private registry needs no
#     image.privateRegistry of its own) only when its lower-case host, normalized, equals an imageRegistries entry
#     without a path, and in the operator chart only while operator.imageRegistry is empty. Same rule as the operator.
TI='services.communication.workloadAllowList'
ACR='salzburgdev.azurecr.io'
DILOS="$ACR/meshmakers/octo-dilos-adapter"
tir() { local c="$1" repo="$2"; shift 2; "$c" --set "$TI.clusterSecretTenantImages[0].tenantId=lkv" --set-string "$TI.clusterSecretTenantImages[0].repository=$repo" "$@"; }
TIF="$(mktemp)"
tif() { local c="$1"; shift; "$c" -f "$TIF" "$@"; } # the repository written verbatim into a values file
tifile() { printf 'services:\n  communication:\n    workloadAllowList:\n      imageRegistries: ["%s"]\n      clusterSecretTenantImages:\n        - tenantId: lkv\n          repository: %s\n' "$ACR" "$1" >"$TIF"; }
HOSTMSG="clusterSecretTenantImages[0].repository must be an image repository path"
OUT="$(tir op "$DILOS" --set "$TI.imageRegistries[0]=$ACR")"
check "operator: E1 host repository of a listed bare registry is rendered" test "$(wav CLUSTERSECRETTENANTIMAGES__0__REPOSITORY)" = "value: \"$DILOS\""
check "octo-mesh: E1 host repository of a listed bare registry renders" tir render "$DILOS" --set "$TI.imageRegistries[0]=$ACR"
OUT="$(tir render "$DILOS" --set "$TI.imageRegistries[0]=$ACR")"
check "octo-mesh: E1 host repository of a listed bare registry renders, no variable for the controller" test "$(grep -c "CLUSTERSECRETTENANTIMAGES" <<<"$OUT")" = 0
for c in op render; do
check "$c: E7 the imageRegistries entry is normalized (upper case, trailing slash)" tir $c "$DILOS" --set "$TI.imageRegistries[0]=SALZBURGDEV.AZURECR.IO/"
check "$c: E5 a listed port qualifies the same port"                 tir $c "$ACR:5000/meshmakers/x" --set "$TI.imageRegistries[0]=$ACR:5000"
check "$c: E8 a Docker Hub alias qualifies when docker.io is listed"  tir $c "index.docker.io/meshmakers/x" --set "$TI.imageRegistries[0]=docker.io"
check "$c: a host-less repository still needs no registry"           tir $c "meshmakers/fda-seen-adapter"
for r in "$ACR/evil" "$ACR.evil.com/meshmakers/x" "evil.com/$ACR/x" "azurecr.io/meshmakers/x" "$ACR:5000/meshmakers/x" \
         "$DILOS:latest" "$DILOS@sha256:0123" "https://$DILOS" "user@$DILOS" "user:pw@$DILOS" \
         "$ACR/meshmakers/../octo-dilos-adapter" "$ACR/meshmakers/octo..dilos" "SALZBURGDEV.AZURECR.IO/meshmakers/octo-dilos-adapter" \
         "Salzburgdev.azurecr.io/meshmakers/octo-dilos-adapter" "$ACR/Meshmakers/x" "$ACR./meshmakers/x" "-$ACR/meshmakers/x" \
         "$ACR//meshmakers/x" "docker.io/meshmakers/x" "index.docker.io/meshmakers/x"; do
renders_fail "$c: E2-E8 '$r' with only $ACR listed fails" "$HOSTMSG" tir $c "$r" --set "$TI.imageRegistries[0]=$ACR"
done
for r in '"salzburgdev.azurecr.io/meshmakers/octo dilos"' '"salzburgdev.azurecr.io/meshmakers/x\nsecond"' "'salzburgdev.azurecr.io/meshmakers/{{ .Values.x }}'"; do
tifile "$r"
renders_fail "$c: E6 $r fails" "$HOSTMSG" tif $c
done
renders_fail "$c: E9 an imageRegistries entry with a path qualifies no host" "$HOSTMSG" tir $c "$ACR/customer-x/app" --set "$TI.imageRegistries[0]=$ACR/customer-x"
renders_fail "$c: E9 docker.io/meshmakers qualifies no docker.io host"     "$HOSTMSG" tir $c "docker.io/meshmakers/x" --set "$TI.imageRegistries[0]=docker.io/meshmakers"
renders_fail "$c: E5 a listed port qualifies no host without that port" "$HOSTMSG" tir $c "$DILOS" --set "$TI.imageRegistries[0]=$ACR:5000"
renders_fail "$c: E10 a host repository without any imageRegistries fails" "$HOSTMSG" tir $c "$DILOS"
renders_fail "$c: E11 Enforce refuses an unlisted host the same way"      "$HOSTMSG" tir $c "$DILOS" --set "$TI.mode=Enforce" --set "$TI.helmRepositories[0]=https://meshmakers.github.io/charts" --set "$TI.imageRegistries[0]=other.azurecr.io"
done
renders_fail "operator: E12 a host repository with operator.imageRegistry set fails" "$HOSTMSG" tir op "$DILOS" --set "$TI.imageRegistries[0]=$ACR" --set "operator.imageRegistry=$ACR"
check "operator: E12 a host-less repository with operator.imageRegistry set still renders" tir op "meshmakers/fda-seen-adapter" --set "operator.imageRegistry=docker.mm.cloud"
rm -f "$TIF"

# 43. AB#11825: services.<name>.progressDeadlineSeconds -> Deployment spec.progressDeadlineSeconds, only when set
pd_doc() { # pd_doc <rendered> <deployment name suffix>: prints the Deployment document of that service
  awk -v n="$2" 'BEGIN{RS="\n---\n"} /\nkind: Deployment\n/ && $0 ~ ("\n  name: t-" n "\n") {print}' <<<"$1"
}
OUT="$(render)"
check "progress deadline: default renders no progressDeadlineSeconds" test "$(grep -c 'progressDeadlineSeconds' <<<"$OUT")" = 0
OUT="$(render --set services.communication.progressDeadlineSeconds=1500)"
check "progress deadline: set on communication renders it once" test "$(grep -c 'progressDeadlineSeconds' <<<"$OUT")" = 1
check "progress deadline: it sits in the communication controller Deployment spec" grep -qx '  progressDeadlineSeconds: 1500' <<<"$(pd_doc "$OUT" communication-controller-services)"
check "progress deadline: identity stays without it" test "$(grep -c 'progressDeadlineSeconds' <<<"$(pd_doc "$OUT" identity-services)")" = 0
PDF="$(mktemp)"
printf 'services:\n  identity:\n    progressDeadlineSeconds: 900\n  assetRepository:\n    progressDeadlineSeconds: 901\n  bot:\n    progressDeadlineSeconds: 902\n  communication:\n    progressDeadlineSeconds: 903\n  platformServices:\n    progressDeadlineSeconds: 904\n' >"$PDF"
OUT="$(render -f "$PDF")"
check "progress deadline: values file (YAML number) sets every service on its own (5x)" test "$(grep -c '^  progressDeadlineSeconds: 90[0-4]$' <<<"$OUT")" = 5
check "progress deadline: identity gets its own value" grep -qx '  progressDeadlineSeconds: 900' <<<"$(pd_doc "$OUT" identity-services)"
check "progress deadline: platform services get their own value" grep -qx '  progressDeadlineSeconds: 904' <<<"$(pd_doc "$OUT" platform-services)"
rm -f "$PDF"
OUT="$(render --set-json 'services.communication.progressDeadlineSeconds=null')"
check "progress deadline: null keeps the Kubernetes default (not rendered)" test "$(grep -c 'progressDeadlineSeconds' <<<"$OUT")" = 0
check "progress deadline: lower bound 1 renders" grep -q '^  progressDeadlineSeconds: 1$' <<<"$(render --set services.communication.progressDeadlineSeconds=1)"
check "progress deadline: upper bound 3600 renders" grep -q '^  progressDeadlineSeconds: 3600$' <<<"$(render --set services.communication.progressDeadlineSeconds=3600)"
PDMSG="services.communication.progressDeadlineSeconds must be a whole number of seconds from 1 to 3600"
for v in 0 -1 3601 1.5 '"1500"' true '[1500]'; do
renders_fail "progress deadline: $v fails" "$PDMSG" render --set-json "services.communication.progressDeadlineSeconds=$v"
done

# 44. AB#11302: backups of blueprint updates (services.assetRepository.blueprintSnapshots.enabled,
# OCTO_BLUEPRINTSNAPSHOTS__ENABLED), asset repository only, rendered only when set.
BSK=services.assetRepository.blueprintSnapshots
BSMSG="$BSK.enabled must be true or false (a YAML boolean), got"
BSHINT="is not supported: the backups of blueprint updates are switched at $BSK.enabled"
bs() { tr -d '\r' <<<"$OUT" | grep -A1 'name: OCTO_BLUEPRINTSNAPSHOTS__ENABLED$' | grep -o 'value: .*'; }
BSF="$(mktemp)"
bsfile() { printf 'services:\n  assetRepository:\n    blueprintSnapshots:\n      enabled: %s\n' "$1" >"$BSF"; render -f "$BSF"; }
BSBASE="$(render | tr -d '\r')"
check "blueprint snapshots: default renders no BLUEPRINTSNAPSHOTS variable" test "$(grep -ci 'BLUEPRINTSNAPSHOTS' <<<"$BSBASE")" = 0
for v in true false; do
OUT="$(render --set $BSK.enabled=$v)"
check "blueprint snapshots: enabled=$v (--set) renders it once as \"$v\"" test "$(grep -c 'OCTO_BLUEPRINTSNAPSHOTS' <<<"$OUT") $(bs)" = "1 value: \"$v\""
OUT="$(bsfile $v)"
check "blueprint snapshots: enabled: $v (values file) renders it once as \"$v\"" test "$(grep -c 'OCTO_BLUEPRINTSNAPSHOTS' <<<"$OUT") $(bs)" = "1 value: \"$v\""
check "blueprint snapshots: enabled: $v adds only its two lines" test "$(tr -d '\r' <<<"$OUT" | awk '/name: OCTO_BLUEPRINTSNAPSHOTS__ENABLED$/ {skip=1; next} skip {skip=0; next} {print}')" = "$BSBASE"
check "blueprint snapshots: enabled: $v is rendered in the asset repository Deployment only" test "$(tr -d '\r' <<<"$OUT" | awk 'BEGIN{RS="\n---\n"} /OCTO_BLUEPRINTSNAPSHOTS__ENABLED/' | grep -E '^kind:|^  name:' | tr '\n' ' ')" = 'kind: Deployment   name: t-asset-rep-services '
done
check "blueprint snapshots: enabled: null renders the same chart as unset" test "$(bsfile null | tr -d '\r')" = "$BSBASE"
check "blueprint snapshots: a null map renders the same chart as unset" test "$(render --set $BSK=null | tr -d '\r')" = "$BSBASE"
OUT="$(render --set services.assetRepository.deploy=false --set $BSK.enabled=true)"
check "blueprint snapshots: deploy false renders no switch" test "$(grep -c 'OCTO_BLUEPRINTSNAPSHOTS' <<<"$OUT")" = 0
renders_fail "blueprint snapshots: quoted \"true\" fails (--set-string)" "$BSMSG 'true'" render --set-string $BSK.enabled=true
renders_fail "blueprint snapshots: quoted \"false\" fails (values file)" "$BSMSG 'false'" bsfile '"false"'
renders_fail "blueprint snapshots: text fails"             "$BSMSG 'Enabled'" render --set $BSK.enabled=Enabled
renders_fail "blueprint snapshots: empty text fails"       "$BSMSG ''" render --set-string $BSK.enabled=
renders_fail "blueprint snapshots: 1 fails"                "$BSMSG '1'" render --set $BSK.enabled=1
renders_fail "blueprint snapshots: 0 fails (values file)"  "$BSMSG '0'" bsfile 0
renders_fail "blueprint snapshots: a list fails"           "$BSMSG '[true]'" bsfile '[true]'
renders_fail "blueprint snapshots: invalid value fails with deploy false" "$BSMSG 'on'" render --set-string $BSK.enabled=on --set services.assetRepository.deploy=false
renders_fail "blueprint snapshots: a plain true instead of the map fails" "$BSK must be a map with the key enabled, got 'true'" render --set $BSK=true
renders_fail "blueprint snapshots: a plain false instead of the map fails" "$BSK must be a map with the key enabled, got 'false'" render --set $BSK=false
renders_fail "blueprint snapshots: unknown key fails"      "$BSK.keepPerBlueprint is not a known value (enabled)" render --set $BSK.keepPerBlueprint=9
renders_fail "blueprint snapshots: wrongly cased enabled fails" "$BSK.Enabled is not a known value (enabled)" render --set $BSK.Enabled=true
for k in BlueprintSnapshots blueprint_snapshots blueprintSnapshot; do
renders_fail "blueprint snapshots: look-alike key $k fails" "services.assetRepository.$k $BSHINT" render --set services.assetRepository.$k.enabled=true
done
renders_fail "blueprint snapshots: on another service fails" "services.bot.blueprintSnapshots $BSHINT" render --set services.bot.blueprintSnapshots.enabled=true
renders_fail "blueprint snapshots: under services fails"   "services.blueprintSnapshots $BSHINT" render --set services.blueprintSnapshots.enabled=true
renders_fail "blueprint snapshots: at the root fails"      "blueprintSnapshots $BSHINT" render --set blueprintSnapshots.enabled=true
rm -f "$BSF"

# AB#11834: every values key of the charts that renders a routed host is a key the controller reads
# (host-key-contract.sh, rules in workload-host-key-rule.txt).
bash "$CHART/tests/host-key-contract.sh" || fail=1

exit $fail
