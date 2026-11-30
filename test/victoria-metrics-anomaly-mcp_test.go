package test

import (
	"context"
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/util/wait"
)

// mcpInitializeRequest is a minimal MCP initialize call; the server answers it without contacting vmanomaly.
const mcpInitializeRequest = `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"helm-test","version":"0"}}}`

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
	require.True(t, mcpInitializeSucceeds(t, ctx, cp, mcpName, ""), "MCP request without a token must succeed when mcp.authToken is unset")
}

// TestVictoriaMetricsAnomalyMCPInstallWithAuthToken tests that mcp.authToken makes the server require the bearer token.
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
	require.False(t, mcpInitializeSucceeds(t, ctx, cp, mcpName, ""), "MCP request without a token must be rejected")
	require.False(t, mcpInitializeSucceeds(t, ctx, cp, mcpName, "wrong-token"), "MCP request with a wrong token must be rejected")
	require.True(t, mcpInitializeSucceeds(t, ctx, cp, mcpName, "test-token"), "MCP request with the configured token must succeed")
}

// mcpInitializeSucceeds sends an MCP initialize request to the chart service from a pod in the cluster,
// optionally with a bearer token, and reports whether the server accepted it. The pod reuses the chart
// image, whose busybox wget exits non-zero on HTTP errors such as 401.
func mcpInitializeSucceeds(t *testing.T, ctx context.Context, cp *chartParams, service, token string) bool {
	t.Helper()
	deployment, err := cp.client.AppsV1().Deployments(cp.namespace).Get(ctx, service, metav1.GetOptions{})
	require.NoError(t, err)
	container := deployment.Spec.Template.Spec.Containers[0]

	args := []string{"wget", "-q", "-O", "/dev/null",
		"--header", "Content-Type: application/json",
		"--header", "Accept: application/json, text/event-stream",
	}
	if token != "" {
		args = append(args, "--header", "Authorization: Bearer "+token)
	}
	args = append(args, "--post-data", mcpInitializeRequest,
		fmt.Sprintf("http://%s:%d/mcp", service, container.Ports[0].ContainerPort))

	pod := &corev1.Pod{
		ObjectMeta: metav1.ObjectMeta{GenerateName: "mcp-auth-check-", Namespace: cp.namespace},
		Spec: corev1.PodSpec{
			RestartPolicy: corev1.RestartPolicyNever,
			Containers: []corev1.Container{{
				Name:            "check",
				Image:           container.Image,
				ImagePullPolicy: container.ImagePullPolicy,
				Command:         args,
			}},
		},
	}
	created, err := cp.client.CoreV1().Pods(cp.namespace).Create(ctx, pod, metav1.CreateOptions{})
	require.NoError(t, err)

	var phase corev1.PodPhase
	err = wait.PollUntilContextTimeout(ctx, pollingInterval, resourceWaitTimeout, true, func(ctx context.Context) (bool, error) {
		p, err := cp.client.CoreV1().Pods(cp.namespace).Get(ctx, created.Name, metav1.GetOptions{})
		if err != nil {
			return false, nil
		}
		phase = p.Status.Phase
		return phase == corev1.PodSucceeded || phase == corev1.PodFailed, nil
	})
	require.NoError(t, err, "MCP check pod %s did not finish", created.Name)
	t.Logf("MCP initialize (token set: %t) from pod %s: %s", token != "", created.Name, strings.ToLower(string(phase)))
	return phase == corev1.PodSucceeded
}
