package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"regexp"
	"slices"
)

const kataRuntime = "io.containerd.kata.v2"

const usage = "usage: sbxproto <up|check|exec|down|compose-up|compose-down> [flags] [-- command]"

type options struct {
	command      string
	name         string
	runtime      string
	proxyRuntime string
	transport    string
	image        string
	file         string
	args         []string
	set          map[string]bool // flags given on the command line
}

var (
	commands  = []string{"up", "check", "exec", "down", "compose-up", "compose-down"}
	runtimes  = []string{"runc", kataRuntime}
	validName = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]*$`)
)

func parseOptions(args []string) (options, error) {
	if len(args) == 0 || !slices.Contains(commands, args[0]) {
		return options{}, errors.New(usage)
	}
	o := options{command: args[0], set: map[string]bool{}}
	fs := flag.NewFlagSet(o.command, flag.ContinueOnError)
	fs.SetOutput(io.Discard) // main prints the returned error
	fs.StringVar(&o.name, "name", "sbxproto", "project name")
	fs.StringVar(&o.runtime, "runtime", "runc", "runtime of proxy and agent")
	fs.StringVar(&o.proxyRuntime, "proxy-runtime", "", "runtime of the proxy")
	fs.StringVar(&o.transport, "transport", "socket", "socket or net")
	fs.StringVar(&o.image, "image", "ghcr.io/bugrasan/sbx-proxy:1", "image")
	fs.StringVar(&o.file, "file", "", "compose file")
	if err := fs.Parse(args[1:]); err != nil {
		return o, fmt.Errorf("%w\n%s", err, usage)
	}
	fs.Visit(func(f *flag.Flag) { o.set[f.Name] = true })
	o.args = fs.Args()
	if o.proxyRuntime == "" {
		o.proxyRuntime = o.runtime
	}
	return o, o.validate()
}

func (o options) validate() error {
	compose := o.command == "compose-up" || o.command == "compose-down"
	switch {
	case !validName.MatchString(o.name):
		return fmt.Errorf("invalid --name %q", o.name)
	case !slices.Contains(runtimes, o.runtime):
		return fmt.Errorf("invalid --runtime %q", o.runtime)
	case !slices.Contains(runtimes, o.proxyRuntime):
		return fmt.Errorf("invalid --proxy-runtime %q", o.proxyRuntime)
	case o.transport != "socket" && o.transport != "net":
		return fmt.Errorf("invalid --transport %q", o.transport)
	case compose != (o.file != ""):
		return errors.New("--file is needed for compose-* and only there")
	case o.command == "exec" && len(o.args) == 0:
		return errors.New("exec needs a command after --")
	case o.command != "exec" && len(o.args) > 0:
		return fmt.Errorf("unexpected argument %q", o.args[0])
	}
	return nil
}
