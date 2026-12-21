{{/*
Expand the name of the chart.
*/}}
{{- define "octo-mesh-app.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "octo-mesh-app.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "octo-mesh-app.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "octo-mesh-app.labels" -}}
helm.sh/chart: {{ include "octo-mesh-app.chart" . }}
{{ include "octo-mesh-app.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "octo-mesh-app.selectorLabels" -}}
app.kubernetes.io/name: {{ include "octo-mesh-app.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "octo-mesh-app.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "octo-mesh-app.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
The secretKeyRef of a secretEnv / secretFiles entry. Only the operator's envelope
{ valueFrom: { secretKeyRef: { name, key } } } is accepted: a plain value would put a secret into the values.
*/}}
{{- define "octo-mesh-app.secretKeyRef" -}}
{{- $entry := index . 1 -}}
{{- if not (and (kindIs "map" $entry) (kindIs "map" $entry.valueFrom) (kindIs "map" $entry.valueFrom.secretKeyRef) $entry.valueFrom.secretKeyRef.name $entry.valueFrom.secretKeyRef.key) -}}
{{- fail (printf "%s must be a secret value override (valueFrom.secretKeyRef from the operator Secret), never a plain value" (index . 0)) -}}
{{- end -}}
{{- toYaml $entry.valueFrom.secretKeyRef -}}
{{- end }}

{{/* Name of the ConfigMap holding the config file and configFiles. */}}
{{- define "octo-mesh-app.configMapName" -}}
{{- printf "%s-config" (include "octo-mesh-app.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/* True when the release has any config file. */}}
{{- define "octo-mesh-app.hasConfig" -}}
{{- if or .Values.configFile.name .Values.configFiles }}true{{ end }}
{{- end }}

{{/* The data of the config ConfigMap: the config file and configFiles, file name: content. */}}
{{- define "octo-mesh-app.configData" -}}
{{- if .Values.configFile.name }}
{{ .Values.configFile.name | quote }}: {{ .Values.configFile.content | default "" | toString | quote }}
{{- end }}
{{- range $name, $content := .Values.configFiles }}
{{ $name | quote }}: {{ $content | toString | quote }}
{{- end }}
{{- end }}

{{/* Name of the hook ConfigMap that carries the new config to the validator Job. */}}
{{- define "octo-mesh-app.validateConfigMapName" -}}
{{- printf "%s-validate" (include "octo-mesh-app.fullname" .) | trunc 63 | trimSuffix "-" }}
{{- end }}
