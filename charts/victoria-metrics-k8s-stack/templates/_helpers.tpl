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

{{- define "vm.read.endpoint" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $endpoint := dict -}}
  {{- $_ := set . "style" "managed" -}}
  {{- if $Values.vmsingle.enabled -}}
    {{- $_ := set . "appKey" (list "vmsingle" "spec") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if and $Values.vmcluster.enabled $Values.vmcluster.spec.vmselect.enabled -}}
    {{- $_ := set . "appKey" (list "vmcluster" "spec" "vmselect") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if $Values.vmdistributed.enabled -}}
    {{- $_ := set . "appKey" (list "vmdistributed" "spec" "vmauth" "spec") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if $Values.external.vm.read.url -}}
    {{- $endpoint = $Values.external.vm.read -}}
  {{- end -}}
  {{- with $endpoint -}}
    {{- toYaml . -}}
  {{- end -}}
{{- end }}

{{- define "vm.write.endpoint" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $endpoint := dict -}}
  {{- $_ := set . "style" "managed" -}}
  {{- if $Values.vmsingle.enabled -}}
    {{- $_ := set . "appKey" (list "vmsingle" "spec") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if and $Values.vmcluster.enabled $Values.vmcluster.spec.vminsert.enabled -}}
    {{- $_ := set . "appKey" (list "vmcluster" "spec" "vminsert") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if $Values.vmdistributed.enabled -}}
    {{- $_ := set . "appKey" (list "vmdistributed" "spec" "vmauth" "spec") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if $Values.external.vm.write.url -}}
    {{- $endpoint = $Values.external.vm.write -}}
  {{- end -}}
  {{- with $endpoint -}}
    {{- toYaml . -}}
  {{- end -}}
{{- end -}}

{{- /* vm.prometheus.read appends /select/<tenant>/prometheus to vm.read.endpoint for cluster/distributed deployments */ -}}
{{- define "vm.prometheus.read" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $endpoint := fromYaml (include "vm.read.endpoint" .) -}}
  {{- if $endpoint.url -}}
    {{- if or (and $Values.vmcluster.enabled $Values.vmcluster.spec.vmselect.enabled) $Values.vmdistributed.enabled -}}
      {{- $tenant := $Values.tenant | default 0 -}}
      {{- $_ := set $endpoint "url" (printf "%s/select/%d/prometheus" $endpoint.url (int $tenant)) -}}
    {{- end -}}
    {{- toYaml $endpoint -}}
  {{- end -}}
{{- end }}

{{- /* vm.prometheus.write appends the prometheus remote-write path to vm.write.endpoint */ -}}
{{- define "vm.prometheus.write" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $endpoint := fromYaml (include "vm.write.endpoint" .) -}}
  {{- if $endpoint.url -}}
    {{- if $Values.vmsingle.enabled -}}
      {{- $_ := set $endpoint "url" (printf "%s/api/v1/write" $endpoint.url) -}}
    {{- else if or (and $Values.vmcluster.enabled $Values.vmcluster.spec.vminsert.enabled) $Values.vmdistributed.enabled -}}
      {{- $tenant := $Values.tenant | default 0 -}}
      {{- $_ := set $endpoint "url" (printf "%s/insert/%d/prometheus/api/v1/write" $endpoint.url (int $tenant)) -}}
    {{- end -}}
    {{- toYaml $endpoint -}}
  {{- end -}}
{{- end -}}

{{- /* VMAlert remotes */ -}}
{{- define "vm.alert.remotes" -}}
  {{- $ctx := . -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $remotes := dict -}}
  {{- $fullname := include "vm.managed.fullname" . -}}
  {{- $_ := set $ctx "style" "managed" -}}
  {{- $vmRemoteWrite := include "vm.prometheus.write" $ctx | fromYaml -}}
  {{- if and $Values.vmalert.remoteWriteVMAgent $Values.vmagent.enabled -}}
    {{- $_ := set $ctx "appKey" (list "vmagent" "spec") -}}
    {{- $vmRemoteWrite = dict "url" (printf "%s/api/v1/write" (include "vm.url" $ctx)) -}}
    {{- $_ := unset $ctx "appKey" -}}
  {{- end -}}
  {{- with $vmRemoteWrite -}}
    {{- $_ := set $remotes "remoteWrite" . -}}
  {{- end -}}
  {{- $vmReadEndpoint := fromYaml (include "vm.prometheus.read" $ctx) -}}
  {{- $vlReadEndpoint := fromYaml (include "vl.read.endpoint" $ctx) -}}
  {{- with $vmReadEndpoint -}}
    {{- $_ := set $remotes "remoteRead" . -}}
  {{- end -}}
  {{- if and $vmReadEndpoint.url $vlReadEndpoint.url -}}
    {{- $_ := set $ctx "appKey" (list "internal" "vmauth" "spec") -}}
    {{- $_ := set $ctx "fullname" (include "vm.fullname" $ctx) -}}
    {{- $_ := set $remotes "datasource" (dict "url" (include "vm.url" $ctx)) -}}
    {{- $_ := unset $ctx "appKey" -}}
    {{- $_ := unset $ctx "fullname" -}}
  {{- else if $vmReadEndpoint.url -}}
    {{- $_ := set $remotes "datasource" $vmReadEndpoint -}}
  {{- else if $vlReadEndpoint.url -}}
    {{- $_ := set $remotes "datasource" $vlReadEndpoint -}}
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
    {{- $configName := printf "%s-additional-notifier" $fullname -}}
    {{- $notifierConfigRef := dict "name" $configName "key" "notifier-configs.yaml" -}}
    {{- $_ := set $remotes "notifierConfigRef" $notifierConfigRef -}}
  {{- else if $Values.alertmanager.enabled -}}
    {{- $notifiers := list -}}
    {{- $appSecure := not (empty ((($Values.alertmanager).spec).webConfig).tls_server_config) -}}
    {{- $_ := set $ctx "appKey" (list "alertmanager" "spec") -}}
    {{- $_ := set $ctx "kindOverride" "vmalertmanager" -}}
    {{- $_ := set $ctx "appSecure" $appSecure -}}
    {{- $_ := set $ctx "appRoute" (($Values.alertmanager).spec).routePrefix -}}
    {{- $alertManagerReplicas := $Values.alertmanager.spec.replicaCount | default 1 | int -}}
    {{- range until $alertManagerReplicas -}}
      {{- $_ := set $ctx "appIdx" . -}}
      {{- $notifier := mergeOverwrite (deepCopy ($Values.vmalert.notifierConfig | default dict)) (dict "url" (include "vm.url" $ctx)) -}}
      {{- $notifiers = append $notifiers $notifier -}}
      {{- $_ := unset $ctx "appIdx" }}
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

{{- /* VMAlert spec */ -}}
{{- define "vm.alert.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $Chart := (.helm).Chart | default .Chart }}
  {{- $image := include "vm.cr.image" . | fromYaml }}
  {{- $extraArgs := dict "remoteWrite.disablePathAppend" "true" -}}
  {{- $fullname := include "vm.managed.fullname" . }}
  {{- if $Values.vmalert.templateFiles -}}
    {{- $ruleTmpl := printf "/etc/vm/configs/%s-extra-tpl/*.tmpl" $fullname -}}
    {{- $_ := set $extraArgs "rule.templates" $ruleTmpl -}}
  {{- end -}}
  {{- $vmAlertTemplates := include "vm.alert.templates" . | fromYaml -}}
  {{- $vmAlertRemotes := include "vm.alert.remotes" . | fromYaml -}}
  {{- $spec := dict "extraArgs" $extraArgs -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $spec "license" (fromYaml .) -}}
  {{- end -}}
  {{- with concat ($vmAlertRemotes.notifiers | default list) ($Values.vmalert.spec.notifiers | default list) }}
    {{- $_ := set $vmAlertRemotes "notifiers" . }}
  {{- end }}
  {{- $spec := deepCopy (omit $Values.vmalert.spec "notifiers") | mergeOverwrite $vmAlertRemotes | mergeOverwrite $vmAlertTemplates | mergeOverwrite $spec }}
  {{- if not (or (hasKey $spec "notifier") (hasKey $spec "notifiers") (hasKey $spec "notifierConfigRef") (hasKey $spec.extraArgs "notifier.blackhole")) }}
    {{- fail "Neither `notifier`, `notifiers` nor `notifierConfigRef` is set for vmalert. If it's intentionally please consider setting `.vmalert.spec.extraArgs.['notifier.blackhole']` to `'true'`"}}
  {{- end }}
  {{- $output := deepCopy (omit $Values.vmalert.spec "notifiers") | mergeOverwrite $vmAlertRemotes | mergeOverwrite $vmAlertTemplates | mergeOverwrite $spec -}}
  {{- if or $Values.grafana.enabled $Values.external.grafana.host }}
    {{- if not (index $output.extraArgs "external.alert.source") -}}
      {{- $alertSourceTpl := `{"datasource":%q,"queries":[{"expr":{{"{{"}} .Expr|jsonEscape|queryEscape {{"}}"}},"refId":"A"}],"range":{"from":"{{"{{"}} .ActiveAt.UnixMilli {{"}}"}}","to":"now"}}` -}}
      {{- $alertSource := "" -}}
      {{- if $Values.external.grafana.host -}}
        {{- $alertSource = printf $alertSourceTpl $Values.external.grafana.datasource -}}
      {{- else -}}
        {{- $alertSource = printf $alertSourceTpl (index $Values.defaultDatasources.victoriametrics.datasources 0 "name") -}}
      {{- end -}}
      {{- $_ := set $output.extraArgs "external.alert.source" (printf "explore?left=%s" $alertSource) -}}
    {{- end -}}
    {{- if not (index $output.extraArgs "external.url") -}}
      {{- $_ := set $output.extraArgs "external.url" (include "vm-k8s-stack.grafana.addr" .) -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $output "image" $image -}}
  {{- tpl ($output | toYaml) . -}}
{{- end -}}

{{- /* VM Agent remoteWrites */ -}}
{{- /* VMAgent/VLAgent spec. Accepts optional .agentKey and .writeEndpoint on context;
     defaults to vmagent with vm.prometheus.write when unset. */ -}}
{{- define "vm.agent.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $agentKey := .agentKey | default "vmagent" -}}
  {{- $agentValues := index $Values $agentKey -}}
  {{- $image := include "vm.cr.image" . | fromYaml }}
  {{- $remoteWrites := $agentValues.additionalRemoteWrites | default list }}
  {{- $rws := $agentValues.spec.remoteWrite | default list }}
  {{- $writeEndpoint := .writeEndpoint | default (include "vm.prometheus.write" .) -}}
  {{- with $writeEndpoint -}}
    {{- if $rws -}}
      {{- $rws = prepend (slice $rws 1) (mergeOverwrite (fromYaml .) (deepCopy (first $rws))) -}}
    {{- else -}}
      {{- $rws = append $rws (fromYaml .) -}}
    {{- end -}}
  {{- end -}}
  {{- $remoteWrites = concat $remoteWrites $rws }}
  {{- $spec := dict "remoteWrite" $remoteWrites -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $spec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $output := mergeOverwrite (deepCopy $agentValues.spec) (deepCopy $spec) -}}
  {{- $_ := set $output "image" $image -}}
  {{- tpl ($output | toYaml) . -}}
{{- end }}

{{- /* Populates .vm, .vl and .vt on the context with read/write URL components */ -}}
{{- define "vm.auth.context" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $_ := set . "style" "managed" -}}
  {{- $vm := dict -}}
  {{- $vmRead := fromYaml (include "vm.read.endpoint" .) -}}
  {{- if $vmRead.url -}}
    {{- $url := urlParse $vmRead.url -}}
    {{- if and $Values.vmcluster.enabled $Values.vmcluster.spec.vmselect.enabled -}}
      {{- $_ := set $url "path" (printf "%s/select" $url.path) -}}
    {{- end -}}
    {{- $_ := set $vm "read" $url -}}
  {{- end -}}
  {{- $vmWrite := fromYaml (include "vm.write.endpoint" .) -}}
  {{- if $vmWrite.url -}}
    {{- $url := urlParse $vmWrite.url -}}
    {{- if and $Values.vmcluster.enabled $Values.vmcluster.spec.vminsert.enabled -}}
      {{- $_ := set $url "path" (printf "%s/insert" $url.path) -}}
    {{- end -}}
    {{- $_ := set $vm "write" $url -}}
  {{- end -}}
  {{- $_ := set . "vm" $vm -}}
  {{- $vl := dict -}}
  {{- $vlRead := fromYaml (include "vl.read.endpoint" .) -}}
  {{- if $vlRead.url -}}
    {{- $_ := set $vl "read" (urlParse $vlRead.url) -}}
  {{- end -}}
  {{- $vlWrite := fromYaml (include "vl.write.endpoint" .) -}}
  {{- if $vlWrite.url -}}
    {{- $_ := set $vl "write" (urlParse $vlWrite.url) -}}
  {{- end -}}
  {{- $_ := set . "vl" $vl -}}
  {{- $vt := dict -}}
  {{- $vtRead := fromYaml (include "vt.read.endpoint" .) -}}
  {{- if $vtRead.url -}}
    {{- $_ := set $vt "read" (urlParse $vtRead.url) -}}
  {{- end -}}
  {{- $vtWrite := fromYaml (include "vt.write.endpoint" .) -}}
  {{- if $vtWrite.url -}}
    {{- $_ := set $vt "write" (urlParse $vtWrite.url) -}}
  {{- end -}}
  {{- $_ := set . "vt" $vt -}}
{{- end -}}

{{- /* Default targetRefs for unauthorizedUserAccessSpec */ -}}
{{- define "vm.auth.targetRefs" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $refs := list -}}
  {{- if $Values.vmsingle.enabled -}}
    {{- $ctx := dict "helm" .helm "appKey" (list "vmsingle" "spec") -}}
    {{- $refs = append $refs (dict "crd" (dict "kind" "VMSingle" "name" (include "vm.cr.fullname" $ctx) "namespace" (include "vm.namespace" $ctx))) -}}
  {{- else -}}
    {{- if and $Values.vmcluster.enabled $Values.vmcluster.spec.vmselect.enabled -}}
      {{- $ctx := dict "helm" .helm "appKey" (list "vmcluster" "spec") -}}
      {{- $refs = append $refs (dict "crd" (dict "kind" "VMCluster/vmselect" "name" (include "vm.cr.fullname" $ctx) "namespace" (include "vm.namespace" $ctx))) -}}
    {{- else -}}
      {{- with .vm.read -}}
        {{- $refs = append $refs (dict "static" (dict "url" (printf "%s/" (urlJoin (omit . "path")))) "paths" (list (printf "%s/.*" .path))) -}}
      {{- end -}}
    {{- end -}}
    {{- if and $Values.vmcluster.enabled $Values.vmcluster.spec.vminsert.enabled -}}
      {{- $ctx := dict "helm" .helm "appKey" (list "vmcluster" "spec") -}}
      {{- $refs = append $refs (dict "crd" (dict "kind" "VMCluster/vminsert" "name" (include "vm.cr.fullname" $ctx) "namespace" (include "vm.namespace" $ctx))) -}}
    {{- else -}}
      {{- with .vm.write -}}
        {{- $refs = append $refs (dict "static" (dict "url" (printf "%s/" (urlJoin (omit . "path")))) "paths" (list (printf "%s/.*" .path))) -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- toYaml $refs -}}
{{- end -}}

{{- /* VMAuth spec */ -}}
{{- define "vm.auth.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $image := include "vm.cr.image" . | fromYaml }}
  {{- include "vm.auth.context" . -}}
  {{- $spec := deepCopy $Values.vmauth.spec }}
  {{- if $spec.unauthorizedUserAccessSpec }}
    {{- if $spec.unauthorizedUserAccessSpec.disabled }}
      {{- $_ := unset $spec "unauthorizedUserAccessSpec" }}
    {{- else -}}
      {{- $_ := unset $spec.unauthorizedUserAccessSpec "disabled" }}
      {{- if not (or $spec.unauthorizedUserAccessSpec.url_map $spec.unauthorizedUserAccessSpec.url_prefix $spec.unauthorizedUserAccessSpec.targetRefs) -}}
        {{- $targetRefs := fromYamlArray (include "vm.auth.targetRefs" .) -}}
        {{- if $targetRefs -}}
          {{- $_ := set $spec.unauthorizedUserAccessSpec "targetRefs" $targetRefs -}}
        {{- end -}}
      {{- end -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $spec "image" $image -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $spec "license" (fromYaml .) -}}
  {{- end -}}
  {{- tpl (toYaml $spec) . -}}
{{- end -}}

{{- /* Alermanager spec */ -}}
{{- define "vm.alertmanager.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $fullname := include "vm.managed.fullname" . -}}
  {{- $app := $Values.alertmanager }}
  {{- $spec := $app.spec -}}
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

{{- /* Single spec */ -}}
{{- define "vm.single.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $Chart := (.helm).Chart | default .Chart }}
  {{- $image := include "vm.cr.image" . | fromYaml }}
  {{- $extraArgs := dict -}}
  {{- $_ := set . "style" "managed" -}}
  {{- if $Values.vmalert.enabled }}
    {{- $_ := set . "appKey" (list "vmalert" "spec") }}
    {{- $_ := set $extraArgs "vmalert.proxyURL" (include "vm.url" .) -}}
  {{- end -}}
  {{- $spec := dict "extraArgs" $extraArgs -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $spec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $output := deepCopy $Values.vmsingle.spec | mergeOverwrite $spec -}}
  {{- $_ := set $output "image" $image -}}
  {{- tpl ($output | toYaml) . -}}
{{- end }}

{{- /* Cluster spec */ -}}
{{- define "vm.select.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $Chart := (.helm).Chart | default .Chart }}
  {{- $extraArgs := dict -}}
  {{- $_ := set . "style" "managed" -}}
  {{- if $Values.vmalert.enabled -}}
    {{- $_ := set . "appKey" (list "vmalert" "spec") -}}
    {{- $_ := set $extraArgs "vmalert.proxyURL" (include "vm.url" .) -}}
  {{- end -}}
  {{- $spec := dict "extraArgs" $extraArgs -}}
  {{- toYaml $spec -}}
{{- end -}}

{{- define "vm.cluster.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $Chart := (.helm).Chart | default .Chart }}
  {{- $selectSpec := include "vm.select.spec" . | fromYaml -}}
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
  {{- $selectSpec := include "vm.select.spec" . | fromYaml -}}
  {{- $distributedSpec := deepCopy (($Values.vmdistributed).spec | default dict) -}}
  {{- $clusterSpec := deepCopy ((($distributedSpec.zoneCommon).vmcluster).spec | default dict) -}}
  {{- $clusterSpec = mergeOverwrite (dict "clusterVersion" (printf "%s-cluster" (include "vm.image.tag" .))) $clusterSpec -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $distributedSpec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $_ := include "vm.stack.cluster.images" (dict "helm" .helm "spec" $clusterSpec "components" (list "vmselect" "vminsert" "vmstorage")) }}
  {{- $clusterSpec = mergeOverwrite (dict "vmselect" $selectSpec) $clusterSpec }}
  {{- $zoneCommon := $distributedSpec.zoneCommon | default dict }}
  {{- $_ := set $distributedSpec "zoneCommon" $zoneCommon }}
  {{- $_ := set $zoneCommon "vmcluster" ($zoneCommon.vmcluster | default dict) }}
  {{- $_ := set $zoneCommon.vmcluster "spec" $clusterSpec }}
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

{{- /* Datasources */ -}}
{{- define "vm.data.sources" -}}
  {{- $ctx := . }}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $datasources := $Values.defaultDatasources.extra | default list -}}
  {{- $vmReadEndpoint := include "vm.prometheus.read" $ctx -}}
  {{- $vlReadEndpoint := include "vl.read.endpoint" $ctx -}}
  {{- $vtReadEndpoint := include "vt.read.endpoint" $ctx -}}
  {{- if $vmReadEndpoint -}}
    {{- $readEndpoint := fromYaml $vmReadEndpoint -}}
    {{- $defaultDatasources := list -}}
    {{- range $ds := $Values.defaultDatasources.victoriametrics.datasources }}
      {{- $_ := set $ds "url" $readEndpoint.url -}}
      {{- $defaultDatasources = append $defaultDatasources $ds -}}
    {{- end }}
    {{- $datasources = concat $datasources $defaultDatasources -}}
  {{- end -}}
  {{- if $vlReadEndpoint -}}
    {{- $readEndpoint := fromYaml $vlReadEndpoint -}}
    {{- $defaultDatasources := list -}}
    {{- range $ds := $Values.defaultDatasources.victorialogs.datasources }}
      {{- $_ := set $ds "url" $readEndpoint.url -}}
      {{- $defaultDatasources = append $defaultDatasources $ds -}}
    {{- end }}
    {{- $datasources = concat $datasources $defaultDatasources -}}
  {{- end -}}
  {{- if $vtReadEndpoint -}}
    {{- $readEndpoint := fromYaml $vtReadEndpoint -}}
    {{- $defaultDatasources := list -}}
    {{- range $ds := $Values.defaultDatasources.victoriatraces.datasources }}
      {{- $_ := set $ds "url" (printf "%s/select/jaeger" $readEndpoint.url) -}}
      {{- $defaultDatasources = append $defaultDatasources $ds -}}
    {{- end }}
    {{- $datasources = concat $datasources $defaultDatasources -}}
  {{- end -}}
  {{- if $Values.alertmanager.enabled -}}
    {{- range $ds := $Values.defaultDatasources.alertmanager.datasources }}
      {{- $appSecure := not (empty ((($Values.alertmanager).spec).webConfig).tls_server_config) -}}
      {{- $_ := set $ctx "appKey" (list "alertmanager" "spec") -}}
      {{- $_ := set $ctx "kindOverride" "vmalertmanager" -}}
      {{- $_ := set $ctx "style" "managed" -}}
      {{- $_ := set $ctx "appSecure" $appSecure -}}
      {{- $_ := set $ctx "appRoute" (($Values.alertmanager).spec).routePrefix -}}
      {{- $_ := set $ds "url" (include "vm.url" $ctx) -}}
      {{- $_ := set $ds "type" "alertmanager" -}}
      {{- $datasources = append $datasources $ds -}}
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

{{- define "vl.read.endpoint" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $endpoint := dict -}}
  {{- $_ := set . "style" "managed" -}}
  {{- if $Values.vlsingle.enabled -}}
    {{- $_ := set . "appKey" (list "vlsingle" "spec") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if and $Values.vlcluster.enabled $Values.vlcluster.spec.vlselect.enabled -}}
    {{- $_ := set . "appKey" (list "vlcluster" "spec" "vlselect") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if $Values.vldistributed.enabled -}}
    {{- $_ := set . "appKey" (list "vldistributed" "spec" "vmauth" "spec") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if $Values.external.vl.read.url -}}
    {{- $_ := set $endpoint "url" ((($Values.external).vl).read).url -}}
  {{- end -}}
  {{- with $endpoint -}}
    {{- toYaml . -}}
  {{- end -}}
{{- end }}

{{- define "vl.write.endpoint" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $endpoint := dict -}}
  {{- $_ := set . "style" "managed" -}}
  {{- if $Values.vlsingle.enabled -}}
    {{- $_ := set . "appKey" (list "vlsingle" "spec") -}}
    {{- $baseURL := include "vm.url" . -}}
    {{- $_ := set $endpoint "url" (printf "%s/insert/native" $baseURL) -}}
  {{- else if and $Values.vlcluster.enabled $Values.vlcluster.spec.vlinsert.enabled -}}
    {{- $_ := set . "appKey" (list "vlcluster" "spec" "vlinsert") -}}
    {{- $baseURL := include "vm.url" . -}}
    {{- $_ := set $endpoint "url" (printf "%s/insert/native" $baseURL) -}}
  {{- else if $Values.vldistributed.enabled -}}
    {{- $_ := set . "appKey" (list "vldistributed" "spec" "vmauth" "spec") -}}
    {{- $baseURL := include "vm.url" . -}}
    {{- $_ := set $endpoint "url" (printf "%s/insert/native" $baseURL) -}}
  {{- else if $Values.external.vl.write.url -}}
    {{- $endpoint = $Values.external.vl.write -}}
  {{- end -}}
  {{- with $endpoint -}}
    {{- toYaml . -}}
  {{- end -}}
{{- end -}}

{{- /* VLAgent spec */ -}}
{{- define "vl.agent.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $agentValues := $Values.vlagent -}}
  {{- $remoteWrites := $agentValues.additionalRemoteWrites | default list }}
  {{- $rws := $agentValues.spec.remoteWrite | default list }}
  {{- $writeEndpoint := include "vl.write.endpoint" . -}}
  {{- with $writeEndpoint -}}
    {{- if $rws -}}
      {{- $rws = prepend (slice $rws 1) (mergeOverwrite (fromYaml .) (deepCopy (first $rws))) -}}
    {{- else -}}
      {{- $rws = append $rws (fromYaml .) -}}
    {{- end -}}
  {{- end -}}
  {{- $remoteWrites = concat $remoteWrites $rws }}
  {{- $spec := dict "remoteWrite" $remoteWrites -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $spec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $mergedSpec := mergeOverwrite (deepCopy $agentValues.spec) (deepCopy $spec) -}}
  {{- $_ := include "vm.stack.spec.image" (dict "helm" .helm "spec" $mergedSpec "key" "logs") -}}
  {{- $mergedSpec | toYaml -}}
{{- end }}

{{- /* VLSingle spec */ -}}
{{- define "vl.single.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $extraArgs := dict -}}
  {{- if $Values.vmalert.enabled }}
    {{- $_ := set . "appKey" (list "vmalert" "spec") }}
    {{- $_ := set $extraArgs "vmalert.proxyURL" (include "vm.url" .) -}}
  {{- end -}}
  {{- $spec := dict "extraArgs" $extraArgs -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $spec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $mergedSpec := deepCopy $Values.vlsingle.spec | mergeOverwrite $spec -}}
  {{- $_ := include "vm.stack.spec.image" (dict "helm" .helm "spec" $mergedSpec "key" "logs") -}}
  {{- $mergedSpec | toYaml -}}
{{- end }}

{{- /* VLCluster select spec */ -}}
{{- define "vl.select.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $extraArgs := dict -}}
  {{- if $Values.vmalert.enabled -}}
    {{- $_ := set . "appKey" (list "vmalert" "spec") -}}
    {{- $_ := set $extraArgs "vmalert.proxyURL" (include "vm.url" .) -}}
  {{- end -}}
  {{- $spec := dict "extraArgs" $extraArgs -}}
  {{- toYaml $spec -}}
{{- end -}}

{{- /* VLCluster spec */ -}}
{{- define "vl.cluster.spec" -}}
  {{- $Values := (.helm).Values | default .Values }}
  {{- $clusterSpec := deepCopy $Values.vlcluster.spec -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $clusterSpec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $_ := include "vm.stack.cluster.images" (dict "helm" .helm "spec" $clusterSpec "components" (list "vlselect" "vlinsert" "vlstorage") "key" "logs") }}
  {{- $clusterSpec = mergeOverwrite (dict "vlselect" (include "vl.select.spec" . | fromYaml)) $clusterSpec }}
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
  {{- $selectSpec := include "vl.select.spec" . | fromYaml -}}
  {{- $distributedSpec := deepCopy (($Values.vldistributed).spec | default dict) -}}
  {{- $clusterSpec := deepCopy ((($distributedSpec.zoneCommon).vlcluster).spec | default dict) -}}
  {{- with (include "vm.license.global" .) -}}
    {{- $_ := set $distributedSpec "license" (fromYaml .) -}}
  {{- end -}}
  {{- $_ := include "vm.stack.cluster.images" (dict "helm" .helm "spec" $clusterSpec "components" (list "vlselect" "vlinsert" "vlstorage") "key" "logs") }}
  {{- $clusterSpec = mergeOverwrite (dict "vlselect" $selectSpec) $clusterSpec }}
  {{- $zoneCommon := $distributedSpec.zoneCommon | default dict }}
  {{- $_ := set $distributedSpec "zoneCommon" $zoneCommon }}
  {{- $_ := set $zoneCommon "vlcluster" ($zoneCommon.vlcluster | default dict) }}
  {{- $_ := set $zoneCommon.vlcluster "spec" $clusterSpec }}
  {{- $_ := include "vm.stack.variant.images" (dict "helm" .helm "specs" (list ($zoneCommon.vlagent).spec ($zoneCommon.vlsingle).spec) "key" "logs") }}
  {{- tpl (toYaml $distributedSpec) . -}}
{{- end -}}

{{- define "vt.read.endpoint" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $endpoint := dict -}}
  {{- $_ := set . "style" "managed" -}}
  {{- if $Values.vtsingle.enabled -}}
    {{- $_ := set . "appKey" (list "vtsingle" "spec") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if and $Values.vtcluster.enabled $Values.vtcluster.spec.vtselect.enabled -}}
    {{- $_ := set . "appKey" (list "vtcluster" "spec" "vtselect") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if $Values.external.vt.read.url -}}
    {{- $_ := set $endpoint "url" ((($Values.external).vt).read).url -}}
  {{- end -}}
  {{- with $endpoint -}}
    {{- toYaml . -}}
  {{- end -}}
{{- end }}

{{- define "vt.write.endpoint" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $endpoint := dict -}}
  {{- $_ := set . "style" "managed" -}}
  {{- if $Values.vtsingle.enabled -}}
    {{- $_ := set . "appKey" (list "vtsingle" "spec") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if and $Values.vtcluster.enabled $Values.vtcluster.spec.vtinsert.enabled -}}
    {{- $_ := set . "appKey" (list "vtcluster" "spec" "vtinsert") -}}
    {{- $_ := set $endpoint "url" (include "vm.url" .) -}}
  {{- else if $Values.external.vt.write.url -}}
    {{- $endpoint = $Values.external.vt.write -}}
  {{- end -}}
  {{- with $endpoint -}}
    {{- toYaml . -}}
  {{- end -}}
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

{{- /* targetRefs for internal VMAuth: /select/logsql/.* routes to VL, everything else to VM */ -}}
{{- define "vm.auth.internal.targetRefs" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- $refs := list -}}
  {{- if $Values.vlsingle.enabled -}}
    {{- $ctx := dict "helm" .helm "appKey" (list "vlsingle" "spec") -}}
    {{- $refs = append $refs (dict "crd" (dict "kind" "VLSingle" "name" (include "vm.cr.fullname" $ctx) "namespace" (include "vm.namespace" $ctx)) "paths" (list "/select/logsql/.*")) -}}
  {{- else if and $Values.vlcluster.enabled $Values.vlcluster.spec.vlselect.enabled -}}
    {{- $ctx := dict "helm" .helm "appKey" (list "vlcluster" "spec") -}}
    {{- $refs = append $refs (dict "crd" (dict "kind" "VLCluster/vlselect" "name" (include "vm.cr.fullname" $ctx) "namespace" (include "vm.namespace" $ctx)) "paths" (list "/select/logsql/.*")) -}}
  {{- else -}}
    {{- with .vl.read -}}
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
    {{- $vmRead := fromYaml (include "vm.prometheus.read" .) -}}
    {{- with $vmRead.url -}}
      {{- $refs = append $refs (dict "static" (dict "url" (printf "%s/" .)) "paths" (list "/.*")) -}}
    {{- end -}}
  {{- end -}}
  {{- toYaml $refs -}}
{{- end -}}

{{- /* VMAuth spec for routing vmalert: /select/logsql/.* → VL, everything else → VM */ -}}
{{- define "vm.auth.internal.spec" -}}
  {{- $Values := (.helm).Values | default .Values -}}
  {{- include "vm.auth.context" . -}}
  {{- $spec := deepCopy $Values.internal.vmauth.spec -}}
  {{- $uaSpec := $spec.unauthorizedUserAccessSpec | default dict -}}
  {{- if not (or $uaSpec.url_map $uaSpec.url_prefix $uaSpec.targetRefs) -}}
    {{- $targetRefs := fromYamlArray (include "vm.auth.internal.targetRefs" .) -}}
    {{- if $targetRefs -}}
      {{- $_ := set $uaSpec "targetRefs" $targetRefs -}}
    {{- end -}}
  {{- end -}}
  {{- $_ := set $spec "unauthorizedUserAccessSpec" $uaSpec -}}
  {{- tpl (toYaml $spec) . -}}
{{- end -}}
