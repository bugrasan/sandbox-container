package main

import (
	"strings"
	"testing"
)

func TestParseOptions(t *testing.T) {
	o, err := parseOptions([]string{"up", "--name", "a", "--runtime", kataRuntime})
	if err != nil {
		t.Fatal(err)
	}
	if o.command != "up" || o.name != "a" || o.runtime != kataRuntime ||
		o.proxyRuntime != kataRuntime || o.transport != "socket" {
		t.Errorf("got %+v", o)
	}
	o, err = parseOptions([]string{"up", "--runtime", kataRuntime, "--proxy-runtime", "runc"})
	if err != nil || o.proxyRuntime != "runc" {
		t.Errorf("proxy runtime: %+v, %v", o, err)
	}
	o, err = parseOptions([]string{"exec", "--name", "a", "--", "ls", "--name", "x"})
	if err != nil || strings.Join(o.args, " ") != "ls --name x" {
		t.Errorf("exec: %+v, %v", o, err)
	}
}

func TestParseOptionsRejects(t *testing.T) {
	for _, line := range []string{
		"", "nope", "up extra", "exec", "compose-up", "compose-down",
		"up --name ../x", "up --runtime runsc", "up --proxy-runtime x",
		"up --transport tcp", "up --file c.yaml", "up --bad",
	} {
		if o, err := parseOptions(strings.Fields(line)); err == nil {
			t.Errorf("%q accepted: %+v", line, o)
		}
	}
}

func TestDialOutcome(t *testing.T) {
	refused := "2026/12/27 18:01:01 socat[14] W connect(6): x\n" +
		"2026/12/27 18:01:01 socat[14] E TCP:10.0.0.1:1: Connection refused\n"
	tests := []struct {
		name      string
		res       execResult
		connected bool
		wantErr   bool
	}{
		{"connected", execResult{}, true, false},
		{"refused", execResult{code: 1, stderr: refused}, false, false},
		{"socat missing", execResult{code: 127, stderr: "not found"}, false, true},
		{"other failure", execResult{code: 1, stderr: "E unknown option"}, false, true},
	}
	for _, tt := range tests {
		connected, _, err := dialOutcome(tt.res)
		if connected != tt.connected || (err != nil) != tt.wantErr {
			t.Errorf("%s: connected %v, err %v", tt.name, connected, err)
		}
	}
}

func TestProxyStatus(t *testing.T) {
	log := `2026/12/27 socat[403] I sending "CONNECT denied.test:443 HTTP/1.0\r\n"
2026/12/27 socat[403] I proxy_connect: received answer "HTTP/1.1 503 Service Unavailable\r\n"`
	if got := proxyStatus(log); got != "503" {
		t.Errorf("got %q, want 503", got)
	}
	if got := proxyStatus("socat[403] E Connection refused"); got != "" {
		t.Errorf("got %q, want none", got)
	}
}

const statusLines = `/proc/1/status:PPid:	0
/proc/1/status:Uid:	1000	1000	1000	1000
/proc/7/status:PPid:	1
/proc/7/status:Uid:	1000	1000	1000	1000
/proc/7/status:CapEff:	0000000000000000
/proc/7/status:NoNewPrivs:	1
/proc/self/status:PPid:	0
/proc/self/status:Uid:	1000	1000	1000	1000
/proc/self/status:CapEff:	0000000000000000
/proc/self/status:NoNewPrivs:	1
`

func TestHardening(t *testing.T) {
	if ok, detail := hardened(statusLines); !ok {
		t.Errorf("good input fails: %s", detail)
	}
	for _, change := range [][2]string{
		{"/proc/7/status:Uid:	1000	1000", "/proc/7/status:Uid:	1000	0"},
		{"/proc/7/status:NoNewPrivs:	1", "/proc/7/status:NoNewPrivs:	0"},
		{"/proc/self/status:CapEff:	0000000000000000", "/proc/self/status:CapEff:	0000000000000400"},
		{"/proc/7/status:PPid:	1", "/proc/7/status:PPid:	0"},
		{"/proc/self/", "/proc/9/"},
	} {
		in := strings.ReplaceAll(statusLines, change[0], change[1])
		if in == statusLines {
			t.Fatalf("no change for %q", change[0])
		}
		if ok, detail := hardened(in); ok {
			t.Errorf("%q passes: %s", change[1], detail)
		}
	}
}

func TestMedian(t *testing.T) {
	if got := median([]float64{9, 1, 5}); got != 5 {
		t.Errorf("odd: %v", got)
	}
	if got := median([]float64{4, 1, 3, 2}); got != 2.5 {
		t.Errorf("even: %v", got)
	}
}
