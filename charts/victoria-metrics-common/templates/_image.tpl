{{/*
Victoria Metrics Image
*/}}
{{- define "vm.image" -}}
  {{- $image := (fromYaml (include "vm.internal.image" .)).image | default dict -}}
  {{- $tag := include "vm.image.tag" . -}}
  {{- if empty $image.repository -}}
    {{- fail "cannot create image without `.repository` defined" -}}
  {{- end -}}
  {{- $result := tpl (printf "%s:%s" $image.repository $tag) . -}}
  {{- with $image.registry | default "" -}}
    {{- $result = (printf "%s/%s" . $result) -}}
  {{- end -}}
  {{- $result -}}
{{- end -}}

{{- define "vm.image.tag" -}}
  {{- $Chart := (.helm).Chart | default .Chart -}}
  {{- $image := (fromYaml (include "vm.internal.image" .)).image | default dict -}}
  {{- $tag := $image.tag -}}
  {{- if empty $tag }}
    {{- $tag = .appVersion | default $Chart.AppVersion -}}
    {{- $variant := $image.variant }}
    {{- if eq (include "vm.enterprise.disabled" .) "false" -}}
      {{- if $variant }}
        {{- $variant = printf "enterprise-%s" $variant }}
      {{- else }}
        {{- $variant = "enterprise" }}
      {{- end }}
    {{- end -}}
    {{- with $variant -}}
      {{- $tag = (printf "%s-%s" $tag .) -}}
    {{- end -}}
  {{- end -}}
  {{- $tag -}}
{{- end -}}

{{- define "vm.cr.image" -}}
  {{- $image := (fromYaml (include "vm.internal.image" .)).image | default dict -}}
  {{- $_ := set $image "tag" (include "vm.image.tag" .) -}}
  {{- tpl (toYaml (omit $image "variant" "registry")) . -}}
{{- end -}}

{{- define "vm.internal.image" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $image := (include "vm.internal.values" (dict "ctx" . "keys" (list "image") "required" true) | fromYaml).image | default dict -}}
  {{- if not $image.registry }}
    {{- if (($Values.global).image).registry -}}
      {{- $_ := set $image "registry" (($Values.global).image).registry -}}
    {{- else if hasKey $image "registry" -}}
      {{- $_ := unset $image "registry" -}}
    {{- end -}}
  {{- end -}}
  {{- toYaml (dict "image" $image) -}}
{{- end -}}
