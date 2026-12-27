// Command sbxproto is a throwaway prototype; see ../SPEC.md.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/moby/moby/client"
	"golang.org/x/term"
)

type composeLine struct {
	Step     string            `json:"step"`
	MS       int64             `json:"ms"`
	Services map[string]string `json:"services"`
}

func main() {
	code, err := run()
	if err != nil {
		fmt.Fprintln(os.Stderr, "sbxproto:", err)
		code = 1
	}
	os.Exit(code)
}

func run() (int, error) {
	o, err := parseOptions(os.Args[1:])
	if err != nil {
		return 1, err
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	start := time.Now()
	ms := func() int64 { return time.Since(start).Milliseconds() }

	if o.command == "compose-up" || o.command == "compose-down" {
		services, err := composeRun(ctx, o)
		if err != nil {
			return 1, err
		}
		printJSON(composeLine{o.command, ms(), services})
		return 0, nil
	}

	e, err := newEngine()
	if err != nil {
		return 1, fmt.Errorf("create engine client: %w", err)
	}
	defer e.Close()
	switch o.command {
	case "up":
		if err := e.up(ctx, o); err != nil {
			return 1, err
		}
		fmt.Printf(`{"step":"up","ms":%d}`+"\n", ms())
	case "check":
		failed, err := e.check(ctx, o)
		return min(failed, 1), err
	case "exec":
		return e.interactive(ctx, o.object(".agent"), o.args)
	case "down":
		left, err := e.removeAll(ctx, o.name)
		if left < 0 {
			return 1, err // unknown, so print no count
		}
		fmt.Printf(`{"step":"down","ms":%d,"left":%d}`+"\n", ms(), left)
		if err == nil && left > 0 {
			err = errors.New("down " + o.name + ": objects are left")
		}
		return 0, err
	}
	return 0, nil
}

// interactive connects a command to the streams of this process; with a
// terminal on stdin it uses a TTY in raw mode.
func (e engine) interactive(ctx context.Context, name string, cmd []string) (int, error) {
	s := execStreams{stdin: os.Stdin, stdout: os.Stdout, stderr: os.Stderr}
	fd := int(os.Stdin.Fd())
	if !term.IsTerminal(fd) {
		return e.exec(ctx, name, cmd, s)
	}
	old, err := term.MakeRaw(fd)
	if err != nil {
		return 1, fmt.Errorf("set terminal to raw mode: %w", err)
	}
	defer term.Restore(fd, old)

	size := func() client.ConsoleSize {
		width, height, _ := term.GetSize(fd)
		return client.ConsoleSize{Height: uint(height), Width: uint(width)}
	}
	winch := make(chan os.Signal, 1)
	signal.Notify(winch, syscall.SIGWINCH)
	resizes := make(chan client.ConsoleSize)
	go func() {
		for range winch {
			resizes <- size()
		}
	}()
	s.tty, s.size, s.resizes = true, size(), resizes
	return e.exec(ctx, name, cmd, s)
}

func printJSON(v any) { json.NewEncoder(os.Stdout).Encode(v) }
