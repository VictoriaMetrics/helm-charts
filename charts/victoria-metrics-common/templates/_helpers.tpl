{{- define "vm.namespace" -}}
  {{- include "vm.validate.args" . -}}
  {{- $Release := (.helm).Release | default .Release -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $componentNs := "" -}}
  {{- $appKey := .appKey -}}
  {{- if $appKey -}}
    {{- $firstKey := $appKey -}}
    {{- if kindIs "slice" $appKey -}}
      {{- $firstKey = first $appKey -}}
    {{- end -}}
    {{- if kindIs "string" $firstKey -}}
      {{- $component := index $Values $firstKey -}}
      {{- if kindIs "map" $component -}}
        {{- $componentNs = $component.namespaceOverride | default "" -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- $componentNs | default $Values.namespaceOverride | default ($Values.global).namespaceOverride | default $Release.Namespace -}}
{{- end -}}

{{- define "vm.trunc" -}}
  {{- if or ((.Values).global).disableNameTruncation (.Values).disableNameTruncation -}}
    {{- .value -}}
  {{- else -}}
    {{- .value | trunc 63 | trimSuffix "-" -}}
  {{- end -}}
{{- end -}}

{{- define "vm.internal.values" -}}
  {{- $ctx := .ctx -}}
  {{- $values := ($ctx.helm).Values | default $ctx.Values -}}
  {{- with $ctx.appKey -}}
    {{- $appKey := ternary (list .) . (kindIs "string" .) -}}
    {{- range $key := $appKey -}}
      {{- $values = index ($values | default dict) $key | default dict -}}
      {{- $ctx = index ($ctx | default dict) $key | default dict -}}
      {{- if and $.required (empty $values) (empty $ctx) -}}
        {{- fail (printf "No data for appKey %s" (join "->" $appKey)) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- $result := dict -}}
  {{- range $key := .keys -}}
    {{- if and (kindIs "map" $ctx) (hasKey $ctx $key) -}}
      {{- $_ := set $result $key (index $ctx $key) -}}
    {{- else if and (kindIs "map" $values) (hasKey $values $key) -}}
      {{- $_ := set $result $key (index $values $key) -}}
    {{- end -}}
  {{- end -}}
  {{- toYaml $result -}}
{{- end -}}

{{- define "vm.validate.args" -}}
  {{- $Chart := (.helm).Chart | default .Chart -}}
  {{- $Capabilities := (.helm).Capabilities | default .Capabilities -}}
  {{- if semverCompare "<3.14.0" $Capabilities.HelmVersion.Version }}
    {{- fail "This chart requires helm version 3.14.0 or higher" }}
  {{- end }}
  {{- if empty $Chart -}}
    {{- fail "invalid template data" -}}
  {{- end -}}
{{- end -}}

{{- /* Expand the name of the chart. */ -}}
{{- define "vm.name" -}}
  {{- include "vm.validate.args" . -}}
  {{- $Chart := (.helm).Chart | default .Chart -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $nameOverride := $Values.nameOverride | default ($Values.global).nameOverride | default $Chart.Name -}}
  {{- include "vm.trunc" (dict "Values" $Values "value" $nameOverride) -}}
{{- end -}}

{{- /*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/ -}}
{{- define "vm.fullname" -}}
  {{- include "vm.validate.args" . -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $Chart := (.helm).Chart | default .Chart -}}
  {{- $Release := (.helm).Release | default .Release -}}
  {{- $fullname := "" -}}
  {{- if $Values.fullnameOverride -}}
    {{- $fullname = $Values.fullnameOverride -}}
  {{- else if ($Values.global).fullnameOverride -}}
    {{- $fullname = $Values.global.fullnameOverride -}}
  {{- else -}}
    {{- $name := default $Chart.Name $Values.nameOverride -}}
    {{- if contains $name $Release.Name -}}
      {{- $fullname = $Release.Name -}}
    {{- else -}}
      {{- $fullname = (printf "%s-%s" $Release.Name $name) }}
    {{- end -}}
  {{- end -}}
  {{- $fullname = tpl $fullname . -}}
  {{- include "vm.trunc" (dict "Values" $Values "value" $fullname) -}}
{{- end }}

{{- define "vm.cr.fullname" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- if eq (include "vm.useLegacyNaming" .) "true" -}}
    {{- fail "useLegacyNaming: true is not supported by this chart; CR names must remain stable regardless of naming style" -}}
  {{- end -}}
  {{- $_ := set . "overrideKey" "name" -}}
  {{- $fullname := include "vm.internal.key" . -}}
  {{- $_ := unset . "overrideKey" -}}
  {{- if empty $fullname -}}
    {{- $fullname = include "vm.fullname" . -}}
  {{- end -}}
  {{- $fullname = tpl $fullname . -}}
  {{- include "vm.trunc" (dict "Values" $Values "value" $fullname) -}}
{{- end -}}

{{- define "vm.managed.fullname" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $_ := set . "overrideKey" "name" -}}
  {{- $fullname := include "vm.internal.key" . -}}
  {{- $_ := unset . "overrideKey" -}}
  {{- if empty $fullname -}}
    {{- $fullname = include "vm.fullname" . -}}
  {{- end -}}
  {{- $isLegacy := eq (include "vm.useLegacyNaming" .) "true" -}}
  {{- if include "vm.internal.key.default" . -}}
    {{- $prefix := include "vm.operator.kind" . -}}
    {{- if $isLegacy -}}
      {{- $fullname = printf "%s-%s" $fullname $prefix -}}
    {{- else -}}
      {{- $fullname = printf "%s-%s" $prefix $fullname -}}
    {{- end -}}
  {{- end -}}
  {{- $fullname = tpl $fullname . -}}
  {{- include "vm.trunc" (dict "Values" $Values "value" $fullname) -}}
{{- end -}}

{{- /*
vm.operator.kind returns the operator resource-name prefix (e.g. "vlsingle",
"vminsert", or an explicit .kindOverride for names that don't fit that pattern).
*/ -}}
{{- define "vm.operator.kind" -}}
  {{- $kind := include "vm.labels.kind" . -}}
  {{- if not $kind -}}
    {{- fail (printf "vm.operator.kind: appKey %q is not vm/vl/vt-prefixed; pass an explicit \"kindOverride\" for the desired resource name" (include "vm.internal.key.default" .)) -}}
  {{- end -}}
  {{- $kind -}}
{{- end -}}

{{- /*
vm.useLegacyNaming resolves the effective useLegacyNaming setting for the current context.
It traverses the appKey path in Values so that per-component settings (e.g.
.Values.vmsingle.spec.useLegacyNaming) take precedence over the chart-level
.Values.useLegacyNaming.
Returns "true", "false", or "" (not set at any level).
*/ -}}
{{- define "vm.useLegacyNaming" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $result := "" -}}
  {{- if hasKey $Values "useLegacyNaming" -}}
    {{- $result = ternary "true" "false" $Values.useLegacyNaming -}}
  {{- end -}}
  {{- $appKey := list -}}
  {{- if .appKey -}}
    {{- $appKey = ternary (list .appKey) .appKey (kindIs "string" .appKey) -}}
  {{- end -}}
  {{- $values := $Values -}}
  {{- range $ak := $appKey -}}
    {{- if kindIs "map" $values -}}
      {{- $values = index $values $ak | default dict -}}
      {{- if and (kindIs "map" $values) (hasKey $values "useLegacyNaming") -}}
        {{- $result = ternary "true" "false" (index $values "useLegacyNaming") -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- $result -}}
{{- end -}}

{{- define "vm.plain.fullname" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $_ := set . "overrideKey" "fullnameOverride" -}}
  {{- $fullname := include "vm.internal.key" . -}}
  {{- $_ := unset . "overrideKey" -}}
  {{- if empty $fullname -}}
    {{- if eq (include "vm.useLegacyNaming" .) "false" -}}
      {{- $base := ((.helm).Release | default .Release).Name -}}
      {{- if .appKey -}}
        {{- $base = $Values.fullnameOverride | default ($Values.global).fullnameOverride | default $base -}}
      {{- end -}}
      {{- $fullname = printf "%s-%s" (include "vm.operator.kind" .) $base -}}
    {{- else -}}
      {{- $fullname = include "vm.fullname" . -}}
      {{- with include "vm.internal.key.default" . -}}
        {{- $fullname = printf "%s-%s" $fullname . -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- $fullname = tpl $fullname . -}}
  {{- include "vm.trunc" (dict "Values" $Values "value" $fullname) -}}
{{- end -}}

{{- define "vm.internal.key" -}}
  {{- include "vm.validate.args" . -}}
  {{- $overrideKey := .overrideKey | default "fullnameOverride" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $key := "" -}}
  {{- if .appKey -}}
    {{- $appKey := ternary (list .appKey) .appKey (kindIs "string" .appKey) -}}
    {{- $ctx := . -}}
    {{- $values := $Values -}}
    {{- range $ak := $appKey }}
      {{- $values = ternary (dict) (index $values $ak | default dict) (empty $values) -}}
      {{- $ctx = ternary (dict) (index $ctx $ak | default dict) (empty $ctx) -}}
      {{- if and (empty $values) (empty $ctx) -}}
        {{- fail (printf "No data for appKey %s" (join "->" $appKey)) -}}
      {{- end -}}
      {{- if and (kindIs "map" $values) (index $values $overrideKey) -}}
        {{- $key = index $values $overrideKey -}}
      {{- else if and (kindIs "map" $ctx) (index $ctx $overrideKey) -}}
        {{- $key = index $ctx $overrideKey -}}
      {{- end -}}
    {{- end }}
    {{- if and (empty $key) .fallback -}}
      {{- $key = include "vm.internal.key.default" . -}}
    {{- end -}}
  {{- else if eq $overrideKey "fullnameOverride" -}}
    {{- if $Values.fullnameOverride -}}
      {{- $key = $Values.fullnameOverride -}}
    {{- else if ($Values.global).fullnameOverride -}}
      {{- $key = $Values.global.fullnameOverride -}}
    {{- end -}}
  {{- end -}}
  {{- $key -}}
{{- end -}}

{{- define "vm.internal.key.default" -}}
  {{- with .appKey -}}
  {{- $key := ternary (list .) . (kindIs "string" .) -}}
  {{- last (without $key "spec") -}}
  {{- end -}}
{{- end -}}

{{- /* Create chart name and version as used by the chart label. */ -}}
{{- define "vm.chart" -}}
  {{- include "vm.validate.args" . -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $Chart := (.helm).Chart | default .Chart -}}
  {{- $chart := printf "%s-%s" $Chart.Name $Chart.Version | replace "+" "_" -}}
  {{- include "vm.trunc" (dict "Values" $Values "value" $chart) -}}
{{- end }}

{{- define "vm.metaLabels" -}}
  {{- include "vm.validate.args" . -}}
  {{- $Release := (.helm).Release | default .Release -}}
  {{- $labels := .extraLabels | default dict -}}
  {{- $_ := set $labels "helm.sh/chart" (include "vm.chart" .) -}}
  {{- $_ := set $labels "app.kubernetes.io/managed-by" $Release.Service -}}
  {{- toYaml $labels -}}
{{- end -}}

{{- define "vm.podLabels" -}}
  {{- include "vm.validate.args" . -}}
  {{- $Release := (.helm).Release | default .Release -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $globalLabels := deepCopy (($Values.global).extraLabels | default dict) -}}
  {{- $labels := fromYaml (include "vm.selectorLabels" .) -}}
  {{- if and $labels.app (ne (include "vm.labels.operator" .) "true") -}}
    {{- $_ := set $labels "app.kubernetes.io/component" $labels.app -}}
  {{- end -}}
  {{- $labels = mergeOverwrite $globalLabels $labels (.extraLabels | default dict) -}}
  {{- $_ := set $labels "app.kubernetes.io/managed-by" $Release.Service -}}
  {{- toYaml $labels -}}
{{- end -}}

{{- define "vm.annotations" -}}
  {{- include "vm.validate.args" . -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $globalAnnotations := deepCopy (($Values.global).extraAnnotations | default dict) -}}
  {{- $annotations := mergeOverwrite $globalAnnotations (.extraAnnotations | default dict) -}}
  {{- if $annotations -}}
    {{- toYaml $annotations -}}
  {{- end -}}
{{- end -}}

{{- define "vm.keyValue" -}}
  {{- $pairs := list -}}
  {{- range $k, $v := . -}}
    {{- $pairs = append $pairs (printf "%s=%s" $k $v) -}}
  {{- end -}}
  {{- join "," ($pairs | sortAlpha) -}}
{{- end -}}

{{- /* Common labels */ -}}
{{- define "vm.labels" -}}
  {{- include "vm.validate.args" . -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $globalLabels := deepCopy (($Values.global).extraLabels | default dict) -}}
  {{- $labels := fromYaml (include "vm.commonLabels" .) -}}
  {{- $labels = mergeOverwrite $globalLabels $labels (fromYaml (include "vm.metaLabels" .)) -}}
  {{- with (include "vm.image.tag" .) }}
    {{- $_ := set $labels "app.kubernetes.io/version" (regexReplaceAll "(.*)(@sha.*)" . "${1}") -}}
  {{- end -}}
  {{- toYaml $labels -}}
{{- end -}}

{{- define "vm.release" -}}
  {{- include "vm.validate.args" . -}}
  {{- $Release := (.helm).Release | default .Release -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $release := default $Release.Name $Values.argocdReleaseOverride -}}
  {{- include "vm.trunc" (dict "Values" $Values "value" $release) -}}
{{- end -}}

{{- define "vm.app.name" -}}
  {{- $_ := set . "overrideKey" "name" -}}
  {{- $_ := set . "fallback" true -}}
  {{- tpl (include "vm.internal.key" .) . -}}
  {{- $_ := unset . "overrideKey" -}}
  {{- $_ := unset . "fallback" -}}
{{- end -}}

{{- /*
vm.labels.kind returns the operator kind used in labels (e.g. "vmagent", "vmselect"),
taken from .kindOverride or from a vm/vl/vt-prefixed appKey. Unlike vm.operator.kind
it returns an empty string instead of failing when the kind can't be determined.
*/ -}}
{{- define "vm.labels.kind" -}}
  {{- if .kindOverride -}}
    {{- .kindOverride -}}
  {{- else -}}
    {{- $appKey := include "vm.internal.key.default" . -}}
    {{- if or (hasPrefix "vm" $appKey) (hasPrefix "vl" $appKey) (hasPrefix "vt" $appKey) -}}
      {{- $appKey -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- /*
vm.labels.operator returns "true" when labels follow the VictoriaMetrics operator convention:
`useLegacyNaming: false` and a known kind.
*/ -}}
{{- define "vm.labels.operator" -}}
  {{- if and (eq (include "vm.useLegacyNaming" .) "false") (include "vm.labels.kind" .) -}}
    true
  {{- end -}}
{{- end -}}

{{- /*
Selector labels.
With `useLegacyNaming: false` and a known kind the name, instance, component and managed-by
labels match the ones the VictoriaMetrics operator sets for the same component, so that
Deployments/StatefulSets created by the operator can be adopted by the chart in place
(selector/serviceName/volumeClaimTemplates are immutable, so any mismatch forces a delete
and recreate instead of an adoption).
*/ -}}
{{- define "vm.selectorLabels" -}}
  {{- $labels := .extraLabels | default dict -}}
  {{- if eq (include "vm.labels.operator" .) "true" -}}
    {{- $_ := set $labels "app.kubernetes.io/name" (include "vm.labels.kind" .) -}}
    {{- $_ := set $labels "app.kubernetes.io/instance" (include "vm.release" .) -}}
    {{- if not (hasKey $labels "app.kubernetes.io/component") -}}
      {{- $_ := set $labels "app.kubernetes.io/component" "monitoring" -}}
    {{- end -}}
    {{- $_ := set $labels "managed-by" "vm-operator" -}}
  {{- else -}}
    {{- $_ := set $labels "app.kubernetes.io/name" (include "vm.name" .) -}}
    {{- $_ := set $labels "app.kubernetes.io/instance" (include "vm.release" .) -}}
    {{- with (include "vm.app.name" .) -}}
      {{- $_ := set $labels "app" . -}}
    {{- end -}}
  {{- end -}}
  {{- toYaml $labels -}}
{{- end }}

{{- define "vm.commonLabels" -}}
  {{- $labels := fromYaml (include "vm.selectorLabels" . ) -}}
  {{- if and $labels.app (ne (include "vm.labels.operator" .) "true") -}}
    {{- $_ := set $labels "app.kubernetes.io/component" $labels.app -}}
    {{- $_ := unset $labels "app" -}}
  {{- end -}}
  {{- toYaml $labels -}}
{{- end -}}
