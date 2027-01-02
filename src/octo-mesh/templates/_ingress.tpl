{{/*
AB#10485: which ingress controller the Ingress objects of this chart are written for.
ingress.controller wins when set (nginx or traefik); empty derives it from ingress.className: a class name that
contains "traefik" (traefik, traefik-canary, ...) means Traefik, everything else (nginx, empty) means ingress-nginx.
*/}}
{{- define "octo-mesh.ingress-controller" -}}
{{- $controller := .Values.ingress.controller | default "" | toString | trim | lower -}}
{{- if not $controller -}}
{{- $controller = ternary "traefik" "nginx" (contains "traefik" (.Values.ingress.className | default "" | toString | lower)) -}}
{{- end -}}
{{- if not (has $controller (list "nginx" "traefik")) -}}
{{- fail (printf "ingress.controller %q must be nginx or traefik (or empty to derive it from ingress.className)" (toString .Values.ingress.controller)) -}}
{{- end -}}
{{- $controller -}}
{{- end -}}

{{/*
AB#7265: the validated exact-match CORS allowlist (scheme://host[:port], no path, no wildcard), as a JSON list.
Shared by both controllers so a value that cannot inject nginx config cannot inject a Traefik rule either.
*/}}
{{- define "octo-mesh.ingress-cors-origins" -}}
{{- $origins := list -}}
{{- range ((.Values.ingress.cors | default dict).allowedOrigins | default list) -}}
{{- if not (regexMatch "^https?://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?$" (toString .)) -}}
{{- fail (printf "ingress.cors.allowedOrigins entry %q must be an exact origin (scheme://host[:port], no path, no wildcard)" (toString .)) -}}
{{- end -}}
{{- $origins = append $origins (toString .) -}}
{{- end -}}
{{- toJson $origins -}}
{{- end -}}

{{/*
AB#10485: an nginx size ("110m", "512k", "1g", "1024", "0") in bytes, for Traefik's buffering middleware.
Units as nginx reads them: none = bytes, k = KiB, m = MiB, g = GiB (either case). Anything else fails the render.
*/}}
{{- define "octo-mesh.ingress-size-bytes" -}}
{{- $size := toString . | trim -}}
{{- if not (regexMatch "^[0-9]{1,9}[kKmMgG]?$" $size) -}}
{{- fail (printf "ingress body size %q must be a number with an optional unit k, m or g (nginx size syntax, e.g. 110m)" $size) -}}
{{- end -}}
{{- $number := regexFind "^[0-9]+" $size -}}
{{- $unit := lower (trimPrefix $number $size) -}}
{{- $factor := index (dict "" 1 "k" 1024 "m" 1048576 "g" 1073741824) $unit -}}
{{- mul (atoi $number) $factor -}}
{{- end -}}

{{/* The host of every deployed service, as the Ingress rules write it (publicUri without scheme and trailing /). */}}
{{- define "octo-mesh.ingress-hosts" -}}
{{- $hosts := list -}}
{{- range .Values.services -}}
{{- if .deploy -}}
{{- $hosts = append $hosts (.publicUri | replace "https://" "" | trimSuffix "/") -}}
{{- end -}}
{{- end -}}
{{- toJson $hosts -}}
{{- end -}}

{{/*
AB#10485: the request body limit of the Traefik variant in bytes (0 = no limit). An explicit
nginx.ingress.kubernetes.io/proxy-body-size in ingress.annotations wins over ingress.proxyBodySize, as it does
for ingress-nginx, so a cluster overlay written for nginx keeps its limit after the switch.
*/}}
{{- define "octo-mesh.ingress-body-bytes" -}}
{{- $size := index (.Values.ingress.annotations | default dict) "nginx.ingress.kubernetes.io/proxy-body-size" | default .Values.ingress.proxyBodySize | default "" | toString | trim -}}
{{- if $size -}}{{- include "octo-mesh.ingress-size-bytes" $size -}}{{- else -}}0{{- end -}}
{{- end -}}

{{/*
AB#10485: memRequestBodyBytes of the Traefik body-size Middleware, from ingress.traefik.memRequestBodySize (nginx size
syntax, default 1m). Traefik keeps a request body up to this size in memory and spools the rest to a temporary file, so
the memory an upload takes at the edge stays bounded whatever maxRequestBodyBytes allows. An absent, null or empty value
means 1m, so the bound is never dropped by omission; 0, more than 64m, a fraction, a size nginx would not read and a
non-map ingress.traefik fail the render. The template renders at most maxRequestBodyBytes (a spool larger than the
limit means nothing).
*/}}
{{- define "octo-mesh.ingress-traefik-mem-request-bytes" -}}
{{- $cfg := .Values.ingress.traefik -}}
{{- if kindIs "invalid" $cfg }}{{ $cfg = dict }}{{ end -}}
{{- if not (kindIs "map" $cfg) -}}
{{- fail (printf "ingress.traefik must be a map, not %s (AB#10485)" (kindOf $cfg)) -}}
{{- end -}}
{{- $v := index $cfg "memRequestBodySize" -}}
{{- if kindIs "invalid" $v }}{{ $v = "1m" }}{{ end -}}
{{- if or (kindIs "float64" $v) (kindIs "int64" $v) (kindIs "int" $v) -}}
{{- $i := int64 $v -}}
{{- if ne (float64 $i) (float64 $v) -}}
{{- fail (printf "ingress.traefik.memRequestBodySize %v must be a whole number of bytes or a size such as 1m (AB#10485)" $v) -}}
{{- end -}}
{{- $v = printf "%d" $i -}}
{{- end -}}
{{- $s := toString $v | trim -}}
{{- if eq $s "" }}{{ $s = "1m" }}{{ end -}}
{{- if not (regexMatch "^[0-9]{1,9}[kKmMgG]?$" $s) -}}
{{- fail (printf "ingress.traefik.memRequestBodySize %q must be a number with an optional unit k, m or g (nginx size syntax, e.g. 1m) (AB#10485)" $s) -}}
{{- end -}}
{{- $n := include "octo-mesh.ingress-size-bytes" $s | atoi -}}
{{- if le $n 0 -}}
{{- fail (printf "ingress.traefik.memRequestBodySize %q must be more than 0 bytes (AB#10485)" $s) -}}
{{- end -}}
{{- /* Tyr AB#10485: a huge value would lift the memory bound in effect, so 64m is the ceiling. */ -}}
{{- if gt $n 67108864 -}}
{{- fail (printf "ingress.traefik.memRequestBodySize %q must be at most 64m: larger request bodies are spooled to disk, not held in memory (AB#10485)" $s) -}}
{{- end -}}
{{- $n -}}
{{- end -}}

{{- /*
  AB#10485: the Traefik router annotations of the Ingress (traefik.ingress.kubernetes.io/router.*), keyed by the
  lower-cased annotation key, as JSON. Traefik matches the part of the key after the annotation prefix
  case-insensitively (router.EntryPoints, Router.Middlewares, Router.TLS, router.TLS.certResolver), so every
  router.* key the chart reads goes through this helper. The whole key is lower-cased, also the prefix (which Traefik
  matches exactly): a mixed-case prefix only restricts or guards the CORS copies more, it never opens one. Keys that
  differ only in case are joined with "," in key order (entry points and middlewares then name all of them; for TLS
  any true value counts).
*/}}
{{- define "octo-mesh.traefik-router-annotations" -}}
{{- $out := dict -}}
{{- range $key, $value := (. | default dict) -}}
{{- $lowerKey := toString $key | lower -}}
{{- if hasPrefix "traefik.ingress.kubernetes.io/router." $lowerKey -}}
{{- $text := toString $value | trim -}}
{{- $prev := index $out $lowerKey | default "" -}}
{{- if and $prev $text -}}
{{- $_ := set $out $lowerKey (printf "%s,%s" $prev $text) -}}
{{- else if $text -}}
{{- $_ := set $out $lowerKey $text -}}
{{- else if not (hasKey $out $lowerKey) -}}
{{- $_ := set $out $lowerKey "" -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- toJson $out -}}
{{- end -}}
