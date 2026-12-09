#!/usr/bin/env bash
# Add console support to existing OneServer installs without replacing the world.
set -Eeuo pipefail
umask 022

CONSOLE_RAW=https://raw.githubusercontent.com/inw2st/OneServer/main/console
CONSOLE_WORK=
CONSOLE_SERVER=minecraft
CONSOLE_DIR=/opt/minecraft
CONSOLE_DROPIN=/etc/systemd/system/minecraft.service.d/90-oneserver-console.conf

console_die() { printf '\n[오류] %s\n' "$*" >&2; exit 1; }
console_cleanup() { [[ -z $CONSOLE_WORK ]] || rm -rf -- "$CONSOLE_WORK"; }
console_fetch() {
    curl --fail --silent --show-error --location --retry 3 --connect-timeout 15 --max-time 120 \
        --proto '=https' --proto-redir '=https' "$1" -o "$2"
}
console_read_exec_start() {
    # systemctl cat lists the base file followed by drop-ins in application order.
    local line section='' exec_line=''
    while IFS= read -r line; do
        case $line in
            \[*\]) section=$line ;;
            ExecStart=*) [[ $section != '[Service]' ]] || exec_line=${line#ExecStart=} ;;
        esac
    done
    printf '%s\n' "$exec_line"
}
console_exec_start() {
    local exec_line
    exec_line=$(console_read_exec_start)
    exec_line=${exec_line#/usr/local/lib/oneserver/start-server }
    [[ $exec_line == /opt/minecraft-java/temurin-*/bin/java\ * && $exec_line == *" -jar $CONSOLE_DIR/server.jar"* && $exec_line != *\\ ]] \
        || { echo 'OneServer의 단일 줄 Java 실행 설정이 필요합니다.' >&2; return 1; }
    printf '%s\n' "$exec_line"
}
console_dropin() {
    printf '[Service]\nRuntimeDirectory=%s\nRuntimeDirectoryMode=0700\nExecStart=\nExecStart=/usr/local/lib/oneserver/start-server %s\n' "$CONSOLE_SERVER" "$1"
}
console_restore() {
    local backup=$1 name target
    for name in dropin start-server minecraft-console; do
        case $name in
            dropin) target=$CONSOLE_DROPIN ;;
            start-server) target=/usr/local/lib/oneserver/start-server ;;
            minecraft-console) target="/usr/local/bin/$CONSOLE_SERVER-console" ;;
        esac
        if [[ -f $backup/previous-$name ]]; then cp -p -- "$backup/previous-$name" "$target"
        else rm -f -- "$target"; fi
    done
    systemctl daemon-reload
}
console_wait_ready() {
    python3 - "$CONSOLE_SERVER" <<'PY'
import os
import sys
import time
for _ in range(60):
    try:
        descriptor = os.open('/run/' + sys.argv[1] + '/console.in', os.O_WRONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        os.close(descriptor)
        break
    except OSError:
        time.sleep(0.25)
else:
    raise SystemExit(1)
PY
}
console_main() {
    local mode='' exec_line timestamp backup active=0 argument
    for argument in "$@"; do
        case $argument in
            --no-restart) mode=--no-restart ;;
            --cobbleverse) CONSOLE_SERVER=cobbleverse; CONSOLE_DIR=/opt/cobbleverse ;;
            *) console_die '사용법: sudo bash enable-console.sh [--no-restart] [--cobbleverse]' ;;
        esac
    done
    CONSOLE_DROPIN="/etc/systemd/system/$CONSOLE_SERVER.service.d/90-oneserver-console.conf"
    ((EUID == 0)) || console_die "sudo bash $0 로 실행하세요."
    [[ -d /run/systemd/system ]] || console_die 'systemd로 부팅된 Ubuntu VM에서 실행하세요.'
    [[ -f $CONSOLE_DIR/server.jar ]] || console_die '기존 OneServer 서버를 찾을 수 없습니다.'
    [[ $(systemctl show -p User --value "$CONSOLE_SERVER.service") == "$CONSOLE_SERVER" ]] || console_die "$CONSOLE_SERVER 계정으로 실행되는 서버가 필요합니다."
    exec_line=$(systemctl cat "$CONSOLE_SERVER.service" | console_exec_start) || console_die '기존 서버 실행 설정을 읽지 못했습니다.'
    CONSOLE_WORK=$(mktemp -d /tmp/oneserver-console.XXXXXXXX)
    chmod 700 "$CONSOLE_WORK"
    trap console_cleanup EXIT
    console_fetch "$CONSOLE_RAW/start-server.sh" "$CONSOLE_WORK/start-server"
    console_fetch "$CONSOLE_RAW/minecraft-console.py" "$CONSOLE_WORK/minecraft-console"
    bash -n "$CONSOLE_WORK/start-server"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y python3 python3-prompt-toolkit
    python3 -c 'import ast, sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$CONSOLE_WORK/minecraft-console"
    install -d -m 755 /usr/local/lib/oneserver "/etc/systemd/system/$CONSOLE_SERVER.service.d"
    console_dropin "$exec_line" > "$CONSOLE_WORK/dropin"
    timestamp=$(date +%Y%m%d-%H%M%S)-$$
    backup="/var/backups/oneserver-console/$timestamp"
    install -d -m 700 "$backup"
    systemctl cat "$CONSOLE_SERVER.service" > "$backup/service-before.txt"
    if [[ -f $CONSOLE_DROPIN ]]; then cp -p -- "$CONSOLE_DROPIN" "$backup/previous-dropin"; fi
    if [[ -f /usr/local/lib/oneserver/start-server ]]; then cp -p /usr/local/lib/oneserver/start-server "$backup/previous-start-server"; fi
    if [[ -f /usr/local/bin/$CONSOLE_SERVER-console ]]; then cp -p "/usr/local/bin/$CONSOLE_SERVER-console" "$backup/previous-minecraft-console"; fi
    install -m 755 -o root -g root "$CONSOLE_WORK/start-server" /usr/local/lib/oneserver/start-server
    install -m 755 -o root -g root "$CONSOLE_WORK/minecraft-console" "/usr/local/bin/$CONSOLE_SERVER-console"
    install -m 644 -o root -g root "$CONSOLE_WORK/dropin" "$CONSOLE_DROPIN"
    systemctl daemon-reload
    if [[ $(systemctl cat "$CONSOLE_SERVER.service" | console_read_exec_start) != "/usr/local/lib/oneserver/start-server $exec_line" ]]; then
        console_restore "$backup"
        console_die '다른 서비스 설정이 ExecStart를 덮어씁니다. 기존 설정으로 복원했습니다.'
    fi
    if [[ $mode != --no-restart ]]; then
        if systemctl is-active --quiet "$CONSOLE_SERVER.service"; then active=1; fi
        if ((active)); then
            printf '\n[안내] 콘솔 적용을 위해 서버를 정상 정지 후 재시작합니다.\n'
            if ! systemctl restart "$CONSOLE_SERVER.service" || ! console_wait_ready; then
                console_restore "$backup"
                systemctl stop "$CONSOLE_SERVER.service" || true
                systemctl start "$CONSOLE_SERVER.service" || true
                console_die "재시작에 실패하여 기존 설정으로 복원했습니다. 로그: sudo journalctl -u $CONSOLE_SERVER -n 50"
            fi
        else
            printf '\n[안내] 서버가 정지되어 있어 그대로 유지했습니다. 시작: sudo systemctl start %s\n' "$CONSOLE_SERVER"
        fi
    fi
    printf '\n콘솔 설정 완료! 접속: sudo %s-console\nCtrl+C로 콘솔만 닫습니다. stop은 서버를 정지합니다.\n기존 서비스 설정 백업: %s\n' "$CONSOLE_SERVER" "$backup"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then console_main "$@"; fi
