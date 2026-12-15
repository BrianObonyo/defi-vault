"""sandwich-detector: finds sandwich attacks in Uniswap V2 and V3 swap data.

Written by Brian Obonyo (https://github.com/BrianObonyo).
"""

from .detect import DetectorConfig, detect_sandwiches
from .models import Sandwich, Swap

__all__ = ["DetectorConfig", "Sandwich", "Swap", "detect_sandwiches"]
__version__ = "0.1.0"
