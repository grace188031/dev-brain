"""component_listed: a component's release section is closed (not marked unreleased or WIP)."""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import release_tag  # noqa: E402

TAG = "frontend-v1.2.0"


class ComponentListedTest(unittest.TestCase):
    def test_a_closed_section_is_listed(self) -> None:
        for line in ("## frontend-v1.2.0 (2026-11-20, release #5)", "## frontend-v1.2.0, backend-v0.3.0 (release #5)"):
            self.assertTrue(release_tag.component_listed(line + "\n", TAG, 5), line)

    def test_an_unreleased_or_wip_section_is_not_listed(self) -> None:
        for line in ("## frontend-v1.2.0 (unreleased, release #5)", "## WIP frontend-v1.2.0 (release #5)",
                     "## frontend-v1.2.0 [Unreleased] (release #5)", "## frontend-v1.2.0 - wip (2026-11-20, release #5)"):
            self.assertFalse(release_tag.component_listed(line + "\n", TAG, 5), line)


if __name__ == "__main__":
    unittest.main()
