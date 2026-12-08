{{- define "vm.object.metadata" -}}
name: {{ .name | default (include "vm.plain.fullname" .ctx) }}
namespace: {{ include "vm.namespace" .ctx }}
labels: {{ include "vm.labels" (merge (dict "extraLabels" (deepCopy (.labels | default dict))) (omit .ctx "extraLabels")) | nindent 2 }}
{{- with include "vm.annotations" (merge (dict "extraAnnotations" (deepCopy (.annotations | default dict))) (omit .ctx "extraAnnotations")) }}
annotations: {{ . | nindent 2 }}
{{- end }}
{{- end -}}

{{- define "vm.object.selector" -}}
{{- include "vm.selectorLabels" (omit .ctx "extraLabels") -}}
{{- end -}}

{{- define "vm.service.port" -}}
{{- $service := .service | default dict -}}
{{- $name := "http" -}}
{{- $addrFlag := (.extraArgs | default dict).httpListenAddr -}}
{{- if empty $addrFlag -}}
  {{- $addrFlag = include "vm.addr.primary" .http -}}
  {{- range .http -}}
    {{- if .primary -}}
      {{- $name = .name -}}
    {{- end -}}
  {{- end -}}
{{- end -}}
{{- $port := dig $name "port" "" ($service.portOverrides | default dict) | default ($service.servicePort | default (include "vm.port.from.flag" (dict "flag" $addrFlag "default" ""))) -}}
{{- if empty $port -}}
  {{- fail "unable to detect service port: set `service.servicePort`, `extraArgs.httpListenAddr` or an `http` item with `primary: true`" -}}
{{- end -}}
{{- $port -}}
{{- end -}}

{{- define "vm.pdb" -}}
{{- $pdb := .pdb -}}
{{- $hasMin := and (not (kindIs "invalid" $pdb.minAvailable)) (ne (toString $pdb.minAvailable) "") -}}
{{- $hasMax := and (not (kindIs "invalid" $pdb.maxUnavailable)) (ne (toString $pdb.maxUnavailable) "") -}}
{{- if and $hasMin $hasMax -}}
  {{- fail "podDisruptionBudget.minAvailable and podDisruptionBudget.maxUnavailable are mutually exclusive" -}}
{{- end -}}
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata: {{ include "vm.object.metadata" (dict "ctx" .ctx "name" .name "labels" .labels "annotations" $pdb.annotations) | nindent 2 }}
spec:
  {{- if $hasMin }}
  minAvailable: {{ $pdb.minAvailable }}
  {{- end }}
  {{- if $hasMax }}
  maxUnavailable: {{ $pdb.maxUnavailable }}
  {{- end }}
  {{- with $pdb.unhealthyPodEvictionPolicy }}
  unhealthyPodEvictionPolicy: {{ . }}
  {{- end }}
  selector:
    matchLabels: {{ include "vm.object.selector" . | nindent 6 }}
{{- end -}}

{{- define "vm.hpa" -}}
{{- $hpa := .hpa -}}
{{- $name := .name | default (include "vm.plain.fullname" .ctx) -}}
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata: {{ include "vm.object.metadata" (dict "ctx" .ctx "name" $name "labels" .labels "annotations" $hpa.annotations) | nindent 2 }}
spec:
  maxReplicas: {{ $hpa.maxReplicas }}
  minReplicas: {{ $hpa.minReplicas }}
  scaleTargetRef:
    apiVersion: apps/v1
    kind: {{ .kind }}
    name: {{ $name }}
  {{- with $hpa.metrics }}
  metrics: {{ toYaml . | nindent 4 }}
  {{- end }}
  {{- with $hpa.behavior }}
  behavior: {{ toYaml . | nindent 4 }}
  {{- end }}
{{- end -}}

{{- define "vm.vpa" -}}
{{- $vpa := .vpa -}}
{{- $name := .name | default (include "vm.plain.fullname" .ctx) -}}
{{- $Capabilities := (.ctx.helm).Capabilities | default .ctx.Capabilities -}}
{{- if $Capabilities.APIVersions.Has "autoscaling.k8s.io/v1" -}}
apiVersion: autoscaling.k8s.io/v1
kind: VerticalPodAutoscaler
metadata: {{ include "vm.object.metadata" (dict "ctx" .ctx "name" $name "labels" .labels "annotations" $vpa.annotations) | nindent 2 }}
spec:
  {{- with $vpa.recommenders }}
  recommenders: {{ toYaml . | nindent 4 }}
  {{- end }}
  targetRef:
    apiVersion: apps/v1
    kind: {{ .kind }}
    name: {{ $name }}
  {{- with $vpa.updatePolicy }}
  updatePolicy: {{ toYaml . | nindent 4 }}
  {{- end }}
  {{- with $vpa.resourcePolicy }}
  resourcePolicy: {{ toYaml . | nindent 4 }}
  {{- end }}
{{- end -}}
{{- end -}}

{{- define "vm.networkPolicy" -}}
{{- $np := .networkPolicy -}}
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {{ include "vm.object.metadata" (dict "ctx" .ctx "name" .name "labels" .labels "annotations" $np.annotations) | nindent 2 }}
spec:
  podSelector:
    matchLabels: {{ include "vm.object.selector" . | nindent 6 }}
  {{- with $np.policyTypes }}
  policyTypes: {{ toYaml . | nindent 4 }}
  {{- end }}
  {{- with $np.ingress }}
  ingress: {{ toYaml . | nindent 4 }}
  {{- end }}
  {{- with $np.egress }}
  egress: {{ toYaml . | nindent 4 }}
  {{- end }}
{{- end -}}

{{- define "vm.serviceAccount" -}}
{{- $sa := .serviceAccount -}}
{{- $name := tpl ($sa.name | default (.name | default (include "vm.plain.fullname" .ctx))) .ctx -}}
apiVersion: v1
kind: ServiceAccount
metadata: {{ include "vm.object.metadata" (dict "ctx" .ctx "name" $name "labels" .labels "annotations" $sa.annotations) | nindent 2 }}
{{- if not (kindIs "invalid" .automount) }}
automountServiceAccountToken: {{ .automount }}
{{- end }}
{{- end -}}

{{- define "vm.ingress" -}}
{{- $ingress := .ingress -}}
{{- $name := .name | default (include "vm.plain.fullname" .ctx) -}}
{{- $root := .ctx.helm | default .ctx -}}
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata: {{ include "vm.object.metadata" (dict "ctx" .ctx "name" $name "labels" .labels "annotations" $ingress.annotations) | nindent 2 }}
spec:
  {{- with $ingress.ingressClassName }}
  ingressClassName: {{ . }}
  {{- end }}
  {{- with $ingress.tls }}
  tls: {{ tpl (toYaml .) $root | nindent 4 }}
  {{- end }}
  rules:
    {{- range $host := $ingress.hosts }}
    {{- $paths := ternary (list $host.path) $host.path (kindIs "string" $host.path) }}
    - host: {{ tpl $host.name $root | quote }}
      http:
        paths:
          {{- range $path := $paths }}
          - path: {{ $path }}
            {{- with $ingress.pathType }}
            pathType: {{ . }}
            {{- end }}
            backend:
              service:
                name: {{ $.service | default $name }}
                port: {{ include "vm.ingress.port" $host | nindent 18 }}
          {{- end }}
    {{- end }}
{{- end -}}

{{- define "vm.route" -}}
{{- $route := .route -}}
{{- $name := .name | default (include "vm.plain.fullname" .ctx) -}}
{{- $root := .ctx.helm | default .ctx -}}
apiVersion: {{ $route.apiVersion | default "gateway.networking.k8s.io/v1" }}
kind: {{ $route.kind | default "HTTPRoute" }}
metadata: {{ include "vm.object.metadata" (dict "ctx" .ctx "name" $name "labels" .labels "annotations" (tpl (toYaml ($route.annotations | default dict)) $root | fromYaml)) | nindent 2 }}
spec:
  {{- with $route.parentRefs }}
  parentRefs: {{ toYaml . | nindent 4 }}
  {{- end }}
  {{- with $route.hostnames }}
  hostnames: {{ tpl (toYaml .) $root | nindent 4 }}
  {{- end }}
  rules:
    {{- with $route.extraRules }}
    {{- tpl (toYaml .) $root | nindent 4 }}
    {{- end }}
    - backendRefs:
        - name: {{ .service | default $name }}
          port: {{ $route.port | default .port }}
          group: ''
          kind: Service
          weight: 1
      {{- with $route.filters }}
      filters: {{ toYaml . | nindent 8 }}
      {{- end }}
      {{- with $route.matches }}
      matches: {{ tpl (toYaml .) $root | nindent 8 }}
      {{- end }}
      {{- with $route.timeouts }}
      timeouts: {{ toYaml . | nindent 8 }}
      {{- end }}
{{- end -}}
