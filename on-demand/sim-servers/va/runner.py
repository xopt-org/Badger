import argparse
import logging
import sys
from pathlib import Path

from lume_pva.runner import PutMode, Runner
from virtual_accelerator.registry import get_model

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import lume_pva_workarounds
from stand_ins import with_stand_ins

lume_pva_workarounds.apply()


def main():
    parser = argparse.ArgumentParser(
        description="Serve a virtual-accelerator registry model as EPICS PVs"
    )
    parser.add_argument("model", help="Registry name or chain, e.g. fast_cu_hxr_s2e")
    parser.add_argument("--end-ele", help="Last lattice element to simulate")
    parser.add_argument("--n-particles", type=int, help="Particles to track")
    parser.add_argument(
        "--stand-ins", help="YAML of extra PVs to serve (see stand_ins.py)"
    )
    args = parser.parse_args()

    logging.basicConfig(level=logging.INFO)
    logging.getLogger("pytao").setLevel(logging.WARNING)

    kwargs = {"n_particles": args.n_particles} if args.n_particles else {}
    model = get_model(args.model, end_ele=args.end_ele, **kwargs)
    model = with_stand_ins(model, args.stand_ins)
    # Ack puts only after the model has re-evaluated (see lcls_fel/runner.py)
    config = Runner.generate_config(model, put_mode=PutMode.Complete)
    Runner(model, config=config).run()


if __name__ == "__main__":
    main()
