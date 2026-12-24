{{/* Keys of .Values.clients to render, from global.pocketIdClients. */}}
{{- define "pic.enabled" -}}
{{- $out := list -}}
{{- range splitList "," (toString (default "" .Values.global.pocketIdClients)) -}}
{{- if trim . }}{{ $out = append $out (trim .) }}{{ end -}}
{{- end -}}
{{- $out | toJson -}}
{{- end -}}

{{/* https://<host><tsSuffix>.<baseDomain>; fails when the cluster parameters are empty. */}}
{{- define "pic.url" -}}
{{- if not .root.Values.global.baseDomain -}}{{- fail "global.baseDomain is required when clients are enabled" -}}{{- end -}}
{{- printf "https://%s%s.%s" .host .root.Values.global.tsSuffix .root.Values.global.baseDomain -}}
{{- end -}}
