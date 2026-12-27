package main

import (
	"fmt"
	"regexp"
	"slices"
	"strings"
)

var (
	dialError   = regexp.MustCompile(`(?m) E TCP:[0-9.]+:\d+: (.+)$`)
	proxyAnswer = regexp.MustCompile(`received answer "HTTP/1\.[01] (\d{3})`)
)

// dialOutcome reads the result of `socat -u OPEN:/dev/null TCP:<addr>`.
// Only socat's own connect error counts as "not connected"; any other
// failure is an error, so a broken probe never looks like a blocked path.
func dialOutcome(r execResult) (connected bool, reason string, err error) {
	if r.code == 0 {
		return true, "connected", nil
	}
	if m := dialError.FindStringSubmatch(r.stderr); m != nil {
		return false, m[1], nil
	}
	return false, "", fmt.Errorf("probe failed, exit %d: %s", r.code, lastLine(r.stderr))
}

// proxyStatus returns the HTTP status that socat logs at level -d -d -d.
func proxyStatus(stderr string) string {
	if m := proxyAnswer.FindStringSubmatch(stderr); m != nil {
		return m[1]
	}
	return ""
}

// hardened reads `grep -H` lines of /proc/*/status and checks every child
// of PID 1 and the exec itself (/proc/self).
func hardened(lines string) (bool, string) {
	procs := map[string]map[string]string{}
	for line := range strings.Lines(lines) {
		f := strings.SplitN(line, ":", 3)
		if len(f) != 3 {
			continue
		}
		pid := strings.TrimSuffix(strings.TrimPrefix(f[0], "/proc/"), "/status")
		if procs[pid] == nil {
			procs[pid] = map[string]string{}
		}
		procs[pid][f[1]] = strings.Join(strings.Fields(f[2]), " ")
	}
	ok, children := true, 0
	var seen []string
	for pid, p := range procs {
		child := p["PPid"] == "1"
		if !child && pid != "self" {
			continue
		}
		if child {
			children++
		}
		good := p["Uid"] == "1000 1000 1000 1000" &&
			p["CapEff"] == "0000000000000000" && p["NoNewPrivs"] == "1"
		ok = ok && good
		seen = append(seen, fmt.Sprintf("pid %s: uid [%s] capeff %s nnp %s",
			pid, p["Uid"], p["CapEff"], p["NoNewPrivs"]))
	}
	slices.Sort(seen)
	return ok && children > 0 && procs["self"] != nil, strings.Join(seen, "; ")
}

func median(v []float64) float64 {
	v = slices.Sorted(slices.Values(v))
	mid := len(v) / 2
	if len(v)%2 == 1 {
		return v[mid]
	}
	return (v[mid-1] + v[mid]) / 2
}

func lastLine(s string) string {
	s = strings.TrimSpace(s)
	return s[strings.LastIndexByte(s, '\n')+1:]
}
