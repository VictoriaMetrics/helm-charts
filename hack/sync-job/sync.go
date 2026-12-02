package main

import (
	"context"
	"encoding/json/v2"
	"fmt"
	"io"
	"log"
	"os"

	corev1 "k8s.io/api/core/v1"
	k8serrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/client-go/dynamic"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/rest"
	"k8s.io/client-go/tools/clientcmd"
	"k8s.io/client-go/util/retry"
	"go.yaml.in/yaml/v3"
)

const managedByLabel = "app.kubernetes.io/managed-by"
const managedByValue = "sync-job"
const instanceLabel = "app.kubernetes.io/instance"

var grafanaDashboardGVR = schema.GroupVersionResource{
	Group:    "grafana.integreatly.org",
	Version:  "v1beta1",
	Resource: "grafanadashboards",
}

var vmruleGVR = schema.GroupVersionResource{
	Group:    "operator.victoriametrics.com",
	Version:  "v1beta1",
	Resource: "vmrules",
}

type syncClient struct {
	cs             kubernetes.Interface
	dyn            dynamic.Interface
	namespace      string
	instance       string
	resourcePrefix string
	ownerRef       *metav1.OwnerReference
	out            io.Writer
}

func (k *syncClient) writeManifest(obj any) {
	data, err := yaml.Marshal(obj)
	if err != nil {
		log.Printf("marshal manifest: %v", err)
		return
	}
	fmt.Fprintf(k.out, "---\n%s", data)
}

func newSyncClient(namespace, instance, resourcePrefix string) (*syncClient, error) {
	cfg, err := rest.InClusterConfig()
	if err != nil {
		kubecfg := os.Getenv("KUBECONFIG")
		if kubecfg == "" {
			kubecfg = os.ExpandEnv("$HOME/.kube/config")
		}
		cfg, err = clientcmd.BuildConfigFromFlags("", kubecfg)
		if err != nil {
			return nil, fmt.Errorf("build kube config: %w", err)
		}
	}
	cs, err := kubernetes.NewForConfig(cfg)
	if err != nil {
		return nil, fmt.Errorf("create k8s client: %w", err)
	}
	dyn, err := dynamic.NewForConfig(cfg)
	if err != nil {
		return nil, fmt.Errorf("create dynamic client: %w", err)
	}
	return &syncClient{cs: cs, dyn: dyn, namespace: namespace, instance: instance, resourcePrefix: resourcePrefix}, nil
}

func (k *syncClient) baseLabels() map[string]any {
	labels := map[string]any{managedByLabel: managedByValue}
	if k.instance != "" {
		labels[instanceLabel] = k.instance
	}
	return labels
}

func (k *syncClient) labelSelector() string {
	if k.instance != "" {
		return fmt.Sprintf("%s=%s,%s=%s", managedByLabel, managedByValue, instanceLabel, k.instance)
	}
	return fmt.Sprintf("%s=%s", managedByLabel, managedByValue)
}

func (k *syncClient) applyConfigMap(ctx context.Context, name string, data map[string]string, extraLabels, extraAnnotations map[string]string) error {
	labels := map[string]string{
		managedByLabel: managedByValue,
		instanceLabel:  k.instance,
	}
	for key, val := range extraLabels {
		labels[key] = val
	}
	cm := &corev1.ConfigMap{
		ObjectMeta: metav1.ObjectMeta{
			Name:        name,
			Namespace:   k.namespace,
			Labels:      labels,
			Annotations: extraAnnotations,
		},
		Data: data,
	}
	if k.ownerRef != nil {
		cm.OwnerReferences = []metav1.OwnerReference{*k.ownerRef}
	}
	if k.out != nil {
		cm.TypeMeta = metav1.TypeMeta{APIVersion: "v1", Kind: "ConfigMap"}
		obj, err := runtime.DefaultUnstructuredConverter.ToUnstructured(cm)
		if err != nil {
			return fmt.Errorf("convert ConfigMap to unstructured: %w", err)
		}
		k.writeManifest(obj)
		return nil
	}
	client := k.cs.CoreV1().ConfigMaps(k.namespace)
	return retryOnConflict(func() error {
		existing, err := client.Get(ctx, name, metav1.GetOptions{})
		if k8serrors.IsNotFound(err) {
			cm.ResourceVersion = ""
			_, err = client.Create(ctx, cm, metav1.CreateOptions{})
			return err
		}
		if err != nil {
			return err
		}
		cm.ResourceVersion = existing.ResourceVersion
		_, err = client.Update(ctx, cm, metav1.UpdateOptions{})
		return err
	})
}

func retryOnConflict(fn func() error) error {
	return retry.OnError(retry.DefaultRetry, func(err error) bool {
		return k8serrors.IsConflict(err) || k8serrors.IsAlreadyExists(err)
	}, fn)
}

func applyUnstructured(ctx context.Context, client dynamic.ResourceInterface, obj *unstructured.Unstructured) error {
	data, err := json.Marshal(obj.Object)
	if err != nil {
		return fmt.Errorf("marshal %s %q: %w", obj.GetKind(), obj.GetName(), err)
	}
	if err := obj.UnmarshalJSON(data); err != nil {
		return fmt.Errorf("unmarshal %s %q: %w", obj.GetKind(), obj.GetName(), err)
	}
	return retryOnConflict(func() error {
		existing, err := client.Get(ctx, obj.GetName(), metav1.GetOptions{})
		if k8serrors.IsNotFound(err) {
			obj.SetResourceVersion("")
			_, err = client.Create(ctx, obj, metav1.CreateOptions{})
			return err
		}
		if err != nil {
			return err
		}
		obj.SetResourceVersion(existing.GetResourceVersion())
		_, err = client.Update(ctx, obj, metav1.UpdateOptions{})
		return err
	})
}

func (k *syncClient) deleteConfigMap(ctx context.Context, name string) error {
	err := k.cs.CoreV1().ConfigMaps(k.namespace).Delete(ctx, name, metav1.DeleteOptions{})
	if k8serrors.IsNotFound(err) {
		return nil
	}
	return err
}

func (k *syncClient) listManagedConfigMaps(ctx context.Context) ([]string, error) {
	if k.out != nil {
		return nil, nil
	}
	list, err := k.cs.CoreV1().ConfigMaps(k.namespace).List(ctx, metav1.ListOptions{
		LabelSelector: k.labelSelector(),
	})
	if err != nil {
		return nil, err
	}
	names := make([]string, 0, len(list.Items))
	for _, cm := range list.Items {
		names = append(names, cm.Name)
	}
	return names, nil
}

func (k *syncClient) applyGrafanaDashboard(ctx context.Context, name, jsonContent string, extraSpec map[string]any, extraLabels, extraAnnotations map[string]string) error {
	spec := map[string]any{"json": jsonContent}
	for key, val := range extraSpec {
		spec[key] = val
	}
	labels := k.baseLabels()
	for key, val := range extraLabels {
		labels[key] = val
	}
	metadata := map[string]any{
		"name":      name,
		"namespace": k.namespace,
		"labels":    labels,
	}
	if len(extraAnnotations) > 0 {
		annots := make(map[string]any, len(extraAnnotations))
		for key, val := range extraAnnotations {
			annots[key] = val
		}
		metadata["annotations"] = annots
	}
	if k.ownerRef != nil {
		metadata["ownerReferences"] = []any{map[string]any{
			"apiVersion": k.ownerRef.APIVersion,
			"kind":       k.ownerRef.Kind,
			"name":       k.ownerRef.Name,
			"uid":        string(k.ownerRef.UID),
		}}
	}
	obj := &unstructured.Unstructured{
		Object: map[string]any{
			"apiVersion": "grafana.integreatly.org/v1beta1",
			"kind":       "GrafanaDashboard",
			"metadata":   metadata,
			"spec":       spec,
		},
	}
	if k.out != nil {
		k.writeManifest(obj.Object)
		return nil
	}
	return applyUnstructured(ctx, k.dyn.Resource(grafanaDashboardGVR).Namespace(k.namespace), obj)
}

func (k *syncClient) deleteGrafanaDashboard(ctx context.Context, name string) error {
	err := k.dyn.Resource(grafanaDashboardGVR).Namespace(k.namespace).Delete(ctx, name, metav1.DeleteOptions{})
	if k8serrors.IsNotFound(err) {
		return nil
	}
	return err
}

func (k *syncClient) listManagedGrafanaDashboards(ctx context.Context) ([]string, error) {
	if k.out != nil {
		return nil, nil
	}
	list, err := k.dyn.Resource(grafanaDashboardGVR).Namespace(k.namespace).List(ctx, metav1.ListOptions{
		LabelSelector: k.labelSelector(),
	})
	if err != nil {
		return nil, err
	}
	names := make([]string, 0, len(list.Items))
	for _, item := range list.Items {
		names = append(names, item.GetName())
	}
	return names, nil
}

func (k *syncClient) applyVMRule(ctx context.Context, name string, spec map[string]any, extraLabels, extraAnnotations map[string]string) error {
	labels := k.baseLabels()
	for key, val := range extraLabels {
		labels[key] = val
	}
	metadata := map[string]any{
		"name":      name,
		"namespace": k.namespace,
		"labels":    labels,
	}
	if len(extraAnnotations) > 0 {
		annots := make(map[string]any, len(extraAnnotations))
		for key, val := range extraAnnotations {
			annots[key] = val
		}
		metadata["annotations"] = annots
	}
	if k.ownerRef != nil {
		metadata["ownerReferences"] = []any{map[string]any{
			"apiVersion": k.ownerRef.APIVersion,
			"kind":       k.ownerRef.Kind,
			"name":       k.ownerRef.Name,
			"uid":        string(k.ownerRef.UID),
		}}
	}
	obj := &unstructured.Unstructured{
		Object: map[string]any{
			"apiVersion": "operator.victoriametrics.com/v1beta1",
			"kind":       "VMRule",
			"metadata":   metadata,
			"spec":       spec,
		},
	}
	if k.out != nil {
		k.writeManifest(obj.Object)
		return nil
	}
	return applyUnstructured(ctx, k.dyn.Resource(vmruleGVR).Namespace(k.namespace), obj)
}

func (k *syncClient) deleteVMRule(ctx context.Context, name string) error {
	err := k.dyn.Resource(vmruleGVR).Namespace(k.namespace).Delete(ctx, name, metav1.DeleteOptions{})
	if k8serrors.IsNotFound(err) {
		return nil
	}
	return err
}

func (k *syncClient) resolveOwnerRef(ctx context.Context, saName string) error {
	sa, err := k.cs.CoreV1().ServiceAccounts(k.namespace).Get(ctx, saName, metav1.GetOptions{})
	if err != nil {
		return err
	}
	k.ownerRef = &metav1.OwnerReference{
		APIVersion: "v1",
		Kind:       "ServiceAccount",
		Name:       sa.Name,
		UID:        sa.UID,
	}
	return nil
}

func (k *syncClient) listManagedVMRules(ctx context.Context) ([]string, error) {
	if k.out != nil {
		return nil, nil
	}
	list, err := k.dyn.Resource(vmruleGVR).Namespace(k.namespace).List(ctx, metav1.ListOptions{
		LabelSelector: k.labelSelector(),
	})
	if err != nil {
		return nil, err
	}
	names := make([]string, 0, len(list.Items))
	for _, item := range list.Items {
		names = append(names, item.GetName())
	}
	return names, nil
}
