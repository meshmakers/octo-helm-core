{{- /*
AB#11825: optional Deployment progress deadline. Called with (dict "key" "<values path>" "value" <value>).
Renders nothing when the value is unset or null (Kubernetes then keeps its default of 600 s), otherwise the
whole number of seconds. Anything else fails the render: a string, a fraction, 0, a negative number or more than
3600 s (a rollout that needs more than an hour is a fault, not a slow start).
*/}}
{{- define "octo-mesh.progressDeadlineSeconds" -}}
{{- $v := .value -}}
{{- if not (kindIs "invalid" $v) -}}
{{- $ok := false -}}
{{- if or (kindIs "int" $v) (kindIs "int64" $v) -}}
{{- $ok = true -}}
{{- else if kindIs "float64" $v -}}
{{- $ok = eq (float64 (int64 $v)) $v -}}
{{- end -}}
{{- if or (not $ok) (lt (int64 $v) 1) (gt (int64 $v) 3600) -}}
{{- fail (printf "%s must be a whole number of seconds from 1 to 3600, got '%v'" .key $v) -}}
{{- end -}}
{{- int64 $v -}}
{{- end -}}
{{- end -}}
