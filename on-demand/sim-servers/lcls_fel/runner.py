import argparse
import sys
from collections.abc import Iterable, Mapping
from pathlib import Path
from typing import Any

from lcls_fel_model import load_model
from lume.model import LUMEModel
from lume.variables import Variable
from lume_pva.runner import PutMode, Runner
from lume_torch.base import LUMETorchModel

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import lume_pva_workarounds
from stand_ins import with_stand_ins

lume_pva_workarounds.apply()


class FELSurrogate(LUMEModel):
    """LUME wrapper around the LCLS FEL surrogate model.

    Wraps the trained ``lcls_fel_model`` TorchModel, exposing all of its
    quadrupole, corrector, phase, and undulator input PVs as settable
    variables and the predicted FEL pulse energy ``GDET:FEE1:241:ENRC`` (mJ)
    as the output variable.
    """

    def __init__(self) -> None:
        super().__init__()
        self.surrogate = LUMETorchModel(load_model())

    def _get(self, names: Iterable[str]) -> dict[str, Any]:
        return self.surrogate.get(list(names))

    def _set(self, values: Mapping[str, Any]) -> None:
        self.surrogate.set(dict(values))

    @property
    def supported_variables(self) -> dict[str, Variable]:
        return self.surrogate.supported_variables

    def reset(self) -> None:
        self.surrogate.reset()


def main():
    parser = argparse.ArgumentParser(
        description="Serve the LCLS FEL surrogate as EPICS PVs"
    )
    parser.add_argument(
        "--stand-ins", help="YAML of extra PVs to serve (see stand_ins.py)"
    )
    args = parser.parse_args()

    model = with_stand_ins(FELSurrogate(), args.stand_ins)
    # Ack puts only after the model has re-evaluated, so Badger's read of the
    # output right after caput(wait=True) sees the new value, not the stale one.
    # lume-pva defaults to PutMode.Immediate.
    config = Runner.generate_config(model, put_mode=PutMode.Complete)
    runner = Runner(model, config=config)
    runner.run()


if __name__ == "__main__":
    main()
