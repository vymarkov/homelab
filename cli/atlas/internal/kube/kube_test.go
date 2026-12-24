package kube

import (
	"context"
	"errors"
	"path/filepath"
	"testing"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/runtime/schema"
	dynamicfake "k8s.io/client-go/dynamic/fake"
	kubefake "k8s.io/client-go/kubernetes/fake"
	k8stesting "k8s.io/client-go/testing"
)

func fakeKube(deployments []*appsv1.Deployment, configMaps []*corev1.ConfigMap) Kube {
	typed := kubefake.NewSimpleClientset()
	for _, d := range deployments {
		if _, err := typed.AppsV1().Deployments(d.Namespace).Create(context.Background(), d, metav1.CreateOptions{}); err != nil {
			panic(err)
		}
	}
	for _, cm := range configMaps {
		if _, err := typed.CoreV1().ConfigMaps(cm.Namespace).Create(context.Background(), cm, metav1.CreateOptions{}); err != nil {
			panic(err)
		}
	}
	dyn := dynamicfake.NewSimpleDynamicClientWithCustomListKinds(runtime.NewScheme(), map[schema.GroupVersionResource]string{
		{Group: "argoproj.io", Version: "v1alpha1", Resource: "applications"}: "ApplicationList",
	})
	return NewFromClients(typed, dyn)
}

func fakeKubeWithApps(apps ...*unstructured.Unstructured) Kube {
	var objs []runtime.Object
	for _, a := range apps {
		objs = append(objs, a)
	}
	dyn := dynamicfake.NewSimpleDynamicClientWithCustomListKinds(runtime.NewScheme(), map[schema.GroupVersionResource]string{
		{Group: "argoproj.io", Version: "v1alpha1", Resource: "applications"}: "ApplicationList",
	}, objs...)
	return NewFromClients(kubefake.NewSimpleClientset(), dyn)
}

func newDeployment(ns, name string, available bool) *appsv1.Deployment {
	st := corev1.ConditionFalse
	if available {
		st = corev1.ConditionTrue
	}
	return &appsv1.Deployment{
		ObjectMeta: metav1.ObjectMeta{Namespace: ns, Name: name},
		Status: appsv1.DeploymentStatus{Conditions: []appsv1.DeploymentCondition{
			{Type: appsv1.DeploymentAvailable, Status: st},
		}},
	}
}

func newConfigMap(ns, name, key, value string) *corev1.ConfigMap {
	return &corev1.ConfigMap{
		ObjectMeta: metav1.ObjectMeta{Namespace: ns, Name: name},
		Data:       map[string]string{key: value},
	}
}

func newApplication(name, healthStatus string) *unstructured.Unstructured {
	obj := &unstructured.Unstructured{
		Object: map[string]interface{}{
			"apiVersion": "argoproj.io/v1alpha1",
			"kind":       "Application",
			"metadata": map[string]interface{}{
				"name":      name,
				"namespace": "argocd",
			},
		},
	}
	if healthStatus != "" {
		unstructured.SetNestedMap(obj.Object, map[string]interface{}{
			"status": healthStatus,
		}, "status", "health")
	}
	return obj
}

func TestDeploymentAvailableTrue(t *testing.T) {
	kube := fakeKube([]*appsv1.Deployment{newDeployment("default", "my-deploy", true)}, nil)
	ok, err := kube.DeploymentAvailable(context.Background(), "default", "my-deploy")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !ok {
		t.Fatal("expected true")
	}
}

func TestDeploymentAvailableFalseWhenConditionFalse(t *testing.T) {
	kube := fakeKube([]*appsv1.Deployment{newDeployment("default", "my-deploy", false)}, nil)
	ok, err := kube.DeploymentAvailable(context.Background(), "default", "my-deploy")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if ok {
		t.Fatal("expected false")
	}
}

func TestDeploymentAvailableNotFound(t *testing.T) {
	kube := fakeKube(nil, nil)
	ok, err := kube.DeploymentAvailable(context.Background(), "default", "no-such-deploy")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if ok {
		t.Fatal("expected false for not found")
	}
}

func TestConfigMapValueFound(t *testing.T) {
	kube := fakeKube(nil, []*corev1.ConfigMap{newConfigMap("default", "my-cm", "key1", "val1")})
	val, found, err := kube.ConfigMapValue(context.Background(), "default", "my-cm", "key1")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !found {
		t.Fatal("expected found")
	}
	if val != "val1" {
		t.Fatalf("expected val1, got %s", val)
	}
}

func TestConfigMapValueMissingKey(t *testing.T) {
	kube := fakeKube(nil, []*corev1.ConfigMap{newConfigMap("default", "my-cm", "key1", "val1")})
	_, found, err := kube.ConfigMapValue(context.Background(), "default", "my-cm", "missing-key")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if found {
		t.Fatal("expected not found for missing key")
	}
}

func TestConfigMapValueNotFound(t *testing.T) {
	kube := fakeKube(nil, nil)
	_, found, err := kube.ConfigMapValue(context.Background(), "default", "no-cm", "key1")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if found {
		t.Fatal("expected not found for missing configmap")
	}
}

func TestAppHealthHealthy(t *testing.T) {
	app := newApplication("platform-pocket-id", "Healthy")
	kube := fakeKubeWithApps(app)
	status, found, err := kube.AppHealth(context.Background(), "platform-pocket-id")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !found {
		t.Fatal("expected found")
	}
	if status != "Healthy" {
		t.Fatalf("expected Healthy, got %s", status)
	}
}

func TestAppHealthProgressing(t *testing.T) {
	app := newApplication("platform-pocket-id", "Progressing")
	kube := fakeKubeWithApps(app)
	status, found, err := kube.AppHealth(context.Background(), "platform-pocket-id")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !found {
		t.Fatal("expected found")
	}
	if status != "Progressing" {
		t.Fatalf("expected Progressing, got %s", status)
	}
}

func TestAppHealthMissingCR(t *testing.T) {
	kube := fakeKube(nil, nil)
	status, found, err := kube.AppHealth(context.Background(), "platform-pocket-id")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if found {
		t.Fatal("expected not found for missing CR")
	}
	if status != "" {
		t.Fatalf("expected empty string, got %s", status)
	}
}

func TestAppHealthNoStatusYet(t *testing.T) {
	app := &unstructured.Unstructured{
		Object: map[string]interface{}{
			"apiVersion": "argoproj.io/v1alpha1",
			"kind":       "Application",
			"metadata": map[string]interface{}{
				"name":      "platform-pocket-id",
				"namespace": "argocd",
			},
		},
	}
	kube := fakeKubeWithApps(app)
	status, found, err := kube.AppHealth(context.Background(), "platform-pocket-id")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !found {
		t.Fatal("expected found")
	}
	if status != "" {
		t.Fatalf("expected empty string, got %s", status)
	}
}

func TestPollStopsOnTrue(t *testing.T) {
	var count int
	ctx := context.Background()
	err := Poll(ctx, 10, time.Millisecond, func() (bool, error) {
		count++
		if count < 3 {
			return false, nil
		}
		return true, nil
	})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if count != 3 {
		t.Fatalf("expected 3 calls, got %d", count)
	}
}

func TestPollReturnsFuncError(t *testing.T) {
	ctx := context.Background()
	wantErr := errors.New("boom")
	err := Poll(ctx, 3, time.Millisecond, func() (bool, error) {
		return false, wantErr
	})
	if !errors.Is(err, wantErr) {
		t.Fatalf("expected %v, got %v", wantErr, err)
	}
}

func TestPollTimesOut(t *testing.T) {
	ctx := context.Background()
	err := Poll(ctx, 5, time.Millisecond, func() (bool, error) {
		return false, nil
	})
	if err == nil {
		t.Fatal("expected timeout error")
	}
	want := "timed out after 5 attempts"
	if err.Error() != want {
		t.Fatalf("expected %q, got %q", want, err.Error())
	}
}

func TestPollHonoursContextCancel(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel() // cancel immediately
	err := Poll(ctx, 10, time.Millisecond, func() (bool, error) {
		return false, nil
	})
	if !errors.Is(err, context.Canceled) {
		t.Fatalf("expected context.Canceled, got %v", err)
	}
}

func TestNonNotFoundErrorsAreReturned(t *testing.T) {
	typed := kubefake.NewSimpleClientset()
	typed.PrependReactor("get", "deployments", func(k8stesting.Action) (bool, runtime.Object, error) {
		return true, nil, apierrors.NewForbidden(schema.GroupResource{Resource: "deployments"}, "x", errors.New("no"))
	})
	dyn := dynamicfake.NewSimpleDynamicClientWithCustomListKinds(runtime.NewScheme(), map[schema.GroupVersionResource]string{
		{Group: "argoproj.io", Version: "v1alpha1", Resource: "applications"}: "ApplicationList",
	})
	k := NewFromClients(typed, dyn)
	if _, err := k.DeploymentAvailable(context.Background(), "ns", "x"); err == nil {
		t.Fatal("forbidden must be returned, not treated as absent")
	}
}

func TestNewRejectsMissingKubeconfig(t *testing.T) {
	if _, err := New(filepath.Join(t.TempDir(), "nope")); err == nil {
		t.Fatal("expected error for a missing kubeconfig")
	}
}
