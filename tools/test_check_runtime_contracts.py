import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import check_runtime_contracts as contracts


class EntitySceneContracts(unittest.TestCase):
    def test_indirect_entity_inheritance(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            game = root / "game"
            game.mkdir()
            (game / "parent.gd").write_text("extends EntityRoot\nclass_name CustomRoot\n")
            (game / "child.gd").write_text('extends "res://game/parent.gd"\n')
            with patch.multiple(contracts, ROOT=root, GAME=game, ADDON=root / "addons"):
                index = contracts.script_class_index()
                index["EntityRoot"] = contracts.ENTITY_ROOT_SCRIPT
                self.assertTrue(contracts.inherits_script("res://game/child.gd", contracts.ENTITY_ROOT_SCRIPT, index))
                self.assertFalse(contracts.inherits_script("res://game/unknown.gd", contracts.ENTITY_ROOT_SCRIPT, index))

    def test_derived_scene_rejects_legacy_node_and_missing_contract(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            game = root / "game"
            addon = root / "addons" / "mkit"
            game.mkdir()
            kernel = addon / "kernel" / "entity"
            kernel.mkdir(parents=True)
            (kernel / "entity_root.gd").write_text("extends CharacterBody2D\nclass_name EntityRoot\n")
            (game / "child.gd").write_text("extends EntityRoot\n")
            (game / "child.tscn").write_text(
                '[gd_scene format=3]\n'
                '[ext_resource type="Script" path="res://game/child.gd" id="1"]\n'
                '[node name="Child" type="CharacterBody2D"]\nscript = ExtResource("1")\n'
                '[node name="StateMachine" type="Node" parent="."]\n'
            )
            with patch.multiple(contracts, ROOT=root, GAME=game, ADDON=addon):
                issues = []
                contracts.check_entity_scenes(issues)
                self.assertTrue(any("legacy StateMachine child" in x for x in issues))
                self.assertTrue(any("missing EntityRoot child EntityIdentity" in x for x in issues))


class SimulationBoundaryContracts(unittest.TestCase):
    def test_direct_wall_clock_and_private_event_dispatch_are_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            game = root / "game"
            addon = root / "addons" / "mkit"
            game.mkdir()
            kernel = addon / "kernel"
            (kernel / "services").mkdir(parents=True)
            (kernel / "events").mkdir()
            (kernel / "services" / "wall_clock.gd").write_text(
                "func now_unix(): return Time.get_unix_time_from_system()\n"
            )
            (kernel / "events" / "event_service.gd").write_text(
                "func emit(event): bus._dispatch_event(event)\n"
            )
            (game / "invalid.gd").write_text(
                "# Time.get_unix_time_from_system()\n"
                "var example = \"bus._dispatch_event(event)\"\n"
                "func bad():\n"
                "    Time.get_unix_time_from_system()\n"
                "    Mkit.time().get_unix_time()\n"
                "    bus._dispatch_event(event)\n"
            )
            with patch.multiple(contracts, ROOT=root, GAME=game, ADDON=addon):
                issues = []
                contracts.check_simulation_boundaries(issues)
                self.assertEqual(len(issues), 3)
                self.assertEqual(sum("[wall-clock]" in issue for issue in issues), 2)
                self.assertEqual(sum("[event-bus]" in issue for issue in issues), 1)
                self.assertTrue(all("game/invalid.gd" in issue for issue in issues))


class AddonScriptUidContracts(unittest.TestCase):
    def test_missing_invalid_duplicate_and_valid_sidecars(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            addon = root / "addons" / "mkit"
            addon.mkdir(parents=True)
            for name in ("missing", "invalid", "duplicate_a", "duplicate_b", "valid"):
                (addon / (name + ".gd")).write_text("extends RefCounted\n")
            (addon / "invalid.gd.uid").write_text("uid://invalid-z9\n")
            (addon / "duplicate_a.gd.uid").write_text("uid://b\n")
            (addon / "duplicate_b.gd.uid").write_text("uid://ab\n")
            (addon / "valid.gd.uid").write_text("uid://c\n")
            with patch.multiple(contracts, ROOT=root, ADDON=addon):
                issues = []
                contracts.check_addon_script_uids(issues)
                self.assertEqual(len(issues), 3)
                self.assertTrue(any("missing stable" in issue for issue in issues))
                self.assertTrue(any("invalid ResourceUID" in issue for issue in issues))
                self.assertTrue(any("duplicate UID" in issue for issue in issues))


if __name__ == "__main__":
    unittest.main()
