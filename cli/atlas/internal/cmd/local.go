package cmd

import (
	"context"

	"github.com/vymarkov/homelab/cli/atlas/internal/bootstrap"
	"github.com/vymarkov/homelab/cli/atlas/internal/cluster/docker"
	"github.com/vymarkov/homelab/cli/atlas/internal/cluster/k3d"
)

// dockerAPI is the interface that wraps Docker operations needed by localCluster.
type dockerAPI interface {
	Daemon(ctx context.Context) (docker.Info, error)
	EnsureNetwork(ctx context.Context, name string, mtu int) error
	NetworkExists(ctx context.Context, name string) (bool, error)
	HostMTU() (int, error)
}

// realDocker delegates to the docker package functions.
type realDocker struct{}

func (realDocker) Daemon(ctx context.Context) (docker.Info, error) {
	return docker.Daemon(ctx)
}

func (realDocker) EnsureNetwork(ctx context.Context, name string, mtu int) error {
	return docker.EnsureNetwork(ctx, name, mtu)
}

func (realDocker) NetworkExists(ctx context.Context, name string) (bool, error) {
	return docker.NetworkExists(ctx, name)
}

func (realDocker) HostMTU() (int, error) {
	return docker.HostMTU()
}

// localCluster implements bootstrap.LocalCluster for k3d-backed local clusters.
type localCluster struct {
	K3d    k3d.Cluster
	Docker dockerAPI
	Name   string
}

// Ensure localCluster implements bootstrap.LocalCluster.
var _ bootstrap.LocalCluster = (*localCluster)(nil)

// Exists reports whether a k3d cluster with this name exists.
func (c *localCluster) Exists(ctx context.Context) (bool, error) {
	return c.K3d.Exists(ctx, c.Name)
}

// Create creates the k3d cluster, using a pre-existing Docker network when available.
func (c *localCluster) Create(ctx context.Context) error {
	info, err := c.Docker.Daemon(ctx)
	if err != nil {
		return err
	}

	net := "k3d-" + c.Name

	// Try to get the host MTU; on error use 0 (ignored by EnsureNetwork).
	mtu, err := c.Docker.HostMTU()
	if err != nil {
		mtu = 0
	}

	if err := c.Docker.EnsureNetwork(ctx, net, mtu); err != nil {
		return err
	}

	exists, err := c.Docker.NetworkExists(ctx, net)
	if err != nil {
		return err
	}
	network := ""
	if exists {
		network = net
	}

	return c.K3d.Create(ctx, c.Name, k3d.CreateArgs(c.Name, info.Driver, network))
}
