{{- define "garage.labels" -}}
app.kubernetes.io/name: garage
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | quote }}
{{- end }}

{{- define "garage.selectorLabels" -}}
app.kubernetes.io/name: garage
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "garage.image" -}}
{{ printf "%s:%s@%s" .Values.image.repository .Values.image.tag .Values.image.digest }}
{{- end }}

{{- define "garage.bucketJobImage" -}}
{{- if .Values.bucketJob.image.digest -}}
{{ printf "%s:%s@%s" .Values.bucketJob.image.repository .Values.bucketJob.image.tag .Values.bucketJob.image.digest }}
{{- else -}}
{{ printf "%s:%s" .Values.bucketJob.image.repository .Values.bucketJob.image.tag }}
{{- end -}}
{{- end }}
