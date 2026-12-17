{{- define "keycloak.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{- define "keycloak.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name (include "keycloak.name" .) | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}

{{- define "keycloak.labels" -}}
app.kubernetes.io/name: {{ include "keycloak.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{- end }}

{{- define "keycloak.secretName" -}}
{{- if .Values.credentials.create }}
{{- printf "%s-credentials" (include "keycloak.fullname" .) }}
{{- else }}
{{- required "credentials.existingSecret is required when credentials.create=false" .Values.credentials.existingSecret }}
{{- end }}
{{- end }}

{{- define "keycloak.postgresqlName" -}}
{{- printf "%s-postgresql" (include "keycloak.fullname" .) }}
{{- end }}
