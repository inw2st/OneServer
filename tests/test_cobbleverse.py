"""Pack selection and separate service/console behavior, without external downloads."""
import importlib.util
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import zipfile


ROOT = Path(__file__).resolve().parents[1]
LIB_SPEC = importlib.util.spec_from_file_location("cobbleverse_libraries", ROOT / "modpacks/cobbleverse-libraries.py")
libraries = importlib.util.module_from_spec(LIB_SPEC)
LIB_SPEC.loader.exec_module(libraries)


class CobbleverseTests(unittest.TestCase):
    def bash(self, code, *, env=None, script="install.sh", stdin=None):
        result = subprocess.run(
            ["bash", "-c", 'source "$1"; ' + code, "test", str(ROOT / script)],
            env={**os.environ, **(env or {})}, input=stdin, text=True, capture_output=True,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout.strip()

    def test_cobbleverse_uses_separate_service_directory_account_and_port(self):
        self.assertEqual(self.bash("""
            select_server_type --cobbleverse
            printf '%s %s %s %s %s %s' "$SERVER_TYPE" "$SERVER_DIR" "$MC_USER" "$SERVICE" "$CONSOLE_NAME" "$DEFAULT_PORT"
        """), "cobbleverse /opt/cobbleverse cobbleverse cobbleverse.service cobbleverse-console 25566")

    def test_pack_selection_resolves_pack_version_to_its_minecraft_version(self):
        with tempfile.TemporaryDirectory() as directory:
            packs = [
                {"version_number": "9.9-beta", "version_type": "beta", "loaders": ["fabric"], "game_versions": ["26.3"], "files": [{"filename": "p.mrpack"}]},
                {"version_number": "1.8.1", "version_type": "release", "loaders": ["fabric"], "game_versions": ["1.21.1"], "files": [{"filename": "p.mrpack"}]},
            ]
            Path(directory, "source.json").write_text(json.dumps(packs))
            output = self.bash("""
                WORK_DIR=$FIXTURE; SERVER_TYPE=cobbleverse
                fetch() { cp "$WORK_DIR/source.json" "$3"; }
                ask() { ANSWER=1; }
                choose_server
                printf '\\nSELECTED:%s:%s' "$PACK_VERSION" "$MC_VERSION"
            """, env={"FIXTURE": directory})
            self.assertTrue(output.endswith("SELECTED:1.8.1:1.21.1"), output)

    def test_pack_download_uses_mrpack_hash_and_minecraft_java_requirement(self):
        with tempfile.TemporaryDirectory() as directory:
            pack = {"files": [{"filename": "COBBLEVERSE.mrpack", "primary": True,
                               "url": "https://example.invalid/pack.mrpack", "hashes": {"sha512": "c" * 128}}]}
            Path(directory, "pack-version.json").write_text(json.dumps(pack))
            Path(directory, "manifest.json").write_text(json.dumps({"versions": [{"id": "1.21.1", "url": "https://example.invalid/metadata"}]}))
            Path(directory, "source-version.json").write_text('{"javaVersion":{"majorVersion":21}}')
            output = self.bash("""
                WORK_DIR=$FIXTURE; SERVER_TYPE=cobbleverse; MC_VERSION=1.21.1
                fetch() { cp "$WORK_DIR/source-version.json" "$3"; }
                resolve_download
                printf '%s %s %s %s' "$JAVA_MAJOR" "$HASH_TOOL" "$JAR_URL" "$JAR_HASH"
            """, env={"FIXTURE": directory})
            self.assertEqual(output, "21 sha512sum https://example.invalid/pack.mrpack " + "c" * 128)

    def test_console_name_selects_the_cobbleverse_service_and_fifo(self):
        spec = importlib.util.spec_from_file_location("cobbleverse_console_test", ROOT / "console/minecraft-console.py")
        module = importlib.util.module_from_spec(spec)
        with mock.patch.object(sys, "argv", ["/usr/local/bin/cobbleverse-console"]):
            spec.loader.exec_module(module)
        self.assertEqual(module.SERVICE, "cobbleverse.service")
        self.assertEqual(module.FIFO, Path("/run/cobbleverse/console.in"))

    def test_cobbleverse_console_dropin_preserves_java_and_heap(self):
        java = "/opt/minecraft-java/temurin-21/bin/java -Xms512M -Xmx6144M -jar /opt/cobbleverse/server.jar nogui"
        output = self.bash("""
            CONSOLE_SERVER=cobbleverse; CONSOLE_DIR=/opt/cobbleverse
            command=$(console_exec_start)
            console_dropin "$command"
        """, script="enable-console.sh", stdin="[Service]\nExecStart=" + java + "\n")
        self.assertIn("RuntimeDirectory=cobbleverse\n", output)
        self.assertIn("ExecStart=/usr/local/lib/oneserver/start-server " + java, output)
        self.assertNotIn("/opt/minecraft/server.jar", output)

    def library_fixture(self, directory, *, environment="*", valid_hash=True):
        content = io.BytesIO()
        with zipfile.ZipFile(content, "w") as jar:
            jar.writestr("fabric.mod.json", json.dumps({"id": "athena", "environment": environment}))
        data = content.getvalue()
        item = {"path": "mods/athena-fabric-test.jar", "env": {"server": "unsupported"},
                "hashes": {"sha512": hashlib.sha512(data).hexdigest() if valid_hash else "0" * 128},
                "downloads": ["https://cdn.modrinth.com/test.jar"]}
        archive = Path(directory) / "pack.mrpack"
        with zipfile.ZipFile(archive, "w") as pack:
            pack.writestr("modrinth.index.json", json.dumps({"files": [item]}))
        Path(directory, "mods").mkdir()
        return archive, item, data

    def test_server_compatible_required_library_restored_with_exact_pack_hash(self):
        with tempfile.TemporaryDirectory() as directory:
            archive, item, data = self.library_fixture(directory)
            with mock.patch.object(libraries, "download", return_value=data):
                libraries.install_libraries(archive, directory)
            self.assertEqual(Path(directory, item["path"]).read_bytes(), data)
            with mock.patch.object(libraries, "download") as download:
                libraries.install_libraries(archive, directory)
                download.assert_not_called()

    def test_bad_hash_and_client_only_library_are_rejected(self):
        for environment, valid_hash in (("*", False), ("client", True)):
            with self.subTest(environment=environment, valid_hash=valid_hash), tempfile.TemporaryDirectory() as directory:
                archive, item, data = self.library_fixture(directory, environment=environment, valid_hash=valid_hash)
                with mock.patch.object(libraries, "download", return_value=data), self.assertRaises(ValueError):
                    libraries.install_libraries(archive, directory)
                self.assertFalse(Path(directory, item["path"]).exists())

    def test_library_paths_cannot_escape_mods_directory(self):
        index = {"files": [{"path": path} for path in
                           ("../mods/athena-evil.jar", "mods/../../athena-evil.jar", "config/fusion-evil.jar")]}
        self.assertEqual(list(libraries.required_libraries(index)), [])


if __name__ == "__main__":
    unittest.main()
