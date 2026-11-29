#!/usr/bin/env python3
"""Tests for tf.py using fake values; never decrypts real files or contacts anything."""
import json
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import tf


def fixture_values():
    values = {field: f"test-fixture-{field}-only" for field in tf.FIELDS}
    values["state_passphrase"] = "p" * tf.MIN_PASSPHRASE
    return values


class TfTests(unittest.TestCase):
    def setUp(self):
        self.values = fixture_values()

    def decrypt(self, payload, returncode=0, stderr=""):
        result = subprocess.CompletedProcess([], returncode, payload, stderr)
        with patch.object(tf.subprocess, "run", return_value=result) as run:
            return tf.decrypt_credentials(Path("encrypted.yaml")), run

    def test_decryption_is_captured_not_printed(self):
        values, run = self.decrypt(json.dumps(self.values))
        self.assertEqual(values, self.values)
        self.assertTrue(run.call_args.kwargs["capture_output"])

    def test_decrypt_failure_reports_sops_reason_not_payload(self):
        with self.assertRaises(ValueError) as error:
            self.decrypt("private-payload", 128, "no identity matched")
        self.assertIn("no identity matched", str(error.exception))
        self.assertNotIn("private-payload", str(error.exception))

    def test_missing_field_is_named_without_values(self):
        wrong = dict(self.values)
        del wrong["garage_secret_access_key"]
        marker = "fixture-value-must-not-print"
        wrong["misnamed_field"] = marker
        with self.assertRaises(ValueError) as error:
            self.decrypt(json.dumps(wrong))
        message = str(error.exception)
        self.assertIn("garage_secret_access_key", message)
        self.assertIn("misnamed_field", message)
        self.assertNotIn(marker, message)
        self.assertTrue(all(v not in message for v in self.values.values()))

    def test_state_passphrase_minimum_length(self):
        bad = "q" * (tf.MIN_PASSPHRASE - 1)
        wrong = dict(self.values, state_passphrase=bad)
        with self.assertRaises(ValueError) as error:
            self.decrypt(json.dumps(wrong))
        self.assertIn("state_passphrase", str(error.exception))
        self.assertNotIn(bad, str(error.exception))

    def test_credential_files_are_private_and_exclusive(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory) / "credentials"
            paths = tf.write_credentials(self.values, root)
            self.assertEqual(stat.S_IMODE(root.stat().st_mode), 0o700)
            self.assertEqual(set(paths), set(tf.FILE_FIELDS))
            for field, name in paths.items():
                path = Path(name)
                self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
                self.assertEqual(path.read_text(), self.values[field])
            for field in tf.ENV_FIELDS:
                self.assertFalse(any(self.values[field] in p.read_text() for p in root.iterdir()))
            with self.assertRaises(FileExistsError):
                tf.write_credentials(self.values, root)

    def test_credential_path_is_stable(self):
        self.assertEqual(tf.CREDENTIAL_DIR.name, "openwrt-terraform-credentials")

    def test_child_environment(self):
        paths = {field: f"/nonexistent/test-fixture/{field}" for field in tf.FILE_FIELDS}
        environment = tf.child_environment(self.values, paths, Path("/nonexistent/module"), {
            "PATH": "/bin", "TF_CLI_ARGS_plan": "-out=unsafe.plan", "TF_LOG": "TRACE",
            "SOPS_AGE_KEY": "fixture-age-key", "OPENWRT_PASSWORD": "fixture-password",
            "OPENWRT_INSECURE": "true", "AWS_PROFILE": "work", "AWS_ENDPOINT_URL_S3": "https://elsewhere",
            "TF_VAR_state_passphrase": "inherited-must-be-replaced",
        })
        self.assertEqual(environment["PATH"], "/bin")
        for name in ("TF_CLI_ARGS_plan", "TF_LOG", "SOPS_AGE_KEY", "OPENWRT_PASSWORD",
                     "OPENWRT_INSECURE", "AWS_PROFILE", "AWS_ENDPOINT_URL_S3"):
            self.assertNotIn(name, environment)
        self.assertEqual(environment["AWS_ACCESS_KEY_ID"], self.values["garage_access_key_id"])
        self.assertEqual(environment["AWS_SECRET_ACCESS_KEY"], self.values["garage_secret_access_key"])
        self.assertEqual(environment["TF_VAR_state_passphrase"], self.values["state_passphrase"])
        self.assertNotIn("AWS_SSE_CUSTOMER_KEY", environment)
        self.assertEqual(environment["OPENWRT_PASSWORD_FILE"], paths["rpc_password"])
        secret_files = json.loads(environment["TF_VAR_secret_files"])
        self.assertEqual(len(secret_files), 3)
        self.assertTrue(all(self.values[f] not in environment["TF_VAR_secret_files"] for f in tf.FILE_FIELDS))


if __name__ == "__main__":
    unittest.main()
