{{- define "vm.license.secret.key" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $plain := (($Values.license).secret).key | default ((($Values.global).license).secret).key -}}
  {{- $managed := (($Values.license).keyRef).key | default ((($Values.global).license).keyRef).key }}
  {{- if $plain -}}
    {{- $plain -}}
  {{- else if $managed -}}
    {{- $managed -}}
  {{- end -}}
{{- end -}}

{{- define "vm.license.secret.name" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $plain := (($Values.license).secret).name | default ((($Values.global).license).secret).name -}}
  {{- $managed := (($Values.license).keyRef).name | default ((($Values.global).license).keyRef).name -}}
  {{- if $plain -}}
    {{- $plain -}}
  {{- else if $managed -}}
    {{- $managed -}}
  {{- end -}}
{{- end -}}

{{- define "vm.license.key" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- ($Values.license).key | default (($Values.global).license).key | default "" -}}
{{- end -}}

{{- define "vm.license.eula" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- ($Values.license).acceptEULA | default (($Values.global).license).acceptEULA | default false -}}
{{- end -}}

{{- define "vm.extraArgs.eula" -}}
  {{- $values := (.helm).Values | default .Values -}}
  {{- $ctx := . -}}
  {{- with .appKey -}}
    {{- range $ak := ternary (list .) . (kindIs "string" .) -}}
      {{- $values = index ($values | default dict) $ak | default dict -}}
      {{- $ctx = index ($ctx | default dict) $ak | default dict -}}
    {{- end -}}
  {{- end -}}
  {{- $extraArgs := ternary $ctx.extraArgs $values.extraArgs (hasKey $ctx "extraArgs") | default dict -}}
  {{- eq (toString (index $extraArgs "eula")) "true" -}}
{{- end -}}

{{- define "vm.enterprise.disabled" -}}
  {{- $licenseKey := (include "vm.license.key" .) -}}
  {{- $licenseSecretKey := (include "vm.license.secret.key" .) -}}
  {{- $licenseSecretName := (include "vm.license.secret.name" .) -}}
  {{- $eula := or (eq (include "vm.license.eula" .) "true") (eq (include "vm.extraArgs.eula" .) "true") -}}
  {{- or .noEnterprise (and (not $eula) (empty $licenseKey) (and (empty $licenseSecretName) (empty $licenseSecretKey))) -}}
{{- end -}}

{{- define "vm.enterprise.only" -}}
  {{- if eq (include "vm.enterprise.disabled" .) "true" }}
    {{ fail `Pass valid license at .Values.license or .Values.global.license if you have an enterprise license for running this software, or set .Values.license.acceptEULA or .Values.global.license.acceptEULA to accept the ESA.
       See https://victoriametrics.com/legal/esa/ for details.
       Documentation - https://docs.victoriametrics.com/victoriametrics/enterprise/
       for more information, visit https://victoriametrics.com/products/enterprise/
       To request a trial license, go to https://victoriametrics.com/products/enterprise/trial/` }}
  {{- end -}}
{{- end -}}

{{/*
Return license volume mount
*/}}
{{- define "vm.license.volume" -}}
  {{- $licenseSecretKey := (include "vm.license.secret.key" .) -}}
  {{- $licenseSecretName := (include "vm.license.secret.name" .) -}}
  {{- if and $licenseSecretName $licenseSecretKey -}}
- name: license-key
  secret:
    secretName: {{ $licenseSecretName }}
  {{- end -}}
{{- end -}}

{{/*
Return license volume mount for container
*/}}
{{- define "vm.license.mount" -}}
  {{- $licenseSecretKey := (include "vm.license.secret.key" .) -}}
  {{- $licenseSecretName := (include "vm.license.secret.name" .) -}}
  {{- if and $licenseSecretName $licenseSecretKey -}}
- name: license-key
  mountPath: /etc/vm-license-key
  readOnly: true
  {{- end -}}
{{- end -}}

{{/*
Return license flag if necessary.
*/}}
{{- define "vm.license.flag" -}}
  {{- $licenseKey := (include "vm.license.key" .) -}}
  {{- $licenseSecretKey := (include "vm.license.secret.key" .) -}}
  {{- $licenseSecretName := (include "vm.license.secret.name" .) -}}
  {{- $flags := dict -}}
  {{- if eq (include "vm.license.eula" .) "true" -}}
    {{- $_ := set $flags "eula" "true" -}}
  {{- end -}}
  {{- if $licenseKey -}}
    {{- $_ := set $flags "license" $licenseKey -}}
  {{- else if and $licenseSecretName $licenseSecretKey -}}
    {{- $flagName := ternary "license-file" "licenseFile" (eq .flagStyle "kebab") -}}
    {{- $_ := set $flags $flagName (printf "/etc/vm-license-key/%s" $licenseSecretKey) -}}
  {{- end -}}
  {{- with $flags -}}
    {{- toYaml . -}}
  {{- end -}}
{{- end -}}
