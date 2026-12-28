#!/usr/bin/env bash
# AB#11834 contract test: every values key of a chart in this repository that puts a host into an Ingress or a Traefik
# IngressRoute is a key the communication controller reads as a host (rules in workload-host-key-rule.txt, mirrored
# from WorkloadHostnameClaims.cs of octo-communication-controller-services).
#
# A chart cannot know which hosts a tenant owns; the controller refuses a foreign host. It can only do that for keys it
# reads. This test walks every string value of each chart (octo-mesh with ingress-nginx and with Traefik,
# octo-mesh-demo-app, octo-mesh-schema-provider), sets one at a time to a sentinel host (bare and as https:// URL),
# renders, and fails when the sentinel reaches an Ingress or IngressRoute through a key that matches no rule. A new host
# key therefore fails here until the controller reads it and the rule file names it.
#
# The frozen AB#11834 abuse cases it stands for, each enforced in the controller by WorkloadHostnameClaimGuardTests
# (octo-communication-controller-services, tests/CommunicationControllerService.Tests/Services):
# - ai.publicUri, mcp.publicUri, services.<key>.publicUri, worker.previewIngress.domain with worker.tenants[].id,
#   *.tailscale.hostname / hostnamePattern set to a foreign host -> NestedPublicUri_OnAForeignHost_InValuesYaml_IsRefused,
#   NestedPublicUri_OnAForeignHost_ByOverridePath_IsRefused, PreviewIngress_InValuesYaml_IsRefused,
#   PreviewIngress_ByOverridePath_IsRefused, TailscaleHostname_InValuesYaml_IsRefused,
#   TailscaleHostname_ByOverridePath_IsRefused; here: the self-check below (those keys match a rule) and the walk.
# - worker.tenants[].id set to another tenant's id -> AdapterOnTheSharedHost_SettingItsIngressPathOrTenantId_IsRefused,
#   AdapterOnTheSharedHost_SettingItsIngressPathOrTenantIdInValuesYaml_IsRefused, PreviewIngress_*_IsRefused; here:
#   a tenant id only reaches a route together with previewIngress, which the rule reads (self-check below).
# - server-alias or *-snippet at any depth -> ServerAliasOrSnippet_AtAnyDepth_InValuesYaml_IsRefused,
#   ServerAliasOrSnippet_AtAnyDepth_ByOverridePath_IsRefused; here: render-tests.sh (section 10d) checks that under
#   Traefik no such annotation reaches a rendered object of octo-mesh.
# - an unknown key that holds a host -> UnknownKeyHoldingAHost_InValuesYaml_IsRefused,
#   UnknownKeyHoldingAHost_ByOverridePath_IsRefused; here: the walk below.
# Needs only `helm`. Run from anywhere: src/octo-mesh/tests/host-key-contract.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$HERE/../.." && pwd)"
RULES="$HERE/workload-host-key-rule.txt"
fail=0
SENTINEL="sentinel-host.test"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
# A chart without resources whose template prints the dotted path of every string value of the values it gets.
mkdir -p "$TMP/walk/templates"
printf 'apiVersion: v2\nname: walk\nversion: 0.0.1\n' >"$TMP/walk/Chart.yaml"
cat >"$TMP/walk/templates/walk.yaml" <<'EOF'
{{- define "walk" -}}
{{- $p := .p -}}
{{- range $k, $v := .v -}}
{{- $path := ternary (toString $k) (printf "%s.%s" $p $k) (eq $p "") -}}
{{- if kindIs "map" $v -}}
{{ include "walk" (dict "p" $path "v" $v) }}
{{- else if kindIs "string" $v }}
# key: {{ $path }}
{{- end -}}
{{- end -}}
{{- end -}}
{{ include "walk" (dict "p" "" "v" .Values) }}
EOF

covered() { # covered <dotted path>: true when a rule of workload-host-key-rule.txt matches it
  local re
  while IFS= read -r re; do
    [[ -z "$re" || "$re" == \#* ]] && continue
    if grep -Eiq -- "$re" <<<"$1"; then return 0; fi
  done <"$RULES"
  return 1
}

# The routed hosts of a render, one per line: the rules[].host and tls[].hosts[] of every Ingress and the Host(`...`)
# matchers of every IngressRoute (names, classes and labels are no host).
routes() {
  awk 'BEGIN{RS="\n---\n"} /\nkind: (Ingress|IngressRoute)\n/' <<<"$1" | awk '
    /^[[:space:]]*(- )?host:[[:space:]]/ { v=$0; sub(/^[[:space:]]*(- )?host:[[:space:]]*/, "", v); print v; inh=0; next }
    /^[[:space:]]*(- )?hosts:[[:space:]]*$/ { inh=1; match($0, /[^[:space:]-]/); ind=RSTART; next }
    inh && /^[[:space:]]*- / { match($0, /-/); if (RSTART >= ind) { v=$0; sub(/^[[:space:]]*- /, "", v); print v; next } }
    { inh=0 }
    { while (match($0, /Host\(`[^`]*`\)/)) { print substr($0, RSTART + 6, RLENGTH - 8); $0 = substr($0, RSTART + RLENGTH) } }'
}

# probe <label> <chart dir> <helm args...>: walk the chart's values and check every key that renders the sentinel
probe() {
  local label="$1" chart="$2"; shift 2
  local keys n=0 hosts=0 bad=0 key value out
  keys="$(helm template w "$TMP/walk" -f "$chart/values.yaml" | sed -n 's/^# key: //p')"
  while IFS= read -r key; do
    # keys with characters --set cannot address (annotation names) are covered by the snippet tests of render-tests.sh
    [[ "$key" =~ ^[A-Za-z0-9_.]+$ ]] || continue
    n=$((n + 1))
    for value in "k$n.$SENTINEL" "https://k$n.$SENTINEL"; do
      out="$(helm template t "$chart" "$@" --set-string "$key=$value" 2>/dev/null)" || continue
      if grep -qF "$SENTINEL" <<<"$(routes "$out")"; then
        hosts=$((hosts + 1))
        if ! covered "$key"; then echo "FAIL - $label: key $key puts a host into a route but no controller rule reads it"; bad=1; fail=1; fi
        break
      fi
    done
  done <<<"$keys"
  if [ "$n" -lt 5 ]; then echo "FAIL - $label: walked only $n keys"; fail=1; fi
  if [ "$hosts" -lt 1 ]; then echo "FAIL - $label: no key rendered a host (probe found nothing)"; fail=1; fi
  [ "$bad" = 0 ] && echo "ok   - $label: $hosts of $n keys render a host, each read by the controller"
  return 0
}

# Self-check of the rule matcher: the frozen AB#11834 keys are covered, unrelated keys are not.
for k in ai.publicUri mcp.publicUri services.identity.publicUri worker.previewIngress.domain worker.previewIngress \
  ai.tailscale.hostname mcp.tailscale.hostnamePattern ingress.host redirectHosts serviceDefaults.domain; do
  if covered "$k"; then echo "ok   - rule reads $k"; else echo "FAIL - rule does not read $k"; fail=1; fi
done
for k in services.identity.image.tag ingress.className services.identity.externalUrl; do
  if covered "$k"; then echo "FAIL - rule wrongly reads $k"; fail=1; else echo "ok   - rule does not read $k"; fi
done

MIN="$SRC/octo-mesh/tests/values-minimal.yaml"
probe "octo-mesh (ingress-nginx)" "$SRC/octo-mesh" -n octo -f "$MIN"
probe "octo-mesh (traefik)" "$SRC/octo-mesh" -n octo -f "$MIN" --set ingress.className=traefik
probe "octo-mesh-demo-app" "$SRC/octo-mesh-demo-app" --set ingress.enabled=true --set publicUri=https://demo.example.test
probe "octo-mesh-schema-provider" "$SRC/octo-mesh-schema-provider" --set ingress.enabled=true

exit $fail
