package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"time"

	"github.com/docker/cli/cli/command"
	"github.com/docker/cli/cli/config"
	"github.com/docker/cli/cli/flags"
	"github.com/moby/moby/api/pkg/stdcopy"
	"github.com/moby/moby/client"
	"github.com/spf13/pflag"
)

type engine struct{ client.APIClient }

// newEngine uses the lookup of the Docker CLI, which follows DOCKER_HOST and
// Docker contexts; the client negotiates the API version on the first request.
func newEngine() (engine, error) {
	file, err := config.Load("")
	if err != nil {
		// Without the file, a wrong engine could be used silently
		return engine{}, err
	}
	c, err := command.NewAPIClientFromFlags(dockerOptions(), file)
	return engine{c}, err
}

// dockerOptions reads DOCKER_TLS_VERIFY and DOCKER_CERT_PATH as docker does.
func dockerOptions() *flags.ClientOptions {
	o, set := flags.NewClientOptions(), pflag.NewFlagSet("docker", pflag.ContinueOnError)
	o.InstallFlags(set)
	o.SetDefaultOptions(set)
	return o
}

type execResult struct {
	stdout, stderr string
	code           int
}

type execStreams struct {
	stdin          io.Reader // nil: no stdin
	stdout, stderr io.Writer
	tty            bool
	size           client.ConsoleSize        // initial TTY size
	resizes        <-chan client.ConsoleSize // later TTY sizes, may be nil
}

// exec runs a command in a container and returns its exit code. When ctx
// ends, it stops waiting; the engine has no call to kill the process.
func (e engine) exec(ctx context.Context, name string, cmd []string, s execStreams) (int, error) {
	created, err := e.ExecCreate(ctx, name, client.ExecCreateOptions{
		Cmd: cmd, TTY: s.tty, ConsoleSize: s.size,
		AttachStdin: s.stdin != nil, AttachStdout: true, AttachStderr: true,
	})
	if err != nil {
		return 0, fmt.Errorf("create exec in %s: %w", name, err)
	}
	conn, err := e.ExecAttach(ctx, created.ID, client.ExecAttachOptions{TTY: s.tty, ConsoleSize: s.size})
	if err != nil {
		return 0, fmt.Errorf("start exec in %s: %w", name, err)
	}
	defer conn.Close()
	// The hijacked connection ignores ctx, so close it to unblock the copy.
	defer context.AfterFunc(ctx, conn.Close)()

	if s.stdin != nil {
		go func() {
			io.Copy(conn.Conn, s.stdin)
			conn.CloseWrite() // end of input for the process
		}()
	}
	if s.tty {
		resizeCtx, stop := context.WithCancel(ctx)
		defer stop()
		go e.followSize(resizeCtx, created.ID, s.size, s.resizes)
	}
	if s.tty {
		_, err = io.Copy(s.stdout, conn.Reader)
	} else {
		_, err = stdcopy.StdCopy(s.stdout, s.stderr, conn.Reader)
	}
	if ctx.Err() != nil {
		return 0, fmt.Errorf("exec in %s: %w", name, ctx.Err())
	}
	if err != nil {
		return 0, fmt.Errorf("read exec output of %s: %w", name, err)
	}
	return e.exitCode(ctx, created.ID)
}

// exitCode waits until the engine has recorded the exit: the output can end
// earlier, and ExecInspect reports a missing exit code as 0.
func (e engine) exitCode(ctx context.Context, id string) (int, error) {
	for {
		r, err := e.ExecInspect(ctx, id, client.ExecInspectOptions{})
		if err != nil {
			return 0, fmt.Errorf("inspect exec %s: %w", id, err)
		}
		if !r.Running {
			return r.ExitCode, nil
		}
		if err := sleep(ctx, 10*time.Millisecond); err != nil {
			return 0, fmt.Errorf("wait for exec %s: %w", id, err)
		}
	}
}

// followSize sets the initial size again after the start, for runtimes that
// ignore it at creation, and then applies every later size.
func (e engine) followSize(ctx context.Context, id string, size client.ConsoleSize, resizes <-chan client.ConsoleSize) {
	for {
		// The process may not have started yet, so retry for a short time.
		for range 20 {
			if _, err := e.ExecResize(ctx, id, client.ExecResizeOptions(size)); err == nil {
				break
			}
			if sleep(ctx, 50*time.Millisecond) != nil {
				return
			}
		}
		select {
		case <-ctx.Done():
			return
		case size = <-resizes:
		}
	}
}

// capture runs a command and collects its output, with a time limit.
func (e engine) capture(ctx context.Context, name string, stdin io.Reader, cmd ...string) (execResult, error) {
	ctx, cancel := context.WithTimeout(ctx, execLimit)
	defer cancel()
	var stdout, stderr bytes.Buffer
	code, err := e.exec(ctx, name, cmd, execStreams{stdin: stdin, stdout: &stdout, stderr: &stderr})
	return execResult{stdout.String(), stderr.String(), code}, err
}

// objects are the IDs or names of everything that has the project label.
type objects struct{ containers, networks, volumes []string }

func (o objects) count() int { return len(o.containers) + len(o.networks) + len(o.volumes) }

func (e engine) find(ctx context.Context, project string) (objects, error) {
	var found objects
	filter := client.Filters{}.Add("label", labelName+"="+project)
	containers, err := e.ContainerList(ctx, client.ContainerListOptions{All: true, Filters: filter})
	if err != nil {
		return found, fmt.Errorf("list containers of %s: %w", project, err)
	}
	networks, err := e.NetworkList(ctx, client.NetworkListOptions{Filters: filter})
	if err != nil {
		return found, fmt.Errorf("list networks of %s: %w", project, err)
	}
	volumes, err := e.VolumeList(ctx, client.VolumeListOptions{Filters: filter})
	if err != nil {
		return found, fmt.Errorf("list volumes of %s: %w", project, err)
	}
	for _, c := range containers.Items {
		found.containers = append(found.containers, c.ID)
	}
	for _, n := range networks.Items {
		found.networks = append(found.networks, n.ID)
	}
	for _, v := range volumes.Items {
		found.volumes = append(found.volumes, v.Name)
	}
	return found, nil
}

// removeAll removes all objects of a project and returns how many are left,
// or -1 when it cannot tell.
func (e engine) removeAll(ctx context.Context, project string) (int, error) {
	found, err := e.find(ctx, project)
	if err != nil {
		return -1, err
	}
	var errs []error
	note := func(kind, id string, err error) {
		if err != nil {
			errs = append(errs, fmt.Errorf("remove %s %s: %w", kind, id, err))
		}
	}
	for _, id := range found.containers {
		_, err := e.ContainerRemove(ctx, id, client.ContainerRemoveOptions{Force: true, RemoveVolumes: true})
		note("container", id, err)
	}
	for _, id := range found.networks {
		_, err := e.NetworkRemove(ctx, id, client.NetworkRemoveOptions{})
		note("network", id, err)
	}
	for _, id := range found.volumes {
		_, err := e.VolumeRemove(ctx, id, client.VolumeRemoveOptions{})
		note("volume", id, err)
	}
	left, err := e.find(ctx, project)
	if err != nil {
		return -1, errors.Join(append(errs, err)...)
	}
	return left.count(), errors.Join(errs...)
}

func sleep(ctx context.Context, d time.Duration) error {
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(d):
		return nil
	}
}
