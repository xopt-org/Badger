#!/usr/bin/env bash
# Run Badger (mini by default) locally against a virtual accelerator (VA): a
# sim server that serves a model as EPICS PVs on localhost. -e picks a setup
# (sim server + templates); Badger runs with its own config file, so your
# global Badger config is never touched.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SIMS="$SCRIPT_DIR/sim-servers"
PYTHON="${PYTHON:-python}"

PLUGINS=""
TEMPLATES=""
SETUP="fel"
SIM=""
WAIT_PV=""
WAIT_PV_SET=""
VA_HOME="$HOME/badger-va"
BADGER_ARGS=(-mini)

usage() {
    cat <<EOF
Usage: $(basename "$0") -p PLUGIN_ROOT [options] [-- EXTRA_BADGER_ARGS...]

  -p, --plugins DIR     Badger plugin root (contains environments/ and interfaces/)
  -e, --env SETUP       VA setup for an environment (default: fel):
                          fel                 lcls_fel_surrogate env on the FEL surrogate
                          cu_hxr_lcls         cu_hxr lcls env on the FEL surrogate
                          cu_hxr_nc_inj_emit  cu_hxr nc_inj_emit env on fast_cu_hxr_s2e
  -t, --templates DIR   Routine template root (default: the setup's templates)
  -s, --sim CMD         Sim server command, overriding the setup's
                        ("none" to use a sim you started yourself)
  -w, --wait-pv PV      PV to wait for before launching Badger, overriding the
                        setup's ("" to skip)
  -H, --home DIR        Where the config, archive, and logs go (default: ~/badger-va)
  -g, --gui             Launch the full Badger GUI instead of Badger mini
  -h, --help            Show this help
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        -p|--plugins)   PLUGINS="$2"; shift 2 ;;
        -e|--env)       SETUP="$2"; shift 2 ;;
        -t|--templates) TEMPLATES="$2"; shift 2 ;;
        -s|--sim)       SIM="$2"; shift 2 ;;
        -w|--wait-pv)   WAIT_PV="$2"; WAIT_PV_SET=1; shift 2 ;;
        -H|--home)      VA_HOME="$2"; shift 2 ;;
        -g|--gui)       BADGER_ARGS=(-g); shift ;;
        -h|--help)      usage; exit 0 ;;
        --)             shift; BADGER_ARGS+=("$@"); break ;;
        *)              echo "Unknown option: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ -z "$PLUGINS" ] || [ ! -d "$PLUGINS/environments" ]; then
    echo "Error: -p must point to a plugin root containing environments/" >&2
    exit 1
fi

# Each setup picks the sim server, the PV that signals it is up, and the
# routine templates (templates/<setup>/ in this repo, if any)
case "$SETUP" in
    fel)
        SETUP_SIM="$PYTHON $SIMS/lcls_fel/runner.py"
        SETUP_WAIT_PV="GDET:FEE1:241:ENRC"
        ;;
    cu_hxr_lcls)
        SETUP_SIM="$PYTHON $SIMS/lcls_fel/runner.py --stand-ins $SIMS/stand-ins/cu_hxr_lcls-fel.yaml"
        SETUP_WAIT_PV="GDET:FEE1:241:ENRC"
        ;;
    cu_hxr_nc_inj_emit)
        if [ -z "${LCLS_LATTICE:-}" ]; then
            echo "Error: set LCLS_LATTICE to an lcls-lattice checkout for this setup" >&2
            exit 1
        fi
        SETUP_SIM="$PYTHON $SIMS/va/runner.py fast_cu_hxr_s2e --end-ele OTR4 --n-particles 20000 --stand-ins $SIMS/stand-ins/cu_hxr_nc_inj_emit-fast_cu_hxr.yaml"
        SETUP_WAIT_PV="OTRS:IN20:571:Image:ArrayData"
        ;;
    *)
        echo "Unknown setup: $SETUP" >&2; usage >&2; exit 1 ;;
esac
SIM="${SIM:-$SETUP_SIM}"
[ -n "$WAIT_PV_SET" ] || WAIT_PV="$SETUP_WAIT_PV"

# Confine EPICS Channel Access to localhost so Badger can only reach the VA,
# never real machine PVs (this overrides any EPICS settings in your shell).
export EPICS_CA_ADDR_LIST=127.0.0.1
export EPICS_CA_AUTO_ADDR_LIST=NO
export EPICS_CAS_INTF_ADDR_LIST=127.0.0.1
export EPICS_CAS_BEACON_ADDR_LIST=127.0.0.1

PLUGINS="$(cd "$PLUGINS" && pwd)"
mkdir -p "$VA_HOME"/{archive,logbook,logs,temp}
VA_HOME="$(cd "$VA_HOME" && pwd)"

if [ -z "$TEMPLATES" ]; then
    if [ "$SETUP" = fel ] && [ -d "$PLUGINS/environments/lcls_fel_surrogate/templates" ]; then
        TEMPLATES="$PLUGINS/environments/lcls_fel_surrogate/templates"
    else
        # Copy this repo's templates for the setup, filling in absolute paths
        TEMPLATES="$VA_HOME/templates/$SETUP"
        mkdir -p "$TEMPLATES"
        rm -f "$TEMPLATES"/*.yaml
        for f in "$SCRIPT_DIR/templates/$SETUP"/*.yaml; do
            [ -e "$f" ] && sed "s|@SIM_SERVERS@|$SIMS|g" "$f" > "$TEMPLATES/$(basename "$f")"
        done
    fi
fi
TEMPLATES="$(cd "$TEMPLATES" && pwd)"

# Regenerated on every launch so it always matches the arguments above
CONFIG="$VA_HOME/config.yaml"
cat > "$CONFIG" <<EOF
BADGER_PLUGIN_ROOT: "$PLUGINS"
BADGER_TEMPLATE_ROOT: "$TEMPLATES"
BADGER_ARCHIVE_ROOT: "$VA_HOME/archive"
BADGER_LOGBOOK_ROOT: "$VA_HOME/logbook"
BADGER_LOG_DIRECTORY: "$VA_HOME/logs"
BADGER_TEMP_DIRECTORY: "$VA_HOME/temp"
EOF

if [ "$SIM" != "none" ]; then
    echo "Starting sim server: $SIM"
    bash -c "exec $SIM" &
    SIM_PID=$!
    trap 'kill "$SIM_PID" 2>/dev/null || true' EXIT
fi

if [ -n "$WAIT_PV" ]; then
    echo "Waiting for $WAIT_PV..."
    "$PYTHON" - "$WAIT_PV" "${SIM_PID:-}" <<'PY'
import os, sys, epics
name, sim_pid = sys.argv[1], sys.argv[2]
pv = epics.get_pv(name)
for _ in range(120):
    try:
        if sim_pid:
            os.kill(int(sim_pid), 0)
    except ProcessLookupError:
        sys.exit("Sim server exited before serving PVs")
    if pv.wait_for_connection(1):
        sys.exit(0)
sys.exit(f"{name} not reachable after 120s")
PY
fi

echo "Launching Badger (config: $CONFIG)"
badger "${BADGER_ARGS[@]}" -cf "$CONFIG"
