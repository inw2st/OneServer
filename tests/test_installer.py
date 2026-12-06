"""Behavior checks without changing host accounts, services, or firewalls."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class InstallerTests(unittest.TestCase):
    def run_bash(self, body, *, env=None):
        result = subprocess.run(
            ["bash", "-c", 'source "$1"; ' + body, "test", str(ROOT / "install.sh")],
            text=True, capture_output=True, env={**os.environ, **(env or {})},
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        return result.stdout.strip()

    def test_port_validation(self):
        self.run_bash("""
            for port in 1024 25565 65535 02565; do valid_port "$port" || exit 10; done
            for port in 0 22 1023 65536 999999 -1 '1;exit' abc ''; do
                if valid_port "$port"; then exit 11; fi
            done
        """)

    def test_paper_java_versions(self):
        expected = {"1.8.8": 8, "1.12.2": 11, "1.16.4": 11, "1.16.5": 16,
                    "1.17.1": 17, "1.19.4": 17, "1.20.1": 21, "1.21.11": 21,
                    "26.1.2": 25, "26.3": 25}
        for version, major in expected.items():
            with self.subTest(version=version):
                self.assertEqual(self.run_bash(f"paper_java {version}"), str(major))

    def test_metadata_network_normalization(self):
        for network in ("projects/123/networks/default", "projects/123/global/networks/default",
                        "https://www.googleapis.com/compute/v1/projects/123/global/networks/default"):
            with self.subTest(network=network):
                out = self.run_bash('normalize_gcp_network "$NETWORK"; echo "$GCP_NETWORK_PROJECT $GCP_NETWORK"',
                                    env={"NETWORK": network})
                self.assertEqual(out, "123 https://www.googleapis.com/compute/v1/projects/123/global/networks/default")

    def resolve_fixture(self, server_type, metadata, builds=None, expect_failure=False):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            (directory / "manifest.json").write_text(json.dumps({"versions": [
                {"id": "1.21.11", "url": "https://example.invalid/version.json"}]}))
            (directory / "source-version.json").write_text(json.dumps(metadata))
            (directory / "source-builds.json").write_text(json.dumps(builds or []))
            body = """
                WORK_DIR=$FIXTURE_DIR; SERVER_TYPE=$FIXTURE_TYPE; MC_VERSION=1.21.11
                fetch() {
                    case $1 in
                        */builds) cp "$WORK_DIR/source-builds.json" "$3" ;;
                        *) cp "$WORK_DIR/source-version.json" "$3" ;;
                    esac
                }
                resolve_download
                printf '%s %s %s %s' "$JAVA_MAJOR" "$HASH_TOOL" "$JAR_URL" "$JAR_HASH"
            """
            if expect_failure:
                result = subprocess.run(["bash", "-c", 'source "$1"; ' + body, "test", str(ROOT / "install.sh")],
                                        text=True, capture_output=True,
                                        env={**os.environ, "FIXTURE_DIR": temp, "FIXTURE_TYPE": server_type})
                self.assertNotEqual(result.returncode, 0)
                return result.stderr
            return self.run_bash(body, env={"FIXTURE_DIR": temp, "FIXTURE_TYPE": server_type})

    def test_vanilla_download_and_java_from_metadata(self):
        result = self.resolve_fixture("vanilla", {"javaVersion": {"majorVersion": 21},
            "downloads": {"server": {"url": "https://example.invalid/vanilla.jar", "sha1": "a" * 40}}})
        self.assertEqual(result, f"21 sha1sum https://example.invalid/vanilla.jar {'a' * 40}")

    def test_paper_uses_newest_stable_build(self):
        builds = [{"id": number, "channel": channel, "downloads": {"server:default": {
            "url": f"https://example.invalid/{number}.jar", "checksums": {"sha256": "b" * 64}}}}
            for number, channel in [(99, "EXPERIMENTAL"), (40, "STABLE"), (41, "STABLE")]]
        result = self.resolve_fixture("paper", {"javaVersion": {"majorVersion": 17}}, builds)
        self.assertEqual(result, f"21 sha256sum https://example.invalid/41.jar {'b' * 64}")

    def test_paper_does_not_switch_versions_if_no_stable_build(self):
        error = self.resolve_fixture("paper", {}, [{"id": 1, "channel": "EXPERIMENTAL"}], True)
        self.assertIn("안정 빌드가 없습니다", error)

    def test_missing_vanilla_server_is_rejected(self):
        self.assertIn("공식 서버 다운로드", self.resolve_fixture("vanilla", {}, expect_failure=True))

    def test_gcp_adds_tag_without_removing_existing_tags_and_waits(self):
        with tempfile.TemporaryDirectory() as temp:
            output = self.run_bash("""
                WORK_DIR=$FIXTURE_DIR; GCP_PROJECT=demo; GCP_ZONE=asia-northeast3-a
                GCP_INSTANCE=vm; GCP_NETWORK_PROJECT=demo; PORT=25565
                GCP_NETWORK=https://www.googleapis.com/compute/v1/projects/demo/global/networks/default
                GCP_TAG=mc-123-25565; GCP_RULE=$GCP_TAG
                metadata() { printf '{"access_token":"test-token"}'; }
                gcp_request() {
                    printf '%s %s %s\\n' "$1" "$2" "${3-}" >> "$WORK_DIR/requests"
                    case $2 in
                        */instances/vm) GCP_BODY='{"tags":{"fingerprint":"abc","items":["ssh"]}}' ;;
                        */setTags|*/global/firewalls)
                            GCP_BODY='{"selfLink":"https://compute.googleapis.com/compute/v1/projects/demo/global/operations/test"}' ;;
                        */operations/test) GCP_BODY='{"status":"DONE"}' ;;
                        */firewalls/mc-123-25565) GCP_HTTP=404; return 1 ;;
                        *) return 1 ;;
                    esac
                }
                gcp_apply
                cat "$WORK_DIR/requests"
            """, env={"FIXTURE_DIR": temp})
            tag_line = next(line for line in output.splitlines() if "/setTags" in line)
            tags = json.loads(tag_line.split(" ", 2)[2])
            self.assertEqual(tags, {"fingerprint": "abc", "items": ["mc-123-25565", "ssh"]})
            rule_line = next(line for line in output.splitlines() if line.startswith("POST ") and "/global/firewalls " in line)
            rule = json.loads(rule_line.split(" ", 2)[2])
            self.assertEqual(rule["targetTags"], ["mc-123-25565"])
            self.assertEqual(rule["allowed"], [{"IPProtocol": "tcp", "ports": ["25565"]}])
            self.assertEqual(output.count("GET https://compute.googleapis.com/compute/v1/projects/demo/global/operations/test"), 2)

    def test_gcp_operation_error_is_not_reported_as_success(self):
        self.run_bash("""
            gcp_request() { GCP_BODY='{"status":"DONE","error":{"errors":[{"message":"denied"}]}}'; }
            if gcp_wait https://compute.googleapis.com/compute/v1/projects/demo/global/operations/test; then exit 10; fi
        """)

    def test_gcp_permission_error_does_not_create_firewall(self):
        out = self.run_bash("""
            GCP_PROJECT=demo; GCP_ZONE=zone; GCP_INSTANCE=vm
            metadata() { printf '{"access_token":"test-token"}'; }
            gcp_request() { echo "called:$1"; return 1; }
            if gcp_apply; then exit 10; fi
        """)
        self.assertEqual(out, "called:GET")

    def test_cloud_shell_command_checks_existing_rule_and_uses_correct_vm(self):
        with tempfile.TemporaryDirectory() as temp:
            output = self.run_bash("""
                GCP_PROJECT=vm-project; GCP_ZONE=asia-northeast3-a; GCP_INSTANCE=my-vm
                GCP_NETWORK_PROJECT=host-project; PORT=25565
                GCP_NETWORK=https://www.googleapis.com/compute/v1/projects/host-project/global/networks/default
                GCP_TAG=mc-123-25565; GCP_RULE=$GCP_TAG
                gcp_fallback "$FIXTURE_DIR/command"
                gcloud() {
                    printf '%s\\n' "$*" >> "$FIXTURE_DIR/requests"
                    if [[ $3 == describe ]]; then
                        printf '%s' '{"network":"https://www.googleapis.com/compute/v1/projects/host-project/global/networks/default","direction":"INGRESS","targetTags":["mc-123-25565"],"sourceRanges":["0.0.0.0/0"],"allowed":[{"IPProtocol":"tcp","ports":["25565"]}]}'
                    fi
                }
                eval "$GCP_COMMAND"
                cat "$FIXTURE_DIR/requests"
            """, env={"FIXTURE_DIR": temp})
            self.assertNotIn("firewall-rules create", output)
            self.assertIn("describe mc-123-25565 --project=host-project", output)
            self.assertIn("instances add-tags my-vm --project=vm-project --zone=asia-northeast3-a --tags=mc-123-25565", output)


if __name__ == "__main__":
    unittest.main()
