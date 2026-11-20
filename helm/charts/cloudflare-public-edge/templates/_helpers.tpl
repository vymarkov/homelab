{{/* Fail loudly instead of creating a half-configured tunnel. */}}
{{- define "edge.enabled" -}}
{{- if eq (toString .Values.global.cloudflarePublicEnabled) "true" -}}
{{- if not .Values.global.publicDomain -}}
{{- fail "global.publicDomain is required when cloudflarePublicEnabled is true" -}}
{{- end -}}
{{- if not .Values.global.cloudflareAccountId -}}
{{- fail "global.cloudflareAccountId is required when cloudflarePublicEnabled is true" -}}
{{- end -}}
true
{{- end -}}
{{- end -}}
