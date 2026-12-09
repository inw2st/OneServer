#!/usr/bin/python3
"""Local Minecraft console: stdin FIFO plus the existing systemd journal."""
import argparse
import errno
import os
from pathlib import Path
import stat
import subprocess
import sys
import threading


SERVER_NAME = "cobbleverse" if Path(sys.argv[0]).name == "cobbleverse-console" else "minecraft"
FIFO = Path("/run") / SERVER_NAME / "console.in"
SERVICE = SERVER_NAME + ".service"


class ConsoleError(Exception):
    pass


def service_running():
    return subprocess.run(
        ["systemctl", "is-active", "--quiet", SERVICE], check=False,
    ).returncode == 0


def normalize_command(command):
    command = command.strip()
    if command.startswith("/"):
        command = command[1:]
    if any(char in command for char in ("\n", "\r", "\0")):
        raise ConsoleError("명령어는 한 줄씩 입력하세요.")
    return command


def send_command(command, fifo=FIFO):
    command = normalize_command(command)
    if not command:
        return
    descriptor = None
    try:
        descriptor = os.open(fifo, os.O_WRONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        if not stat.S_ISFIFO(os.fstat(descriptor).st_mode):
            raise ConsoleError("콘솔 입력 경로가 올바르지 않습니다.")
        data = (command + "\n").encode("utf-8")
        if len(data) > os.fpathconf(descriptor, "PC_PIPE_BUF"):
            raise ConsoleError("명령어가 너무 깁니다. 더 짧게 입력하세요.")
        # One atomic, nonblocking write: multiple consoles cannot mix commands.
        if os.write(descriptor, data) != len(data):
            raise ConsoleError("명령어를 모두 전송하지 못했습니다.")
    except OSError as error:
        if error.errno in (errno.ENOENT, errno.ENXIO, errno.EPIPE):
            raise ConsoleError("서버가 꺼져 있거나 아직 시작 중입니다. 잠시 후 다시 접속하세요.") from error
        if error.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
            raise ConsoleError("서버 입력이 밀려 있습니다. 잠시 후 다시 입력하세요.") from error
        raise ConsoleError("콘솔 입력 실패: " + str(error)) from error
    finally:
        if descriptor is not None:
            os.close(descriptor)


def interactive():
    from prompt_toolkit import PromptSession
    from prompt_toolkit.completion import WordCompleter
    from prompt_toolkit.patch_stdout import patch_stdout

    print("Minecraft 콘솔 | 명령어 입력 후 Enter")
    print("Ctrl+C / Ctrl+D / :quit = 콘솔만 닫기 | stop = 서버 정지")
    print("예: op 닉네임, list, say 안녕하세요, save-all")
    session = PromptSession(completer=WordCompleter([
        "op", "deop", "list", "say", "save-all", "stop", "whitelist",
        "gamemode", "gamerule", "time", "weather", "kick", "ban", "pardon",
    ]), complete_while_typing=False)
    journal = subprocess.Popen(
        ["journalctl", "-u", SERVICE, "--follow", "--lines=30", "--output=cat", "--no-pager"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        encoding="utf-8", errors="replace", start_new_session=True,
    )

    def follow_logs():
        for line in journal.stdout:
            print(line, end="", flush=True)

    try:
        with patch_stdout():
            reader = threading.Thread(target=follow_logs, daemon=True)
            reader.start()
            try:
                while True:
                    command = normalize_command(session.prompt(SERVER_NAME + "> "))
                    if command in (":quit", ":exit"):
                        break
                    try:
                        if command and not service_running():
                            raise ConsoleError(f"서버가 꺼져 있습니다. sudo systemctl start {SERVER_NAME} 로 시작하세요.")
                        send_command(command)
                        if command == "stop":
                            print("서버에 정지 명령을 전송했습니다.")
                            break
                    except ConsoleError as error:
                        print("[안내] " + str(error))
            except (KeyboardInterrupt, EOFError):
                pass
            finally:
                if journal.poll() is None:
                    journal.terminate()
                try:
                    journal.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    journal.kill()
                    journal.wait()
                reader.join(timeout=1)
    finally:
        journal.stdout.close()
    print("콘솔 연결을 닫았습니다.")


def main(argv=None):
    parser = argparse.ArgumentParser(description="Minecraft 실시간 로그 및 명령어 콘솔")
    parser.add_argument("command", nargs=argparse.REMAINDER, help="콘솔을 열지 않고 명령어 한 번 전송")
    args = parser.parse_args(argv)
    if os.geteuid() != 0:
        print(f"sudo {SERVER_NAME}-console 로 실행하세요.", file=sys.stderr)
        return 1
    if not service_running() or not FIFO.exists():
        print(f"서버가 꺼져 있거나 콘솔 준비 중입니다. sudo systemctl start {SERVER_NAME} 후 다시 시도하세요.", file=sys.stderr)
        return 1
    try:
        if args.command:
            send_command(" ".join(args.command))
            print("서버에 명령어를 전송했습니다. 결과는 서버 로그에서 확인하세요.")
        elif sys.stdin.isatty() and sys.stdout.isatty():
            interactive()
        else:
            raise ConsoleError(f"SSH 터미널에서 실행하거나 {SERVER_NAME}-console 뒤에 명령어를 적어주세요.")
    except (ConsoleError, OSError, ImportError) as error:
        print("[오류] " + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
