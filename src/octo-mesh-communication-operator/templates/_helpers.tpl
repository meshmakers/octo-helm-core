{{/*
Expand the name of the chart.
*/}}
{{- define "octoMeshCommunicationOperator.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "octoMeshCommunicationOperator.fullname" -}}
    {{- if .Values.fullnameOverride }}
        {{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
    {{- else }}
        {{- $name := default "communication-operator" .Values.nameOverride  }}
        {{- printf "%s-%s" .Release.Name $name | lower | trunc 63 | trimSuffix "-" | lower }}
    {{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "octoMeshCommunicationOperator.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "octoMeshCommunicationOperator.labels" -}}
helm.sh/chart: {{ include "octoMeshCommunicationOperator.chart" . }}
{{ include "octoMeshCommunicationOperator.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "octoMeshCommunicationOperator.selectorLabels" -}}
app.kubernetes.io/name: {{ include "octoMeshCommunicationOperator.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
The ServiceAccount of the operator. No value selects it: pods of workloads can share the namespace and run as
`default`, so the operator's rights are never bound to that account.
*/}}
{{- define "octoMeshCommunicationOperator.serviceAccountName" -}}
{{- $accountName := include "octoMeshCommunicationOperator.fullname" . }}
{{- if eq (trim $accountName) "default" }}
{{- fail "fullnameOverride must not be 'default': the operator's ServiceAccount has its name, and every pod without an account of its own would get the operator's rights" }}
{{- end }}
{{- $accountName }}
{{- end }}

{{/*
Check if a mandadory value exists
*/}}
{{- define "checkMandatoryValue" -}}
{{- if not .value -}}
{{- fail (printf "Value %s does not exist. Please define a corresponding value." .name) -}}
{{- end -}}
{{- end -}}

{{/*
Webhook TLS material — resolves the CA + service certificate pair once per
Helm render and caches it on the root scope ($._webhookCerts) so that
secret.yaml, mutators.yaml and validators.yaml all reference the SAME
material in a single render.

Resolution order:
  1. Use values.serviceHooks.{caKey,caCrt,svcKey,svcCrt} if ALL four are
     provided. Lets operators override with externally-issued certs.
  2. Otherwise `lookup` the existing -webhook-ca and -webhook-cert Secrets.
     Reusing them on upgrade keeps the CA stable so the kube-apiserver's
     cached webhook-CA bundle stays valid across releases.
  3. As a last resort (fresh install), `genCA` + `genSignedCert` produce
     a self-signed pair valid for 10 years.

Returns nothing directly — callers read `index $ "_webhookCerts"` after
the include.
*/}}
{{- define "octoMeshCommunicationOperator.webhookCerts" -}}
{{- if not (hasKey $ "_webhookCerts") -}}
  {{- $caKey  := .Values.serviceHooks.caKey  -}}
  {{- $caCrt  := .Values.serviceHooks.caCrt  -}}
  {{- $svcKey := .Values.serviceHooks.svcKey -}}
  {{- $svcCrt := .Values.serviceHooks.svcCrt -}}
  {{- if not (and $caKey $caCrt $svcKey $svcCrt) -}}
    {{- $svcName := include "octoMeshCommunicationOperator.fullname" . -}}
    {{- $ns      := .Release.Namespace -}}
    {{- $caSecret   := (lookup "v1" "Secret" $ns (printf "%s-webhook-ca"   $svcName)) -}}
    {{- $certSecret := (lookup "v1" "Secret" $ns (printf "%s-webhook-cert" $svcName)) -}}
    {{- if and $caSecret $certSecret -}}
      {{- $caKey  = index $caSecret.data   "ca-key.pem"  | b64dec -}}
      {{- $caCrt  = index $caSecret.data   "ca.pem"      | b64dec -}}
      {{- $svcKey = index $certSecret.data "svc-key.pem" | b64dec -}}
      {{- $svcCrt = index $certSecret.data "svc.pem"     | b64dec -}}
    {{- else -}}
      {{- $altNames := list
            $svcName
            (printf "%s.%s"                  $svcName $ns)
            (printf "%s.%s.svc"              $svcName $ns)
            (printf "%s.%s.svc.cluster.local" $svcName $ns) -}}
      {{- $ca   := genCA (printf "%s-ca" $svcName) 3650 -}}
      {{- $cert := genSignedCert $svcName nil $altNames 3650 $ca -}}
      {{- $caKey  = $ca.Key -}}
      {{- $caCrt  = $ca.Cert -}}
      {{- $svcKey = $cert.Key -}}
      {{- $svcCrt = $cert.Cert -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $ "_webhookCerts" (dict "caKey" $caKey "caCrt" $caCrt "svcKey" $svcKey "svcCrt" $svcCrt) -}}
{{- end -}}
{{- end -}}
{{/*
SECRET attribute key ring for operator-deployed workloads (AB#5536, concept
AB#5528 §3.5). Same derivation as the octo-mesh chart's
"octo-mesh.secretEncryption" helper — keep the two in step:

  default:  { k1: clusterSecrets.instanceSecretKey }, active k1
  override: a non-empty clusterSecrets.secretEncryptionKeys REPLACES the ring
            (rotation), clusterSecrets.secretEncryptionActiveKeyId picks the
            active key (default k1)
  legacy:   LegacyV1Key is always clusterSecrets.instanceSecretKey

instanceSecretKey must be the same value as the core chart's
secrets.communicationInstanceSecretKey (Vault `instance_secret_key`).
Returns JSON: { "keys": {...}, "activeKeyId": "...", "legacyV1Key": "..." }.
*/}}
{{- define "octoMeshCommunicationOperator.secretEncryption" -}}
{{- $cs := .Values.operator.clusterSecrets -}}
{{- $instanceKey := $cs.instanceSecretKey | default "" -}}
{{- $keys := dict -}}
{{- $override := $cs.secretEncryptionKeys | default dict -}}
{{- if $override -}}
{{- range $kid, $value := $override -}}
{{- if not (regexMatch "^[a-z0-9]{1,32}$" $kid) -}}
{{- fail (printf "operator.clusterSecrets.secretEncryptionKeys: key id '%s' must be 1-32 lowercase letters or digits" $kid) -}}
{{- end -}}
{{- if not $value -}}
{{- fail (printf "operator.clusterSecrets.secretEncryptionKeys.%s is empty; remove the entry instead" $kid) -}}
{{- end -}}
{{- if ne (len (b64dec $value)) 32 -}}
{{- fail (printf "operator.clusterSecrets.secretEncryptionKeys.%s must be a base64-encoded 32-byte key (openssl rand -base64 32)" $kid) -}}
{{- end -}}
{{- $_ := set $keys $kid $value -}}
{{- end -}}
{{- else if $instanceKey -}}
{{- $_ := set $keys "k1" $instanceKey -}}
{{- end -}}
{{- $active := "" -}}
{{- if $keys -}}
{{- $active = $cs.secretEncryptionActiveKeyId | default "k1" -}}
{{- if not (hasKey $keys $active) -}}
{{- fail (printf "operator.clusterSecrets.secretEncryptionActiveKeyId '%s' is not a key id of the SECRET key ring (%s)" $active (keys $keys | sortAlpha | join ", ")) -}}
{{- end -}}
{{- end -}}
{{- /*
Missing-key guard (AB#5528 phase 3), opt-in via clusterSecrets.secretEncryptionRequired
(default false = unchanged). Same rules as "octo-mesh.secretEncryptionRequiredCheck"
in the octo-mesh chart: fail when the ring is empty or instanceSecretKey is not a
base64 32-byte key (catches an unresolved "$(VAULT_instance_secret_key)" macro).
Leave it off for edge operators that intentionally run without a key ring.
*/}}
{{- if not (has (toString $cs.secretEncryptionRequired) (list "true" "false" "<nil>" "")) -}}
{{- fail (printf "operator.clusterSecrets.secretEncryptionRequired must be true or false, got '%v'" $cs.secretEncryptionRequired) -}}
{{- end -}}
{{- if eq (toString $cs.secretEncryptionRequired) "true" -}}
{{- if not $keys -}}
{{- fail "operator.clusterSecrets.secretEncryptionRequired is true but the SECRET key ring is empty: set operator.clusterSecrets.instanceSecretKey (Vault instance_secret_key, base64 32 bytes) or operator.clusterSecrets.secretEncryptionKeys" -}}
{{- end -}}
{{- if and $instanceKey (ne (len (b64dec (trim $instanceKey))) 32) -}}
{{- fail "operator.clusterSecrets.instanceSecretKey must be a base64-encoded 32-byte key (openssl rand -base64 32) when operator.clusterSecrets.secretEncryptionRequired is true; a value like $(VAULT_instance_secret_key) means the Vault key is missing for this cluster" -}}
{{- end -}}
{{- end -}}
{{- toJson (dict "keys" $keys "activeKeyId" $active "legacyV1Key" $instanceKey) -}}
{{- end -}}

{{/*
AB#5528 phase 3 / AB#5062 — operator client-credentials configuration.
Returns JSON: {"enabled": bool, "chartOwned": bool, "secretName", "clientIdKey",
"clientSecretKey", "issuerUri", "tenantId"}. Validates the combination and fails the
render on a half-configured or ambiguous setup, because a silently dropped credential
degrades to an anonymous hub connection that looks healthy until Enforce is armed.
*/}}
{{- define "octoMeshCommunicationOperator.authentication" -}}
{{- $a := .Values.operator.authentication | default dict -}}
{{- $clientId := $a.clientId | default "" | trim -}}
{{- $clientSecret := $a.clientSecret | default "" -}}
{{- $existing := $a.existingSecret | default "" | trim -}}
{{- $result := dict "enabled" false "chartOwned" false -}}
{{- if and $existing (or $clientId $clientSecret) -}}
{{- fail "operator.authentication: set either existingSecret or clientId/clientSecret, not both" -}}
{{- end -}}
{{- if and $clientSecret (not $clientId) -}}
{{- fail "operator.authentication.clientSecret is set but clientId is empty" -}}
{{- end -}}
{{- if and $clientId (not $clientSecret) -}}
{{- fail "operator.authentication.clientId is set but clientSecret is empty (the operator client is confidential; use existingSecret to supply both from a Secret)" -}}
{{- end -}}
{{- if or $clientId $existing -}}
{{- $issuer := $a.issuerUri | default .Values.operator.authUri | default "" -}}
{{- if not $issuer -}}
{{- fail "operator.authentication is configured but neither operator.authentication.issuerUri nor operator.authUri is set" -}}
{{- end -}}
{{- if not ($a.tenantId | default "" | trim) -}}
{{- fail "operator.authentication.tenantId is required when operator credentials are configured (normally the system tenant, e.g. octosystem)" -}}
{{- end -}}
{{- $_ := set $result "enabled" true -}}
{{- $_ := set $result "issuerUri" $issuer -}}
{{- $_ := set $result "tenantId" $a.tenantId -}}
{{- if $existing -}}
{{- $_ := set $result "secretName" $existing -}}
{{- $_ := set $result "clientIdKey" ($a.existingSecretClientIdKey | default "clientId") -}}
{{- $_ := set $result "clientSecretKey" ($a.existingSecretClientSecretKey | default "clientSecret") -}}
{{- else -}}
{{- $_ := set $result "chartOwned" true -}}
{{- $_ := set $result "secretName" (printf "%s-operator-auth" (include "octoMeshCommunicationOperator.fullname" .)) -}}
{{- $_ := set $result "clientIdKey" "client-id" -}}
{{- $_ := set $result "clientSecretKey" "client-secret" -}}
{{- end -}}
{{- end -}}
{{- toJson $result -}}
{{- end -}}

{{- define "octoMeshCommunicationOperator.workload-allow-list-env" -}}
{{- /*
AB#10274 piece C: the operator's own copy of the cluster's workload allow-list (section WorkloadAllowList,
WorkloadAllowListOptions), read from the SAME value path as the octo-mesh chart, services.communication.workloadAllowList,
so one values file per cluster drives the controller (pieces B, D) and the operator (piece C). The operator checks the
Helm repository URL and the rendered manifest of every workload: images against imageRegistries, objects in another
namespace, and cluster-scoped objects unless the chart is on clusterScopedCharts. Rendered as
OCTO_WORKLOADALLOWLIST__MODE, __HELMREPOSITORIES__<i>, __IMAGEREGISTRIES__<i> and
__CLUSTERSCOPEDCHARTS__<i>__REPOSITORYURL / __CHARTNAME (the operator host strips the OCTO_ prefix). clusterSecretCharts
is the controller's: checked like the octo-mesh chart does, never rendered here. Fails the render on: an unknown key,
a mode other than Audit or Enforce (a boolean, number or map included), an entry that is not a non-empty string or has
the wrong shape, a repository that is not an absolute URL, a registry that does not start with a registry host, a
duplicate, and mode Enforce without a Helm repository or without an image registry (either would refuse every
workload). Also fails on any other key under services or services.communication, and on an allow-list-like key
anywhere else in the values tree (octoMeshCommunicationOperator.allow-list-key-scan), so a misplaced or misspelled
section cannot leave the operator in Audit unnoticed.
*/ -}}
{{- include "octoMeshCommunicationOperator.allow-list-key-scan" (dict "node" .Values "path" "") }}
{{- $services := .Values.services }}
{{- if kindIs "invalid" $services }}
{{- $services = dict }}
{{- end }}
{{- if not (kindIs "map" $services) }}
{{- fail (printf "services must be a map, got '%v'" $services) }}
{{- end }}
{{- range $k, $_ := $services }}
{{- if ne $k "communication" }}
{{- fail (printf "services.%s is not a known value: the operator chart reads only services.communication.workloadAllowList" $k) }}
{{- end }}
{{- end }}
{{- $communication := $services.communication }}
{{- if kindIs "invalid" $communication }}
{{- $communication = dict }}
{{- end }}
{{- if not (kindIs "map" $communication) }}
{{- fail (printf "services.communication must be a map, got '%v'" $communication) }}
{{- end }}
{{- range $k, $_ := $communication }}
{{- if ne $k "workloadAllowList" }}
{{- fail (printf "services.communication.%s is not a known value: the operator chart reads only services.communication.workloadAllowList" $k) }}
{{- end }}
{{- end }}
{{- $cfg := $communication.workloadAllowList }}
{{- if kindIs "invalid" $cfg }}
{{- $cfg = dict }}
{{- end }}
{{- if not (kindIs "map" $cfg) }}
{{- fail (printf "services.communication.workloadAllowList must be a map, got '%v'" $cfg) }}
{{- end }}
{{- range $k, $_ := $cfg }}
{{- if not (has $k (list "mode" "helmRepositories" "imageRegistries" "clusterSecretCharts" "clusterScopedCharts" "clusterSecretTenantImages")) }}
{{- fail (printf "services.communication.workloadAllowList.%s is not a known value: known are mode, helmRepositories, imageRegistries, clusterSecretCharts, clusterScopedCharts and clusterSecretTenantImages" $k) }}
{{- end }}
{{- end }}
{{- $lists := dict }}
{{- range $name := list "helmRepositories" "imageRegistries" "clusterSecretCharts" "clusterScopedCharts" "clusterSecretTenantImages" }}
{{- $l := get $cfg $name }}
{{- if kindIs "invalid" $l }}
{{- $l = list }}
{{- end }}
{{- if not (kindIs "slice" $l) }}
{{- fail (printf "services.communication.workloadAllowList.%s must be a list, got '%v'" $name $l) }}
{{- end }}
{{- $_ := set $lists $name $l }}
{{- end }}
{{- $mode := $cfg.mode }}
{{- if or (kindIs "invalid" $mode) (and (kindIs "string" $mode) (eq $mode "")) }}
{{- $mode = "Audit" }}
{{- end }}
{{- if not (and (kindIs "string" $mode) (has $mode (list "Audit" "Enforce"))) }}
{{- fail (printf "services.communication.workloadAllowList.mode must be Audit or Enforce, got '%v'" $mode) }}
{{- end }}
{{- if and (eq $mode "Enforce") (eq (len $lists.helmRepositories) 0) }}
{{- fail "services.communication.workloadAllowList.mode Enforce needs at least one entry in helmRepositories: without it every workload deploy is refused" }}
{{- end }}
{{- if and (eq $mode "Enforce") (eq (len $lists.imageRegistries) 0) }}
{{- fail "services.communication.workloadAllowList.mode Enforce needs at least one entry in imageRegistries: without it the operator refuses every workload with an image" }}
{{- end }}
- name: OCTO_WORKLOADALLOWLIST__MODE
  value: {{ $mode | quote }}
{{- $port := "([0-9]{1,4}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])" }}
{{- /* AB#10274 (Tyr): https only - a plain-http repository lets an on-path attacker swap the chart while its URL still
matches the list */ -}}
{{- $urlPattern := printf "^[Hh][Tt][Tt][Pp][Ss]://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:%s)?(/[^?#[:space:]]*)?$" $port }}
{{- $seen := dict }}
{{- range $i, $url := $lists.helmRepositories }}
{{- if or (not (kindIs "string" $url)) (not (regexMatch $urlPattern (trim $url))) }}
{{- fail (printf "services.communication.workloadAllowList.helmRepositories[%d] must be an absolute URL with https, without user info, query or fragment, got '%v'" $i $url) }}
{{- end }}
{{- $key := trimSuffix "/" (lower (trim $url)) }}
{{- if hasKey $seen $key }}
{{- fail (printf "services.communication.workloadAllowList.helmRepositories[%d]: '%s' is listed twice" $i $url) }}
{{- end }}
{{- $_ := set $seen $key true }}
{{ printf "- name: OCTO_WORKLOADALLOWLIST__HELMREPOSITORIES__%d" $i }}
  value: {{ trim $url | quote }}
{{- end }}
{{- $seen = dict }}
{{- range $i, $registry := $lists.imageRegistries }}
{{- if or (not (kindIs "string" $registry)) (not (regexMatch "^([A-Za-z0-9-]+[.][A-Za-z0-9.-]+(:[0-9]+)?|[A-Za-z0-9.-]+:[0-9]+|localhost)(/[a-z0-9._-]+)*/?$" (trim $registry))) }}
{{- fail (printf "services.communication.workloadAllowList.imageRegistries[%d] must be a registry host (with a dot or a port, or localhost), optionally with a namespace path, got '%v'" $i $registry) }}
{{- end }}
{{- /* only Enforce refuses it: Audit must never break a deploy, and an Audit list may still hold such an entry while
it is being narrowed (test-2: docker.io for the lkv weclapp adapter); NOTES.txt names it in Audit */ -}}
{{- if and (eq $mode "Enforce") (include "workload-allow-list.public-registry" $registry) }}
{{- fail (printf "services.communication.workloadAllowList.imageRegistries[%d]: '%s' is a public registry where anyone publishes; mode Enforce needs a namespace path, e.g. docker.io/meshmakers" $i $registry) }}
{{- end }}
{{- $key := trimSuffix "/" (lower (trim $registry)) }}
{{- if hasKey $seen $key }}
{{- fail (printf "services.communication.workloadAllowList.imageRegistries[%d]: '%s' is listed twice" $i $registry) }}
{{- end }}
{{- $_ := set $seen $key true }}
{{ printf "- name: OCTO_WORKLOADALLOWLIST__IMAGEREGISTRIES__%d" $i }}
  value: {{ trim $registry | quote }}
{{- end }}
{{- range $name := list "clusterSecretCharts" "clusterScopedCharts" }}
{{- $seen = dict }}
{{- range $i, $chart := get $lists $name }}
{{- if not (kindIs "map" $chart) }}
{{- fail (printf "services.communication.workloadAllowList.%s[%d] must be a map with repositoryUrl and chartName, got '%v'" $name $i $chart) }}
{{- end }}
{{- range $k, $_ := $chart }}
{{- if not (has $k (list "repositoryUrl" "chartName")) }}
{{- fail (printf "services.communication.workloadAllowList.%s[%d].%s is not a known value: known are repositoryUrl and chartName" $name $i $k) }}
{{- end }}
{{- end }}
{{- range $f := list "repositoryUrl" "chartName" }}
{{- $v := get $chart $f }}
{{- if or (not (kindIs "string" $v)) (eq (trim $v) "") }}
{{- fail (printf "services.communication.workloadAllowList.%s[%d].%s must be a non-empty string, got '%v'" $name $i $f $v) }}
{{- end }}
{{- end }}
{{- if not (regexMatch $urlPattern (trim $chart.repositoryUrl)) }}
{{- fail (printf "services.communication.workloadAllowList.%s[%d].repositoryUrl must be an absolute URL with https, without user info, query or fragment, got '%v'" $name $i $chart.repositoryUrl) }}
{{- end }}
{{- $key := printf "%s|%s" (trimSuffix "/" (lower (trim $chart.repositoryUrl))) (trim $chart.chartName) }}
{{- if hasKey $seen $key }}
{{- fail (printf "services.communication.workloadAllowList.%s[%d]: chart '%s' of '%s' is listed twice" $name $i $chart.chartName $chart.repositoryUrl) }}
{{- end }}
{{- $_ := set $seen $key true }}
{{- if eq $name "clusterScopedCharts" }}
{{ printf "- name: OCTO_WORKLOADALLOWLIST__CLUSTERSCOPEDCHARTS__%d__REPOSITORYURL" $i }}
  value: {{ trim $chart.repositoryUrl | quote }}
{{ printf "- name: OCTO_WORKLOADALLOWLIST__CLUSTERSCOPEDCHARTS__%d__CHARTNAME" $i }}
  value: {{ trim $chart.chartName | quote }}
{{- end }}
{{- end }}
{{- end }}
{{- /* AB#10774: clusterSecretTenantImages - per tenant, the one image repository its workloads with cluster secrets may
name in their own values (image.repository, plus a plain image.tag). The operator reads it
(WorkloadAllowListOptions.ClusterSecretTenantImages); the controller ignores it. A repository is a path below the
cluster registry, or (AB#11745) <host>/<path> with a host that is an imageRegistries entry without a path, so a
workload of a private registry needs no image.privateRegistry of its own: workload-allow-list.tenant-image-repository. */ -}}
{{- $seen = dict }}
{{- range $i, $entry := $lists.clusterSecretTenantImages }}
{{- if not (kindIs "map" $entry) }}
{{- fail (printf "services.communication.workloadAllowList.clusterSecretTenantImages[%d] must be a map with tenantId and repository, got '%v'" $i $entry) }}
{{- end }}
{{- range $k, $_ := $entry }}
{{- if not (has $k (list "tenantId" "repository")) }}
{{- fail (printf "services.communication.workloadAllowList.clusterSecretTenantImages[%d].%s is not a known value: known are tenantId and repository" $i $k) }}
{{- end }}
{{- end }}
{{- range $f := list "tenantId" "repository" }}
{{- $v := get $entry $f }}
{{- if or (not (kindIs "string" $v)) (eq (trim $v) "") }}
{{- fail (printf "services.communication.workloadAllowList.clusterSecretTenantImages[%d].%s must be a non-empty string, got '%v'" $i $f $v) }}
{{- end }}
{{- end }}
{{- if not (regexMatch "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$" (trim $entry.tenantId)) }}
{{- fail (printf "services.communication.workloadAllowList.clusterSecretTenantImages[%d].tenantId must be a tenant id, got '%v'" $i $entry.tenantId) }}
{{- end }}
{{- if ne (include "workload-allow-list.tenant-image-repository" (dict "repository" (trim $entry.repository) "registries" $lists.imageRegistries "operatorRegistry" (($.Values.operator | default dict).imageRegistry)) | trim) "true" }}
{{- fail (printf "services.communication.workloadAllowList.clusterSecretTenantImages[%d].repository must be an image repository path without tag or digest, e.g. meshmakers/fda-seen-adapter, or <registry host>/<path> whose host is an imageRegistries entry without a path and operator.imageRegistry empty, got '%v'" $i $entry.repository) }}
{{- end }}
{{- $key := printf "%s|%s" (lower (trim $entry.tenantId)) (trim $entry.repository) }}
{{- if hasKey $seen $key }}
{{- fail (printf "services.communication.workloadAllowList.clusterSecretTenantImages[%d]: repository '%s' of tenant '%s' is listed twice" $i $entry.repository $entry.tenantId) }}
{{- end }}
{{- $_ := set $seen $key true }}
{{ printf "- name: OCTO_WORKLOADALLOWLIST__CLUSTERSECRETTENANTIMAGES__%d__TENANTID" $i }}
  value: {{ trim $entry.tenantId | quote }}
{{ printf "- name: OCTO_WORKLOADALLOWLIST__CLUSTERSECRETTENANTIMAGES__%d__REPOSITORY" $i }}
  value: {{ trim $entry.repository | quote }}
{{- end }}
{{- end }}

{{- define "octoMeshCommunicationOperator.allow-list-key-scan" -}}
{{- /*
AB#10274 piece C: walks the whole values tree (maps and lists) and fails on any allow-list-like key - "workload allow"
anywhere in the name, or a name ending in "allowlist(s)" that contains no "/" (prefixed annotation and label keys such
as nginx.ingress.kubernetes.io/allowlist-source-range stay legal) - whose path is not
services.communication.workloadAllowList (or operator.mcpServerAllowList, the MCP server list of the mesh adapters). Same rule as the octo-mesh chart's gate-key scan, so a misplaced
(service.communication.workloadAllowList, operator.workloadAllowList) or mis-cased (Services...) section fails here
too. Called with (dict "node" .Values "path" ""); renders nothing.
*/ -}}
{{- $path := .path }}
{{- if kindIs "map" .node }}
{{- range $k, $v := .node }}
{{- $seg := ternary (printf "[%q]" $k) $k (contains "." $k) }}
{{- $full := ternary $seg (printf "%s.%s" $path $seg) (eq $path "") }}
{{- $norm := regexReplaceAll "[^a-z0-9]" (lower $k) "" }}
{{- $allowKey := or (regexMatch "workloads?allow" $norm) (and (not (contains "/" $k)) (regexMatch "allowlists?$" $norm)) }}
{{- if and $allowKey (not (has $full (list "services.communication.workloadAllowList" "operator.mcpServerAllowList"))) }}
{{- fail (printf "%s is not a known value: the workload allow-list is set only by services.communication.workloadAllowList, the MCP server allow-list only by operator.mcpServerAllowList" $full) }}
{{- end }}
{{- include "octoMeshCommunicationOperator.allow-list-key-scan" (dict "node" $v "path" $full) }}
{{- end }}
{{- else if kindIs "slice" .node }}
{{- range $i, $v := .node }}
{{- include "octoMeshCommunicationOperator.allow-list-key-scan" (dict "node" $v "path" (printf "%s[%d]" $path $i)) }}
{{- end }}
{{- end }}
{{- end }}

{{- define "workload-allow-list.public-registry" -}}
{{- /* AB#10274: prints "true" for a public registry where anyone publishes, bare (no namespace path), with or without
a port, and ttl.sh with any path (anonymous push to every name); prints nothing otherwise. A deny list, so not
exhaustive. Shared by the allow-list checks and NOTES.txt of this chart. */ -}}
{{- $bare := trimSuffix "/" (lower (trim (toString .))) }}
{{- $pubHost := regexReplaceAll ":[0-9]+$" $bare "" }}
{{- $host := regexReplaceAll ":[0-9]+$" (first (splitList "/" $bare)) "" }}
{{- if or (eq $host "ttl.sh") (and (not (contains "/" $bare)) (or (has $pubHost (list "docker.io" "index.docker.io" "registry-1.docker.io" "registry.hub.docker.com" "ghcr.io" "docker.pkg.github.com" "quay.io" "gcr.io" "public.ecr.aws" "registry.gitlab.com" "codeberg.org" "gitea.com")) (hasSuffix ".gcr.io" $pubHost) (hasSuffix ".pkg.dev" $pubHost))) -}}
true
{{- end -}}
{{- end }}

{{- define "workload-allow-list.tenant-image-repository" -}}
{{- /* AB#10774, AB#11745: prints "true" when .repository (trimmed) may be the repository of a clusterSecretTenantImages
entry, nothing otherwise. Either a path below the cluster registry (lower-case components, at least two, a first one
without a dot or port), or <host>[:port]/<such a path> whose host is written in lower case and, normalized (trailing
slash, lower case, Docker Hub aliases to docker.io), equals an entry of .registries (imageRegistries) without a path,
while .operatorRegistry (operator.imageRegistry) is empty: the chart would put a second registry in front. An entry
with a path, a prefix of the host or a longer host never qualifies it. Same rule as the operator
(WorkloadAllowListRegistration.IsValidTenantImage); this chart and the other workload allow-list chart define it with
the same text. */ -}}
{{- $repo := .repository }}
{{- $pathForm := "^[a-z0-9]+([_-][a-z0-9]+)*(/[a-z0-9]+(([._]|__|-+)[a-z0-9]+)*)+$" }}
{{- $aliases := list "index.docker.io" "registry-1.docker.io" "registry.hub.docker.com" }}
{{- if le (len $repo) 255 }}
{{- if regexMatch $pathForm $repo -}}
true
{{- else if and (eq (trim (toString (.operatorRegistry | default ""))) "") (contains "/" $repo) }}
{{- $host := first (splitList "/" $repo) }}
{{- $rest := trimPrefix (printf "%s/" $host) $repo }}
{{- if and (regexMatch "^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?([.][a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*(:[0-9]{1,5})?$" $host) (or (contains "." $host) (contains ":" $host) (eq $host "localhost")) (regexMatch $pathForm $rest) }}
{{- $canonical := ternary "docker.io" $host (has $host $aliases) }}
{{- $found := dict }}
{{- range $r := (.registries | default list) }}
{{- $entry := trimSuffix "/" (lower (trim (toString $r))) }}
{{- if not (contains "/" $entry) }}
{{- if has $entry $aliases }}{{ $entry = "docker.io" }}{{ end }}
{{- if eq $entry $canonical }}{{ $_ := set $found "yes" true }}{{ end }}
{{- end }}
{{- end }}
{{- if hasKey $found "yes" -}}
true
{{- end }}
{{- end }}
{{- end }}
{{- end -}}
{{- end }}

{{- define "octo-mesh-operator.read-guard-take" -}}
{{- /*
A node read limit of the operator (operator.runtimeReadGuardDefaultTake / runtimeReadGuardMaxResultTake) as a
whole number from 1 to 2147483647, else the render fails (a boolean, a list, a fraction, 0, a negative number, text).
Called with (list key value); outputs the integer.
*/ -}}
{{- $key := index . 0 }}
{{- $value := index . 1 }}
{{- $message := printf "operator.%s must be a whole number from 1 to 2147483647, got '%v'" $key $value }}
{{- if or (kindIs "bool" $value) (kindIs "map" $value) (kindIs "slice" $value) (and (kindIs "string" $value) (not (regexMatch "^[1-9][0-9]*$" $value))) }}
{{- fail $message }}
{{- end }}
{{- if and (or (kindIs "float64" $value) (kindIs "float32" $value)) (ne (float64 $value) (floor $value)) }}
{{- fail $message }}
{{- end }}
{{- if or (lt (float64 $value) 1.0) (gt (float64 $value) 2147483647.0) }}
{{- fail $message }}
{{- end }}
{{- $value | int64 }}
{{- end }}

{{- define "octo-mesh-operator.default-write-key-scan" -}}
{{- /*
AB#10093: walks the whole values tree (maps and lists, every depth, also outside operator) and fails the render on
every key that looks like the default writer mode but is not operator.defaultWriteMode - lower-cased, every character
other than a-z and 0-9 removed, containing "defaultwrit". So a value copied from the octo-mesh chart
(dataPermissions.defaultWriteMode at the root), a nested or misspelled key fails instead of leaving every mesh adapter
on the lower bound AuditOnly. The same for "typeroles(s)mod" outside operator.typeRolesMode, and
the same for "readguard" outside the three operator.runtimeReadGuard* values. Called with
(dict "node" .Values "path" ""); renders nothing.
*/ -}}
{{- $path := .path }}
{{- if kindIs "map" .node }}
{{- range $k, $v := .node }}
{{- $seg := ternary (printf "[%q]" $k) $k (contains "." $k) }}
{{- $full := ternary $seg (printf "%s.%s" $path $seg) (eq $path "") }}
{{- $norm := regexReplaceAll "[^a-z0-9]" (lower $k) "" }}
{{- if and (regexMatch "defaultwrit" $norm) (ne $full "operator.defaultWriteMode") }}
{{- fail (printf "%s is not a known value: the default writer mode of the workloads is set only by operator.defaultWriteMode (Off, AuditOnly or Enforce)" $full) }}
{{- end }}
{{- /* AB#10577: the same for the mode of the per-type writer sets */ -}}
{{- if and (regexMatch "typeroles?" $norm) (ne $full "operator.typeRolesMode") }}
{{- fail (printf "%s is not a known value: the mode of the per-type writer sets of the workloads is set only by operator.typeRolesMode (Off, AuditOnly or Enforce)" $full) }}
{{- end }}
{{- /* The same for the node read guard (e.g. runtimeReadGuard.mode copied from the octo-mesh chart) */ -}}
{{- if and (regexMatch "readguard" $norm) (not (has $full (list "operator.runtimeReadGuardMode" "operator.runtimeReadGuardDefaultTake" "operator.runtimeReadGuardMaxResultTake"))) }}
{{- fail (printf "%s is not a known value: the node read guard of the adapters is set only by operator.runtimeReadGuardMode, operator.runtimeReadGuardDefaultTake and operator.runtimeReadGuardMaxResultTake" $full) }}
{{- end }}
{{- /* The same for the MCP server allow-list (e.g. mcpServerAllowList copied from the adapter chart) */ -}}
{{- if and (regexMatch "mcpservers?allow" $norm) (ne $full "operator.mcpServerAllowList") }}
{{- fail (printf "%s is not a known value: the MCP server allow-list of the mesh adapters is set only by operator.mcpServerAllowList" $full) }}
{{- end }}
{{- include "octo-mesh-operator.default-write-key-scan" (dict "node" $v "path" $full) }}
{{- end }}
{{- else if kindIs "slice" .node }}
{{- range $i, $v := .node }}
{{- include "octo-mesh-operator.default-write-key-scan" (dict "node" $v "path" (printf "%s[%d]" $path $i)) }}
{{- end }}
{{- end }}
{{- end }}

{{/*
AB#10485: the ingress controller the workload Ingresses are written for - the explicit operator.ingress.controller, or
derived from operator.ingress.className as the octo-mesh chart does (a class name that contains "traefik", in any
case, means Traefik, any other ingress-nginx). Any other value fails the render. Also with operator.ingress {} or null.
*/}}
{{- define "octoMeshCommunicationOperator.ingressController" -}}
{{- $ingressValues := .Values.operator.ingress | default dict }}
{{- $controller := $ingressValues.controller | default "" | toString | trim | lower }}
{{- if not $controller }}
{{- $controller = ternary "traefik" "nginx" (contains "traefik" ($ingressValues.className | default "" | toString | lower)) }}
{{- end }}
{{- if not (has $controller (list "nginx" "traefik")) }}
{{- fail (printf "operator.ingress.controller %q must be nginx or traefik (or empty to derive it from operator.ingress.className)" (toString $ingressValues.controller)) }}
{{- end }}
{{- $controller }}
{{- end }}

{{/*
AB#10485: the HTTP activator under Traefik (operator.ingress.onDemand), as JSON: {"active":false} or
{"active":true,"service":...,"read":...,"send":...,"body":...}. Active only with controller traefik and
activatorService set; set under ingress-nginx it fails the render (nothing of it would apply there). Every value is
checked with the operator's own rules (Service name an RFC 1035 label, whole seconds, a size such as 300m), because
the values also become CEL literals of the ondemand-ingress guard; a malformed value fails the render.
*/}}
{{- define "octoMeshCommunicationOperator.onDemand" -}}
{{- $ingressValues := .Values.operator.ingress | default dict }}
{{- $onDemand := $ingressValues.onDemand | default dict }}
{{- $service := $onDemand.activatorService | default "" | toString | trim }}
{{- $controller := include "octoMeshCommunicationOperator.ingressController" . }}
{{- if not $service }}
{{- dict "active" false | toJson }}
{{- else }}
{{- if ne $controller "traefik" }}
{{- fail "operator.ingress.onDemand.activatorService is set, but the ingress controller is nginx: the octo-ondemand class exists only under Traefik (AB#10485); with ingress-nginx the activator runs through operator.ingress.annotations. Leave it empty or set operator.ingress.controller traefik." }}
{{- end }}
{{- if not (regexMatch "^[a-z]([-a-z0-9]{0,61}[a-z0-9])?$" $service) }}
{{- fail "operator.ingress.onDemand.activatorService must be a Service name (RFC 1035 label: lower-case letters, digits and '-', starting with a letter, at most 63 characters)" }}
{{- end }}
{{- $read := $onDemand.proxyReadTimeout | default "600" | toString | trim }}
{{- $send := $onDemand.proxySendTimeout | default "600" | toString | trim }}
{{- $body := $onDemand.proxyBodySize | default "300m" | toString | trim }}
{{- if not (regexMatch "^[1-9][0-9]{0,4}$" $read) }}
{{- fail "operator.ingress.onDemand.proxyReadTimeout must be a whole number of seconds (1-99999)" }}
{{- end }}
{{- if not (regexMatch "^[1-9][0-9]{0,4}$" $send) }}
{{- fail "operator.ingress.onDemand.proxySendTimeout must be a whole number of seconds (1-99999)" }}
{{- end }}
{{- if not (regexMatch "^[1-9][0-9]{0,5}[kmg]?$" $body) }}
{{- fail "operator.ingress.onDemand.proxyBodySize must be a size such as 300m (digits, optional k, m or g)" }}
{{- end }}
{{- dict "active" true "service" $service "read" $read "send" $send "body" $body | toJson }}
{{- end }}
{{- end }}
