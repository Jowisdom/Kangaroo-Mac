"""Exercise release checks without a sign-in, network calls or a real app."""
from pathlib import Path
from types import SimpleNamespace
import os
import tempfile
import unittest
from unittest.mock import patch

import release


class ReleaseTests(unittest.TestCase):
    def test_versions(self):
        with tempfile.TemporaryDirectory() as root, patch.object(release, "DIST", Path(root)):
            (Path(root) / "Kangaroo-Native-2.0.99-mac-arm64.zip").touch()
            for old in ("2.0.99", "2.0.8", "1.2.300"):
                with self.assertRaises(SystemExit):
                    release.check_version(old)
            release.check_version("2.0.100")
            (Path(root) / "Kangaroo-Native-2.0.100-mac-universal.dmg").touch()
            with self.assertRaises(SystemExit):
                release.check_version("2.0.100")
            release.check_version("2.0.101")

    def test_build_and_product_lookup_target_only_arm64(self):
        with patch.object(release, "run") as runner:
            runner.return_value.stdout = "/tmp/Products/Release\n"
            self.assertEqual(release.compile_product(), Path("/tmp/Products/Release"))
            self.assertEqual(runner.call_count, 2)
            build, lookup = runner.call_args_list
            self.assertEqual(build.args[:2], ("swift", "build"))
            self.assertEqual(build.args.count("--arch"), 1)
            self.assertEqual(build.args[build.args.index("--arch") + 1], "arm64")
            self.assertEqual(lookup.args, (*build.args, "--show-bin-path"))

    def test_reject_other_architectures(self):
        for archs in ("x86_64", "x86_64 arm64", "arm64 x86_64"):
            with self.subTest(archs=archs), patch.object(release, "run") as runner:
                runner.return_value.stdout = archs + "\n"
                with self.assertRaises(SystemExit):
                    release.verify_architecture(Path("KangarooNative"))
                self.assertEqual(runner.call_count, 1)

    def test_arm64_minimum_version(self):
        binary = Path("KangarooNative")
        with patch.object(release, "run") as runner:
            runner.side_effect = [SimpleNamespace(stdout="arm64\n"),
                                  SimpleNamespace(stdout="    minos 13.0\n")]
            release.verify_architecture(binary)
            self.assertEqual(runner.call_args_list[0].args, ("lipo", "-archs", binary))
            self.assertIn("vtool", runner.call_args.args)
            runner.side_effect = [SimpleNamespace(stdout="arm64\n"),
                                  SimpleNamespace(stdout="    minos 14.0\n")]
            with self.assertRaises(SystemExit):
                release.verify_architecture(binary)

    def test_missing_identity_never_falls_back(self):
        with patch.dict(os.environ, KANGAROO_SIGNING_IDENTITY="", KANGAROO_NOTARY_PROFILE=""), \
             patch.object(release, "run") as runner:
            runner.return_value.stdout = "0 valid identities found"
            with self.assertRaises(SystemExit):
                release.credentials()
            self.assertEqual(runner.call_count, 1)
            self.assertEqual(runner.call_args.args[0], "security")

    def test_interrupted_publication_preserves_foreign_output(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            stage = root / "stage"
            stage.mkdir()
            items = [(stage / name, root / name) for name in ("archive", "checksum", "app")]
            for src, _ in items[:2]:
                src.write_bytes(b"new")
            items[-1][0].mkdir()
            items[-1][1].mkdir()
            (items[-1][1] / "keep").write_bytes(b"existing")
            with self.assertRaises(FileExistsError):
                release.publish(items)
            self.assertTrue(all(src.exists() for src, _ in items))
            self.assertTrue(all(not dst.exists() for _, dst in items[:2]))
            self.assertEqual((items[-1][1] / "keep").read_bytes(), b"existing")

    def test_no_overwrite_of_existing_archive(self):
        with tempfile.TemporaryDirectory() as directory:
            new, existing = Path(directory) / "new", Path(directory) / "existing"
            new.write_bytes(b"new")
            existing.write_bytes(b"old")
            with self.assertRaises(FileExistsError):
                release.move_exclusive(new, existing)
            self.assertEqual(existing.read_bytes(), b"old")
            self.assertEqual(new.read_bytes(), b"new")


if __name__ == "__main__":
    unittest.main()
