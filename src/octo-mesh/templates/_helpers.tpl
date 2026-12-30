{{/*
Expand the name of the chart.
*/}}
{{- define "octo-mesh.name" -}}
{{- default .Chart.Name | trunc 63 | trimSuffix "-" | lower }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "octo-mesh.fullname" -}}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}

{{/*
Create a default fully qualified app name of a service
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "octo-mesh.service-fullname" -}}
    {{- if .svc.fullnameOverride }}
        {{- .svc.fullnameOverride | trunc 63 | trimSuffix "-" }}
    {{- else }}
        {{- $name := default .name .svc.nameOverride  }}
        {{- printf "%s-%s" .global.Release.Name $name | trunc 63 | trimSuffix "-" | lower }}
    {{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "octo-mesh.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "octo-mesh.labels" -}}
helm.sh/chart: {{ include "octo-mesh.chart" . }}
{{ include "octo-mesh.selectorLabels" .  }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "octo-mesh.selectorLabels" -}}
app.kubernetes.io/name: {{ include "octo-mesh.name" . }}
app.kubernetes.io/instance: {{ include "octo-mesh.fullname" . }}
{{- end }}


{{/*
Common labels service related
*/}}
{{- define "octo-mesh.service-labels" -}}
{{ include "octo-mesh.service-selectorLabels" (dict "global" .global "name" .name "svc" .svc)  }}
{{- end }}

{{/*
Selector labels service related
*/}}
{{- define "octo-mesh.service-selectorLabels" -}}
{{ include "octo-mesh.selectorLabels" .global }}
app.kubernetes.io/service: {{ include "octo-mesh.service-fullname" (dict "global" .global "name" .name "svc" .svc)  }}
{{- end }}

{{/*
Check if a file exists in the `files` directory. If not, return an error.
*/}}
{{- define "checkFileExists" -}}
{{- if not (index .global.Files .file) -}}
{{- fail (printf "File %s does not exist. Please add the file to the correspondings directory." .file) -}}
{{- end -}}
{{- end -}}

{{/*
Check if a mandadory value exists
*/}}
{{- define "checkMandatoryValue" -}}
{{- if not .value -}}
{{- fail (printf "Value %s does not exist. Please define a corresponding value." .name) -}}
{{- end -}}
{{- end -}}
{{/*
SECRET attribute key ring (AB#5536, concept AB#5528 §3.5, decision 3).

Returns the effective key ring as JSON — read it with
`fromJson (include "octo-mesh.secretEncryption" <root>)`:
  { "keys": {kid: base64Key}, "activeKeyId": "k1", "legacyV1Key": base64Key }

Default (no override map): the existing instance secret
(secrets.communicationInstanceSecretKey) IS key `k1` and the legacy `enc:v1`
key, and `k1` is active. No new required value — a cluster without an
instance secret gets an empty ring and the chart emits nothing.

Rotation override: a non-empty secrets.secretEncryptionKeys REPLACES the
derived ring, so a rotation lists every key that must still decrypt
(k1 = the instance secret again, plus k2) and sets
secrets.secretEncryptionActiveKeyId. LegacyV1Key always stays the instance
secret, because that is the key every existing `enc:v1:` value was written
with — it is dropped only by removing the instance secret itself, once a
sweep has proven no `enc:v1` value remains.

Key ids are restricted to lowercase letters and digits: the id becomes part
of an environment variable name, a Secret key and the `enc:v2:<kid>:`
envelope header, and the env var keeps its case (OCTO_SECRETENCRYPTION__KEYS__k1)
so the configuration key matches the id the engine writes.
*/}}
{{- define "octo-mesh.secretEncryption" -}}
{{- $s := .Values.secrets -}}
{{- $instanceKey := $s.communicationInstanceSecretKey | default "" -}}
{{- $keys := dict -}}
{{- $override := $s.secretEncryptionKeys | default dict -}}
{{- if $override -}}
{{- range $kid, $value := $override -}}
{{- if not (regexMatch "^[a-z0-9]{1,32}$" $kid) -}}
{{- fail (printf "secrets.secretEncryptionKeys: key id '%s' must be 1-32 lowercase letters or digits" $kid) -}}
{{- end -}}
{{- if not $value -}}
{{- fail (printf "secrets.secretEncryptionKeys.%s is empty; remove the entry instead" $kid) -}}
{{- end -}}
{{- if ne (len (b64dec $value)) 32 -}}
{{- fail (printf "secrets.secretEncryptionKeys.%s must be a base64-encoded 32-byte key (openssl rand -base64 32)" $kid) -}}
{{- end -}}
{{- $_ := set $keys $kid $value -}}
{{- end -}}
{{- else if $instanceKey -}}
{{- $_ := set $keys "k1" $instanceKey -}}
{{- end -}}
{{- $active := "" -}}
{{- if $keys -}}
{{- $active = $s.secretEncryptionActiveKeyId | default "k1" -}}
{{- if not (hasKey $keys $active) -}}
{{- fail (printf "secrets.secretEncryptionActiveKeyId '%s' is not a key id of the SECRET key ring (%s)" $active (keys $keys | sortAlpha | join ", ")) -}}
{{- end -}}
{{- end -}}
{{- include "octo-mesh.secretEncryptionRequiredCheck" (dict "required" $s.secretEncryptionRequired "keys" $keys "instanceKey" $instanceKey "path" "secrets" "instanceKeyName" "secrets.communicationInstanceSecretKey") -}}
{{- toJson (dict "keys" $keys "activeKeyId" $active "legacyV1Key" $instanceKey) -}}
{{- end -}}

{{/*
Missing-key guard for the SECRET attribute key ring (AB#5528 phase 3).

Opt-in, off by default: with <path>.secretEncryptionRequired unset or false the
chart renders exactly as before — an empty ring is tolerated (the services start
and only SECRET attribute access fails at runtime), so clusters that never
configured an instance secret keep deploying. A cluster whose Vault entry is
verified sets the flag to true; from then on rendering FAILS instead of silently
rolling out engine hosts without a key ring when
  - the ring is empty (no instance secret and no override map), or
  - the instance secret is set but is not a base64-encoded 32-byte key — this
    also catches an unresolved pipeline macro such as "$(VAULT_instance_secret_key)",
    which Azure DevOps leaves in place when the Vault key does not exist.
Only boolean true / the string "true" enables it, so a --set-string "false" does
not turn the guard on by accident; any other value (e.g. "yes") fails rendering.
The instance secret is trimmed before the length check, like the engine does.
With a rotation override and no instance secret the guard passes although
LegacyV1Key is empty — intended once no enc:v1 value remains.

Call with (dict "required" <flag> "keys" <ring keys> "instanceKey" <value>
"path" "<values path of the flag>" "instanceKeyName" "<values path of the instance secret>").
Emits nothing. Shared shape with octo-helm-pro (octo-mesh-ai/-mcp/-reporting)
and the communication operator chart — keep them in step.
*/}}
{{- define "octo-mesh.secretEncryptionRequiredCheck" -}}
{{- if not (has (toString .required) (list "true" "false" "<nil>" "")) -}}
{{- fail (printf "%s.secretEncryptionRequired must be true or false, got '%v'" .path .required) -}}
{{- end -}}
{{- if eq (toString .required) "true" -}}
{{- if not .keys -}}
{{- fail (printf "%s.secretEncryptionRequired is true but the SECRET key ring is empty: set %s (Vault instance_secret_key, base64 32 bytes) or %s.secretEncryptionKeys" .path .instanceKeyName .path) -}}
{{- end -}}
{{- if and .instanceKey (ne (len (b64dec (trim .instanceKey))) 32) -}}
{{- fail (printf "%s must be a base64-encoded 32-byte key (openssl rand -base64 32) when %s.secretEncryptionRequired is true; a value like $(VAULT_instance_secret_key) means the Vault key is missing for this cluster" .instanceKeyName .path) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
AB#5560 service account name of a service. Empty when the service neither creates nor names an account,
so the pod spec keeps the namespace default and renders as before.
*/}}
{{- define "octo-mesh.service-serviceAccountName" -}}
{{- $sa := .svc.serviceAccount | default dict }}
{{- if $sa.create }}
{{- $sa.name | default (include "octo-mesh.service-fullname" .) }}
{{- else }}
{{- $sa.name | default "" }}
{{- end }}
{{- end }}

{{/*
AB#5560 name of the claim backing services.<svc>.persistence.
*/}}
{{- define "octo-mesh.service-persistenceClaimName" -}}
{{- .svc.persistence.existingClaim | default (printf "%s-data" (include "octo-mesh.service-fullname" .)) }}
{{- end }}

{{/*
AB#5560 effective artifact-store provider of the bot: the explicit value, otherwise FileSystem when the
bot has a PVC, otherwise "" (no OCTO_ARTIFACTSTORAGE__* at all, the bot keeps its built-in defaults).
*/}}
{{- define "octo-mesh.bot-artifactProvider" -}}
{{- $store := .svc.artifactStorage | default dict }}
{{- $persistence := .svc.persistence | default dict }}
{{- if $store.provider }}
{{- $store.provider }}
{{- else if $persistence.enabled }}
{{- "FileSystem" }}
{{- end }}
{{- end }}

{{/*
AB#9319 bot index upgrade env: services.bot.indexUpgrade.* -> OCTO_INDEXUPGRADE__* (section IndexUpgrade of
octo-bot-services, AB#9118). Each variable is rendered only when its value is set (not null); an unset value leaves
the service's code default (Window schedule, window off). Included only by the bot block of _env.tpl; the values are
validated once per render by "octo-mesh.bot-index-upgrade-validate", so this only renders.
*/}}
{{- define "octo-mesh.bot-index-upgrade-env" -}}
{{- $iu := .svc.indexUpgrade | default dict }}
{{- $window := $iu.window | default dict }}
{{- if not (kindIs "invalid" $iu.schedule) }}
- name: OCTO_INDEXUPGRADE__SCHEDULE
  value: {{ $iu.schedule | quote }}
{{- end }}
{{- if not (kindIs "invalid" $window.enabled) }}
- name: OCTO_INDEXUPGRADE__WINDOW__ENABLED
  value: {{ $window.enabled | toString | quote }}
{{- end }}
{{- if not (kindIs "invalid" $window.cron) }}
- name: OCTO_INDEXUPGRADE__WINDOW__CRON
  value: {{ $window.cron | quote }}
{{- end }}
{{- if not (kindIs "invalid" $window.maxDuration) }}
- name: OCTO_INDEXUPGRADE__WINDOW__MAXDURATION
  value: {{ $window.maxDuration | quote }}
{{- end }}
{{- /* AB#11695: 0 is the emergency stop, so test for null, never for empty; int64 because a values file delivers a float64 */}}
{{- if not (kindIs "invalid" $iu.maxConcurrent) }}
- name: OCTO_INDEXUPGRADE__MAXCONCURRENT
  value: {{ $iu.maxConcurrent | int64 | quote }}
{{- end }}
{{- end }}

{{/*
AB#9319: validates services.bot.indexUpgrade once per render, also when bot is not deployed (deploy: false), like
AB#9027/AB#9295. A set value the service could not use fails the render with the key in the message; so do a
misspelled key (a key under services.bot containing "indexupgrade" in any casing that is not exactly indexUpgrade, or
an unknown key under indexUpgrade or indexUpgrade.window), indexUpgrade or window that is not a map, and indexUpgrade
on any other service, where it would be ignored silently. AB#11695: indexUpgrade at the values root or as a sibling of
bot, and maxConcurrent at the values root or directly under bot, fail too (any casing, also of bot), so that an emergency
stop one level off is not ignored silently. Called from deployment.yaml with the chart root; renders nothing.
*/}}
{{- define "octo-mesh.bot-index-upgrade-validate" -}}
{{- $misplaced := "%s is not a known value: the index upgrade is set at services.bot.indexUpgrade (schedule, window, maxConcurrent)" }}
{{- range $k, $v := .Values }}
{{- if and (has (lower $k) (list "indexupgrade" "maxconcurrent")) (not (kindIs "invalid" $v)) }}
{{- fail (printf $misplaced $k) }}
{{- end }}
{{- end }}
{{- range $name, $svc := .Values.services }}
{{- if and (eq (lower $name) "indexupgrade") (not (kindIs "invalid" $svc)) }}
{{- fail (printf $misplaced (printf "services.%s" $name)) }}
{{- end }}
{{- range $k, $v := ($svc | default dict) }}
{{- if contains "indexupgrade" (lower $k) }}
{{- if ne $name "bot" }}
{{- if not (kindIs "invalid" $v) }}
{{- fail (printf "services.%s.%s is not supported: only services.bot runs the index upgrade (services.bot.indexUpgrade)" $name $k) }}
{{- end }}
{{- else if ne $k "indexUpgrade" }}
{{- fail (printf "services.bot.%s is not a known value: did you mean services.bot.indexUpgrade?" $k) }}
{{- end }}
{{- else if and (eq (lower $name) "bot") (eq (lower $k) "maxconcurrent") (not (kindIs "invalid" $v)) }}
{{- fail (printf $misplaced (printf "services.%s.%s" $name $k)) }}
{{- end }}
{{- end }}
{{- end }}
{{- $iu := .Values.services.bot.indexUpgrade }}
{{- if not (kindIs "invalid" $iu) }}
{{- if not (kindIs "map" $iu) }}
{{- fail (printf "services.bot.indexUpgrade must be a map (schedule, window, maxConcurrent), got '%v'" $iu) }}
{{- end }}
{{- range $k, $_ := $iu }}
{{- if not (has $k (list "schedule" "window" "maxConcurrent")) }}
{{- fail (printf "services.bot.indexUpgrade.%s is not a known value (schedule, window, maxConcurrent)" $k) }}
{{- end }}
{{- end }}
{{- $schedule := $iu.schedule }}
{{- if and (not (kindIs "invalid" $schedule)) (not (and (kindIs "string" $schedule) (has $schedule (list "Immediate" "Window")))) }}
{{- fail (printf "services.bot.indexUpgrade.schedule must be Immediate or Window, got '%v'" $schedule) }}
{{- end }}
{{- $maxConcurrent := $iu.maxConcurrent }}
{{- if not (kindIs "invalid" $maxConcurrent) }}
{{- /* AB#11695: a number (float64 from a values file, int64 from --set), whole, within the int of the service. Text is
   refused, also "0": float64 and int64 turn text into 0, which would switch the upgrade off, so the kind decides */}}
{{- $isNumber := or (kindIs "float64" $maxConcurrent) (kindIs "int64" $maxConcurrent) (kindIs "int" $maxConcurrent) }}
{{- $number := float64 $maxConcurrent }}
{{- if or (not $isNumber) (ne $number (floor $number)) (lt $number 0.0) (gt $number 2147483647.0) }}
{{- fail (printf "services.bot.indexUpgrade.maxConcurrent must be a whole number from 0 to 2147483647 (not quoted), got '%v'" $maxConcurrent) }}
{{- end }}
{{- end }}
{{- $window := $iu.window }}
{{- if not (kindIs "invalid" $window) }}
{{- if not (kindIs "map" $window) }}
{{- fail (printf "services.bot.indexUpgrade.window must be a map (enabled, cron, maxDuration), got '%v'" $window) }}
{{- end }}
{{- range $k, $_ := $window }}
{{- if not (has $k (list "enabled" "cron" "maxDuration")) }}
{{- fail (printf "services.bot.indexUpgrade.window.%s is not a known value (enabled, cron, maxDuration)" $k) }}
{{- end }}
{{- end }}
{{- if and (not (kindIs "invalid" $window.enabled)) (not (kindIs "bool" $window.enabled)) }}
{{- fail (printf "services.bot.indexUpgrade.window.enabled must be true or false, got '%v'" $window.enabled) }}
{{- end }}
{{- $cron := $window.cron }}
{{- if and (not (kindIs "invalid" $cron)) (not (and (kindIs "string" $cron) (ne (trim $cron) ""))) }}
{{- fail (printf "services.bot.indexUpgrade.window.cron must be a non-empty cron expression, got '%v'" $cron) }}
{{- end }}
{{- $maxDuration := $window.maxDuration }}
{{- if not (kindIs "invalid" $maxDuration) }}
{{- /* .NET TimeSpan "[d.]hh:mm[:ss[.fffffff]]", e.g. 04:00:00 or 1.00:00:00, longer than zero; at most 7 day
   digits, so the value stays below TimeSpan.MaxValue (about 10675199 days) and binding cannot overflow */}}
{{- if not (and (kindIs "string" $maxDuration) (regexMatch `^([0-9]{1,7}\.)?([01]?[0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9](\.[0-9]{1,7})?)?$` $maxDuration) (regexMatch `[1-9]` $maxDuration)) }}
{{- fail (printf "services.bot.indexUpgrade.window.maxDuration must be a .NET TimeSpan longer than zero with at most 7 day digits such as \"04:00:00\", got '%v'" $maxDuration) }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}

{{/*
AB#10868: fixup scripts switch of the bot (Bot:FixupScripts:Enabled). Always rendered on the bot container, "false" unless
services.bot.fixupScripts.enabled is the YAML boolean true. A fixup script runs with the bot's MongoDB admin account, so the
chart default stays off; switch a cluster on only with the developer's go for that cluster. Checked by
octo-mesh.bot-fixup-scripts-check.
*/}}
{{- define "octo-mesh.bot-fixup-scripts-env" -}}
{{- $fs := .svc.fixupScripts | default dict }}
- name: OCTO_BOT__FIXUPSCRIPTS__ENABLED
  value: {{ ternary "true" "false" (and (kindIs "bool" $fs.enabled) $fs.enabled) | quote }}
{{- end }}

{{/*
AB#10868: checks services.bot.fixupScripts once per render, also when bot is not deployed (deploy: false). Fails the
render on: fixupScripts that is not a map, a key under it other than enabled, enabled that is not a YAML boolean (a quoted
"true" too), and a key that looks like the switch (lower-cased, only a-z kept, containing "fixupscript") under services or
at the root other than exactly services.bot.fixupScripts - such a value would be ignored and leave the switch off without
notice. Called from deployment.yaml with the chart root; renders nothing.
*/}}
{{- define "octo-mesh.bot-fixup-scripts-check" -}}
{{- range $k, $v := .Values }}
{{- if contains "fixupscript" (regexReplaceAll "[^a-z]" (lower $k) "") }}
{{- fail (printf "%s is not supported: the fixup scripts switch is services.bot.fixupScripts.enabled" $k) }}
{{- end }}
{{- end }}
{{- range $name, $svc := .Values.services }}
{{- if kindIs "map" $svc }}
{{- range $k, $v := $svc }}
{{- if contains "fixupscript" (regexReplaceAll "[^a-z]" (lower $k) "") }}
{{- if ne $name "bot" }}
{{- fail (printf "services.%s.%s is not supported: only services.bot runs fixup scripts (services.bot.fixupScripts.enabled)" $name $k) }}
{{- else if ne $k "fixupScripts" }}
{{- fail (printf "services.bot.%s is not a known value: did you mean services.bot.fixupScripts?" $k) }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- $fs := (.Values.services.bot | default dict).fixupScripts }}
{{- if not (kindIs "invalid" $fs) }}
{{- if not (kindIs "map" $fs) }}
{{- fail (printf "services.bot.fixupScripts must be a map with the key enabled, got '%v'" $fs) }}
{{- end }}
{{- range $k, $_ := $fs }}
{{- if ne $k "enabled" }}
{{- fail (printf "services.bot.fixupScripts.%s is not a known value (enabled)" $k) }}
{{- end }}
{{- end }}
{{- if and (not (kindIs "invalid" $fs.enabled)) (not (kindIs "bool" $fs.enabled)) }}
{{- fail (printf "services.bot.fixupScripts.enabled must be true or false (a YAML boolean), got '%v'" $fs.enabled) }}
{{- end }}
{{- end }}
{{- end }}

{{/*
AB#11302: backups of blueprint updates of the asset repository (BlueprintSnapshots:Enabled). Rendered only when
services.assetRepository.blueprintSnapshots.enabled is set; unset or null renders nothing and the service keeps its own
default (off). Checked by octo-mesh.blueprint-snapshots-check.
*/}}
{{- define "octo-mesh.blueprint-snapshots-env" -}}
{{- $bs := .svc.blueprintSnapshots | default dict }}
{{- if kindIs "bool" $bs.enabled }}
- name: OCTO_BLUEPRINTSNAPSHOTS__ENABLED
  value: {{ $bs.enabled | quote }}
{{- end }}
{{- end }}

{{/*
AB#11302: checks services.assetRepository.blueprintSnapshots once per render, also when the asset repository is not
deployed (deploy: false). Fails the render on: blueprintSnapshots that is not a map, a key under it other than enabled,
enabled that is not a YAML boolean (a quoted "true" too), and a key that looks like the switch (lower-cased, only a-z kept,
containing "blueprintsnapshot") at the root, under services or under a service other than exactly
services.assetRepository.blueprintSnapshots - such a value would be ignored without notice. Called from deployment.yaml
with the chart root; renders nothing.
*/}}
{{- define "octo-mesh.blueprint-snapshots-check" -}}
{{- $hint := "is not supported: the backups of blueprint updates are switched at services.assetRepository.blueprintSnapshots.enabled" }}
{{- range $k, $_ := .Values }}
{{- if contains "blueprintsnapshot" (regexReplaceAll "[^a-z]" (lower $k) "") }}
{{- fail (printf "%s %s" $k $hint) }}
{{- end }}
{{- end }}
{{- range $name, $svc := .Values.services }}
{{- if contains "blueprintsnapshot" (regexReplaceAll "[^a-z]" (lower $name) "") }}
{{- fail (printf "services.%s %s" $name $hint) }}
{{- end }}
{{- if kindIs "map" $svc }}
{{- range $k, $_ := $svc }}
{{- if and (contains "blueprintsnapshot" (regexReplaceAll "[^a-z]" (lower $k) "")) (not (and (eq $name "assetRepository") (eq $k "blueprintSnapshots"))) }}
{{- fail (printf "services.%s.%s %s" $name $k $hint) }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- $bs := (.Values.services.assetRepository | default dict).blueprintSnapshots }}
{{- if not (kindIs "invalid" $bs) }}
{{- if not (kindIs "map" $bs) }}
{{- fail (printf "services.assetRepository.blueprintSnapshots must be a map with the key enabled, got '%v'" $bs) }}
{{- end }}
{{- range $k, $_ := $bs }}
{{- if ne $k "enabled" }}
{{- fail (printf "services.assetRepository.blueprintSnapshots.%s is not a known value (enabled)" $k) }}
{{- end }}
{{- end }}
{{- if and (not (kindIs "invalid" $bs.enabled)) (not (kindIs "bool" $bs.enabled)) }}
{{- fail (printf "services.assetRepository.blueprintSnapshots.enabled must be true or false (a YAML boolean), got '%v'" $bs.enabled) }}
{{- end }}
{{- end }}
{{- end }}

{{/*
AB#5560 bot storage env: pre-sweep backup path on the PVC and OCTO_ARTIFACTSTORAGE__* (config section
ArtifactStorage, octo-common-services AB#5561). Credentials only as secretKeyRef into an existing Secret.
Renders nothing with the defaults.
*/}}
{{- define "octo-mesh.bot-storage-env" -}}
{{- $svc := .svc }}
{{- $persistence := $svc.persistence | default dict }}
{{- $store := $svc.artifactStorage | default dict }}
{{- $provider := include "octo-mesh.bot-artifactProvider" . }}
{{- if $persistence.enabled }}
- name: OCTO_BOT__SECRETSWEEP__BACKUPSTORAGEPATH
  value: {{ printf "%s/secret-backups" (trimSuffix "/" $persistence.mountPath) | quote }}
{{- end }}
{{- if $provider }}
- name: OCTO_ARTIFACTSTORAGE__PROVIDER
  value: {{ $provider | quote }}
- name: OCTO_ARTIFACTSTORAGE__INSTANCEPREFIX
  value: {{ $store.instancePrefix | default .global.Release.Name | quote }}
{{- if eq $provider "FileSystem" }}
{{- $fs := $store.fileSystem | default dict }}
{{- if and (not $fs.rootPath) (not $persistence.enabled) }}
{{- fail "services.bot.artifactStorage.provider=FileSystem needs services.bot.persistence.enabled=true or services.bot.artifactStorage.fileSystem.rootPath (on a volume you mount via pod.volumes)." }}
{{- end }}
- name: OCTO_ARTIFACTSTORAGE__FILESYSTEM__ROOTPATH
  value: {{ $fs.rootPath | default (printf "%s/artifacts" (trimSuffix "/" $persistence.mountPath)) | quote }}
{{- else if eq $provider "S3" }}
{{- $s3 := $store.s3 | default dict }}
{{- include "checkMandatoryValue" (dict "name" "services.bot.artifactStorage.s3.bucket" "value" $s3.bucket) }}
{{- with $s3.serviceUrl }}
- name: OCTO_ARTIFACTSTORAGE__S3__SERVICEURL
  value: {{ . | quote }}
{{- end }}
{{- with $s3.crateDbServiceUrl }}
- name: OCTO_ARTIFACTSTORAGE__S3__CRATEDBSERVICEURL
  value: {{ . | quote }}
{{- end }}
{{- with $s3.region }}
- name: OCTO_ARTIFACTSTORAGE__S3__REGION
  value: {{ . | quote }}
{{- end }}
- name: OCTO_ARTIFACTSTORAGE__S3__BUCKET
  value: {{ $s3.bucket | quote }}
- name: OCTO_ARTIFACTSTORAGE__S3__FORCEPATHSTYLE
  value: {{ $s3.forcePathStyle | default false | quote }}
{{- with $s3.serverSideEncryption }}
- name: OCTO_ARTIFACTSTORAGE__S3__SERVERSIDEENCRYPTION
  value: {{ . | quote }}
{{- end }}
{{- if $s3.existingSecret }}
- name: OCTO_ARTIFACTSTORAGE__S3__ACCESSKEYID
  valueFrom:
    secretKeyRef:
      name: {{ $s3.existingSecret | quote }}
      key: {{ $s3.accessKeyIdKey | default "accessKeyId" | quote }}
- name: OCTO_ARTIFACTSTORAGE__S3__SECRETACCESSKEY
  valueFrom:
    secretKeyRef:
      name: {{ $s3.existingSecret | quote }}
      key: {{ $s3.secretAccessKeyKey | default "secretAccessKey" | quote }}
{{- end }}
{{- else if eq $provider "AzureBlob" }}
{{- $az := $store.azureBlob | default dict }}
{{- include "checkMandatoryValue" (dict "name" "services.bot.artifactStorage.azureBlob.container" "value" $az.container) }}
{{- if and $az.connectionStringKey $az.accountKeyKey }}
{{- fail "services.bot.artifactStorage.azureBlob: set either connectionStringKey or accountKeyKey, not both." }}
{{- end }}
{{- if and (or $az.connectionStringKey $az.accountKeyKey) (not $az.existingSecret) }}
{{- fail "services.bot.artifactStorage.azureBlob.connectionStringKey/accountKeyKey need azureBlob.existingSecret." }}
{{- end }}
{{- if and $az.existingSecret (not (or $az.connectionStringKey $az.accountKeyKey)) }}
{{- fail "services.bot.artifactStorage.azureBlob.existingSecret needs connectionStringKey or accountKeyKey." }}
{{- end }}
{{- if not (or $az.useManagedIdentity $az.existingSecret) }}
{{- fail "services.bot.artifactStorage.azureBlob needs useManagedIdentity=true or existingSecret with connectionStringKey/accountKeyKey." }}
{{- end }}
{{- if and (or $az.useManagedIdentity $az.accountKeyKey) (not $az.accountUrl) }}
{{- fail "services.bot.artifactStorage.azureBlob.accountUrl is required with useManagedIdentity or accountKeyKey." }}
{{- end }}
{{- if and $az.useManagedIdentity (not (include "octo-mesh.service-serviceAccountName" .)) }}
{{- fail "services.bot.artifactStorage.azureBlob.useManagedIdentity needs services.bot.serviceAccount.create=true or serviceAccount.name (federated with the workload identity)." }}
{{- end }}
{{- with $az.accountUrl }}
- name: OCTO_ARTIFACTSTORAGE__AZUREBLOB__ACCOUNTURL
  value: {{ . | quote }}
{{- end }}
- name: OCTO_ARTIFACTSTORAGE__AZUREBLOB__CONTAINER
  value: {{ $az.container | quote }}
- name: OCTO_ARTIFACTSTORAGE__AZUREBLOB__USEMANAGEDIDENTITY
  value: {{ $az.useManagedIdentity | default false | quote }}
{{- if $az.connectionStringKey }}
- name: OCTO_ARTIFACTSTORAGE__AZUREBLOB__CONNECTIONSTRING
  valueFrom:
    secretKeyRef:
      name: {{ $az.existingSecret | quote }}
      key: {{ $az.connectionStringKey | quote }}
{{- else if $az.accountKeyKey }}
- name: OCTO_ARTIFACTSTORAGE__AZUREBLOB__ACCOUNTKEY
  valueFrom:
    secretKeyRef:
      name: {{ $az.existingSecret | quote }}
      key: {{ $az.accountKeyKey | quote }}
{{- end }}
{{- else }}
{{- fail (printf "services.bot.artifactStorage.provider must be FileSystem, S3 or AzureBlob (got %q)." $provider) }}
{{- end }}
{{- end }}
{{- end }}

{{/*
CK method idempotency fingerprint key (AB#8280). Returns the key id ("" = not configured) and fails the
render when only one half is set or a half is malformed. The messages name the value, never its content.
Id: services.assetRepository.methods.idempotency.fingerprint.currentId (1-64 chars A-Za-z0-9._-).
Secret: secrets.methodsFingerprintCurrentSecret (base64 of >= 32 bytes, matches the service's own check).
*/}}
{{- define "octo-mesh.methodsFingerprint" -}}
{{- $id := dig "methods" "idempotency" "fingerprint" "currentId" "" .Values.services.assetRepository | default "" -}}
{{- $secret := .Values.secrets.methodsFingerprintCurrentSecret | default "" -}}
{{- if and $id (not $secret) -}}
{{- fail "services.assetRepository.methods.idempotency.fingerprint.currentId is set but secrets.methodsFingerprintCurrentSecret is empty; set both or none" -}}
{{- end -}}
{{- if and $secret (not $id) -}}
{{- fail "secrets.methodsFingerprintCurrentSecret is set but services.assetRepository.methods.idempotency.fingerprint.currentId is empty; set both or none" -}}
{{- end -}}
{{- if $id -}}
{{- if not (regexMatch "^[A-Za-z0-9._-]{1,64}$" $id) -}}
{{- fail "services.assetRepository.methods.idempotency.fingerprint.currentId must be 1-64 characters of A-Za-z0-9._-" -}}
{{- end -}}
{{- if not (and (regexMatch "^[A-Za-z0-9+/]+={0,2}$" $secret) (eq (b64enc (b64dec $secret)) $secret) (ge (len (b64dec $secret)) 32)) -}}
{{- fail "secrets.methodsFingerprintCurrentSecret must be base64 of at least 32 random bytes (openssl rand -base64 32)" -}}
{{- end -}}
{{- $id -}}
{{- end -}}
{{- end -}}
