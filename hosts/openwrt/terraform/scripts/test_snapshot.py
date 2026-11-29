#!/usr/bin/env python3
"""Offline checks for the captured Q20 declaration; never contact a router."""
import json
import re
import unittest
from pathlib import Path

from capture import normalize

ROOT = Path(__file__).resolve().parents[1]


class SnapshotTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with (ROOT / "snapshot.json").open() as source:
            cls.snapshot = json.load(source)

    def test_all_configurations_have_unique_sections(self):
        self.assertEqual(len(self.snapshot["configs"]), 14)
        total = 0
        for config, sections in self.snapshot["configs"].items():
            selectors = [section["selector"] for section in sections]
            self.assertEqual(len(selectors), len(set(selectors)), config)
            total += len(sections)
        self.assertEqual(total, 144)

    def test_scalar_and_list_types_are_preserved(self):
        for sections in self.snapshot["configs"].values():
            for section in sections:
                self.assertIsInstance(section["options"], dict)
                self.assertIsInstance(section["lists"], dict)
                for value in section["options"].values():
                    self.assertIsInstance(value, str)
                for value in section["lists"].values():
                    self.assertIsInstance(value, list)
                    self.assertTrue(all(isinstance(item, str) for item in value))
                self.assertFalse(set(section["options"]) & set(section["lists"]))

    def test_keys_never_enter_snapshot(self):
        redactions = []
        for config, sections in self.snapshot["configs"].items():
            for section in sections:
                for key in section["redacted_options"]:
                    self.assertNotIn(key, section["options"])
                    self.assertNotIn(key, section["lists"])
                    redactions.append((config, section["name"], key))
                for key, value in section["options"].items():
                    if key not in {"PasswordAuth", "RootPasswordAuth"} and re.search(r"(password|private_key|preshared_key|token|secret)", key, re.I):
                        self.assertEqual((config, section["type"], key, value),
                                         ("rpcd", "login", "password", "$p$root"))
        self.assertEqual(len(redactions), 3)
        self.assertTrue(all(config == "wireless" and key == "key"
                            for config, _, key in redactions))

    def test_firewall_order_and_vlans(self):
        firewall = self.snapshot["configs"]["firewall"]
        self.assertEqual(len(firewall), 38)
        self.assertEqual(firewall[0]["type"], "defaults")
        self.assertEqual([s["selector"] for s in firewall if s["type"] == "rule"],
                         [f"@rule[{i}]" for i in range(20)])
        vlans = {s["options"]["vlan"]: s["lists"]["ports"]
                 for s in self.snapshot["configs"]["network"]
                 if s["type"] == "bridge-vlan"}
        self.assertEqual(vlans, {"30": ["lan2:t"], "31": ["lan2:t"],
                                 "40": ["lan2:t"], "99": ["lan1:u*"]})

    def test_dns_ownership_remains_explicit(self):
        domains = [s for s in self.snapshot["configs"]["dhcp"] if s["type"] == "domain"]
        self.assertEqual(len(domains), 42)

    def test_normalization_and_invalid_export(self):
        data = {"schema_version": 1, "configs": {"test": [
            {"options": [], "lists": [], "redacted_options": {}, "selector": "main"}
        ]}}
        normalized = normalize(data)["configs"]["test"][0]
        self.assertEqual(normalized["options"], {})
        self.assertEqual(normalized["lists"], {})
        self.assertEqual(normalized["redacted_options"], [])
        with self.assertRaises(ValueError):
            normalize({"configs": {}})


if __name__ == "__main__":
    unittest.main()
