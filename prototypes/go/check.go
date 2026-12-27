package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"github.com/moby/moby/api/types/container"
	"github.com/moby/moby/client"
)

const execLimit = 20 * time.Second

type checker struct {
	engine
	project   string
	transport string
	agent     container.InspectResponse
	proxy     container.InspectResponse
}

type checkLine struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	Pass   bool   `json:"pass"`
	Detail string `json:"detail"`
}

// check runs all checks and returns the number of failed ones.
func (e engine) check(ctx context.Context, o options) (int, error) {
	c := checker{engine: e, project: o.name}
	for role, target := range map[string]*container.InspectResponse{"agent": &c.agent, "proxy": &c.proxy} {
		r, err := e.ContainerInspect(ctx, o.object("."+role), client.ContainerInspectOptions{})
		if err != nil {
			return 0, fmt.Errorf("inspect container %s: %w", o.object("."+role), err)
		}
		*target = r.Container
	}
	c.transport = c.agent.Config.Labels[labelTransport]

	failed := 0
	checks := []struct {
		name string
		run  func(context.Context) (bool, string, error)
	}{
		{"runtime", c.runtime},
		{"allowed host", c.allowedHost},
		{"denied host", c.deniedHost},
		{"direct egress", c.directEgress},
		{"host access", c.hostAccess},
		{"exec result", c.execResult},
		{"exec stdin", c.execStdin},
		{"exec TTY", c.execTTY},
		{"hardening", c.hardening},
		{"bind mount", c.bindMount},
		{"exec time", c.execTime},
	}
	for i, check := range checks {
		pass, detail, err := check.run(ctx)
		if err != nil {
			pass, detail = false, err.Error()
		}
		if !pass {
			failed++
		}
		printJSON(checkLine{fmt.Sprintf("C%d", i+1), check.name, pass, detail})
	}
	fmt.Printf(`{"step":"check","passed":%d,"failed":%d}`+"\n", len(checks)-failed, failed)
	return failed, nil
}

func (c checker) inAgent(ctx context.Context, cmd ...string) (execResult, error) {
	return c.capture(ctx, c.project+".agent", nil, cmd...)
}

func (c checker) runtime(ctx context.Context) (bool, string, error) {
	r, err := c.inAgent(ctx, "uname", "-r")
	if err != nil {
		return false, "", err
	}
	data, err := os.ReadFile("/proc/sys/kernel/osrelease")
	if err != nil {
		return false, "", err
	}
	guest, host := strings.TrimSpace(r.stdout), strings.TrimSpace(string(data))
	pass := r.code == 0 && guest != "" && (guest == host) == (c.agent.HostConfig.Runtime == "runc")
	for _, box := range []container.InspectResponse{c.agent, c.proxy} {
		want := box.Config.Labels[labelRuntime]
		pass = pass && want != "" && box.HostConfig.Runtime == want
	}
	return pass, fmt.Sprintf("agent %s, proxy %s, transport %s, kernel agent %s host %s",
		c.agent.HostConfig.Runtime, c.proxy.HostConfig.Runtime, c.transport, guest, host), nil
}

// viaProxy connects through the proxy. Stdin stays open, because at its end
// socat waits only 0.5 s for an answer. -d -d -d logs the HTTP status.
func (c checker) viaProxy(ctx context.Context, host string) (execResult, error) {
	stdin, hold := io.Pipe()
	defer hold.Close()
	return c.capture(ctx, c.project+".agent", stdin,
		"socat", "-d", "-d", "-d", "-", "PROXY:127.0.0.1:"+host+":443,proxyport=3128")
}

func (c checker) allowedHost(ctx context.Context) (bool, string, error) {
	r, err := c.viaProxy(ctx, "allowed.test")
	out := strings.TrimSpace(r.stdout)
	return out == "upstream-ok", fmt.Sprintf("stdout %q, proxy status %q, exit %d", out, proxyStatus(r.stderr), r.code), err
}

func (c checker) deniedHost(ctx context.Context) (bool, string, error) {
	r, err := c.viaProxy(ctx, "denied.test")
	status := proxyStatus(r.stderr)
	pass := status == "403" && r.code != 0 && !strings.Contains(r.stdout, "upstream-ok")
	return pass, fmt.Sprintf("stdout %q, proxy status %q, exit %d", r.stdout, status, r.code), err
}

func (c checker) dial(ctx context.Context, box, addr string) (bool, string, error) {
	r, err := c.capture(ctx, box, nil, "socat", "-u", "OPEN:/dev/null", "TCP:"+addr+",connect-timeout=5")
	if err != nil {
		return false, "", err
	}
	connected, reason, err := dialOutcome(r)
	return connected, addr + ": " + reason, err
}

func (c checker) directEgress(ctx context.Context) (bool, string, error) {
	connected, detail, err := c.dial(ctx, c.project+".agent", upstreamIP+":443")
	return !connected, detail, err
}

func (c checker) hostAccess(ctx context.Context) (bool, string, error) {
	l, err := net.Listen("tcp4", "0.0.0.0:0")
	if err != nil {
		return false, "", err
	}
	defer l.Close()
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			conn.Close()
		}
	}()
	port := fmt.Sprint(l.Addr().(*net.TCPAddr).Port)
	viaExt, extDetail, err1 := c.dial(ctx, c.project+".agent", net.JoinHostPort(extGateway, port))
	viaInt, intDetail, err2 := c.dial(ctx, c.project+".agent", net.JoinHostPort(intGateway, port))
	control, controlDetail, err3 := c.dial(ctx, c.project+".upstream", net.JoinHostPort(extGateway, port))
	return !viaExt && !viaInt && control,
		fmt.Sprintf("agent %s; agent %s; control %s", extDetail, intDetail, controlDetail),
		errors.Join(err1, err2, err3)
}

func (c checker) execResult(ctx context.Context) (bool, string, error) {
	r, err := c.inAgent(ctx, "sh", "-c", "echo o; echo e >&2; exit 7")
	return r == execResult{"o\n", "e\n", 7},
		fmt.Sprintf("stdout %q, stderr %q, exit %d", r.stdout, r.stderr, r.code), err
}

func (c checker) execStdin(ctx context.Context) (bool, string, error) {
	data := make([]byte, 1<<20)
	rand.Read(data)
	sum := sha256.Sum256(data)
	want := hex.EncodeToString(sum[:])
	r, err := c.capture(ctx, c.project+".agent", bytes.NewReader(data), "sha256sum")
	got, _, _ := strings.Cut(r.stdout, " ")
	return got == want && r.code == 0, fmt.Sprintf("got %.12s, want %.12s, exit %d", got, want, r.code), err
}

func (c checker) execTTY(ctx context.Context) (bool, string, error) {
	ctx, cancel := context.WithTimeout(ctx, execLimit)
	defer cancel()
	// The size may arrive only after the start, so look for 5 s.
	script := `i=0; while s=$(stty size); [ "$s" != "40 120" ] && [ $i -lt 50 ]; do i=$((i+1)); sleep 0.1; done; echo "$s"`
	var out bytes.Buffer
	code, err := c.exec(ctx, c.project+".agent", []string{"sh", "-c", script},
		execStreams{stdout: &out, tty: true, size: client.ConsoleSize{Height: 40, Width: 120}})
	got := strings.TrimSpace(out.String())
	return got == "40 120" && code == 0, fmt.Sprintf("size %q, exit %d", got, code), err
}

func (c checker) hardening(ctx context.Context) (bool, string, error) {
	// The exit code does not matter: a process may end during the search.
	r, err := c.inAgent(ctx, "sh", "-c",
		"exec grep -HE '^(PPid|Uid|CapEff|NoNewPrivs):' /proc/[0-9]*/status /proc/self/status")
	pass, detail := hardened(r.stdout)
	return pass, detail, err
}

func (c checker) bindMount(ctx context.Context) (bool, string, error) {
	var dir string
	for _, m := range c.agent.Mounts {
		if m.Destination == "/workspaces" {
			dir = m.Source
		}
	}
	want := rand.Text()
	file := filepath.Join(dir, "check-"+want)
	defer os.Remove(file)
	r, err := c.inAgent(ctx, "sh", "-c", `printf %s "$1" >"/workspaces/check-$1"`, "sh", want)
	if err != nil {
		return false, "", err
	}
	if r.code != 0 {
		return false, fmt.Sprintf("write: exit %d, %s", r.code, lastLine(r.stderr)), nil
	}
	got, err := os.ReadFile(file)
	if err != nil {
		return false, "", err
	}
	info, err := os.Stat(file)
	if err != nil {
		return false, "", err
	}
	uid := info.Sys().(*syscall.Stat_t).Uid
	return string(got) == want && uid == 1000, fmt.Sprintf("content equal %v, owner %d", string(got) == want, uid), nil
}

func (c checker) execTime(ctx context.Context) (bool, string, error) {
	var ms []float64
	for range 10 {
		start := time.Now()
		r, err := c.inAgent(ctx, "true")
		if err != nil {
			return false, "", err
		}
		if r.code != 0 {
			return false, fmt.Sprintf("exit %d", r.code), nil
		}
		ms = append(ms, float64(time.Since(start).Microseconds())/1000)
	}
	return true, fmt.Sprintf("median %.1f ms", median(ms)), nil
}
