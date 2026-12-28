## Next release

- bump version of VictoriaTraces MCP to [v1.7.0](https://github.com/victoriametrics/mcp-victoriatraces/releases/tag/v1.7.0)
- added `mcp.passthroughHeaders` to forward headers of incoming MCP requests to VictoriaTraces.
- render `serviceAccount.name` templates with the root context, e.g. `{{ .Release.Name }}`. Previously only `{{ .helm.Release.Name }}` rendered, replace `.helm.` with `.` in custom names when upgrading.
- remove unused `nameOverride` from values. It had no effect, because the chart does not support legacy naming.

## v0.3.0

**Release date:** 15 Dec 2026

![Helm: v3](https://img.shields.io/badge/Helm-v3.14%2B-informational?color=informational&logo=helm&link=https%3A%2F%2Fgithub.com%2Fhelm%2Fhelm%2Freleases%2Ftag%2Fv3.14.0) ![AppVersion: v1.6.0](https://img.shields.io/badge/v1.6.0-success?logo=VictoriaMetrics&labelColor=gray)

- bump common chart version 0.4.3 -> 0.4.7
- bump version of VictoriaTraces MCP to [v1.6.0](https://github.com/victoriametrics/mcp-victoriatraces/releases/tag/v1.6.0). The image is now pulled from `ghcr.io/victoriametrics/mcp-victoriatraces`, since newer releases are no longer published to `ghcr.io/victoriametrics-community/mcp-victoriatraces`.
- added `vt.cloudAPIKey` to work with VictoriaMetrics Cloud deployments. It can be a string or a `valueFrom` map to source the key from a `Secret`. `vt.entrypoint` is not required when it's set.

## v0.2.0

**Release date:** 02 Oct 2026

![Helm: v3](https://img.shields.io/badge/Helm-v3.14%2B-informational?color=informational&logo=helm&link=https%3A%2F%2Fgithub.com%2Fhelm%2Fhelm%2Freleases%2Ftag%2Fv3.14.0) ![AppVersion: v1.5.0](https://img.shields.io/badge/v1.5.0-success?logo=VictoriaMetrics&labelColor=gray)

**Update note**: resource labels were aligned with the VictoriaMetrics operator convention: `app.kubernetes.io/name: vtmcp`, `app.kubernetes.io/instance: <release>` and `app.kubernetes.io/component: monitoring`. The Deployment selector is immutable, so delete the Deployment before upgrading: `kubectl delete deployment vtmcp-<release> -n <namespace>` (use the actual Deployment name if `fullnameOverride` is set).

- updated common dependency 0.4.3

## v0.1.0

**Release date:** 30 Sep 2026

![Helm: v3](https://img.shields.io/badge/Helm-v3.14%2B-informational?color=informational&logo=helm&link=https%3A%2F%2Fgithub.com%2Fhelm%2Fhelm%2Freleases%2Ftag%2Fv3.14.0) ![AppVersion: v1.5.0](https://img.shields.io/badge/v1.5.0-success?logo=VictoriaMetrics&labelColor=gray)

- initial release
