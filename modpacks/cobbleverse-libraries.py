#!/usr/bin/python3
"""Restore exact-pack, server-compatible libraries needed by Cobbleverse content mods."""
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import sys
import time
import urllib.parse
import urllib.request
import zipfile


LIBRARIES = ("athena", "fusion")
USER_AGENT = "OneServer/1.0 (+https://github.com/inw2st/OneServer)"


def required_libraries(index):
    for library in LIBRARIES:
        candidates = [item for item in index["files"]
                      if PurePosixPath(item["path"]).parent == PurePosixPath("mods")
                      and PurePosixPath(item["path"]).name.startswith(library + "-")
                      and item["path"].endswith(".jar")]
        if len(candidates) > 1:
            raise ValueError("팩에 같은 라이브러리가 여러 번 있습니다: " + library)
        if candidates:
            yield library, candidates[0]


def download(item):
    for attempt in range(3):
        for url in item["downloads"]:
            parsed = urllib.parse.urlsplit(url)
            if parsed.scheme != "https" or parsed.hostname != "cdn.modrinth.com":
                continue
            try:
                request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
                with urllib.request.urlopen(request, timeout=60) as response:
                    content = response.read(64 * 1024 * 1024 + 1)
                if len(content) > 64 * 1024 * 1024:
                    raise ValueError("라이브러리 파일이 너무 큽니다.")
                return content
            except OSError:
                continue
        if attempt < 2:
            time.sleep(1)
    raise ValueError("팩에 지정된 라이브러리를 다운로드하지 못했습니다: " + item["path"])


def install_libraries(archive_path, server_dir):
    with zipfile.ZipFile(archive_path) as archive:
        index = json.loads(archive.read("modrinth.index.json"))
    mods = Path(server_dir) / "mods"
    if not mods.is_dir() or mods.is_symlink():
        raise ValueError("서버 mods 폴더가 올바르지 않습니다.")
    for library, item in required_libraries(index):
        expected = item["hashes"]["sha512"]
        destination = mods / PurePosixPath(item["path"]).name
        if destination.is_symlink():
            raise ValueError("라이브러리 경로가 심볼릭 링크입니다.")
        if destination.is_file() and hashlib.sha512(destination.read_bytes()).hexdigest() == expected:
            continue
        content = download(item)
        if hashlib.sha512(content).hexdigest() != expected:
            raise ValueError("라이브러리 체크섬이 다릅니다: " + library)
        with zipfile.ZipFile(io.BytesIO(content)) as jar:
            metadata = json.loads(jar.read("fabric.mod.json"))
        if metadata["id"] != library or metadata.get("environment", "*") not in ("*", "server"):
            raise ValueError("서버에서 사용할 수 없는 라이브러리입니다: " + library)
        destination.write_bytes(content)
        print("서버 필수 라이브러리 복원 (팩과 동일한 파일): " + destination.name)


if __name__ == "__main__":
    try:
        install_libraries(sys.argv[1], sys.argv[2])
    except (OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
        print("[오류] " + str(error), file=sys.stderr)
        sys.exit(1)
