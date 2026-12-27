package main

import (
	"fmt"
	"net/netip"
	"time"

	"github.com/moby/moby/api/types/container"
	"github.com/moby/moby/api/types/mount"
	"github.com/moby/moby/api/types/network"
	"github.com/moby/moby/client"
)

const (
	extSubnet  = "172.30.10.0/24"
	extGateway = "172.30.10.1"
	proxyExtIP = "172.30.10.10"
	upstreamIP = "172.30.10.20"

	intSubnet  = "172.30.11.0/24"
	intGateway = "172.30.11.1"
	proxyIntIP = "172.30.11.10"
	agentIP    = "172.30.11.20"

	egressDir = "/run/egress"
	socket    = egressDir + "/http.sock"

	labelName      = "sbxproto"
	labelRuntime   = "sbxproto.runtime"
	labelTransport = "sbxproto.transport"
)

type containerSpec = client.ContainerCreateOptions

func (o options) object(suffix string) string { return o.name + suffix }

func (o options) labels() map[string]string { return map[string]string{labelName: o.name} }

// baseSpec is the part that all containers share.
func baseSpec(o options, role, user, runtime, networkMode string, cmd ...string) containerSpec {
	return containerSpec{
		Name:   o.object("." + role),
		Config: &container.Config{Image: o.image, User: user, Cmd: cmd, Labels: o.labels()},
		HostConfig: &container.HostConfig{
			Runtime:       runtime,
			NetworkMode:   container.NetworkMode(networkMode),
			RestartPolicy: container.RestartPolicy{Name: container.RestartPolicyDisabled},
		},
	}
}

// harden adds what proxy and agent have in common; the labels let `check`
// compare the requested runtime with the one the engine reports.
func harden(s *containerSpec, o options) {
	init := true
	s.HostConfig.Init = &init
	s.HostConfig.CapDrop = []string{"ALL"}
	s.HostConfig.SecurityOpt = []string{"no-new-privileges:true"}
	s.Config.Labels[labelRuntime] = s.HostConfig.Runtime
	s.Config.Labels[labelTransport] = o.transport
}

func egressMount(o options, readOnly bool) mount.Mount {
	return mount.Mount{Type: mount.TypeVolume, Source: o.object("_egress"), Target: egressDir, ReadOnly: readOnly}
}

// attach gives the container a fixed address on a network.
func attach(s *containerSpec, net, ip string) {
	if s.NetworkingConfig == nil {
		s.NetworkingConfig = &network.NetworkingConfig{EndpointsConfig: map[string]*network.EndpointSettings{}}
	}
	s.NetworkingConfig.EndpointsConfig[net] = &network.EndpointSettings{
		IPAMConfig: &network.EndpointIPAMConfig{IPv4Address: netip.MustParseAddr(ip)},
	}
}

func bridge(o options, subnet, gateway string) client.NetworkCreateOptions {
	return client.NetworkCreateOptions{
		Driver: "bridge",
		Labels: o.labels(),
		IPAM: &network.IPAM{Config: []network.IPAMConfig{{
			Subnet: netip.MustParsePrefix(subnet), Gateway: netip.MustParseAddr(gateway),
		}}},
	}
}

func extNetwork(o options) client.NetworkCreateOptions { return bridge(o, extSubnet, extGateway) }

// intNetwork is isolated: the host gets no address on this bridge.
func intNetwork(o options) client.NetworkCreateOptions {
	n := bridge(o, intSubnet, intGateway)
	n.Internal = true
	n.Options = map[string]string{"com.docker.network.bridge.gateway_mode_ipv4": "isolated"}
	return n
}

// socketSpec hands the volume to the proxy user; it runs once.
func socketSpec(o options) containerSpec {
	s := baseSpec(o, "socket", "0", "runc", "none", "chown", "13:13", egressDir)
	s.HostConfig.Mounts = []mount.Mount{egressMount(o, false)}
	return s
}

func upstreamSpec(o options) containerSpec {
	s := baseSpec(o, "upstream", "0", "runc", o.object("_ext"),
		"socat", "TCP-LISTEN:443,fork,reuseaddr", "SYSTEM:echo upstream-ok")
	attach(&s, o.object("_ext"), upstreamIP)
	return s
}

func squidConfig(transport string) string {
	listen := "127.0.0.1"
	if transport == "net" {
		listen = "0.0.0.0"
	}
	// max_filedescriptors: squid allocates tables for the whole ulimit
	return fmt.Sprintf(`http_port %s:3128
max_filedescriptors 1024
acl allowed dstdomain -n allowed.test
acl https port 443
http_access allow CONNECT allowed https
http_access deny all
hosts_file /etc/hosts
cache deny all
pid_filename none
pinger_enable off
access_log stdio:/dev/stdout
cache_log stdio:/dev/stderr
coredump_dir /tmp
`, listen)
}

func proxySpec(o options) containerSpec {
	script := "cat >/tmp/squid.conf <<'EOF'\n" + squidConfig(o.transport) + "EOF\n"
	probe := "exec 3<>/dev/tcp/127.0.0.1/3128"
	if o.transport == "socket" {
		// The container ends when either process ends.
		script += "squid -N -f /tmp/squid.conf &\n" +
			"socat UNIX-LISTEN:" + socket + ",fork,mode=666,unlink-early TCP:127.0.0.1:3128 &\n" +
			"wait -n; exit 1\n"
		probe += " && test -S " + socket
	} else {
		script += "exec squid -N -f /tmp/squid.conf\n"
	}
	s := baseSpec(o, "proxy", "13:13", o.proxyRuntime, o.object("_ext"), "bash", "-c", script)
	harden(&s, o)
	s.Config.Healthcheck = &container.HealthConfig{
		Test:     []string{"CMD", "bash", "-c", probe},
		Interval: time.Second, Timeout: 5 * time.Second, Retries: 90,
	}
	s.HostConfig.ReadonlyRootfs = true
	s.HostConfig.Tmpfs = map[string]string{"/tmp": ""}
	s.HostConfig.ExtraHosts = []string{"allowed.test:" + upstreamIP, "denied.test:" + upstreamIP}
	s.HostConfig.Mounts = []mount.Mount{egressMount(o, false)}
	attach(&s, o.object("_ext"), proxyExtIP)
	if o.transport == "net" {
		attach(&s, o.object("_int"), proxyIntIP)
	}
	return s
}

func agentSpec(o options, workDir string) containerSpec {
	net, target := "none", "UNIX-CONNECT:"+socket
	if o.transport == "net" {
		net, target = o.object("_int"), "TCP:"+proxyIntIP+":3128"
	}
	s := baseSpec(o, "agent", "1000:1000", o.runtime, net,
		"socat", "TCP-LISTEN:3128,bind=127.0.0.1,fork,reuseaddr", target)
	harden(&s, o)
	s.HostConfig.Mounts = []mount.Mount{
		egressMount(o, true),
		{Type: mount.TypeBind, Source: workDir, Target: "/workspaces"},
	}
	if o.transport == "net" {
		attach(&s, net, agentIP)
	}
	return s
}
