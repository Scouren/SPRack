"""In a checkout, `import _src` makes ../python the package `sprack` (installed, the wheel maps it the same way)."""
import importlib.util
import pathlib
import sys

if "sprack" not in sys.modules:
    _root = pathlib.Path(__file__).resolve().parent.parent / "python"
    _spec = importlib.util.spec_from_file_location("sprack", _root / "__init__.py", submodule_search_locations=[str(_root)])
    sys.modules["sprack"] = _mod = importlib.util.module_from_spec(_spec)
    _spec.loader.exec_module(_mod)
