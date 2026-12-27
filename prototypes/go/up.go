package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"time"

	cerrdefs "github.com/containerd/errdefs"
	"github.com/moby/moby/api/types/container"
	"github.com/moby/moby/client"
)

const healthLimit = 90 * time.Second

func (e engine) up(ctx context.Context, o options) (err error) {
	// Without this check, a failure would remove the objects of an earlier up.
	found, err := e.find(ctx, o.name)
	if err != nil {
		return err
	}
	if found.count() > 0 {
		return fmt.Errorf("up %s: already has %d objects, run down first", o.name, found.count())
	}
	workDir, err := filepath.Abs("work-" + o.name)
	if err != nil {
		return fmt.Errorf("work directory: %w", err)
	}
	newDir := false
	defer func() {
		if err != nil {
			if newDir {
				os.Remove(workDir) // only when empty
			}
			// ctx may be cancelled already, for example by Ctrl-C.
			_, cleanErr := e.removeAll(context.WithoutCancel(ctx), o.name)
			err = errors.Join(err, cleanErr)
		}
	}()

	if err := e.ensureImage(ctx, o.image); err != nil {
		return err
	}
	if err := e.createShared(ctx, o); err != nil {
		return err
	}
	mkErr := os.Mkdir(workDir, 0o755)
	newDir = mkErr == nil
	if err := mkErr; err != nil && !errors.Is(err, os.ErrExist) {
		return fmt.Errorf("create work directory: %w", err)
	}
	if err := os.Chown(workDir, 1000, 1000); err != nil {
		return fmt.Errorf("set owner of work directory: %w", err)
	}
	if err := e.runOnce(ctx, socketSpec(o)); err != nil {
		return err
	}
	if err := e.start(ctx, upstreamSpec(o)); err != nil {
		return err
	}
	proxy := proxySpec(o)
	if err := e.start(ctx, proxy); err != nil {
		return err
	}
	if err := e.waitHealthy(ctx, proxy.Name); err != nil {
		return err
	}
	return e.start(ctx, agentSpec(o, workDir))
}

func (e engine) ensureImage(ctx context.Context, image string) error {
	_, err := e.ImageInspect(ctx, image)
	if err == nil {
		return nil
	}
	if !cerrdefs.IsNotFound(err) {
		return fmt.Errorf("inspect image %s: %w", image, err)
	}
	pull, err := e.ImagePull(ctx, image, client.ImagePullOptions{})
	if err == nil {
		err = pull.Wait(ctx)
	}
	if err != nil {
		return fmt.Errorf("pull image %s: %w", image, err)
	}
	return nil
}

// createShared creates the networks and the volume.
func (e engine) createShared(ctx context.Context, o options) error {
	networks := map[string]client.NetworkCreateOptions{o.object("_ext"): extNetwork(o)}
	if o.transport == "net" {
		networks[o.object("_int")] = intNetwork(o)
	}
	for name, spec := range networks {
		if _, err := e.NetworkCreate(ctx, name, spec); err != nil {
			return fmt.Errorf("create network %s: %w", name, err)
		}
	}
	volume := o.object("_egress")
	if _, err := e.VolumeCreate(ctx, client.VolumeCreateOptions{Name: volume, Labels: o.labels()}); err != nil {
		return fmt.Errorf("create volume %s: %w", volume, err)
	}
	return nil
}

func (e engine) start(ctx context.Context, s containerSpec) error {
	if _, err := e.ContainerCreate(ctx, s); err != nil {
		return fmt.Errorf("create container %s: %w", s.Name, err)
	}
	if _, err := e.ContainerStart(ctx, s.Name, client.ContainerStartOptions{}); err != nil {
		return fmt.Errorf("start container %s: %w", s.Name, err)
	}
	return nil
}

// runOnce starts a container, needs exit code 0, and removes it.
func (e engine) runOnce(ctx context.Context, s containerSpec) error {
	if err := e.start(ctx, s); err != nil {
		return err
	}
	wait := e.ContainerWait(ctx, s.Name, client.ContainerWaitOptions{Condition: container.WaitConditionNotRunning})
	select {
	case err := <-wait.Error:
		return fmt.Errorf("wait for container %s: %w", s.Name, err)
	case r := <-wait.Result:
		if r.StatusCode != 0 {
			return fmt.Errorf("run container %s: exit code %d", s.Name, r.StatusCode)
		}
	}
	if _, err := e.ContainerRemove(ctx, s.Name, client.ContainerRemoveOptions{}); err != nil {
		return fmt.Errorf("remove container %s: %w", s.Name, err)
	}
	return nil
}

func (e engine) waitHealthy(ctx context.Context, name string) error {
	ctx, cancel := context.WithTimeout(ctx, healthLimit)
	defer cancel()
	for {
		r, err := e.ContainerInspect(ctx, name, client.ContainerInspectOptions{})
		if err != nil {
			return fmt.Errorf("wait for healthy %s: %w", name, err)
		}
		state := r.Container.State
		switch {
		case !state.Running:
			return fmt.Errorf("wait for healthy %s: container is %s, exit code %d", name, state.Status, state.ExitCode)
		case state.Health.Status == container.Healthy:
			return nil
		}
		if err := sleep(ctx, 100*time.Millisecond); err != nil {
			return fmt.Errorf("wait for healthy %s: %s: %w", name, state.Health.Status, err)
		}
	}
}
