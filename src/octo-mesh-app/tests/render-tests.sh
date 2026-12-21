#!/usr/bin/env bash
# Render tests for the generic octo-mesh-app chart: config file ConfigMap and checksum, secrets only through the
# operator Secret (env via secretKeyRef, files as projected secret items), PVC and hostNetwork with Recreate, the
# validator init container and the name guards. Needs only `helm` (no cluster). Run from anywhere.
set -euo pipefail
CHART="$(cd "$(dirname "$0")/.." && pwd)"
VALUES="$CHART/tests/values-minimal.yaml"
fail=0
render() { helm template rel "$CHART" -f "$VALUES" "$@"; }
check() { # check <description> <command...>  (command must succeed)
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "ok   - $d"; else echo "FAIL - $d"; fail=1; fi
}
renders_fail() { # renders_fail <description> <expected error text> <helm args...>
  local d="$1" msg="$2"; shift 2
  local err; err="$(render "$@" 2>&1 >/dev/null)" && { echo "FAIL - $d (render succeeded)"; fail=1; return; }
  if grep -qF -- "$msg" <<<"$err"; then echo "ok   - $d"; else echo "FAIL - $d (wrong error: $(head -c 200 <<<"$err"))"; fail=1; fi
}
REF='{"valueFrom":{"secretKeyRef":{"name":"octo-rel-secret","key":"KEY"}}}'
secret_ref() { sed "s/KEY/$1/" <<<"$REF"; }
# deployment_strategy <rendered manifests>: the Deployment's spec.strategy block, one line per field, spaces
# dropped (e.g. "type:Recreate"). Plain awk so the pipeline needs nothing beyond helm.
deployment_strategy() {
  awk '/^---/{dep=0} /^kind: Deployment$/{dep=1} dep && /^  strategy:/{s=1; next} s && /^    /{gsub(/ /,""); print; next} {s=0}' <<<"$1"
}

# 1. Minimal: one Deployment, RollingUpdate, no ConfigMap, no PVC, no hostNetwork, no secret checksum.
OUT="$(render)"
check "minimal renders a Deployment"                  grep -q '^kind: Deployment' <<<"$OUT"
check "minimal has no ConfigMap"                      bash -c "! grep -q '^kind: ConfigMap' <<<\"\$0\"" "$OUT"
check "minimal has no PVC"                            bash -c "! grep -q '^kind: PersistentVolumeClaim' <<<\"\$0\"" "$OUT"
check "minimal uses RollingUpdate"                    grep -q 'type: RollingUpdate' <<<"$OUT"
check "minimal has no hostNetwork"                    bash -c "! grep -q 'hostNetwork' <<<\"\$0\"" "$OUT"
check "minimal has no checksum/secrets"               bash -c "! grep -q 'checksum/secrets' <<<\"\$0\"" "$OUT"
check "service account token is not mounted"          grep -q 'automountServiceAccountToken: false' <<<"$OUT"
renders_fail "image.repository is required"           "image.repository is required" --set image.repository=

# 2. Config file: ConfigMap with the content, mounted read-only, checksum/config follows the content.
CFG=(--set configFile.name=settings.json --set-json 'configFile.content="{\"name\": \"Site A\"}"')
OUT="$(render "${CFG[@]}")"
check "config file renders a ConfigMap"               grep -q '^kind: ConfigMap' <<<"$OUT"
check "ConfigMap holds the content"                   grep -qF '"settings.json": "{\"name\": \"Site A\"}"' <<<"$OUT"
check "config is mounted read-only"                   grep -q 'mountPath: /etc/octo-app$' <<<"$OUT"
SUM1="$(grep 'checksum/config' <<<"$OUT")"
SUM2="$(render --set configFile.name=settings.json --set-json 'configFile.content="{\"name\": \"Site B\"}"' | grep 'checksum/config')"
SUM3="$(render "${CFG[@]}" | grep 'checksum/config')"
check "checksum/config changes with the content"      test "$SUM1" != "$SUM2"
check "checksum/config is stable for the same content" test "$SUM1" = "$SUM3"
OUT="$(render "${CFG[@]}" --set configFiles.extra\\.txt=hello)"
check "configFiles go into the same ConfigMap"        grep -qF '"extra.txt": "hello"' <<<"$OUT"
renders_fail "configFiles must not repeat the config file" "must not contain the config file name" "${CFG[@]}" --set configFiles.settings\\.json=x
renders_fail "a config file name with a slash is refused" "is not allowed" --set configFile.name=../x

# 3. Secrets: env via secretKeyRef, files as projected secret items with mode 0400; plain values are refused.
OUT="$(render --set-json "secretEnv.API_KEY=$(secret_ref secretEnv.API_KEY)" --set-json "secretFiles.db-password=$(secret_ref secretFiles.db-password)" --set octoSecretsChecksum=0123abcd)"
check "secretEnv renders a secretKeyRef"              grep -q 'key: secretEnv.API_KEY' <<<"$OUT"
check "secretFiles render a projected secret item"    grep -q 'key: "secretFiles.db-password"' <<<"$OUT"
check "secret file path is the projection name"       grep -q 'path: "db-password"' <<<"$OUT"
check "secret files are mode 0400"                    grep -q 'defaultMode: 0400' <<<"$OUT"
check "secret files mount outside the config dir"     grep -q 'mountPath: /etc/octo-app-secrets' <<<"$OUT"
check "checksum/secrets is the operator's value"      grep -q 'checksum/secrets: "0123abcd"' <<<"$OUT"
renders_fail "plain secretEnv value is refused"       "never a plain value" --set secretEnv.API_KEY=clear-text
renders_fail "plain secretFiles value is refused"     "never a plain value" --set secretFiles.key=clear-text
renders_fail "secretKeyRef without key is refused"    "never a plain value" --set-json 'secretEnv.API_KEY={"valueFrom":{"secretKeyRef":{"name":"x"}}}'
renders_fail "secretEnv name with a dot is refused"   "is not allowed" --set-json "secretEnv.A-B=$(secret_ref x)"
renders_fail "env and secretEnv must not collide"     "is set in env and in secretEnv" --set env.API_KEY=x --set-json "secretEnv.API_KEY=$(secret_ref x)"

# 4. Persistence: PVC (kept on uninstall) and Recreate strategy.
OUT="$(render --set persistence.enabled=true --set persistence.size=2Gi)"
check "persistence renders a PVC"                     grep -q '^kind: PersistentVolumeClaim' <<<"$OUT"
check "PVC is kept on uninstall"                      grep -q 'helm.sh/resource-policy: keep' <<<"$OUT"
check "PVC requests the size"                         grep -q 'storage: "2Gi"' <<<"$OUT"
check "persistence uses Recreate"                     grep -q 'type: Recreate' <<<"$OUT"
check "data volume is mounted"                        grep -q 'mountPath: /data' <<<"$OUT"

# 5. hostNetwork and the validator init container.
OUT="$(render --set hostNetwork=true)"
check "hostNetwork is set"                            grep -q 'hostNetwork: true' <<<"$OUT"
check "hostNetwork uses ClusterFirstWithHostNet"      grep -q 'dnsPolicy: ClusterFirstWithHostNet' <<<"$OUT"
# AB#11614: under hostNetwork the pod binds its ports on the node itself. A RollingUpdate starts the new pod while the
# old one still holds them, so on a single-node edge cluster the new pod never gets ready and the upgrade rolls back.
# The strategy must be exactly Recreate (no rollingUpdate parameters), with and without persistence.
check "hostNetwork uses exactly Recreate"             test "$(deployment_strategy "$OUT")" = "type:Recreate"
OUT="$(render --set hostNetwork=true --set 'ports[0].name=http' --set 'ports[0].containerPort=8080' --set 'ports[0].hostPort=8080')"
check "hostNetwork with a hostPort uses Recreate"     test "$(deployment_strategy "$OUT")" = "type:Recreate"
OUT="$(render --set hostNetwork=true --set persistence.enabled=true)"
check "hostNetwork with persistence uses Recreate"    test "$(deployment_strategy "$OUT")" = "type:Recreate"
OUT="$(render --set hostNetwork=false)"
check "no hostNetwork keeps exactly RollingUpdate"    test "$(deployment_strategy "$OUT")" = "type:RollingUpdate"
OUT="$(render "${CFG[@]}" --set validator.enabled=true --set validator.image=busybox:1.36 --set 'validator.command={sh,-c,test -s /etc/octo-app/settings.json}')"
check "validator renders an init container"           grep -q 'initContainers:' <<<"$OUT"
check "validator renders a pre-upgrade hook Job"      grep -q '^kind: Job' <<<"$OUT"
check "hook runs before install and upgrade"          grep -q 'helm.sh/hook: pre-install,pre-upgrade' <<<"$OUT"
check "hook keeps a failed Job, drops a succeeded one" grep -q 'hook-delete-policy: before-hook-creation,hook-succeeded' <<<"$OUT"
check "hook Job does not retry"                       grep -q 'backoffLimit: 0' <<<"$OUT"
check "hook ConfigMap carries the new config"         grep -qF -- '-validate' <<<"$OUT"
check "hook ConfigMap comes before the Job"           grep -q 'helm.sh/hook-weight: "-10"' <<<"$OUT"
OUT="$(render "${CFG[@]}")"
check "no validator, no hook Job"                     bash -c "! grep -q '^kind: Job' <<<\"\$0\"" "$OUT"
renders_fail "validator needs image and command"      "needs validator.image and validator.command" --set validator.enabled=true

exit $fail
