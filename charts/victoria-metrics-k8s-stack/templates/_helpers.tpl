{{- /*
vm.versions.resolve resolves an image tag: an explicit .tag wins, otherwise falls back to
global.versions[.key] (e.g. "logs", "traces", "alertmanager"), otherwise empty.
*/ -}}
{{- define "vm.versions.resolve" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- .tag | default (index (($Values.global).versions | default dict) .key) | default "" -}}
{{- end -}}

{{- /*
vm.version.label strips an `@sha256:...` digest from an image tag, so it's safe to use as the
`app.kubernetes.io/version` label; a label value can't contain `@` or exceed 63 characters.
*/ -}}
{{- define "vm.version.label" -}}
  {{- regexReplaceAll "(.*)(@sha.*)" . "${1}" -}}
{{- end -}}

{{- define "vm.stack.labels" -}}
  {{- $labels := include "vm.labels" .ctx | fromYaml -}}
  {{- with include "vm.versions.resolve" (dict "helm" .ctx.helm "tag" .tag "key" .key) -}}
    {{- $_ := set $labels "app.kubernetes.io/version" (include "vm.version.label" .) -}}
  {{- end -}}
  {{- toYaml $labels -}}
{{- end -}}

{{- define "vm.stack.image" -}}
  {{- $image := deepCopy (.image | default dict) -}}
  {{- $helm := .helm -}}
  {{- $version := (($helm).Chart).AppVersion -}}
  {{- with .key -}}
    {{- $version = include "vm.versions.resolve" (dict "helm" $helm "key" .) -}}
  {{- end -}}
  {{- if or $image.tag $version -}}
    {{- $helm = merge (dict "Chart" (dict "AppVersion" $version)) (omit $helm "Chart") -}}
    {{- $image = include "vm.cr.image" (dict "helm" $helm "image" $image "extraArgs" .extraArgs) | fromYaml -}}
  {{- else -}}
    {{- $image = omit $image "variant" "registry" -}}
  {{- end -}}
  {{- with $image -}}
    {{- toYaml . -}}
  {{- end -}}
{{- end -}}

{{- define "vm.stack.spec.image" -}}
  {{- $image := include "vm.stack.image" (dict "helm" .helm "image" .spec.image "extraArgs" .spec.extraArgs "key" .key) | fromYaml -}}
  {{- if $image -}}
    {{- $_ := set .spec "image" $image -}}
  {{- else -}}
    {{- $_ := unset .spec "image" -}}
  {{- end -}}
{{- end -}}

{{- define "vm.stack.variant.images" -}}
  {{- range $spec := .specs -}}
    {{- if (($spec | default dict).image).variant -}}
      {{- $_ := include "vm.stack.spec.image" (dict "helm" $.helm "spec" $spec "key" $.key) -}}
    {{- end -}}
  {{- end -}}
{{- end -}}

{{- define "vm.stack.cluster.images" -}}
  {{- $spec := .spec -}}
  {{- $specs := list -}}
  {{- range $component := .components -}}
    {{- $specs = append $specs (index $spec $component) -}}
  {{- end -}}
  {{- $_ := include "vm.stack.variant.images" (dict "helm" .helm "specs" $specs "key" .key) -}}
  {{- if ($spec.requestsLoadBalancer).enabled -}}
    {{- $balancerSpec := $spec.requestsLoadBalancer.spec | default dict -}}
    {{- $_ := set $spec.requestsLoadBalancer "spec" $balancerSpec -}}
    {{- $_ = include "vm.stack.spec.image" (dict "helm" .helm "spec" $balancerSpec) -}}
  {{- end -}}
{{- end -}}

{{- define "vm.stack.endpoint" -}}
  {{- $Values := .helm.Values -}}
  {{- $product := .product -}}
  {{- $component := printf "%s%s" $product (ternary "select" "insert" (eq .op "read")) -}}
  {{- $cluster := index $Values (printf "%scluster" $product) -}}
  {{- $distributed := index $Values (printf "%sdistributed" $product) | default dict -}}
  {{- $source := "" -}}
  {{- $appKey := list -}}
  {{- if (index $Values (printf "%ssingle" $product)).enabled -}}
    {{- $source = "single" -}}
    {{- $appKey = list (printf "%ssingle" $product) "spec" -}}
  {{- else if and $cluster.enabled (index $cluster.spec $component).enabled -}}
    {{- $source = "cluster" -}}
    {{- $appKey = list (printf "%scluster" $product) "spec" $component -}}
  {{- else if $distributed.enabled -}}
    {{- $source = "distributed" -}}
    {{- $appKey = list (printf "%sdistributed" $product) "spec" "vmauth" "spec" -}}
  {{- end -}}
  {{- $endpoint := dict -}}
  {{- if $appKey -}}
    {{- $endpoint = dict "url" (include "vm.url" (dict "helm" .helm "style" "managed" "appKey" $appKey)) -}}
  {{- else -}}
    {{- $external := index (index ($Values.external | default dict) $product | default dict) .op | default dict -}}
    {{- if $external.url -}}
      {{- $source = "external" -}}
      {{- $endpoint = $external -}}
    {{- end -}}
  {{- end -}}
  {{- with $endpoint -}}
    {{- toYaml (dict "source" $source "endpoint" .) -}}
  {{- end -}}
{{- end -}}

{{- define "vm.stack.api.endpoint" -}}
  {{- $result := include "vm.stack.endpoint" . | fromYaml -}}
  {{- with $result.endpoint -}}
    {{- $tenant := int ($.helm.Values.tenant | default 0) -}}
    {{- $vmSelect := printf "/select/%d/prometheus" $tenant -}}
    {{- $vmInsert := printf "/insert/%d/prometheus/api/v1/write" $tenant -}}
    {{- $paths := dict
      "vm.read.cluster" $vmSelect
      "vm.read.distributed" $vmSelect
      "vm.write.single" "/api/v1/write"
      "vm.write.cluster" $vmInsert
      "vm.write.distributed" $vmInsert
      "vl.write.single" "/insert/native"
      "vl.write.cluster" "/insert/native"
      "vl.write.distributed" "/insert/native"
    -}}
    {{- with index $paths (printf "%s.%s.%s" $.product $.op $result.source) -}}
      {{- $_ := set $result.endpoint "url" (printf "%s%s" $result.endpoint.url .) -}}
    {{- end -}}
    {{- toYaml $result.endpoint -}}
  {{- end -}}
{{- end -}}

{{- define "vm.stack.vmalert.url" -}}
  {{- if .helm.Values.vmalert.enabled -}}
    {{- include "vm.url" (dict "helm" .helm "style" "managed" "appKey" (list "vmalert" "spec")) -}}
  {{- end -}}
{{- end -}}

{{- define "vm.stack.select.spec" -}}
  {{- $extraArgs := dict -}}
  {{- with include "vm.stack.vmalert.url" . -}}
    {{- $_ := set $extraArgs "vmalert.proxyURL" . -}}
  {{- end -}}
  {{- toYaml (dict "extraArgs" $extraArgs) -}}
{{- end -}}

{{- define "vm.stack.alertmanager.url" -}}
  {{- $spec := .helm.Values.alertmanager.spec | default dict -}}
  {{- $ctx := dict
    "helm" .helm
    "style" "managed"
    "appKey" (list "alertmanager" "spec")
    "kindOverride" "vmalertmanager"
    "appSecure" (not (empty ($spec.webConfig).tls_server_config))
    "appRoute" $spec.routePrefix
  -}}
  {{- if hasKey . "appIdx" -}}
    {{- $_ := set $ctx "appIdx" .appIdx -}}
  {{- end -}}
  {{- include "vm.url" $ctx -}}
{{- end -}}

{{- define "vm.stack.auth.endpoints" -}}
  {{- $endpoints := dict -}}
  {{- range $product := list "vm" "vl" "vt" -}}
    {{- $urls := dict -}}
    {{- range $op := list "read" "write" -}}
      {{- $args := dict "helm" $.helm "product" $product "op" $op -}}
      {{- $url := "" -}}
      {{- if eq $product "vm" -}}
        {{- $result := include "vm.stack.endpoint" $args | fromYaml -}}
        {{- $url = ($result.endpoint).url -}}
        {{- if and $url (eq $result.source "cluster") -}}
          {{- $url = printf "%s/%s" $url (ternary "select" "insert" (eq $op "read")) -}}
        {{- end -}}
      {{- else -}}
        {{- $url = (include "vm.stack.api.endpoint" $args | fromYaml).url -}}
      {{- end -}}
      {{- with $url -}}
        {{- $_ := set $urls $op (urlParse .) -}}
      {{- end -}}
    {{- end -}}
    {{- $_ := set $endpoints $product $urls -}}
  {{- end -}}
  {{- toYaml $endpoints -}}
{{- end -}}

{{- define "vm.stack.agent.spec" -}}
  {{- $agent := index .helm.Values (printf "%sagent" .product) -}}
  {{- $agentSpec := deepCopy ($agent.spec | default dict) -}}
  {{- $remoteWrites := $agentSpec.remoteWrite | default list -}}
  {{- with include "vm.stack.api.endpoint" (dict "helm" .helm "product" .product "op" "write") -}}
    {{- $endpoint := fromYaml . -}}
    {{- if $remoteWrites -}}
      {{- $remoteWrites = prepend (rest $remoteWrites) (mergeOverwrite $endpoint (first $remoteWrites)) -}}
    {{- else -}}
      {{- $remoteWrites = list $endpoint -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $agentSpec "remoteWrite" (concat (deepCopy ($agent.additionalRemoteWrites | default list)) $remoteWrites) -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $agentSpec "license" (fromYaml .) -}}
  {{- end -}}
  {{- toYaml $agentSpec -}}
{{- end -}}

{{- define "vm.alert.remotes" -}}
  {{- $Values := .helm.Values -}}
  {{- $remotes := dict -}}
  {{- $remoteWrite := include "vm.stack.api.endpoint" (dict "helm" .helm "product" "vm" "op" "write") | fromYaml -}}
  {{- if and $Values.vmalert.remoteWriteVMAgent $Values.vmagent.enabled -}}
    {{- $vmagentURL := include "vm.url" (dict "helm" .helm "style" "managed" "appKey" (list "vmagent" "spec")) -}}
    {{- $remoteWrite = dict "url" (printf "%s/api/v1/write" $vmagentURL) -}}
  {{- end -}}
  {{- with $remoteWrite -}}
    {{- $_ := set $remotes "remoteWrite" . -}}
  {{- end -}}
  {{- $vmRead := include "vm.stack.api.endpoint" (dict "helm" .helm "product" "vm" "op" "read") | fromYaml -}}
  {{- $vlRead := include "vm.stack.api.endpoint" (dict "helm" .helm "product" "vl" "op" "read") | fromYaml -}}
  {{- with $vmRead -}}
    {{- $_ := set $remotes "remoteRead" . -}}
  {{- end -}}
  {{- if and $vmRead.url $vlRead.url -}}
    {{- $internalCtx := dict "helm" .helm "style" "managed" "appKey" (list "internal" "vmauth" "spec") "fullname" (include "vm.fullname" (dict "helm" .helm)) -}}
    {{- $internalURL := include "vm.url" $internalCtx -}}
    {{- $_ := set $remotes "datasource" (dict "url" $internalURL) -}}
  {{- else if $vmRead.url -}}
    {{- $_ := set $remotes "datasource" $vmRead -}}
  {{- else if $vlRead.url -}}
    {{- $_ := set $remotes "datasource" $vlRead -}}
  {{- end -}}
  {{- if not (($remotes.datasource).url) -}}
    {{- if or (not $Values.vmalert.spec.datasource) (not $Values.vmalert.spec.remoteRead) -}}
      {{- fail "datasource required for vmalert! Either set `vmalert.enabled: false` or provide a VM/VL read endpoint or `vmalert.spec.datasource.url` and `vmalert.spec.remoteRead.url`" -}}
    {{- end -}}
  {{- end -}}
  {{- if $Values.vmalert.additionalNotifierConfigs }}
    {{- if $Values.vmalert.notifierConfig -}}
      {{- fail "`vmalert.notifierConfig` is not supported with `vmalert.additionalNotifierConfigs`, set notifier settings like `tls_config` in `vmalert.additionalNotifierConfigs` instead" -}}
    {{- end -}}
    {{- $configName := printf "%s-additional-notifier" (include "vm.managed.fullname" .) -}}
    {{- $_ := set $remotes "notifierConfigRef" (dict "name" $configName "key" "notifier-configs.yaml") -}}
  {{- else if $Values.alertmanager.enabled -}}
    {{- $notifiers := list -}}
    {{- range $idx := until ($Values.alertmanager.spec.replicaCount | default 1 | int) -}}
      {{- $url := include "vm.stack.alertmanager.url" (dict "helm" $.helm "appIdx" $idx) -}}
      {{- $notifiers = append $notifiers (mergeOverwrite (deepCopy ($Values.vmalert.notifierConfig | default dict)) (dict "url" $url)) -}}
    {{- end }}
    {{- $_ := set $remotes "notifiers" $notifiers -}}
  {{- end -}}
  {{- toYaml $remotes -}}
{{- end -}}

{{- /* VMAlert templates */ -}}
{{- define "vm.alert.templates" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $cms :=  ($Values.vmalert.spec.configMaps | default list) -}}
  {{- if $Values.vmalert.templateFiles -}}
    {{- $fullname := include "vm.managed.fullname" . -}}
    {{- $cms = append $cms (printf "%s-extra-tpl" $fullname) -}}
  {{- end -}}
  {{- $output := dict "configMaps" (compact $cms) -}}
  {{- toYaml $output -}}
{{- end -}}

{{- define "vm.license.global" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $license := (deepCopy ($Values.global).license) | default dict -}}
  {{- if $license.key -}}
    {{- if hasKey $license "keyRef" -}}
      {{- $_ := unset $license "keyRef" -}}
    {{- end -}}
  {{- else if $license.keyRef.name -}}
    {{- if hasKey $license "key" -}}
      {{- $_ := unset $license "key" -}}
    {{- end -}}
  {{- else -}}
    {{- $license = dict -}}
  {{- end -}}
  {{- if eq (include "vm.license.eula" .) "true" -}}
    {{- $_ := set $license "acceptEULA" true -}}
  {{- else -}}
    {{- $_ := unset $license "acceptEULA" -}}
  {{- end -}}
  {{- with $license -}}
    {{- toYaml . -}}
  {{- end -}}
{{- end -}}

{{- define "vm.alert.spec" -}}
  {{- $Values := .helm.Values }}
  {{- $extraArgs := dict "remoteWrite.disablePathAppend" "true" -}}
  {{- if $Values.vmalert.templateFiles -}}
    {{- $_ := set $extraArgs "rule.templates" (printf "/etc/vm/configs/%s-extra-tpl/*.tmpl" (include "vm.managed.fullname" .)) -}}
  {{- end -}}
  {{- $defaults := dict "extraArgs" $extraArgs -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $defaults "license" (fromYaml .) -}}
  {{- end -}}
  {{- $remotes := include "vm.alert.remotes" . | fromYaml -}}
  {{- with concat ($remotes.notifiers | default list) ($Values.vmalert.spec.notifiers | default list) }}
    {{- $_ := set $remotes "notifiers" . }}
  {{- end }}
  {{- $templates := include "vm.alert.templates" . | fromYaml -}}
  {{- $spec := mergeOverwrite $defaults $templates $remotes (deepCopy (omit $Values.vmalert.spec "notifiers")) -}}
  {{- if not (or (hasKey $spec "notifier") (hasKey $spec "notifiers") (hasKey $spec "notifierConfigRef") (hasKey $spec.extraArgs "notifier.blackhole")) }}
    {{- fail "Neither `notifier`, `notifiers` nor `notifierConfigRef` is set for vmalert. If it's intentionally please consider setting `.vmalert.spec.extraArgs.['notifier.blackhole']` to `'true'`"}}
  {{- end }}
  {{- if or $Values.grafana.enabled $Values.external.grafana.host }}
    {{- if not (index $spec.extraArgs "external.alert.source") -}}
      {{- $alertSourceTpl := `{"datasource":%q,"queries":[{"expr":{{"{{"}} .Expr|jsonEscape|queryEscape {{"}}"}},"refId":"A"}],"range":{"from":"{{"{{"}} .ActiveAt.UnixMilli {{"}}"}}","to":"now"}}` -}}
      {{- $datasource := $Values.external.grafana.datasource -}}
      {{- if not $Values.external.grafana.host -}}
        {{- $datasource = index $Values.defaultDatasources.victoriametrics.datasources 0 "name" -}}
      {{- end -}}
      {{- $_ := set $spec.extraArgs "external.alert.source" (printf "explore?left=%s" (printf $alertSourceTpl $datasource)) -}}
    {{- end -}}
    {{- if not (index $spec.extraArgs "external.url") -}}
      {{- $_ := set $spec.extraArgs "external.url" (include "vm-k8s-stack.grafana.addr" .) -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $spec "image" (include "vm.cr.image" . | fromYaml) -}}
  {{- tpl (toYaml $spec) . -}}
{{- end -}}

{{- define "vm.agent.spec" -}}
  {{- $spec := include "vm.stack.agent.spec" (dict "helm" .helm "product" "vm") | fromYaml -}}
  {{- $_ := set $spec "image" (include "vm.cr.image" . | fromYaml) -}}
  {{- tpl (toYaml $spec) . -}}
{{- end -}}

{{- define "vm.auth.targetRefs" -}}
  {{- $Values := .helm.Values -}}
  {{- $endpoints := .endpoints -}}
  {{- $refs := list -}}
  {{- if $Values.vmsingle.enabled -}}
    {{- $ctx := dict "helm" .helm "appKey" (list "vmsingle" "spec") -}}
    {{- $refs = append $refs (dict "crd" (dict "kind" "VMSingle" "name" (include "vm.cr.fullname" $ctx) "namespace" (include "vm.namespace" $ctx))) -}}
  {{- else -}}
    {{- if and $Values.vmcluster.enabled $Values.vmcluster.spec.vmselect.enabled -}}
      {{- $ctx := dict "helm" .helm "appKey" (list "vmcluster" "spec") -}}
      {{- $refs = append $refs (dict "crd" (dict "kind" "VMCluster/vmselect" "name" (include "vm.cr.fullname" $ctx) "namespace" (include "vm.namespace" $ctx))) -}}
    {{- else -}}
      {{- with ($endpoints.vm).read -}}
        {{- $refs = append $refs (dict "static" (dict "url" (printf "%s/" (urlJoin (omit . "path")))) "paths" (list (printf "%s/.*" .path))) -}}
      {{- end -}}
    {{- end -}}
    {{- if and $Values.vmcluster.enabled $Values.vmcluster.spec.vminsert.enabled -}}
      {{- $ctx := dict "helm" .helm "appKey" (list "vmcluster" "spec") -}}
      {{- $refs = append $refs (dict "crd" (dict "kind" "VMCluster/vminsert" "name" (include "vm.cr.fullname" $ctx) "namespace" (include "vm.namespace" $ctx))) -}}
    {{- else -}}
      {{- with ($endpoints.vm).write -}}
        {{- $refs = append $refs (dict "static" (dict "url" (printf "%s/" (urlJoin (omit . "path")))) "paths" (list (printf "%s/.*" .path))) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- toYaml $refs -}}
{{- end -}}

{{- define "vm.auth.spec" -}}
  {{- $spec := deepCopy .helm.Values.vmauth.spec }}
  {{- $endpoints := include "vm.stack.auth.endpoints" . | fromYaml -}}
  {{- with $spec.unauthorizedUserAccessSpec }}
    {{- if .disabled }}
      {{- $_ := unset $spec "unauthorizedUserAccessSpec" }}
    {{- else -}}
      {{- $_ := unset . "disabled" }}
      {{- if not (or .url_map .url_prefix .targetRefs) -}}
        {{- with include "vm.auth.targetRefs" (dict "helm" $.helm "endpoints" $endpoints) | fromYamlArray -}}
          {{- $_ := set $spec.unauthorizedUserAccessSpec "targetRefs" . -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $spec "image" (include "vm.cr.image" . | fromYaml) -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $spec "license" (fromYaml .) -}}
  {{- end -}}
  {{- tpl (toYaml $spec) (merge $endpoints .) -}}
{{- end -}}

{{- /* Alermanager spec */ -}}
{{- define "vm.alertmanager.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $fullname := include "vm.managed.fullname" . -}}
  {{- $app := $Values.alertmanager }}
  {{- $spec := deepCopy $app.spec -}}
  {{- if and (not $spec.configRawYaml) (not $spec.configSecret) (not $Values.alertmanager.useManagedConfig) -}}
    {{- $_ := set $spec "configSecret" $fullname -}}
  {{- end -}}
  {{- $templates := $spec.templates | default list -}}
  {{- if $Values.alertmanager.monzoTemplate.enabled -}}
    {{- $configMap := printf "%s-monzo-tpl" $fullname -}}
    {{- $templates = append $templates (dict "name" $configMap "key" "monzo.tmpl") -}}
  {{- end -}}
  {{- $configMap := printf "%s-extra-tpl" $fullname -}}
  {{- range $key, $value := $Values.alertmanager.templateFiles | default dict -}}
    {{- $templates = append $templates (dict "name" $configMap "key" $key) -}}
  {{- end -}}
  {{- if and ($app.useManagedConfig) (not (hasKey $spec "disableNamespaceMatcher")) }}
    {{- $_ := set $spec "disableNamespaceMatcher" true }}
  {{- end }}
  {{- if (($spec).storage).volumeClaimTemplate -}}
    {{- if not $spec.securityContext }}
      {{- $_ := set $spec "securityContext" (dict "runAsUser" 1000 "runAsGroup" 1000 "fsGroup" 1000) }}
    {{- end -}}
  {{- end }}
  {{- $_ := set $spec "templates" $templates -}}
  {{- $version := include "vm.versions.resolve" (dict "helm" .helm "tag" (($spec.image).tag) "key" "alertmanager") -}}
  {{- with $version -}}
    {{- $_ := set $spec "image" (mergeOverwrite ($spec.image | default dict) (dict "tag" .)) -}}
  {{- end -}}
  {{- toYaml $spec -}}
{{- end -}}

{{- define "vm.single.spec" -}}
  {{- $defaults := include "vm.stack.select.spec" . | fromYaml -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $defaults "license" (fromYaml .) -}}
  {{- end -}}
  {{- $spec := mergeOverwrite $defaults (deepCopy .helm.Values.vmsingle.spec) -}}
  {{- $_ := set $spec "image" (include "vm.cr.image" . | fromYaml) -}}
  {{- tpl (toYaml $spec) . -}}
{{- end }}

{{- define "vm.cluster.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $Chart := (.helm).Chart | default .Chart }}
  {{- $selectSpec := include "vm.stack.select.spec" . | fromYaml -}}
  {{- $clusterSpec := deepCopy $Values.vmcluster.spec -}}
  {{- $clusterSpec = mergeOverwrite (dict "clusterVersion" (printf "%s-cluster" (include "vm.image.tag" .))) $clusterSpec -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $clusterSpec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $_ := include "vm.stack.cluster.images" (dict "helm" .helm "spec" $clusterSpec "components" (list "vmselect" "vminsert" "vmstorage")) }}
  {{- $clusterSpec = mergeOverwrite (dict "vmselect" $selectSpec) $clusterSpec }}
  {{- if not $clusterSpec.vmselect.enabled -}}
    {{- $_ := unset $clusterSpec "vmselect" -}}
  {{- else -}}
    {{- $_ := unset $clusterSpec.vmselect "enabled" -}}
  {{- end -}}
  {{- if not $clusterSpec.vminsert.enabled -}}
    {{- $_ := unset $clusterSpec "vminsert" -}}
  {{- else -}}
    {{- $_ := unset $clusterSpec.vminsert "enabled" -}}
  {{- end -}}
  {{- tpl (toYaml $clusterSpec) . -}}
{{- end -}}

{{- define "vm.distributed.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $Chart := (.helm).Chart | default .Chart }}
  {{- $selectSpec := include "vm.stack.select.spec" . | fromYaml -}}
  {{- $distributedSpec := deepCopy (($Values.vmdistributed).spec | default dict) -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $distributedSpec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $zoneCommon := $distributedSpec.zoneCommon | default dict }}
  {{- $_ := set $distributedSpec "zoneCommon" $zoneCommon }}
  {{- if eq ($distributedSpec.backendType | default "") "VMSingle" }}
    {{- if hasKey $zoneCommon "vmcluster" }}
      {{- fail "vmdistributed.spec.backendType=VMSingle is incompatible with vmdistributed.spec.zoneCommon.vmcluster, set vmdistributed.spec.zoneCommon.vmcluster to null" }}
    {{- end }}
    {{- $_ := set $zoneCommon "vmsingle" ($zoneCommon.vmsingle | default dict) }}
    {{- $_ := set $zoneCommon.vmsingle "spec" (mergeOverwrite $selectSpec ($zoneCommon.vmsingle.spec | default dict)) }}
  {{- else }}
    {{- if hasKey $zoneCommon "vmsingle" }}
      {{- fail "vmdistributed.spec.zoneCommon.vmsingle requires vmdistributed.spec.backendType=VMSingle" }}
    {{- end }}
    {{- $clusterSpec := deepCopy (($zoneCommon.vmcluster).spec | default dict) -}}
    {{- $clusterSpec = mergeOverwrite (dict "clusterVersion" (printf "%s-cluster" (include "vm.image.tag" .))) $clusterSpec -}}
    {{- $_ := include "vm.stack.cluster.images" (dict "helm" .helm "spec" $clusterSpec "components" (list "vmselect" "vminsert" "vmstorage")) }}
    {{- $clusterSpec = mergeOverwrite (dict "vmselect" $selectSpec) $clusterSpec }}
    {{- $_ := set $zoneCommon "vmcluster" ($zoneCommon.vmcluster | default dict) }}
    {{- $_ := set $zoneCommon.vmcluster "spec" $clusterSpec }}
  {{- end }}
  {{- $_ := set $zoneCommon "vmagent" ($zoneCommon.vmagent | default dict) }}
  {{- $agentSpec := $zoneCommon.vmagent.spec | default dict }}
  {{- $_ := set $zoneCommon.vmagent "spec" $agentSpec }}
  {{- $_ := include "vm.stack.spec.image" (dict "helm" .helm "spec" $agentSpec) }}
  {{- $_ := include "vm.stack.variant.images" (dict "helm" .helm "specs" (list ($zoneCommon.vmsingle).spec)) }}
  {{- tpl (toYaml $distributedSpec) . -}}
{{- end -}}

{{- define "vm.data.source.enabled" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $grafana := $Values.grafana -}}
  {{- $installed := list }}
  {{- range $plugin := ($grafana.plugins | default list) -}}
    {{- $plugin = splitList "@" $plugin | first }}
    {{- $installed = append $installed $plugin }}
  {{- end -}}
  {{- $ds := .ds -}}
  {{- toString (or (not $ds.plugin) (has $ds.type $installed)) -}}
{{- end -}}

{{- define "vm.data.sources" -}}
  {{- $Values := .helm.Values }}
  {{- $datasources := $Values.defaultDatasources.extra | default list -}}
  {{- $sources := list
    (dict "product" "vm" "values" "victoriametrics" "path" "")
    (dict "product" "vl" "values" "victorialogs" "path" "")
    (dict "product" "vt" "values" "victoriatraces" "path" "/select/jaeger")
  -}}
  {{- range $source := $sources -}}
    {{- $endpoint := include "vm.stack.api.endpoint" (dict "helm" $.helm "product" $source.product "op" "read") | fromYaml -}}
    {{- with $endpoint.url -}}
      {{- $url := printf "%s%s" . $source.path -}}
      {{- range $ds := (index $Values.defaultDatasources $source.values).datasources -}}
        {{- $datasources = append $datasources (merge (dict "url" $url) (deepCopy $ds)) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- if $Values.alertmanager.enabled -}}
    {{- $url := include "vm.stack.alertmanager.url" (dict "helm" .helm) -}}
    {{- range $ds := $Values.defaultDatasources.alertmanager.datasources }}
      {{- $datasources = append $datasources (merge (dict "url" $url "type" "alertmanager") (deepCopy $ds)) -}}
    {{- end }}
  {{- end -}}
  {{- toYaml (dict "datasources" $datasources) -}}
{{- end }}

{{- define "vm-k8s-stack.grafana.addr" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $grafanaAddr := (($Values.external).grafana).host -}}
  {{- if not (or (hasPrefix "http://" $grafanaAddr) (hasPrefix "https://" $grafanaAddr)) -}}
    {{- $grafanaAddr = printf "http://%s" $grafanaAddr -}}
  {{- end -}}
  {{- if and ($Values.grafana).enabled (($Values.grafana).ingress).enabled -}}
    {{- $grafanaScheme := ternary "https" "http" (gt (len (($Values.grafana).ingress).tls) 0) -}}
    {{- $grafanaHosts := (($Values.grafana).ingress).hosts | default list }}
    {{- if eq (len $grafanaHosts) 0 }}
      {{- fail ".Values.grafana.ingress.hosts should not be empty if .Values.grafana.ingress.enabled is true" }}
    {{- end }}
    {{- $grafanaAddr = printf "%s://%s" $grafanaScheme (index $grafanaHosts 0) -}}
  {{- else if and ($Values.grafana).enabled (($Values.grafana).route).main.enabled -}}
    {{- $grafanaScheme := (($Values.grafana).route).main.scheme | default "http" -}}
    {{- $grafanaHosts := (($Values.grafana).route).main.hostnames | default list }}
    {{- if eq (len $grafanaHosts) 0 }}
      {{- fail ".Values.grafana.route.main.hostnames should not be empty if .Values.grafana.route.main.enabled is true" }}
    {{- end }}
    {{- $grafanaAddr = printf "%s://%s" $grafanaScheme (index $grafanaHosts 0) -}}
  {{- end -}}
  {{- $grafanaAddr -}}
{{- end -}}

{{- define "vm-k8s-stack.alertmanager.namespace" -}}
  {{- include "vm.namespace" (dict "helm" . "appKey" (list "alertmanager" "spec")) -}}
{{- end -}}

{{- define "vl.agent.spec" -}}
  {{- $spec := include "vm.stack.agent.spec" (dict "helm" .helm "product" "vl") | fromYaml -}}
  {{- $_ := include "vm.stack.spec.image" (dict "helm" .helm "spec" $spec "key" "logs") -}}
  {{- toYaml $spec -}}
{{- end }}

{{- define "vl.single.spec" -}}
  {{- $defaults := include "vm.stack.select.spec" . | fromYaml -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $defaults "license" (fromYaml .) -}}
  {{- end -}}
  {{- $spec := mergeOverwrite $defaults (deepCopy .helm.Values.vlsingle.spec) -}}
  {{- $_ := include "vm.stack.spec.image" (dict "helm" .helm "spec" $spec "key" "logs") -}}
  {{- toYaml $spec -}}
{{- end }}

{{- /* VLCluster spec */ -}}
{{- define "vl.cluster.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $clusterSpec := deepCopy $Values.vlcluster.spec -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $clusterSpec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $_ := include "vm.stack.cluster.images" (dict "helm" .helm "spec" $clusterSpec "components" (list "vlselect" "vlinsert" "vlstorage") "key" "logs") }}
  {{- $clusterSpec = mergeOverwrite (dict "vlselect" (include "vm.stack.select.spec" . | fromYaml)) $clusterSpec }}
  {{- if not $clusterSpec.vlselect.enabled -}}
    {{- $_ := unset $clusterSpec "vlselect" -}}
  {{- else -}}
    {{- $_ := unset $clusterSpec.vlselect "enabled" -}}
  {{- end -}}
  {{- if not $clusterSpec.vlinsert.enabled -}}
    {{- $_ := unset $clusterSpec "vlinsert" -}}
  {{- else -}}
    {{- $_ := unset $clusterSpec.vlinsert "enabled" -}}
  {{- end -}}
  {{- tpl (toYaml $clusterSpec) . -}}
{{- end -}}

{{- /* VLDistributed spec */ -}}
{{- define "vl.distributed.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $selectSpec := include "vm.stack.select.spec" . | fromYaml -}}
  {{- $distributedSpec := deepCopy (($Values.vldistributed).spec | default dict) -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $distributedSpec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $zoneCommon := $distributedSpec.zoneCommon | default dict }}
  {{- $_ := set $distributedSpec "zoneCommon" $zoneCommon }}
  {{- if eq ($distributedSpec.backendType | default "") "VLSingle" }}
    {{- if hasKey $zoneCommon "vlcluster" }}
      {{- fail "vldistributed.spec.backendType=VLSingle is incompatible with vldistributed.spec.zoneCommon.vlcluster, set vldistributed.spec.zoneCommon.vlcluster to null" }}
    {{- end }}
    {{- $_ := set $zoneCommon "vlsingle" ($zoneCommon.vlsingle | default dict) }}
    {{- $_ := set $zoneCommon.vlsingle "spec" (mergeOverwrite $selectSpec ($zoneCommon.vlsingle.spec | default dict)) }}
  {{- else }}
    {{- if hasKey $zoneCommon "vlsingle" }}
      {{- fail "vldistributed.spec.zoneCommon.vlsingle requires vldistributed.spec.backendType=VLSingle" }}
    {{- end }}
    {{- $clusterSpec := deepCopy (($zoneCommon.vlcluster).spec | default dict) -}}
    {{- $_ := include "vm.stack.cluster.images" (dict "helm" .helm "spec" $clusterSpec "components" (list "vlselect" "vlinsert" "vlstorage") "key" "logs") }}
    {{- $clusterSpec = mergeOverwrite (dict "vlselect" $selectSpec) $clusterSpec }}
    {{- $_ := set $zoneCommon "vlcluster" ($zoneCommon.vlcluster | default dict) }}
    {{- $_ := set $zoneCommon.vlcluster "spec" $clusterSpec }}
  {{- end }}
  {{- $_ := include "vm.stack.variant.images" (dict "helm" .helm "specs" (list ($zoneCommon.vlagent).spec ($zoneCommon.vlsingle).spec) "key" "logs") }}
  {{- tpl (toYaml $distributedSpec) . -}}
{{- end -}}

{{- /* VTSingle spec */ -}}
{{- define "vt.single.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $spec := dict -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $spec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $mergedSpec := deepCopy $Values.vtsingle.spec | mergeOverwrite $spec -}}
  {{- $_ := include "vm.stack.spec.image" (dict "helm" .helm "spec" $mergedSpec "key" "traces") -}}
  {{- $mergedSpec | toYaml -}}
{{- end }}

{{- /* VTCluster spec */ -}}
{{- define "vt.cluster.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $clusterSpec := deepCopy $Values.vtcluster.spec -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $clusterSpec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $vtselect := deepCopy ($clusterSpec.vtselect | default dict) -}}
  {{- $_ := unset $clusterSpec "vtselect" -}}
  {{- if $vtselect.enabled -}}
    {{- $_ := unset $vtselect "enabled" -}}
    {{- $_ := set $clusterSpec "select" $vtselect -}}
  {{- end -}}
  {{- $vtinsert := deepCopy ($clusterSpec.vtinsert | default dict) -}}
  {{- $_ := unset $clusterSpec "vtinsert" -}}
  {{- if $vtinsert.enabled -}}
    {{- $_ := unset $vtinsert "enabled" -}}
    {{- $_ := set $clusterSpec "insert" $vtinsert -}}
  {{- end -}}
  {{- $vtstorage := deepCopy ($clusterSpec.vtstorage | default dict) -}}
  {{- $_ := unset $clusterSpec "vtstorage" -}}
  {{- $_ := set $clusterSpec "storage" $vtstorage -}}
  {{- $_ := include "vm.stack.cluster.images" (dict "helm" .helm "spec" $clusterSpec "components" (list "select" "insert" "storage") "key" "traces") }}
  {{- tpl (toYaml $clusterSpec) . -}}
{{- end -}}

{{- define "vm.auth.internal.targetRefs" -}}
  {{- $Values := .helm.Values -}}
  {{- $refs := list -}}
  {{- if $Values.vlsingle.enabled -}}
    {{- $ctx := dict "helm" .helm "appKey" (list "vlsingle" "spec") -}}
    {{- $refs = append $refs (dict "crd" (dict "kind" "VLSingle" "name" (include "vm.cr.fullname" $ctx) "namespace" (include "vm.namespace" $ctx)) "paths" (list "/select/logsql/.*")) -}}
  {{- else if and $Values.vlcluster.enabled $Values.vlcluster.spec.vlselect.enabled -}}
    {{- $ctx := dict "helm" .helm "appKey" (list "vlcluster" "spec") -}}
    {{- $refs = append $refs (dict "crd" (dict "kind" "VLCluster/vlselect" "name" (include "vm.cr.fullname" $ctx) "namespace" (include "vm.namespace" $ctx)) "paths" (list "/select/logsql/.*")) -}}
  {{- else -}}
    {{- with (.endpoints.vl).read -}}
      {{- $refs = append $refs (dict "static" (dict "url" (printf "%s/" (urlJoin (omit . "path")))) "paths" (list "/select/logsql/.*")) -}}
    {{- end -}}
  {{- end -}}
  {{- if $Values.vmsingle.enabled -}}
    {{- $ctx := dict "helm" .helm "appKey" (list "vmsingle" "spec") -}}
    {{- $refs = append $refs (dict "crd" (dict "kind" "VMSingle" "name" (include "vm.cr.fullname" $ctx) "namespace" (include "vm.namespace" $ctx)) "paths" (list "/.*")) -}}
  {{- else if and $Values.vmcluster.enabled $Values.vmcluster.spec.vmselect.enabled -}}
    {{- $ctx := dict "helm" .helm "appKey" (list "vmcluster" "spec") -}}
    {{- $tenant := $Values.tenant | default 0 -}}
    {{- $refs = append $refs (dict "crd" (dict "kind" "VMCluster/vmselect" "name" (include "vm.cr.fullname" $ctx) "namespace" (include "vm.namespace" $ctx)) "target_path_suffix" (printf "/select/%d/prometheus" (int $tenant)) "paths" (list "/.*")) -}}
  {{- else -}}
    {{- $vmRead := include "vm.stack.api.endpoint" (dict "helm" .helm "product" "vm" "op" "read") | fromYaml -}}
    {{- with $vmRead.url -}}
      {{- $refs = append $refs (dict "static" (dict "url" (printf "%s/" .)) "paths" (list "/.*")) -}}
    {{- end -}}
  {{- end -}}
  {{- toYaml $refs -}}
{{- end -}}

{{- define "vm.auth.internal.spec" -}}
  {{- $spec := deepCopy .helm.Values.internal.vmauth.spec -}}
  {{- $endpoints := include "vm.stack.auth.endpoints" . | fromYaml -}}
  {{- $uaSpec := $spec.unauthorizedUserAccessSpec | default dict -}}
  {{- if not (or $uaSpec.url_map $uaSpec.url_prefix $uaSpec.targetRefs) -}}
    {{- with include "vm.auth.internal.targetRefs" (dict "helm" .helm "endpoints" $endpoints) | fromYamlArray -}}
      {{- $_ := set $uaSpec "targetRefs" . -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $spec "unauthorizedUserAccessSpec" $uaSpec -}}
  {{- tpl (toYaml $spec) (merge $endpoints .) -}}
{{- end -}}
