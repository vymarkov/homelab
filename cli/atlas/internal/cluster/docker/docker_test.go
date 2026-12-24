package docker

import (
	"testing"
)

func TestHostMTUFromParsesDefaultRoute(t *testing.T) {
	route := "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n" +
		"eth0\t00000000\t00000000\t0003\t0\t0\t0\t00000000\t0\t0\t0\n"
	readMTU := func(nic string) (string, error) {
		if nic != "eth0" {
			t.Errorf("readMTU called with %q, want eth0", nic)
		}
		return "1450", nil
	}
	mtu, err := hostMTUFrom(route, readMTU)
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if mtu != 1450 {
		t.Errorf("mtu = %d, want 1450", mtu)
	}
}

func TestHostMTUFromNoDefaultRoute(t *testing.T) {
	route := "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n" +
		"eth0\t0100A8C0\t0200A8C0\t0003\t0\t0\t0\t00FFFFFF\t0\t0\t0\n"
	readMTU := func(nic string) (string, error) {
		return "1500", nil
	}
	_, err := hostMTUFrom(route, readMTU)
	if err == nil {
		t.Fatal("expected error for no default route, got nil")
	}
}

func TestHostMTUFromBadMTU(t *testing.T) {
	route := "Iface\tDestination\tGateway\tFlags\tRefCnt\tUse\tMetric\tMask\tMTU\tWindow\tIRTT\n" +
		"eth0\t00000000\t00000000\t0003\t0\t0\t0\t00000000\t0\t0\t0\n"
	readMTU := func(nic string) (string, error) {
		return "not-a-number", nil
	}
	_, err := hostMTUFrom(route, readMTU)
	if err == nil {
		t.Fatal("expected error for bad MTU, got nil")
	}
}
