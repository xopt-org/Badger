"""Stand-in PVs for sim servers.

An environment can declare variables that a model does not simulate (timing,
RF summary PVs, upstream correctors, ...). Badger reads the bounds of every
declared variable when it loads the plugin, so a missing PV fails the load.
``with_stand_ins`` adds those names to a model as inert, writable PVs: writes
are stored and read back, nothing else responds to them.

Stand-in files are YAML mapping each PV name to its ``[low, high]`` range; the
initial value is the midpoint. Each ``<device>:BCTRL`` stand-in also gets a
``<device>:STATCTRLSUB.T`` PV fixed at 0 ("settled"), which LCLS environments
poll after setting a magnet.
"""

import logging
from collections.abc import Iterable, Mapping
from typing import Any

import yaml
from lume.model import LUMEModel
from lume.variables import ScalarVariable, Variable

logger = logging.getLogger(__name__)


def load_stand_ins(path: str) -> dict[str, ScalarVariable]:
    with open(path) as f:
        ranges = yaml.safe_load(f) or {}

    variables = {}
    for name, (low, high) in ranges.items():
        variables[name] = ScalarVariable(
            name=name,
            default_value=(low + high) / 2,
            value_range=(low, high),
        )
        if name.endswith(":BCTRL"):
            status = name.rsplit(":", 1)[0] + ":STATCTRLSUB.T"
            variables[status] = ScalarVariable(
                name=status, default_value=0.0, read_only=True
            )
    return variables


class WithStandIns(LUMEModel):
    """A model plus inert stand-in PVs for names it does not serve."""

    def __init__(self, model: LUMEModel, stand_ins: Mapping[str, ScalarVariable]):
        super().__init__()
        self.model = model
        served = model.supported_variables
        skipped = [name for name in stand_ins if name in served]
        if skipped:
            logger.warning("Model already serves %s; not adding stand-ins", skipped)
        self.stand_ins = {k: v for k, v in stand_ins.items() if k not in served}
        self._values = {k: v.default_value for k, v in self.stand_ins.items()}
        logger.info("Serving %d stand-in PVs", len(self.stand_ins))

    def _get(self, names: Iterable[str]) -> dict[str, Any]:
        names = list(names)
        model_names = [n for n in names if n not in self.stand_ins]
        values = self.model.get(model_names) if model_names else {}
        values.update({n: self._values[n] for n in names if n in self.stand_ins})
        return values

    def _set(self, values: Mapping[str, Any]) -> None:
        model_values = {k: v for k, v in values.items() if k not in self.stand_ins}
        if model_values:
            self.model.set(model_values)
        self._values.update({k: v for k, v in values.items() if k in self.stand_ins})

    @property
    def supported_variables(self) -> dict[str, Variable]:
        return {**self.model.supported_variables, **self.stand_ins}

    def reset(self) -> None:
        self.model.reset()
        self._values = {k: v.default_value for k, v in self.stand_ins.items()}


def with_stand_ins(model: LUMEModel, path: str | None) -> LUMEModel:
    """Wrap ``model`` with the stand-ins in ``path``; return it unchanged if None."""
    if path is None:
        return model
    return WithStandIns(model, load_stand_ins(path))
