package main

import (
	"context"
	"testing"

	corev1 "k8s.io/api/core/v1"
	k8serrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	dynamicfake "k8s.io/client-go/dynamic/fake"
	k8sfake "k8s.io/client-go/kubernetes/fake"
	k8stesting "k8s.io/client-go/testing"
)

const testRulesURL = "https://example.com/rules.yaml"

const testRules = `
groups:
  - name: kubelet
    rules:
      - alert: KubeletDown
        expr: up{job="kubelet"} == 0
`

func newTestVMRule(name string, rules []any) *unstructured.Unstructured {
	return &unstructured.Unstructured{Object: map[string]any{
		"apiVersion": "operator.victoriametrics.com/v1beta1",
		"kind":       "VMRule",
		"metadata": map[string]any{
			"name":      name,
			"namespace": "monitoring",
			"labels": map[string]any{
				managedByLabel: managedByValue,
				instanceLabel:  "test",
			},
		},
		"spec": map[string]any{
			"groups": []any{map[string]any{"name": "kubelet", "rules": rules}},
		},
	}}
}

func newFakeSyncClient(dynObjs []runtime.Object, objs ...runtime.Object) (*syncClient, *dynamicfake.FakeDynamicClient, *k8sfake.Clientset) {
	dyn := dynamicfake.NewSimpleDynamicClientWithCustomListKinds(runtime.NewScheme(), map[schema.GroupVersionResource]string{
		vmruleGVR:           "VMRuleList",
		grafanaDashboardGVR: "GrafanaDashboardList",
	}, dynObjs...)
	cs := k8sfake.NewClientset(objs...)
	return &syncClient{
		cs:             cs,
		dyn:            dyn,
		namespace:      "monitoring",
		instance:       "test",
		resourcePrefix: "test",
	}, dyn, cs
}

func failUpdates(fake *k8stesting.Fake, resource string, times int) {
	fake.PrependReactor("update", resource, func(action k8stesting.Action) (bool, runtime.Object, error) {
		if times == 0 {
			return false, nil, nil
		}
		if times > 0 {
			times--
		}
		gr := action.GetResource().GroupResource()
		return true, nil, k8serrors.NewConflict(gr, "test", nil)
	})
}

func countActions(actions []k8stesting.Action, verb, resource string) int {
	n := 0
	for _, a := range actions {
		if a.GetVerb() == verb && a.GetResource().Resource == resource {
			n++
		}
	}
	return n
}

func TestReconcileRules(t *testing.T) {
	type opts struct {
		raw            map[string]string
		updateFailures int
		wantErr        bool
		wantRules      map[string]int
	}
	f := func(o opts) {
		t.Helper()
		existing := []runtime.Object{
			newTestVMRule("test-rule-kubelet", []any{}),
			newTestVMRule("test-rule-other", []any{}),
		}
		kube, dyn, _ := newFakeSyncClient(existing)
		failUpdates(&dyn.Fake, "vmrules", o.updateFailures)
		cfg := &rulesConfig{}
		rawByURL := make(map[string][]byte, len(o.raw))
		for url, body := range o.raw {
			cfg.Sources = append(cfg.Sources, source{URL: url})
			rawByURL[url] = []byte(body)
		}
		err := reconcileRules(context.Background(), kube, cfg, commonConfig{ClusterLabel: "cluster"}, rawByURL, true)
		if o.wantErr != (err != nil) {
			t.Fatalf("unexpected error: %v", err)
		}
		list, err := dyn.Resource(vmruleGVR).Namespace("monitoring").List(context.Background(), metav1.ListOptions{})
		if err != nil {
			t.Fatalf("list vmrules: %v", err)
		}
		got := make(map[string]int, len(list.Items))
		for _, item := range list.Items {
			groups, _, _ := unstructured.NestedSlice(item.Object, "spec", "groups")
			rules, _, _ := unstructured.NestedSlice(groups[0].(map[string]any), "rules")
			got[item.GetName()] = len(rules)
		}
		if len(got) != len(o.wantRules) {
			t.Fatalf("unexpected vmrules: got %v, want %v", got, o.wantRules)
		}
		for name, n := range o.wantRules {
			if got[name] != n {
				t.Fatalf("unexpected rules in vmrule %q: got %v, want %v", name, got, o.wantRules)
			}
		}
	}

	// orphaned vmrule is pruned
	f(opts{
		raw:       map[string]string{testRulesURL: testRules},
		wantRules: map[string]int{"test-rule-kubelet": 1},
	})

	// update conflict is retried
	f(opts{
		raw:            map[string]string{testRulesURL: testRules},
		updateFailures: 1,
		wantRules:      map[string]int{"test-rule-kubelet": 1},
	})

	// persistent update conflict keeps all vmrules
	f(opts{
		raw:            map[string]string{testRulesURL: testRules},
		updateFailures: -1,
		wantErr:        true,
		wantRules:      map[string]int{"test-rule-kubelet": 0, "test-rule-other": 0},
	})

	// parse failure of one source keeps all vmrules
	f(opts{
		raw: map[string]string{
			testRulesURL:                      testRules,
			"https://example.com/broken.yaml": "groups: [",
		},
		wantErr:   true,
		wantRules: map[string]int{"test-rule-kubelet": 1, "test-rule-other": 0},
	})
}

func TestReconcileDashboards(t *testing.T) {
	type opts struct {
		raw            map[string]string
		updateFailures int
		wantErr        bool
		wantConfigMaps []string
	}
	f := func(o opts) {
		t.Helper()
		existing := []runtime.Object{}
		for _, name := range []string{"test-dashboard-overview", "test-dashboard-other"} {
			existing = append(existing, &corev1.ConfigMap{ObjectMeta: metav1.ObjectMeta{
				Name:      name,
				Namespace: "monitoring",
				Labels: map[string]string{
					managedByLabel: managedByValue,
					instanceLabel:  "test",
				},
			}})
		}
		kube, _, cs := newFakeSyncClient(nil, existing...)
		failUpdates(&cs.Fake, "configmaps", o.updateFailures)
		cfg := &dashboardsConfig{Common: dashboardsCommonConfig{Grafana: grafanaConfig{
			LabelName:  "grafana_dashboard",
			LabelValue: "1",
			Datasource: "prometheus",
		}}}
		rawByURL := make(map[string][]byte, len(o.raw))
		for url, body := range o.raw {
			cfg.Sources = append(cfg.Sources, source{URL: url})
			rawByURL[url] = []byte(body)
		}
		err := reconcileDashboards(context.Background(), kube, cfg, commonConfig{ClusterLabel: "cluster"}, rawByURL, true)
		if o.wantErr != (err != nil) {
			t.Fatalf("unexpected error: %v", err)
		}
		list, err := cs.CoreV1().ConfigMaps("monitoring").List(context.Background(), metav1.ListOptions{})
		if err != nil {
			t.Fatalf("list configmaps: %v", err)
		}
		got := make(map[string]bool, len(list.Items))
		for _, item := range list.Items {
			got[item.Name] = true
		}
		if len(got) != len(o.wantConfigMaps) {
			t.Fatalf("unexpected configmaps: got %v, want %v", got, o.wantConfigMaps)
		}
		for _, name := range o.wantConfigMaps {
			if !got[name] {
				t.Fatalf("configmap %q is missing: got %v", name, got)
			}
		}
		if !o.wantErr && countActions(cs.Actions(), "update", "configmaps") == 0 {
			t.Fatalf("expected configmap update")
		}
	}

	overview := `{"title":"Overview","panels":[],"templating":{"list":[]}}`

	// orphaned dashboard is pruned
	f(opts{
		raw:            map[string]string{"https://example.com/overview.json": overview},
		wantConfigMaps: []string{"test-dashboard-overview"},
	})

	// update conflict is retried
	f(opts{
		raw:            map[string]string{"https://example.com/overview.json": overview},
		updateFailures: 2,
		wantConfigMaps: []string{"test-dashboard-overview"},
	})

	// persistent update conflict keeps all dashboards
	f(opts{
		raw:            map[string]string{"https://example.com/overview.json": overview},
		updateFailures: -1,
		wantErr:        true,
		wantConfigMaps: []string{"test-dashboard-overview", "test-dashboard-other"},
	})

	// broken item of a multi-dashboard source keeps all dashboards
	f(opts{
		raw: map[string]string{
			"https://example.com/overview.json": overview,
			"https://example.com/broken.yaml": `
items:
- data:
    other.json: 'not json'
`,
		},
		wantErr:        true,
		wantConfigMaps: []string{"test-dashboard-overview", "test-dashboard-other"},
	})
}
