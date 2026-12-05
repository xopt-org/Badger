# Badger GUI On-Demand (noVNC)

Run the Badger GUI in a container accessible via web browser — no local install needed.

## Architecture

```
Browser → Ingress (/badger) → Gateway (nginx)
                                ├── /badger/              → lobby page (session picker)
                                ├── /badger/session/0/    → badger-gui-0 pod
                                ├── /badger/session/1/    → badger-gui-1 pod
                                └── /badger/session/N/    → badger-gui-N pod
```

Each pod runs: `Xvfb → fluxbox → x11vnc → websockify/noVNC → lume-pva FEL model server (EPICS PVs) → Badger GUI + status server`

The FEL surrogate model is **not** run inside Badger. Each pod starts a lume-pva server
(`sim-servers/lcls_fel/runner.py`) that serves the model's inputs and objective as local EPICS PVs; Badger's
`lcls_fel_surrogate` environment (an `epics` interface wrapper) reads/writes those PVs, simulating
the machine interface. `start.sh` launches the model server first and waits for the objective PV
(`GDET:FEE1:241:ENRC`) to connect before starting the Badger GUI.

## Production URL

```
https://ard-modeling-service.slac.stanford.edu/badger/
```

## Quick Start (Local)

Single instance (no gateway, direct access):

```bash
# From the repository root:
docker build --platform linux/amd64 -f on-demand/Dockerfile -t badger-novnc .
docker run --rm -p 6080:6080 badger-novnc

# Open: http://localhost:6080/vnc.html?resize=scale&autoconnect=true
```

Multi-session local test (with gateway + lobby):

```bash
cd on-demand
docker compose up --build

# Lobby at: http://localhost:6080/badger/
```

## Run Locally Without a Container

`run_local.sh` runs a virtual accelerator (VA) natively: it starts a sim server that
serves a model as EPICS PVs, waits for a PV to come up, then launches Badger mini
(`-g` for the full GUI) with templates for the chosen setup.

- Badger gets its own config file (`~/badger-va/config.yaml`, regenerated each launch),
  so your global Badger config is not touched. Runs, logs, PV archives, and the copied
  templates go to `~/badger-va/` (`-H DIR` puts them elsewhere).
- EPICS Channel Access is forced to localhost, so Badger cannot reach real machine PVs.
- The sim server is stopped when Badger exits.

### Environment setup

One conda env runs all three setups below. Bmad, pytao, and PyTorch come from
conda-forge (a pip torch wheel next to conda's OpenMP crashes on import); the rest is
pip. Run from the repo root:

```bash
conda create -n badger-va -c conda-forge python=3.12 bmad pytao pytorch
conda activate badger-va
pip install -e .                                    # Badger
pip install "virtual-accelerator[bmad,surrogate] @ git+https://github.com/slaclab/virtual-accelerator.git"
pip install git+https://github.com/slaclab/LCLS_FEL_Surrogate.git
pip install git+https://github.com/slaclab/lcls-tools.git git+https://github.com/slaclab/ml-tto.git
pip install "lume-pva==0.5.0"
```

lume-pva is pinned to `0.5.0`: later `main` commits fail to serve virtual-accelerator's
custom variable types. `lcls-tools` and `ml-tto` are only needed by the Badger-Resources
environments.

Plugins and lattice:

```bash
git clone -b main https://github.com/pluflou/Badger-Plugins.git ~/Badger-Plugins
git clone https://github.com/slaclab/Badger-Resources.git ~/Badger-Resources
git clone https://github.com/slaclab/lcls-lattice.git ~/lcls-lattice

# PV archiving (setups 2 and 3) is in Badger-Resources PR #72 until it merges
git -C ~/Badger-Resources fetch origin pull/72/head:pr-72
git -C ~/Badger-Resources checkout pr-72
```

### Setups

Pick one with `-e`. Each starts its sim server and copies its templates into Badger's
template folder; in the GUI, load the template, then run.

| `-e` | Environment | VA | Template |
|---|---|---|---|
| `fel` (default) | `lcls_fel_surrogate` (Badger-Plugins) | LCLS FEL surrogate | Badger-Plugins' FEL templates |
| `cu_hxr_lcls` | `lcls` from `cu_hxr` (Badger-Resources), with PV archiving | LCLS FEL surrogate | `va_ltuh_quads_archive` |
| `cu_hxr_nc_inj_emit` | `nc_inj_emit` from `cu_hxr` (Badger-Resources), automatic emittance with PV archiving | `fast_cu_hxr_s2e` (injector surrogate + Bmad), to OTR4 | `va_inj_emit_optimization` |

```bash
conda activate badger-va

# 1. FEL surrogate env
on-demand/run_local.sh -p ~/Badger-Plugins

# 2. cu_hxr lcls env (archiving) on the FEL surrogate
on-demand/run_local.sh -p ~/Badger-Resources/cu_hxr/plugins -e cu_hxr_lcls

# 3. cu_hxr nc_inj_emit env (emittance, archiving) on fast_cu_hxr_s2e
LCLS_LATTICE=~/lcls-lattice \
    on-demand/run_local.sh -p ~/Badger-Resources/cu_hxr/plugins -e cu_hxr_nc_inj_emit
```

Setups 2 and 3 archive PV snapshots, which needs Badger-Resources PR #72. Setup 3 also
runs on Badger-Resources `main`: the emittance measurement is the same, and the
template's `archive_*` params are ignored.

Setup 3 takes about 30 s per evaluation (an ML quad scan at OTR2). Run
`on-demand/run_local.sh -h` for all options; `-s CMD`/`-w PV` run any other sim server,
`-s none` uses one you started yourself, and arguments after `--` go to `badger`.

### How the Badger-Resources setups are adapted to the VA

These environments are written against the real machine, so each setup bridges the gaps
on the sim side, without changing Badger or the environments:

- **Stand-in PVs** (`sim-servers/stand-ins/*.yaml`, served by `stand_ins.py`): the
  environments declare variables the models don't simulate (timing and L1 RF for `lcls`,
  IN20 correctors for `nc_inj_emit`). Badger reads the bounds of every declared variable
  when it loads the plugin, so these are served as inert PVs: writes are stored and
  change nothing.
- **Template params**: `cu_hxr_lcls` reads `GDET:FEE1:241:ENRC` (the surrogate's output)
  as `pulse_intensity_pv` and skips magnet-settle checks; `cu_hxr_nc_inj_emit` skips
  background images (the VA has no shutter) and uses `sim-servers/va/configs/OTR2.yaml`,
  which clips the QE04 scan range to what the injector surrogate accepts and lowers the
  image threshold (VA images are normalized to a max of 1). Its `min_joint_bmag`
  constraint is `< 5` instead of the production `< 3`: the VA beam is mismatched at OTR2
  (about 3.3–3.6 near nominal), and expected improvement stops if no point is feasible.
- **Archiving** records the routine's variables and objective PVs (`archive_extra_pvs`)
  instead of the environment default `archive_beamline: cu_hxr`; the VA serves only a
  small part of that area, and each snapshot would wait about 5 s on the missing PVs.
- **lume-pva workaround** (`sim-servers/lume_pva_workarounds.py`): lume-pva drops the
  control limits of torch variables, which the environments read as bounds. The runners
  patch this at startup until it is fixed upstream.

Known VA limitations: in `fast_cu_hxr_s2e` the OTR2 image's x/y axes are swapped
relative to its `XRMS`/`YRMS` PVs, so `emittance_x` and `emittance_y` are likely swapped.
Simulating past OTR4 (e.g. to `END`) makes startup take more than 10 minutes.

## Kubernetes Deployment

Deployment is GitOps-driven via ArgoCD. The `badger-gui` Application is registered in the
app-of-apps repo [slaclab/ad-argocd-apps](https://github.com/slaclab/ad-argocd-apps)
(`apps/badger-gui.yaml`, project `apps/appproject-badger-gui.yaml`) and watches
`on-demand/k8s/` on `main` with automated sync, prune, and self-heal.

### How a change gets deployed

```
push to main → .github/workflows/build-image.yml
  → builds ghcr.io/xopt-org/badger/badger-{novnc,gateway}, tagged :latest and :<sha>
  → update-manifests job writes :<sha> into k8s/kustomization.yaml and pushes to main
  → ArgoCD sees the git change and rolls the StatefulSet and gateway
```

No manual `kubectl apply` or `rollout restart` is needed. Because self-heal is on, any
manual change made with `kubectl` (scale, edit, image set) is reverted. Change the manifests
in git instead.

To redeploy without a code change (e.g. to pick up a new Badger-Plugins commit), run the
workflow manually from the Actions tab (`workflow_dispatch`).

### One-time setup

- GHCR packages `badger-novnc` and `badger-gateway` are **public** so the cluster pulls
  without an `imagePullSecret`.
- A GitHub App (e.g. `badger-deploy-bot`) installed on `xopt-org/Badger` with
  `Contents: Read and write`, and allowed to bypass branch protection on `main`. CI uses it
  to push the tag-bump commit. Its Client ID is the repo variable `DEPLOY_APP_CLIENT_ID` and
  its private key is the repo secret `DEPLOY_APP_PRIVATE_KEY`.

### Manual build (local testing only)

```bash
docker build --platform linux/amd64 -f on-demand/Dockerfile -t badger-novnc .
docker build --platform linux/amd64 on-demand/gateway -t badger-gateway
```

## Multi-User Model

- **StatefulSet** creates 20 pods with stable names (`badger-gui-0` through `badger-gui-19`)
- **Headless Service** gives each pod a DNS name for the gateway to route to
- **Gateway** (nginx) serves a lobby page and routes `/badger/session/N/` to the correct pod
- **Status endpoint** (port 8080) on each pod reports VNC client count so the lobby shows occupied/available

Users pick an available session from the lobby. Each session is fully isolated — no shared state between users.

### What Happens When a User Closes Their Browser Tab

1. The Badger session **keeps running** inside the pod (no data lost)
2. If the user reconnects within `IDLE_TIMEOUT` seconds, they pick up where they left off
3. After `IDLE_TIMEOUT` (default 10 min) with no VNC clients, the pod self-terminates
4. Kubernetes automatically restarts it as a fresh session

### Nightly Reset

Runs are archived to each pod's ephemeral filesystem (no PersistentVolume), so they
survive until the pod's container restarts. A pod that stays connected (e.g. a browser
tab left open) never hits the idle timeout, so its archived runs would otherwise leak
across users and days. `daily-restart-cronjob.yaml` runs `kubectl rollout restart
statefulset/badger-gui` at **midnight Pacific** (`America/Los_Angeles`, DST-aware) to
guarantee every session starts the day fresh. It uses a dedicated `badger-restarter`
ServiceAccount with a Role scoped to patching the StatefulSet.

### Scaling

Edit `replicas` in `k8s/statefulset.yaml` **and** `TOTAL_SESSIONS` in `gateway/lobby.html`
in the same commit. Merging to `main` rebuilds the gateway and ArgoCD applies the new
replica count. `kubectl scale` will be reverted by self-heal.

## Plugins & Templates

Environment/interface plugins and routine templates are **not** stored in this repo.
They come from the external [Badger-Plugins](https://github.com/pluflou/Badger-Plugins)
repo (the fork, for now), which the Dockerfile clones into `/opt/Badger-Plugins` at
build time. Override the source with build args `BADGER_PLUGINS_REPO` and
`BADGER_PLUGINS_REF` (branch or tag). `setup_badger.py` then points Badger at it:

- `BADGER_PLUGIN_ROOT` → `/opt/Badger-Plugins` (its `environments/` and `interfaces/` dirs)
- `BADGER_TEMPLATE_ROOT` → `/opt/Badger-Plugins/environments/lcls_fel_surrogate/templates`

The `lcls_fel_surrogate` environment is an `epics` interface wrapper — it does **not** run the
model in-process. It reads/writes the PVs served by `sim-servers/lcls_fel/runner.py` (which wraps the
`lcls-fel-model` package via lume-pva; the Dockerfile installs both the model and the lume-pva
serving stack). To add or change plugins/templates, edit the Badger-Plugins repo and rebuild the
image — no change to this repo is needed.

## Configuration

| Environment Variable | Default | Description |
|---------------------|---------|-------------|
| `RESOLUTION` | `1920x1080x24` | Virtual display resolution |
| `VNC_PORT` | `5900` | Internal VNC port |
| `NOVNC_PORT` | `6080` | noVNC web port |
| `IDLE_TIMEOUT` | `600` | Seconds before idle pod self-terminates (0 = disabled) |

## Performance Tuning

PyTorch autodetects the wrong thread count inside containers. `OMP_NUM_THREADS`, `MKL_NUM_THREADS`, and `OPENBLAS_NUM_THREADS` are set explicitly in the StatefulSet env to match the CPU limit.

## EPICS / FEL Model Serving

The FEL surrogate is served as **local EPICS PVs** by `sim-servers/lcls_fel/runner.py` (lume-pva), one server per
pod. Badger connects to it over Channel Access on localhost — no external IOC is involved.

PV traffic is confined to pod-localhost so the 20 sessions don't collide on shared PV names
(`GDET:FEE1:241:ENRC`, `QUAD:...:BCTRL`, etc.). This is enforced by env vars set in both the
Dockerfile and `k8s/statefulset.yaml`:

```yaml
env:
  - name: EPICS_CA_ADDR_LIST        # pyepics client → local server only
    value: "127.0.0.1"
  - name: EPICS_CA_AUTO_ADDR_LIST
    value: "NO"
  - name: EPICS_CAS_INTF_ADDR_LIST  # pcaspy CA server binds localhost only
    value: "127.0.0.1"
  - name: EPICS_CAS_BEACON_ADDR_LIST
    value: "127.0.0.1"
```

Quick smoke test inside a pod/container:

```bash
python -c "import epics; print(epics.caget('GDET:FEE1:241:ENRC'))"
```

## Troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| `ErrImagePull` / `ImagePullBackOff` | SHA tag not built, or GHCR package private | Check the `Build and Push Docker Images` run for that commit; confirm both packages are public |
| ArgoCD app `OutOfSync` after a manual `kubectl` change | Self-heal reverts it | Make the change in git instead |
| New commit on main but pods didn't roll | `update-manifests` job failed (app not installed on the repo, key revoked, or app missing from the `main` bypass list) | Check the job log; fix the app setup or generate a new private key |
| Lobby shows all sessions "Offline" | Pods not ready yet or DNS not resolving | `kubectl get pods -n badger-gui` — wait for Running state |
| Lobby shows "In Use" but session is free | Status server stale after reconnect | Will self-correct within 5s (poll interval) |
| 502 error on session click | Target pod not ready | Wait ~30s for pod startup, check with `kubectl logs badger-gui-N -n badger-gui` |
| "Failed to connect to server" in noVNC | WebSocket blocked by ingress | Ensure no `configuration-snippet` annotation on ingress; `proxy-http-version: "1.1"` is sufficient |
| Shared session between users | Old deployment still running | Delete old: `kubectl delete deployment badger-gui -n badger-gui` |
| Browser cache issues (400 error) | Stale HSTS/redirect cache | Clear site data or use incognito |
| Readiness probe failing on gateway | Probe path doesn't match prefix | Probe must use `/badger/` not `/` |

## Ingress Notes

The ingress requires only these annotations for full websocket support:

```yaml
nginx.ingress.kubernetes.io/proxy-http-version: "1.1"
nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
nginx.ingress.kubernetes.io/proxy-send-timeout: "3600"
```

Do **not** add `configuration-snippet` with `proxy_set_header Upgrade/Connection` — the nginx ingress controller handles websocket upgrades natively with `proxy-http-version: "1.1"` and adding explicit headers can break the handshake.

## Security Notes

- VNC server runs with **no password** (intended for internal use behind ingress IP whitelist)
- Ingress restricts access to SLAC network ranges only
- For additional auth, add an OAuth proxy sidecar to the gateway deployment

## File Structure

```
on-demand/
├── Dockerfile              # Badger + lume-pva + Xvfb + VNC + noVNC image
├── start.sh                # Container entrypoint (model server → Badger + services)
├── setup_badger.py         # Pre-configures Badger for headless use
├── status_server.py        # HTTP endpoint reporting VNC client count
├── docker-compose.yml      # Local multi-session testing
├── run_local.sh            # Runs a VA + Badger natively (see "Run Locally Without a Container")
├── sim-servers/            # Simulated machines served as local EPICS PVs
│   ├── lcls_fel/
│   │   └── runner.py       # LCLS FEL surrogate via lume-pva
│   ├── va/
│   │   ├── runner.py       # Any virtual-accelerator registry model via lume-pva
│   │   └── configs/        # VA versions of environment config files
│   ├── stand-ins/          # Per-setup YAMLs of inert PVs the models don't simulate
│   ├── stand_ins.py        # Serves those YAMLs alongside a model
│   └── lume_pva_workarounds.py  # Startup patch for a lume-pva bug
├── templates/              # Badger routine templates per run_local.sh setup
├── gateway/
│   ├── Dockerfile          # nginx gateway image
│   ├── nginx.conf          # K8s nginx config (uses pod DNS)
│   ├── nginx.local.conf    # Local docker-compose nginx config
│   └── lobby.html          # Session picker UI
└── k8s/                    # Watched by ArgoCD
    ├── kustomization.yaml  # Resource list + image tags (bumped by CI)
    ├── namespace.yaml      # badger-gui namespace
    ├── statefulset.yaml    # 20 Badger session pods
    ├── service.yaml        # Headless service + ingress
    ├── gateway.yaml        # Gateway deployment + service
    └── daily-restart-cronjob.yaml  # Nightly statefulset restart (clears runs)
```

### Adding another simulated machine

1. Add `sim-servers/<name>/runner.py` serving the model's PVs.
2. Install its model package in the `Dockerfile`.
3. Launch it in `start.sh` (and wait for one of its PVs, as done for the FEL).
4. Add the matching environment and templates in Badger-Plugins.
5. To run it locally, add a setup to the `case` block in `run_local.sh` (sim command,
   PV to wait for) and any templates under `templates/<setup>/`.
