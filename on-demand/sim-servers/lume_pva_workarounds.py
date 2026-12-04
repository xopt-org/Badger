"""Runtime patch for a lume-pva bug that affects the sim servers.

The patch checks for the buggy code first, so it does nothing once the upstream
fix is installed. Delete this module after the fix ships.
"""

from lume_pva import variables as lume_pva_variables


def apply():
    # CA PVs of torch scalar variables drop value_range, so every input reports
    # control limits of 0/0. Use the plain scalar handler's spec instead.
    torch_handler = lume_pva_variables.TorchScalarVariableHandler
    if "ca_pvspec" in vars(torch_handler):
        del torch_handler.ca_pvspec
