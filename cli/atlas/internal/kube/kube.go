// Package kube holds the readiness checks the bootstrap waits on, built on client-go.
package kube

import (
	"context"
	"fmt"
	"time"

	appsv1 "k8s.io/api/apps/v1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/apis/meta/v1/unstructured"
	"k8s.io/apimachinery/pkg/runtime/schema"
	"k8s.io/client-go/dynamic"
	"k8s.io/client-go/kubernetes"
	"k8s.io/client-go/tools/clientcmd"
)

// Kube provides the readiness checks. Only NotFound is treated as "absent";
// every other API error (connection refused, forbidden, ...) is returned.
type Kube interface {
	// DeploymentAvailable is true when the Deployment's Available condition is True.
	DeploymentAvailable(ctx context.Context, ns, name string) (bool, error)
	// ConfigMapValue returns data[key]; a missing ConfigMap or key is "", false, nil.
	ConfigMapValue(ctx context.Context, ns, name, key string) (string, bool, error)
	// AppHealth returns .status.health.status of the Argo CD Application in namespace
	// argocd. CR absent => "", false, nil; present without status yet => "", true, nil.
	AppHealth(ctx context.Context, name string) (string, bool, error)
}

var appGVR = schema.GroupVersionResource{Group: "argoproj.io", Version: "v1alpha1", Resource: "applications"}

type client struct {
	typed kubernetes.Interface
	dyn   dynamic.Interface
}

// New builds a Kube from a kubeconfig file path.
func New(kubeconfig string) (Kube, error) {
	cfg, err := clientcmd.BuildConfigFromFlags("", kubeconfig)
	if err != nil {
		return nil, fmt.Errorf("load kubeconfig %s: %w", kubeconfig, err)
	}
	typed, err := kubernetes.NewForConfig(cfg)
	if err != nil {
		return nil, fmt.Errorf("kubernetes client: %w", err)
	}
	dyn, err := dynamic.NewForConfig(cfg)
	if err != nil {
		return nil, fmt.Errorf("dynamic client: %w", err)
	}
	return NewFromClients(typed, dyn), nil
}

// NewFromClients wraps ready-made clients (used by tests).
func NewFromClients(typed kubernetes.Interface, dyn dynamic.Interface) Kube {
	return &client{typed: typed, dyn: dyn}
}

func (c *client) DeploymentAvailable(ctx context.Context, ns, name string) (bool, error) {
	d, err := c.typed.AppsV1().Deployments(ns).Get(ctx, name, metav1.GetOptions{})
	if apierrors.IsNotFound(err) {
		return false, nil
	}
	if err != nil {
		return false, fmt.Errorf("get deployment %s/%s: %w", ns, name, err)
	}
	for _, cond := range d.Status.Conditions {
		if cond.Type == appsv1.DeploymentAvailable {
			return cond.Status == corev1.ConditionTrue, nil
		}
	}
	return false, nil
}

func (c *client) ConfigMapValue(ctx context.Context, ns, name, key string) (string, bool, error) {
	cm, err := c.typed.CoreV1().ConfigMaps(ns).Get(ctx, name, metav1.GetOptions{})
	if apierrors.IsNotFound(err) {
		return "", false, nil
	}
	if err != nil {
		return "", false, fmt.Errorf("get configmap %s/%s: %w", ns, name, err)
	}
	v, ok := cm.Data[key]
	return v, ok, nil
}

func (c *client) AppHealth(ctx context.Context, name string) (string, bool, error) {
	obj, err := c.dyn.Resource(appGVR).Namespace("argocd").Get(ctx, name, metav1.GetOptions{})
	if apierrors.IsNotFound(err) {
		return "", false, nil
	}
	if err != nil {
		return "", false, fmt.Errorf("get application %s: %w", name, err)
	}
	s, _, _ := unstructured.NestedString(obj.Object, "status", "health", "status")
	return s, true, nil
}

// Poll calls f up to tries times, sleeping every between attempts (not after the
// last). It returns nil as soon as f returns true, f's error immediately, ctx.Err()
// on cancellation, and otherwise an error containing "timed out after <tries> attempts".
func Poll(ctx context.Context, tries int, every time.Duration, f func() (bool, error)) error {
	for i := 0; i < tries; i++ {
		if err := ctx.Err(); err != nil {
			return err
		}
		ok, err := f()
		if err != nil {
			return err
		}
		if ok {
			return nil
		}
		if i < tries-1 {
			t := time.NewTimer(every)
			select {
			case <-ctx.Done():
				t.Stop()
				return ctx.Err()
			case <-t.C:
			}
		}
	}
	return fmt.Errorf("timed out after %d attempts", tries)
}
