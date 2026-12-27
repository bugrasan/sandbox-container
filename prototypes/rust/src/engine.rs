//! Creates and removes the objects through the Docker API.

use std::collections::HashMap;
use std::os::unix::fs::chown;
use std::time::{Duration, Instant};
use std::{fs, io};

use bollard::Docker;
use bollard::errors::Error;
use bollard::models::{
    ContainerCreateBody, HealthStatusEnum, NetworkConnectRequest, VolumeCreateRequest,
};
use bollard::query_parameters::{
    CreateContainerOptionsBuilder, CreateImageOptionsBuilder, InspectContainerOptions,
    InspectImageOptions, ListContainersOptionsBuilder, ListNetworksOptionsBuilder,
    ListVolumesOptionsBuilder, LogsOptionsBuilder, RemoveContainerOptionsBuilder,
    RemoveVolumeOptions, StartContainerOptions, WaitContainerOptions,
};
use futures_util::future::join_all;
use futures_util::{StreamExt, TryStreamExt};

use crate::spec::{self, Plan, Transport};
use crate::{At, Res};

const HEALTHY_WITHIN: Duration = Duration::from_secs(90);

/// Connects with DOCKER_HOST, DOCKER_CONTEXT, and DOCKER_TLS_VERIFY.
pub async fn connect() -> Res<Docker> {
    let docker = Docker::connect_with_defaults().at("connect", "docker")?;
    docker.negotiate_version().await.at("connect", "docker")
}

pub async fn up(docker: &Docker, plan: &Plan) -> Res<()> {
    // Without this, the cleanup below would remove an earlier `up`
    if Objects::find(docker, &plan.name).await?.count() > 0 {
        return Err(format!("up {}: exists already, run down first", plan.name));
    }
    ensure_image(docker, &plan.image).await?;

    let work_dir = plan.work_dir.display().to_string();
    let new_dir = match fs::create_dir(&plan.work_dir) {
        Err(e) if e.kind() == io::ErrorKind::AlreadyExists => false,
        result => result.at("create", &work_dir).map(|()| true)?,
    };
    let result = match chown(&plan.work_dir, Some(1000), Some(1000)) {
        // A signal ends create() as an error, so the cleanup below still runs
        Ok(()) => tokio::select! {
            result = create(docker, plan) => result,
            signal = interrupted() => signal,
        },
        error => error.at("chown", &work_dir),
    };
    let Err(mut error) = result else {
        return Ok(());
    };
    if new_dir {
        let _ = fs::remove_dir(&plan.work_dir);
    }
    // A dropped request can still finish in the engine, so look twice
    let _ = down(docker, &plan.name).await;
    tokio::time::sleep(Duration::from_secs(1)).await;
    match down(docker, &plan.name).await {
        Ok((0, _)) => {}
        Ok((_, errors)) => error += &format!("\ncleanup: {}", errors.join("\n")),
        Err(e) => error += &format!("\ncleanup: {e}"),
    }
    Err(error)
}

/// Ends with an error on SIGINT or SIGTERM.
async fn interrupted() -> Res<()> {
    use tokio::signal::unix::{SignalKind, signal};
    let mut term = signal(SignalKind::terminate()).at("listen for", "SIGTERM")?;
    tokio::select! {
        _ = tokio::signal::ctrl_c() => {}
        _ = term.recv() => {}
    }
    Err("up: interrupted".into())
}

async fn create(docker: &Docker, plan: &Plan) -> Res<()> {
    for network in plan.networks() {
        let name = network.name.clone();
        docker
            .create_network(network)
            .await
            .at("create network", &name)?;
    }
    let volume = VolumeCreateRequest {
        name: Some(plan.volume()),
        labels: Some(plan.labels()),
        ..Default::default()
    };
    docker
        .create_volume(volume)
        .await
        .at("create volume", &plan.volume())?;

    let socket = plan.socket();
    create_container(docker, &socket, plan.socket_body()).await?;
    start(docker, &socket).await?;
    wait_for_success(docker, &socket).await?;
    remove_container(docker, &socket)
        .await
        .at("remove", &socket)?;

    let upstream = spec::upstream(&plan.name);
    create_container(docker, &upstream, plan.upstream_body()).await?;
    start(docker, &upstream).await?;

    let proxy = spec::proxy(&plan.name);
    create_container(docker, &proxy, plan.proxy_body()).await?;
    if plan.transport == Transport::Net {
        let request = NetworkConnectRequest {
            container: proxy.clone(),
            endpoint_config: Some(spec::endpoint(spec::PROXY_INT_IP)),
        };
        docker
            .connect_network(&plan.int(), request)
            .await
            .at("connect to network", &proxy)?;
    }
    start(docker, &proxy).await?;
    wait_for_healthy(docker, &proxy).await?;

    let agent = spec::agent(&plan.name);
    create_container(docker, &agent, plan.agent_body()).await?;
    start(docker, &agent).await
}

async fn ensure_image(docker: &Docker, image: &str) -> Res<()> {
    match docker
        .inspect_image(image, None::<InspectImageOptions>)
        .await
    {
        Err(Error::DockerResponseServerError {
            status_code: 404, ..
        }) => {}
        result => return result.map(drop).at("inspect image", image),
    }
    let (name, tag) = spec::image_and_tag(image);
    let options = CreateImageOptionsBuilder::new()
        .from_image(name)
        .tag(tag)
        .build();
    docker
        .create_image(Some(options), None, None)
        .try_for_each(|_| async { Ok(()) })
        .await
        .at("pull image", image)
}

async fn create_container(docker: &Docker, name: &str, body: ContainerCreateBody) -> Res<()> {
    let options = CreateContainerOptionsBuilder::new().name(name).build();
    let created = docker.create_container(Some(options), body).await;
    created.map(drop).at("create container", name)
}

async fn start(docker: &Docker, name: &str) -> Res<()> {
    let options = None::<StartContainerOptions>;
    let started = docker.start_container(name, options).await;
    started.map(drop).at("start container", name)
}

async fn wait_for_success(docker: &Docker, name: &str) -> Res<()> {
    let mut exit = docker.wait_container(name, None::<WaitContainerOptions>);
    match exit.next().await {
        // bollard turns a nonzero exit code into an error without the code
        Some(Err(Error::DockerContainerWaitError { code, .. })) => Err(format!(
            "wait for {name}: exit code {code}: {}",
            logs(docker, name).await
        )),
        Some(result) => result.map(drop).at("wait for", name),
        None => Err(format!("wait for {name}: no exit code")),
    }
}

async fn wait_for_healthy(docker: &Docker, name: &str) -> Res<()> {
    let start = Instant::now();
    loop {
        let state = docker
            .inspect_container(name, None::<InspectContainerOptions>)
            .await
            .at("inspect container", name)?
            .state
            .unwrap_or_default();
        let health = state.health.and_then(|h| h.status);
        if health == Some(HealthStatusEnum::HEALTHY) {
            return Ok(());
        }
        if state.running != Some(true) || start.elapsed() > HEALTHY_WITHIN {
            return Err(format!(
                "wait for {name}: not healthy, running={:?} health={health:?}: {}",
                state.running,
                logs(docker, name).await
            ));
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

/// Last output of a container, to explain why it failed.
async fn logs(docker: &Docker, name: &str) -> String {
    let options = LogsOptionsBuilder::new()
        .stdout(true)
        .stderr(true)
        .tail("10")
        .build();
    docker
        .logs(name, Some(options))
        .filter_map(|line| async { line.ok().map(|l| l.to_string()) })
        .collect()
        .await
}

async fn remove_container(docker: &Docker, name: &str) -> Result<(), Error> {
    let options = RemoveContainerOptionsBuilder::new().force(true).v(true);
    docker.remove_container(name, Some(options.build())).await
}

/// Everything that carries the label of one project.
struct Objects {
    containers: Vec<String>,
    networks: Vec<String>,
    volumes: Vec<String>,
}

impl Objects {
    async fn find(docker: &Docker, name: &str) -> Res<Self> {
        let label = format!("{}={name}", spec::LABEL);
        let filters = HashMap::from([("label", vec![label.as_str()])]);
        let containers = ListContainersOptionsBuilder::new()
            .all(true)
            .filters(&filters);
        let networks = ListNetworksOptionsBuilder::new().filters(&filters);
        let volumes = ListVolumesOptionsBuilder::new().filters(&filters);
        Ok(Self {
            containers: docker
                .list_containers(Some(containers.build()))
                .await
                .at("list containers", name)?
                .into_iter()
                .filter_map(|c| c.id)
                .collect(),
            networks: docker
                .list_networks(Some(networks.build()))
                .await
                .at("list networks", name)?
                .into_iter()
                .filter_map(|n| n.id)
                .collect(),
            volumes: docker
                .list_volumes(Some(volumes.build()))
                .await
                .at("list volumes", name)?
                .volumes
                .unwrap_or_default()
                .into_iter()
                .map(|v| v.name)
                .collect(),
        })
    }

    fn count(&self) -> usize {
        self.containers.len() + self.networks.len() + self.volumes.len()
    }
}

/// Removes all objects; returns the number left and the errors on the way.
/// An error for an object that is gone anyway does not matter to the caller.
pub async fn down(docker: &Docker, name: &str) -> Res<(usize, Vec<String>)> {
    let objects = Objects::find(docker, name).await?;
    let containers = objects.containers.iter().map(|id| async move {
        remove_container(docker, id)
            .await
            .at("remove container", id)
    });
    let mut results = join_all(containers).await;
    for id in &objects.networks {
        results.push(docker.remove_network(id).await.at("remove network", id));
    }
    for volume in &objects.volumes {
        let removed = docker.remove_volume(volume, None::<RemoveVolumeOptions>);
        results.push(removed.await.at("remove volume", volume));
    }
    let errors = results.into_iter().filter_map(Result::err).collect();
    Ok((Objects::find(docker, name).await?.count(), errors))
}
