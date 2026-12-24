package docker

import (
	"context"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"

	cerrdefs "github.com/containerd/errdefs"
	"github.com/moby/moby/client"
)

// Info holds Docker daemon information.
type Info struct {
	Driver string
}

// Daemon returns the Docker daemon's storage driver.
// Wraps connection errors with "cannot talk to the Docker daemon. Is it running?"
func Daemon(ctx context.Context) (Info, error) {
	c, err := client.New(client.FromEnv)
	if err != nil {
		return Info{}, fmt.Errorf("cannot talk to the Docker daemon. Is it running? %w", err)
	}
	defer c.Close()

	sysInfo, err := c.Info(ctx, client.InfoOptions{})
	if err != nil {
		return Info{}, fmt.Errorf("cannot talk to the Docker daemon. Is it running? %w", err)
	}
	return Info{Driver: sysInfo.Info.Driver}, nil
}

// EnsureNetwork inspects a network and creates it if missing (when mtu > 0).
func EnsureNetwork(ctx context.Context, name string, mtu int) error {
	c, err := client.New(client.FromEnv)
	if err != nil {
		return err
	}
	defer c.Close()

	exists, err := NetworkExists(ctx, name)
	if err != nil {
		return err
	}
	if exists {
		return nil
	}
	if mtu <= 0 {
		return nil
	}
	_, err = c.NetworkCreate(ctx, name, client.NetworkCreateOptions{
		Driver: "bridge",
		Options: map[string]string{
			"com.docker.network.driver.mtu": strconv.Itoa(mtu),
		},
	})
	return err
}

// NetworkExists checks if a Docker network exists by name.
func NetworkExists(ctx context.Context, name string) (bool, error) {
	c, err := client.New(client.FromEnv)
	if err != nil {
		return false, err
	}
	defer c.Close()

	_, err = c.NetworkInspect(ctx, name, client.NetworkInspectOptions{})
	switch {
	case err == nil:
		return true, nil
	case cerrdefs.IsNotFound(err):
		return false, nil
	default:
		return false, fmt.Errorf("inspect docker network %s: %w", name, err)
	}
}

// HostMTU reads the host's default-route NIC MTU from /proc/net/route and
// net.InterfaceByName (ADR-046 §8).
func HostMTU() (int, error) {
	route, err := os.ReadFile("/proc/net/route")
	if err != nil {
		return 0, err
	}
	return hostMTUFrom(string(route), mtuByInterfaceName)
}

func mtuByInterfaceName(nic string) (string, error) {
	iface, err := net.InterfaceByName(nic)
	if err != nil {
		return "", err
	}
	return strconv.Itoa(iface.MTU), nil
}

// hostMTUFrom parses the /proc/net/route text to find the default route's
// NIC, then reads its MTU via readMTU. Pure function for testability.
func hostMTUFrom(route string, readMTU func(nic string) (string, error)) (int, error) {
	lines := strings.Split(route, "\n")
	if len(lines) < 2 {
		return 0, fmt.Errorf("no route entries")
	}
	for _, line := range lines[1:] {
		fields := strings.Split(line, "\t")
		if len(fields) < 9 {
			continue
		}
		if fields[1] == "00000000" {
			nic := fields[0]
			if nic == "" {
				continue
			}
			mtuStr, err := readMTU(nic)
			if err != nil {
				return 0, err
			}
			mtu, err := strconv.Atoi(strings.TrimSpace(mtuStr))
			if err != nil {
				return 0, fmt.Errorf("invalid MTU %q for %s: %w", mtuStr, nic, err)
			}
			return mtu, nil
		}
	}
	return 0, fmt.Errorf("no default route found")
}
