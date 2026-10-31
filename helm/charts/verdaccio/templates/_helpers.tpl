{{- define "verdaccio.labels" -}}
app.kubernetes.io/name: verdaccio
app.kubernetes.io/instance: verdaccio
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | quote }}
{{- end }}

{{- define "verdaccio.selectorLabels" -}}
app.kubernetes.io/name: verdaccio
{{- end }}

{{- define "verdaccio.image" -}}
{{ printf "%s:%s@%s" .Values.image.repository .Values.image.tag .Values.image.digest }}
{{- end }}

{{- define "verdaccio.waitS3Image" -}}
{{ printf "%s:%s@%s" .Values.waitS3.image.repository .Values.waitS3.image.tag .Values.waitS3.image.digest }}
{{- end }}

{{- define "verdaccio.securityContext" -}}
allowPrivilegeEscalation: false
capabilities:
  drop:
    - ALL
readOnlyRootFilesystem: true
runAsNonRoot: true
runAsUser: 10001
seccompProfile:
  type: RuntimeDefault
{{- end }}
