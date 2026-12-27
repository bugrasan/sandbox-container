package main

import (
	"slices"
	"strings"
	"testing"
)

func testOptions(transport string) options {
	return options{name: "t", runtime: kataRuntime, proxyRuntime: "runc", transport: transport, image: "img"}
}

func TestSpecsSocket(t *testing.T) {
	o := testOptions("socket")
	agent, proxy := agentSpec(o, "/w"), proxySpec(o)
	if agent.HostConfig.NetworkMode != "none" || agent.NetworkingConfig != nil {
		t.Errorf("agent has a network: %+v", agent.HostConfig.NetworkMode)
	}
	if !strings.Contains(agent.Config.Cmd[2], "UNIX-CONNECT:/run/egress/http.sock") {
		t.Errorf("agent command: %q", agent.Config.Cmd)
	}
	if len(proxy.NetworkingConfig.EndpointsConfig) != 1 {
		t.Errorf("proxy networks: %v", proxy.NetworkingConfig.EndpointsConfig)
	}
	if !strings.Contains(proxy.Config.Cmd[2], "http_port 127.0.0.1:3128") {
		t.Errorf("proxy command: %q", proxy.Config.Cmd)
	}
	if !agent.HostConfig.Mounts[0].ReadOnly || proxy.HostConfig.Mounts[0].ReadOnly {
		t.Error("the volume must be read-only in the agent only")
	}
}

func TestSpecsNet(t *testing.T) {
	o := testOptions("net")
	agent, proxy := agentSpec(o, "/w"), proxySpec(o)
	eps := agent.NetworkingConfig.EndpointsConfig
	if len(eps) != 1 || eps["t_int"].IPAMConfig.IPv4Address.String() != agentIP {
		t.Errorf("agent endpoints: %v", eps)
	}
	eps = proxy.NetworkingConfig.EndpointsConfig
	if len(eps) != 2 || eps["t_int"].IPAMConfig.IPv4Address.String() != proxyIntIP {
		t.Errorf("proxy endpoints: %v", eps)
	}
	if !strings.Contains(proxy.Config.Cmd[2], "http_port 0.0.0.0:3128") ||
		strings.Contains(proxy.Config.Cmd[2], "UNIX-LISTEN") {
		t.Errorf("proxy command: %q", proxy.Config.Cmd)
	}
}

func TestSpecsHardening(t *testing.T) {
	o := testOptions("socket")
	for name, s := range map[string]containerSpec{kataRuntime: agentSpec(o, "/w"), "runc": proxySpec(o)} {
		h := s.HostConfig
		if h.Runtime != name || !slices.Contains(h.CapDrop, "ALL") ||
			!slices.Contains(h.SecurityOpt, "no-new-privileges:true") ||
			h.Init == nil || !*h.Init || h.RestartPolicy.Name != "no" {
			t.Errorf("%s: %+v", s.Name, h)
		}
		if s.Config.Labels["sbxproto"] != "t" {
			t.Errorf("%s: labels %v", s.Name, s.Config.Labels)
		}
	}
	if !proxySpec(o).HostConfig.ReadonlyRootfs {
		t.Error("the proxy root must be read-only")
	}
}

func TestSquidConfig(t *testing.T) {
	var rules []string
	for line := range strings.Lines(squidConfig("socket")) {
		if strings.HasPrefix(line, "http_access") {
			rules = append(rules, strings.TrimSpace(line))
		}
	}
	want := []string{"http_access allow CONNECT allowed https", "http_access deny all"}
	if !slices.Equal(rules, want) {
		t.Errorf("rules: %q", rules)
	}
}
