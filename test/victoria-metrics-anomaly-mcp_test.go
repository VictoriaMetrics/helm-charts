package test

import (
	"context"
	"fmt"
	"testing"
)

// TestVictoriaMetricsAnomalyMCPInstallDefault tests that the victoria-metrics-anomaly-mcp chart can be installed with default values.
func TestVictoriaMetricsAnomalyMCPInstallDefault(t *testing.T) {
	t.Parallel()
	name := "victoria-metrics-anomaly-mcp"
	cp := chartInstall(t, name, map[string]string{
		"vmanomaly.entrypoint": "http://example.com",
	})
	ctx := context.Background()
	defer chartCleanup(t, ctx, cp)

	mcpName := fmt.Sprintf("vmanomalymcp-%s", cp.releaseName)
	waitUntilDeploymentAvailable(t, ctx, cp.client, cp.namespace, mcpName)
	waitUntilServiceAvailable(t, ctx, cp.client, cp.namespace, mcpName)
}

// TestVictoriaMetricsAnomalyMCPInstallWithAuthToken tests that the chart becomes available with MCP client authentication enabled.
func TestVictoriaMetricsAnomalyMCPInstallWithAuthToken(t *testing.T) {
	t.Parallel()
	name := "victoria-metrics-anomaly-mcp"
	cp := chartInstall(t, name, map[string]string{
		"vmanomaly.entrypoint": "http://example.com",
		"mcp.authToken":        "test-token",
	})
	ctx := context.Background()
	defer chartCleanup(t, ctx, cp)

	mcpName := fmt.Sprintf("vmanomalymcp-%s", cp.releaseName)
	waitUntilDeploymentAvailable(t, ctx, cp.client, cp.namespace, mcpName)
	waitUntilServiceAvailable(t, ctx, cp.client, cp.namespace, mcpName)
}
