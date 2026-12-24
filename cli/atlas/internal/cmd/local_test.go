package cmd

import (
	"context"
	"errors"
	"testing"

	"github.com/vymarkov/homelab/cli/atlas/internal/cluster/docker"
)

// fakeDocker records calls for testing.
type fakeDocker struct {
	daemonDriver  string
	daemonErr     error
	ensureNetName string
	ensureNetMTU  int
	netExistsName string
	netExistsVal  bool
	hostMTUVal    int
	hostMTUErr    error
}

func (f *fakeDocker) Daemon(ctx context.Context) (docker.Info, error) {
	return docker.Info{Driver: f.daemonDriver}, f.daemonErr
}

func (f *fakeDocker) EnsureNetwork(ctx context.Context, name string, mtu int) error {
	f.ensureNetName = name
	f.ensureNetMTU = mtu
	return nil
}

func (f *fakeDocker) NetworkExists(ctx context.Context, name string) (bool, error) {
	f.netExistsName = name
	return f.netExistsVal, nil
}

func (f *fakeDocker) HostMTU() (int, error) {
	return f.hostMTUVal, f.hostMTUErr
}

// fakeK3d records Create calls.
type fakeK3d struct {
	createCalled bool
	createArgs   []string
	clusters     []string
}

func (f *fakeK3d) List(ctx context.Context) ([]string, error) {
	return f.clusters, nil
}

func (f *fakeK3d) Exists(ctx context.Context, name string) (bool, error) {
	return false, nil
}

func (f *fakeK3d) Create(ctx context.Context, name string, args []string) error {
	f.createCalled = true
	f.createArgs = args
	return nil
}

func (f *fakeK3d) Kubeconfig(ctx context.Context, name string) ([]byte, error) {
	return nil, nil
}

func TestCreateUsesNetworkWhenItExists(t *testing.T) {
	docker := &fakeDocker{netExistsVal: true}
	k3d := &fakeK3d{}
	c := &localCluster{
		K3d:    k3d,
		Docker: docker,
		Name:   "atlas",
	}
	if err := c.Create(context.Background()); err != nil {
		t.Fatalf("Create error: %v", err)
	}
	found := false
	for i, a := range k3d.createArgs {
		if a == "--network" && i+1 < len(k3d.createArgs) && k3d.createArgs[i+1] == "k3d-atlas" {
			found = true
			break
		}
	}
	if !found {
		t.Errorf("expected --network k3d-atlas in args, got: %v", k3d.createArgs)
	}
}

func TestCreateWithoutNetworkWhenMTUUnknown(t *testing.T) {
	docker := &fakeDocker{
		hostMTUErr:   errors.New("no docker"),
		netExistsVal: false,
	}
	k3d := &fakeK3d{}
	c := &localCluster{
		K3d:    k3d,
		Docker: docker,
		Name:   "atlas",
	}
	if err := c.Create(context.Background()); err != nil {
		t.Fatalf("Create error: %v", err)
	}
	for _, a := range k3d.createArgs {
		if a == "--network" {
			t.Errorf("expected no --network in args, got: %v", k3d.createArgs)
			return
		}
	}
}

func TestCreateVFSDriverAddsSnapshotter(t *testing.T) {
	docker := &fakeDocker{daemonDriver: "vfs"}
	k3d := &fakeK3d{}
	c := &localCluster{
		K3d:    k3d,
		Docker: docker,
		Name:   "atlas",
	}
	if err := c.Create(context.Background()); err != nil {
		t.Fatalf("Create error: %v", err)
	}
	// k3d.CreateArgs with vfs driver adds --k3s-arg --snapshotter=native@server:* and --k3s-arg --snapshotter=native@agent:*
	found := false
	for i, a := range k3d.createArgs {
		if a == "--k3s-arg" && i+1 < len(k3d.createArgs) && len(k3d.createArgs[i+1]) > 10 && k3d.createArgs[i+1][:10] == "--snapshot" {
			found = true
			break
		}
	}
	if !found {
		t.Errorf("expected --k3s-arg --snapshotter=native in args for vfs driver, got: %v", k3d.createArgs)
	}
}

func TestCreateDaemonErrorStops(t *testing.T) {
	docker := &fakeDocker{daemonErr: errors.New("daemon down")}
	k3d := &fakeK3d{}
	c := &localCluster{
		K3d:    k3d,
		Docker: docker,
		Name:   "atlas",
	}
	err := c.Create(context.Background())
	if err == nil {
		t.Fatal("expected error from Daemon, got nil")
	}
	if k3d.createCalled {
		t.Error("k3d.Create should not have been called")
	}
}

func TestLocalClusterImplementsInterface(t *testing.T) {
	var _ interface {
		Exists(ctx context.Context) (bool, error)
		Create(ctx context.Context) error
	} = (*localCluster)(nil)
}
