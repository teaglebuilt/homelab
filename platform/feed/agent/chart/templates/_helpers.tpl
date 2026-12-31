{{/* Standard labels. Call with (dict "name" <name> "component" <component>). */}}
{{- define "feed-agent.labels" -}}
app.kubernetes.io/name: {{ .name }}
app.kubernetes.io/part-of: feed-agent
{{- with .component }}
app.kubernetes.io/component: {{ . }}
{{- end }}
{{- end -}}
