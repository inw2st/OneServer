"""Exercise the real FIFO transport and wrapper without a Minecraft installation."""
import importlib.util
import fcntl
import os
from pathlib import Path
import pty
import select
import subprocess
import tempfile
import termios
import time
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("minecraft_console", ROOT / "console/minecraft-console.py")
console = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(console)


class ConsoleTests(unittest.TestCase):
    def test_command_delivery_is_literal_and_supports_korean(self):
        with tempfile.TemporaryDirectory() as directory:
            fifo = Path(directory) / "input"
            os.mkfifo(fifo, 0o600)
            descriptor = os.open(fifo, os.O_RDWR | os.O_NONBLOCK)
            try:
                console.send_command('/say 안녕 $(touch /tmp/not-executed); & "test"', fifo)
                self.assertEqual(os.read(descriptor, 4096).decode(),
                                 'say 안녕 $(touch /tmp/not-executed); & "test"\n')
            finally:
                os.close(descriptor)

    def test_server_off_does_not_block(self):
        with tempfile.TemporaryDirectory() as directory:
            fifo = Path(directory) / "input"
            os.mkfifo(fifo, 0o600)
            with self.assertRaisesRegex(console.ConsoleError, "꺼져 있거나"):
                console.send_command("list", fifo)

    def test_multiline_and_long_commands_are_rejected(self):
        for command in ("say hello\nstop", "list\rstop", "op test\0"):
            with self.subTest(command=command), self.assertRaises(console.ConsoleError):
                console.normalize_command(command)
        with tempfile.TemporaryDirectory() as directory:
            fifo = Path(directory) / "input"
            os.mkfifo(fifo)
            descriptor = os.open(fifo, os.O_RDWR | os.O_NONBLOCK)
            try:
                with self.assertRaisesRegex(console.ConsoleError, "너무 깁니다"):
                    console.send_command("x" * 65536, fifo)
            finally:
                os.close(descriptor)

    def test_symlinks_and_regular_files_are_not_written(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "target"
            target.write_text("unchanged")
            link = Path(directory) / "link"
            link.symlink_to(target)
            for path in (target, link):
                with self.subTest(path=path), self.assertRaises(console.ConsoleError):
                    console.send_command("stop", path)
            self.assertEqual(target.read_text(), "unchanged")

    def test_non_root_cannot_control_server(self):
        with mock.patch.object(console.os, "geteuid", return_value=1000), \
                mock.patch.object(console, "send_command") as send:
            self.assertEqual(console.main(["op", "player"]), 1)
            send.assert_not_called()

    def test_wrapper_keeps_server_alive_between_console_connections(self):
        with tempfile.TemporaryDirectory() as directory:
            program = "import sys\nprint('ready', flush=True)\nfor line in sys.stdin:\n print('received:' + line.strip(), flush=True)\n"
            process = subprocess.Popen(
                ["bash", str(ROOT / "console/start-server.sh"), "/usr/bin/python3", "-u", "-c", program],
                env={**os.environ, "RUNTIME_DIRECTORY": directory},
                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )
            fifo = Path(directory) / "console.in"
            try:
                self.assertTrue(select.select([process.stdout], [], [], 3)[0])
                self.assertEqual(process.stdout.readline(), b"ready\n")
                self.assertTrue(fifo.exists())
                for command in ("list", "say second connection"):
                    console.send_command(command, fifo)
                    self.assertTrue(select.select([process.stdout], [], [], 3)[0])
                    self.assertEqual(process.stdout.readline().decode().strip(), "received:" + command)
                    self.assertIsNone(process.poll())
                self.assertEqual(os.stat(fifo).st_mode & 0o777, 0o600)
                self.assertIn(b"python3", Path(f"/proc/{process.pid}/cmdline").read_bytes())
            finally:
                process.terminate()
                process.communicate(timeout=3)

    def test_migration_preserves_java_memory_and_is_repeatable(self):
        java = "/opt/minecraft-java/temurin-25/bin/java -Xms512M -Xmx3072M -jar /opt/minecraft/server.jar nogui"
        for source in (f"[Service]\nExecStart={java}\n", f"[Service]\nExecStart={java}\n[Install]\nWantedBy=multi-user.target\n[Service]\nExecStart=\nExecStart=/usr/local/lib/oneserver/start-server {java}\n"):
            result = subprocess.run(
                ["bash", "-c", 'source "$1"; command=$(console_exec_start); console_dropin "$command"',
                 "test", str(ROOT / "enable-console.sh")], input=source, text=True, capture_output=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("RuntimeDirectoryMode=0700", result.stdout)
            self.assertIn("ExecStart=/usr/local/lib/oneserver/start-server " + java, result.stdout)
            self.assertEqual(result.stdout.count("/usr/local/lib/oneserver/start-server"), 1)

    def test_interactive_prompt_sends_commands_and_ctrl_c_only_detaches(self):
        with tempfile.TemporaryDirectory() as directory:
            fifo = Path(directory) / "console.in"
            server = subprocess.Popen(
                ["bash", str(ROOT / "console/start-server.sh"), "/usr/bin/python3", "-u", "-c",
                 "import sys; print('ready', flush=True)\nfor line in sys.stdin: print(line.strip(), flush=True)"],
                env={**os.environ, "RUNTIME_DIRECTORY": directory},
                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )
            master, slave = pty.openpty()
            client = None
            try:
                self.assertTrue(select.select([server.stdout], [], [], 3)[0])
                self.assertEqual(server.stdout.readline(), b"ready\n")
                runner = f"""
import importlib.util
import subprocess
spec = importlib.util.spec_from_file_location('client', {str(ROOT / 'console/minecraft-console.py')!r})
client = importlib.util.module_from_spec(spec)
spec.loader.exec_module(client)
send = client.send_command
client.send_command = lambda command: send(command, {str(fifo)!r})
client.service_running = lambda: True
popen = subprocess.Popen
client.subprocess.Popen = lambda *args, **kwargs: popen(
    ['/usr/bin/python3', '-u', '-c', 'import time; print("live-log", flush=True); time.sleep(60)'], **kwargs)
client.interactive()
"""
                def own_terminal():
                    # Match SSH: Ctrl+C must also work between prompt raw modes.
                    os.setsid()
                    fcntl.ioctl(0, termios.TIOCSCTTY, 0)

                client = subprocess.Popen(
                    ["/usr/bin/python3", "-c", runner], stdin=slave, stdout=slave, stderr=slave,
                    preexec_fn=own_terminal,
                    env={**os.environ, "TERM": "xterm", "PROMPT_TOOLKIT_NO_CPR": "1"},
                )
                captured = bytearray()
                deadline = time.monotonic() + 8
                while time.monotonic() < deadline and b"minecraft>" not in captured:
                    if select.select([master], [], [], 0.2)[0]:
                        captured.extend(os.read(master, 65536))
                self.assertIn(b"minecraft>", captured, captured.decode(errors="replace"))
                os.write(master, b"say console-test\r")
                self.assertTrue(select.select([server.stdout], [], [], 5)[0])
                self.assertEqual(server.stdout.readline(), b"say console-test\n")
                os.write(master, b"\x03")
                self.assertEqual(client.wait(timeout=8), 0)
                self.assertIsNone(server.poll())
                console.send_command("list", fifo)
                self.assertTrue(select.select([server.stdout], [], [], 3)[0])
                self.assertEqual(server.stdout.readline(), b"list\n")
            finally:
                if client is not None and client.poll() is None:
                    client.kill()
                    client.wait()
                os.close(master)
                os.close(slave)
                server.terminate()
                server.communicate(timeout=3)


if __name__ == "__main__":
    unittest.main()
