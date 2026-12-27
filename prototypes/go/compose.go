package main

import (
	"context"
	"fmt"
	"os"

	"github.com/docker/cli/cli/command"
	"github.com/docker/cli/cli/flags"
	"github.com/docker/compose/v5/pkg/api"
	"github.com/docker/compose/v5/pkg/compose"
)

// composeRun starts or removes a Compose project and returns the state of
// each service. An explicit --name or --runtime overrides the file.
func composeRun(ctx context.Context, o options) (map[string]string, error) {
	load := api.ProjectLoadOptions{ConfigPaths: []string{o.file}}
	if o.set["name"] {
		load.ProjectName = o.name
	}
	if o.set["runtime"] {
		os.Setenv("SBXPROTO_RUNTIME", o.runtime)
	}
	cli, err := command.NewDockerCli()
	if err != nil {
		return nil, fmt.Errorf("create docker cli: %w", err)
	}
	if err := cli.Initialize(flags.NewClientOptions()); err != nil {
		return nil, fmt.Errorf("initialize docker cli: %w", err)
	}
	defer cli.Client().Close()
	service, err := compose.NewComposeService(cli)
	if err != nil {
		return nil, fmt.Errorf("create compose service: %w", err)
	}
	project, err := service.LoadProject(ctx, load)
	if err != nil {
		return nil, fmt.Errorf("load compose file %s: %w", o.file, err)
	}
	if o.command == "compose-up" {
		err = service.Up(ctx, project, api.UpOptions{
			Create: api.CreateOptions{Inherit: true},
			Start:  api.StartOptions{Wait: true, WaitTimeout: healthLimit},
		})
	} else {
		err = service.Down(ctx, project.Name, api.DownOptions{Project: project, Volumes: true})
	}
	if err != nil {
		return nil, fmt.Errorf("%s %s: %w", o.command, project.Name, err)
	}
	containers, err := service.Ps(ctx, project.Name, api.PsOptions{Project: project, All: true})
	if err != nil {
		return nil, fmt.Errorf("list services of %s: %w", project.Name, err)
	}
	states := map[string]string{}
	for _, c := range containers {
		states[c.Service] = string(c.State)
	}
	return states, nil
}
