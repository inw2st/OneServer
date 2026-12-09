#!/usr/bin/env bash
# Interactive Minecraft Java Edition installer for Ubuntu + Google Compute Engine.
set -Eeuo pipefail
umask 022

SERVER_DIR=/opt/minecraft
JAVA_ROOT=/opt/minecraft-java
SERVICE=minecraft.service
MC_USER=minecraft
CONSOLE_NAME=minecraft-console
DEFAULT_PORT=25565
FIREWALL_COMMAND_FILE=/root/minecraft-gcp-firewall-command.txt
MANIFEST_URL=https://piston-meta.mojang.com/mc/game/version_manifest_v2.json
PAPER_API=https://fill.papermc.io/v3/projects/paper
PROJECT_URL=https://github.com/inw2st/OneServer
USER_AGENT="OneServer/1.0 (+${PROJECT_URL})"
WORK_DIR=
GCP_STATUS='GCP VM이 아닙니다. 외부 방화벽은 직접 확인하세요.'
EXTERNAL_IP=

log() { printf '\n[안내] %s\n' "$*"; }
warn() { printf '\n[주의] %s\n' "$*" >&2; }
die() { printf '\n[오류] %s\n' "$*" >&2; exit 1; }
cleanup() { [[ -z $WORK_DIR ]] || rm -rf -- "$WORK_DIR"; }
ask() {
    local prompt=$1 default=${2-}
    printf '%s' "$prompt" > /dev/tty
    IFS= read -r ANSWER < /dev/tty || die '입력이 종료되었습니다.'
    ANSWER=${ANSWER:-$default}
}
fetch() {
    curl --fail --silent --show-error --location --retry 3 \
        --connect-timeout 15 --max-time 600 --proto '=https' --proto-redir '=https' \
        --user-agent "$USER_AGENT" "$@"
}
metadata() {
    curl --fail --silent --show-error --noproxy '*' --connect-timeout 2 --max-time 4 \
        -H 'Metadata-Flavor: Google' "http://169.254.169.254/computeMetadata/v1/$1"
}
valid_port() { [[ $1 =~ ^[0-9]{1,5}$ ]] && ((10#$1 >= 1024 && 10#$1 <= 65535)); }
version_at_least() { [[ $(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1) == "$2" ]]; }
normalize_gcp_network() {
    local path=${1#https://www.googleapis.com/compute/v1/}
    path=${path#https://compute.googleapis.com/compute/v1/}
    [[ $path =~ ^projects/([^/]+)/(global/)?networks/([^/]+)$ ]] || return 1
    GCP_NETWORK_PROJECT=${BASH_REMATCH[1]}
    GCP_NETWORK="https://www.googleapis.com/compute/v1/projects/$GCP_NETWORK_PROJECT/global/networks/${BASH_REMATCH[3]}"
}
paper_java() {
    local version=$1
    if version_at_least "$version" 26.1; then echo 25
    elif version_at_least "$version" 1.20; then echo 21
    elif version_at_least "$version" 1.17; then echo 17
    elif version_at_least "$version" 1.16.5; then echo 16
    elif version_at_least "$version" 1.12; then echo 11
    else echo 8; fi
}

check_host() {
    ((EUID == 0)) || die "sudo bash $0 로 실행하세요."
    [[ -f /etc/os-release ]] || die 'Ubuntu에서 실행하세요.'
    # shellcheck disable=SC1091
    source /etc/os-release
    [[ $ID == ubuntu ]] || die '이 설치기는 Ubuntu 전용입니다.'
    version_at_least "$VERSION_ID" 22.04 || die 'Ubuntu 22.04 이상을 사용하세요.'
    [[ -d /run/systemd/system ]] || die 'systemd로 부팅된 Ubuntu VM이 필요합니다.'
    [[ ! -e $SERVER_DIR && ! -L $SERVER_DIR ]] || die "$SERVER_DIR 가 이미 있습니다. 기존 월드 보호를 위해 설치를 중단합니다."
    [[ ! -e /etc/systemd/system/$SERVICE ]] || die "$SERVICE 가 이미 등록되어 있습니다."
    if getent passwd "$MC_USER" >/dev/null; then die "$MC_USER 계정이 이미 있습니다. 기존 계정 보호를 위해 중단합니다."; fi
    if systemctl cat "$SERVICE" >/dev/null 2>&1; then die "$SERVICE 가 이미 등록되어 있습니다."; fi
    case $(uname -m) in
        x86_64) JAVA_ARCH=x64 ;;
        aarch64|arm64) JAVA_ARCH=aarch64 ;;
        *) die '지원 CPU: x86_64, ARM64' ;;
    esac
    [[ -c /dev/tty ]] || die 'SSH 터미널에서 실행하세요.'
}

select_server_type() {
    (($# <= 1)) || die '사용법: sudo bash install.sh [--cobbleverse]'
    if [[ ${1-} == --cobbleverse ]]; then SERVER_TYPE=cobbleverse
    elif [[ -n ${1-} ]]; then die '사용법: sudo bash install.sh [--cobbleverse]'
    else
    printf '\n=== 마인크래프트 Java Edition 서버 설치 ===\n1) 기본 서버 (Vanilla)\n2) Paper 서버 (플러그인 지원)\n3) Cobbleverse 모드팩 서버\n'
    while :; do
        ask '서버 종류 [1/2/3, 기본 1]: ' 1
        case $ANSWER in
            1|vanilla|Vanilla) SERVER_TYPE=vanilla; break ;;
            2|paper|Paper) SERVER_TYPE=paper; break ;;
            3|cobbleverse|Cobbleverse) SERVER_TYPE=cobbleverse; break ;;
            *) warn '1, 2 또는 3을 입력하세요.' ;;
        esac
    done
    fi
    if [[ $SERVER_TYPE == cobbleverse ]]; then
        SERVER_DIR=/opt/cobbleverse
        MC_USER=cobbleverse
        SERVICE=cobbleverse.service
        CONSOLE_NAME=cobbleverse-console
        DEFAULT_PORT=25566
        FIREWALL_COMMAND_FILE=/root/cobbleverse-gcp-firewall-command.txt
    fi
}

choose_server() {
    fetch "$MANIFEST_URL" -o "$WORK_DIR/manifest.json"
    if [[ $SERVER_TYPE == cobbleverse ]]; then
        fetch 'https://api.modrinth.com/v2/project/cobbleverse/version' -o "$WORK_DIR/pack-versions.json"
        jq -er '.[] | select(.version_type == "release" and (.loaders | index("fabric"))) |
            select(.game_versions | length == 1) | select(any(.files[]; .filename | endswith(".mrpack"))) |
            .version_number' "$WORK_DIR/pack-versions.json" > "$WORK_DIR/versions"
    elif [[ $SERVER_TYPE == paper ]]; then
        fetch "$PAPER_API" -o "$WORK_DIR/paper.json"
        jq -er '.versions | to_entries[] | .value[] | select(test("^[0-9]+(\\.[0-9]+)+$"))' \
            "$WORK_DIR/paper.json" | sort -Vu -r > "$WORK_DIR/versions"
    else
        jq -er '.versions[] | select(.type == "release") | .id' \
            "$WORK_DIR/manifest.json" > "$WORK_DIR/versions"
    fi
    mapfile -t VERSIONS < "$WORK_DIR/versions"
    ((${#VERSIONS[@]})) || die '설치 가능한 버전이 없습니다.'
    show_versions 20
    while :; do
        ask '목록 번호, 정확한 버전명, a=전체 목록 [기본 1]: ' 1
        if [[ $ANSWER == a ]]; then show_versions "${#VERSIONS[@]}"; continue; fi
        if [[ $ANSWER =~ ^[0-9]{1,4}$ ]] && ((10#$ANSWER >= 1 && 10#$ANSWER <= ${#VERSIONS[@]})); then
            MC_VERSION=${VERSIONS[10#$ANSWER-1]}
            break
        fi
        if printf '%s\n' "${VERSIONS[@]}" | grep -Fxq -- "$ANSWER"; then MC_VERSION=$ANSWER; break; fi
        warn '목록에 있는 번호 또는 정확한 버전명을 입력하세요.'
    done
    if [[ $SERVER_TYPE == cobbleverse ]]; then
        PACK_VERSION=$MC_VERSION
        jq -e --arg version "$PACK_VERSION" 'first(.[] | select(.version_type == "release" and .version_number == $version))' \
            "$WORK_DIR/pack-versions.json" > "$WORK_DIR/pack-version.json"
        MC_VERSION=$(jq -er '.game_versions[0]' "$WORK_DIR/pack-version.json")
        log "Cobbleverse $PACK_VERSION: 마크 $MC_VERSION (Fabric 버전은 팩 설정을 따릅니다.)"
    fi
}
show_versions() {
    local limit=$1 i
    printf '\n설치 가능한 %s 버전 (최신순):\n' "$SERVER_TYPE"
    for ((i=0; i<${#VERSIONS[@]} && i<limit; i++)); do printf '%3d) %s\n' "$((i+1))" "${VERSIONS[i]}"; done
}

resolve_download() {
    local metadata_url
    metadata_url=$(jq -er --arg v "$MC_VERSION" '.versions[] | select(.id == $v) | .url' "$WORK_DIR/manifest.json") \
        || die '공식 버전 메타데이터를 찾을 수 없습니다.'
    fetch "$metadata_url" -o "$WORK_DIR/version.json"
    JAVA_MAJOR=$(jq -er '.javaVersion.majorVersion // 8' "$WORK_DIR/version.json")
    if [[ $SERVER_TYPE == cobbleverse ]]; then
        jq -e 'first(.files[] | select(.primary and (.filename | endswith(".mrpack")))) //
            first(.files[] | select(.filename | endswith(".mrpack")))' "$WORK_DIR/pack-version.json" > "$WORK_DIR/pack-file.json"
        JAR_URL=$(jq -er '.url' "$WORK_DIR/pack-file.json")
        JAR_HASH=$(jq -er '.hashes.sha512' "$WORK_DIR/pack-file.json")
        HASH_TOOL=sha512sum
    elif [[ $SERVER_TYPE == paper ]]; then
        JAVA_MAJOR=$(paper_java "$MC_VERSION")
        fetch "$PAPER_API/versions/$MC_VERSION/builds" -o "$WORK_DIR/builds.json"
        jq -e 'map(select(.channel == "STABLE")) | sort_by(.id) | last // empty' \
            "$WORK_DIR/builds.json" > "$WORK_DIR/build.json" \
            || die '선택한 버전에 안정 빌드가 없습니다. 다른 버전을 선택해 다시 실행하세요.'
        JAR_URL=$(jq -er '.downloads."server:default".url' "$WORK_DIR/build.json")
        JAR_HASH=$(jq -er '.downloads."server:default".checksums.sha256' "$WORK_DIR/build.json")
        HASH_TOOL=sha256sum
    else
        JAR_URL=$(jq -er '.downloads.server.url // empty' "$WORK_DIR/version.json") \
            || die '이 버전은 공식 서버 다운로드를 제공하지 않습니다. 다른 버전을 선택하세요.'
        JAR_HASH=$(jq -er '.downloads.server.sha1' "$WORK_DIR/version.json")
        HASH_TOOL=sha1sum
    fi
    [[ $JAVA_MAJOR =~ ^[0-9]+$ ]] || die 'Java 버전 정보가 올바르지 않습니다.'
    [[ $JAR_HASH =~ ^[a-fA-F0-9]+$ ]] || die '다운로드 체크섬이 올바르지 않습니다.'
}

choose_settings() {
    while :; do
        ask "서버 TCP 포트 [기본 $DEFAULT_PORT]: " "$DEFAULT_PORT"
        if valid_port "$ANSWER"; then PORT=$((10#$ANSWER)); else warn '1024~65535 사이 포트가 필요합니다.'; continue; fi
        if ss -H -ltn | awk '{print $4}' | grep -Eq ":${PORT}$"; then warn '이미 사용 중인 포트입니다.'; continue; fi
        break
    done
    local total_mb available_mb max_mb default_mb min_mb=1024
    if [[ $SERVER_TYPE == cobbleverse ]]; then min_mb=4096; fi
    total_mb=$(awk '/MemTotal:/ {print int($2/1024)}' /proc/meminfo)
    available_mb=$(awk '/MemAvailable:/ {print int($2/1024)}' /proc/meminfo)
    max_mb=$((available_mb-768))
    ((max_mb >= min_mb)) || die "여유 메모리가 부족합니다. Cobbleverse는 서버에 최소 4GB를 배정할 수 있는 VM을 사용하세요. 일반 서버는 약 2GB 이상이 필요합니다."
    default_mb=$((total_mb/2))
    if [[ $SERVER_TYPE == cobbleverse ]]; then default_mb=6144
    else ((default_mb <= 4096)) || default_mb=4096; fi
    ((default_mb <= max_mb)) || default_mb=$max_mb
    ((default_mb >= min_mb)) || default_mb=$min_mb
    while :; do
        ask "서버 최대 RAM(MB), ${min_mb}~${max_mb} [기본 ${default_mb}]: " "$default_mb"
        if [[ $ANSWER =~ ^[0-9]{1,7}$ ]] && ((10#$ANSWER >= min_mb && 10#$ANSWER <= max_mb)); then
            RAM_MB=$((10#$ANSWER)); break
        fi
        warn '표시된 범위 안의 MB 숫자를 입력하세요.'
    done
    printf '\n설정: %s %s / Java %s / TCP %s / RAM %sMB\n' "$SERVER_TYPE" "$MC_VERSION" "$JAVA_MAJOR" "$PORT" "$RAM_MB"
    if [[ $SERVER_TYPE == cobbleverse ]]; then
        printf 'Cobbleverse 팩 버전: %s / 새 서버 폴더: %s\n접속할 PC도 같은 Cobbleverse 팩 버전을 설치해야 합니다.\n' "$PACK_VERSION" "$SERVER_DIR"
    fi
    printf '선택한 TCP 포트를 인터넷 전체(IPv4)에 개방합니다.\n'
    printf 'Minecraft EULA: https://aka.ms/MinecraftEULA\n'
    ask '위 설정으로 설치하고 Minecraft EULA에 동의하려면 yes 입력: '
    [[ $ANSWER == yes ]] || die '설치를 취소했습니다. 서버 파일 및 방화벽은 변경하지 않았습니다.'
}

install_java() {
    local asset_url java_url java_hash
    JAVA_DIR="$JAVA_ROOT/temurin-$JAVA_MAJOR"
    if [[ -e $JAVA_DIR || -L $JAVA_DIR ]]; then
        [[ ! -L $JAVA_DIR && -x $JAVA_DIR/bin/java && -f $JAVA_DIR/release && $(stat -c %u "$JAVA_DIR") == 0 ]] \
            || die "$JAVA_DIR 가 정상적인 기존 Java 설치가 아닙니다."
        grep -Eq "^JAVA_VERSION=\"${JAVA_MAJOR}([.\"+-])" "$JAVA_DIR/release" || die '기존 Java의 주 버전이 다릅니다.'
        log "기존 Temurin Java $JAVA_MAJOR 를 재사용합니다."
        return
    fi
    asset_url="https://api.adoptium.net/v3/assets/latest/$JAVA_MAJOR/hotspot?architecture=$JAVA_ARCH&image_type=jre&os=linux&vendor=eclipse"
    log "Temurin Java $JAVA_MAJOR 다운로드 중..."
    fetch "$asset_url" -o "$WORK_DIR/java.json"
    java_url=$(jq -er '.[0].binary.package.link' "$WORK_DIR/java.json")
    java_hash=$(jq -er '.[0].binary.package.checksum' "$WORK_DIR/java.json")
    [[ $java_hash =~ ^[a-fA-F0-9]{64}$ ]] || die 'Java 체크섬이 올바르지 않습니다.'
    fetch "$java_url" -o "$WORK_DIR/java.tar.gz"
    printf '%s  %s\n' "$java_hash" "$WORK_DIR/java.tar.gz" | sha256sum -c -
    mkdir "$WORK_DIR/java"
    tar -xzf "$WORK_DIR/java.tar.gz" --strip-components=1 -C "$WORK_DIR/java"
    "$WORK_DIR/java/bin/java" -version
    install -d -m 755 "$JAVA_ROOT"
    mv -- "$WORK_DIR/java" "$JAVA_DIR"
    chown -R root:root "$JAVA_DIR"
    chmod -R go-w "$JAVA_DIR"
}

install_mrpack_tool() {
    local arch asset expected base
    case $JAVA_ARCH in x64) arch=amd64 ;; aarch64) arch=arm64 ;; *) die '지원하지 않는 CPU입니다.' ;; esac
    asset="mrpack-install_0.23.1_linux_${arch}.tar.gz"
    base=https://github.com/nothub/mrpack-install/releases/download/v0.23.1
    fetch "$base/$asset" -o "$WORK_DIR/$asset"
    fetch "$base/checksums.txt" -o "$WORK_DIR/mrpack-checksums.txt"
    expected=$(awk -v name="$asset" '$2 == name {print $1}' "$WORK_DIR/mrpack-checksums.txt")
    [[ $expected =~ ^[a-fA-F0-9]{64}$ ]] || die 'mrpack-install 체크섬을 찾지 못했습니다.'
    printf '%s  %s\n' "$expected" "$WORK_DIR/$asset" | sha256sum -c -
    mkdir "$WORK_DIR/mrpack-tool"
    tar -xzf "$WORK_DIR/$asset" -C "$WORK_DIR/mrpack-tool"
    install -d -m 755 /usr/local/lib/oneserver
    install -m 755 -o root -g root "$WORK_DIR/mrpack-tool/mrpack-install" /usr/local/lib/oneserver/mrpack-install
}

install_cobbleverse_files() {
    PACK_LOADER=$(python3 - "$WORK_DIR/server.jar" "$MC_VERSION" <<'PY'
import json
import re
import sys
import zipfile
with zipfile.ZipFile(sys.argv[1]) as archive:
    if archive.getinfo('modrinth.index.json').file_size > 2 * 1024 * 1024:
        raise SystemExit('Modrinth index is too large')
    index = json.loads(archive.read('modrinth.index.json'))
dependencies = index['dependencies']
loader = dependencies.get('fabric-loader', '')
if dependencies.get('minecraft') != sys.argv[2] or not re.fullmatch(r'[0-9A-Za-z._+-]+', loader):
    raise SystemExit('Cobbleverse Minecraft/Fabric dependencies do not match the selected release')
print(loader)
PY
    )
    log "Cobbleverse가 지정한 Fabric $PACK_LOADER 설치 중..."
    install_mrpack_tool
    install -m 600 -o "$MC_USER" -g "$MC_USER" "$WORK_DIR/server.jar" "$SERVER_DIR/.cobbleverse.mrpack"
    # Installer and downloaded pack contents run as the server account, never root.
    runuser -u "$MC_USER" -- env HOME="$SERVER_DIR" XDG_CACHE_HOME="$SERVER_DIR/.cache" \
        /usr/local/lib/oneserver/mrpack-install "$SERVER_DIR/.cobbleverse.mrpack" \
        --server-dir "$SERVER_DIR" --server-file server.jar
    fetch 'https://raw.githubusercontent.com/inw2st/OneServer/main/modpacks/cobbleverse-libraries.py' -o "$WORK_DIR/cobbleverse-libraries.py"
    install -m 755 -o root -g root "$WORK_DIR/cobbleverse-libraries.py" /usr/local/lib/oneserver/cobbleverse-libraries.py
    runuser -u "$MC_USER" -- python3 /usr/local/lib/oneserver/cobbleverse-libraries.py "$SERVER_DIR/.cobbleverse.mrpack" "$SERVER_DIR"
    [[ -f $SERVER_DIR/server.jar && -d $SERVER_DIR/mods && -f $SERVER_DIR/packstate.json ]] \
        || die 'Cobbleverse 서버 파일이 완성되지 않았습니다.'
    rm -f -- "$SERVER_DIR/.cobbleverse.mrpack"
    chown -hR "$MC_USER:$MC_USER" "$SERVER_DIR"
}

install_server() {
    log "$SERVER_TYPE $MC_VERSION 다운로드 및 체크섬 검증 중..."
    fetch "$JAR_URL" -o "$WORK_DIR/server.jar"
    printf '%s  %s\n' "$JAR_HASH" "$WORK_DIR/server.jar" | "$HASH_TOOL" -c -
    if getent passwd "$MC_USER" >/dev/null; then die "$MC_USER 계정이 이미 있습니다. 기존 계정 보호를 위해 중단합니다."; fi
    useradd --system --user-group --home-dir "$SERVER_DIR" --shell /usr/sbin/nologin "$MC_USER"
    install -d -m 750 -o "$MC_USER" -g "$MC_USER" "$SERVER_DIR"
    if [[ $SERVER_TYPE == cobbleverse ]]; then install_cobbleverse_files
    else install -m 640 -o "$MC_USER" -g "$MC_USER" "$WORK_DIR/server.jar" "$SERVER_DIR/server.jar"; fi
    printf 'eula=true\n' > "$SERVER_DIR/eula.txt"
    cat > "$SERVER_DIR/server.properties" <<EOF
server-port=$PORT
server-ip=
online-mode=true
enable-rcon=false
enable-query=false
motd=Minecraft Server
view-distance=8
simulation-distance=6
EOF
    printf 'type=%s\nversion=%s\njava=%s\nport=%s\n' "$SERVER_TYPE" "$MC_VERSION" "$JAVA_MAJOR" "$PORT" \
        > "$SERVER_DIR/install-info.txt"
    if [[ $SERVER_TYPE == cobbleverse ]]; then
        printf 'pack-version=%s\nloader-version=%s\n' "$PACK_VERSION" "$PACK_LOADER" >> "$SERVER_DIR/install-info.txt"
    fi
    chown "$MC_USER:$MC_USER" "$SERVER_DIR/eula.txt" "$SERVER_DIR/server.properties" "$SERVER_DIR/install-info.txt"
    chmod 640 "$SERVER_DIR/eula.txt" "$SERVER_DIR/server.properties" "$SERVER_DIR/install-info.txt"
    cat > "/etc/systemd/system/$SERVICE" <<EOF
[Unit]
Description=Minecraft $SERVER_TYPE $MC_VERSION
Wants=network-online.target
After=network-online.target
StartLimitIntervalSec=300
StartLimitBurst=3

[Service]
Type=simple
User=$MC_USER
Group=$MC_USER
WorkingDirectory=$SERVER_DIR
ExecStart=$JAVA_DIR/bin/java -Xms512M -Xmx${RAM_MB}M -jar $SERVER_DIR/server.jar nogui
Restart=on-failure
RestartSec=10
KillSignal=SIGINT
TimeoutStopSec=180
SuccessExitStatus=0 130 143
UMask=0027
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ReadWritePaths=$SERVER_DIR
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable "$SERVICE"
}

install_console() {
    log '대화형 서버 콘솔 설치 중...'
    fetch 'https://raw.githubusercontent.com/inw2st/OneServer/main/enable-console.sh' -o "$WORK_DIR/enable-console.sh"
    if [[ $SERVER_TYPE == cobbleverse ]]; then bash "$WORK_DIR/enable-console.sh" --no-restart --cobbleverse
    else bash "$WORK_DIR/enable-console.sh" --no-restart; fi
}

configure_ubuntu_firewall() {
    log "Ubuntu 방화벽: TCP $PORT 허용"
    ufw allow "$PORT/tcp" comment 'Minecraft Java server'
    if ! ufw status | grep -q 'Status: active'; then
        log 'UFW는 비활성 상태입니다. 허용 규칙을 저장했습니다. 기존 SSH 연결을 위해 자동 활성화하지 않습니다.'
    fi
}

# Sets GCP_BODY and GCP_HTTP. Do not log the bearer token.
gcp_request() {
    local method=$1 url=$2 data=${3-} args=()
    [[ -z $data ]] || args=(-H 'Content-Type: application/json' --data "$data")
    GCP_HTTP=$(curl --silent --show-error --connect-timeout 10 --max-time 30 \
        -X "$method" -H "Authorization: Bearer $GCP_TOKEN" "${args[@]}" \
        -o "$WORK_DIR/gcp-response.json" -w '%{http_code}' "$url") || return 1
    GCP_BODY=$(cat "$WORK_DIR/gcp-response.json")
    if [[ $GCP_HTTP != 2?? ]]; then
        printf 'GCP API HTTP %s: %s\n' "$GCP_HTTP" "$(jq -r '.error.message // "요청 실패"' <<< "$GCP_BODY")" >&2
        return 1
    fi
}
gcp_wait() {
    local operation=$1 i
    [[ $operation == https://www.googleapis.com/compute/v1/* || $operation == https://compute.googleapis.com/compute/v1/* ]] || return 1
    for ((i=0; i<60; i++)); do
        gcp_request GET "$operation" || return 1
        if [[ $(jq -r '.status' <<< "$GCP_BODY") == DONE ]]; then
            if jq -e '.error' <<< "$GCP_BODY" >/dev/null; then
                jq -r '.error.errors[].message' <<< "$GCP_BODY" >&2
                return 1
            fi
            return 0
        fi
        sleep 2
    done
    warn 'GCP 작업 대기 시간이 초과되었습니다.'
    return 1
}
gcp_fallback() {
    # %q quotes discovered values before producing a Cloud Shell command.
    local check output=${1:-/root/minecraft-gcp-firewall-command.txt}
    # shellcheck disable=SC2016 # These are jq variables, not shell variables.
    check='.direction == "INGRESS" and (.disabled != true) and .targetTags == [$tag] and .sourceRanges == ["0.0.0.0/0"] and (.network | endswith($network)) and any(.allowed[]?; .IPProtocol == "tcp" and .ports == [$port])'
    printf -v GCP_COMMAND '(gcloud compute firewall-rules describe %q --project=%q --format=json | jq -e --arg tag %q --arg port %q --arg network %q %q >/dev/null || gcloud compute firewall-rules create %q --project=%q --network=%q --direction=INGRESS --priority=1000 --action=ALLOW --rules=tcp:%q --source-ranges=0.0.0.0/0 --target-tags=%q) && gcloud compute instances add-tags %q --project=%q --zone=%q --tags=%q' \
        "$GCP_RULE" "$GCP_NETWORK_PROJECT" "$GCP_TAG" "$PORT" "/global/networks/${GCP_NETWORK##*/}" "$check" \
        "$GCP_RULE" "$GCP_NETWORK_PROJECT" "$GCP_NETWORK" "$PORT" "$GCP_TAG" \
        "$GCP_INSTANCE" "$GCP_PROJECT" "$GCP_ZONE" "$GCP_TAG"
    printf '%s\n' "$GCP_COMMAND" > "$output"
    chmod 600 "$output"
}
gcp_apply() {
    local base instance_json tags operation rule payload
    GCP_TOKEN=$(metadata instance/service-accounts/default/token | jq -er '.access_token') || return 1
    base="https://compute.googleapis.com/compute/v1/projects"
    gcp_request GET "$base/$GCP_PROJECT/zones/$GCP_ZONE/instances/$GCP_INSTANCE" || return 1
    instance_json=$GCP_BODY
    tags=$(jq -c --arg tag "$GCP_TAG" '{fingerprint: .tags.fingerprint, items: (((.tags.items // []) + [$tag]) | unique)}' <<< "$instance_json") || return 1
    if ! jq -e --arg tag "$GCP_TAG" '(.tags.items // []) | index($tag)' <<< "$instance_json" >/dev/null; then
        gcp_request POST "$base/$GCP_PROJECT/zones/$GCP_ZONE/instances/$GCP_INSTANCE/setTags" "$tags" || return 1
        operation=$(jq -er '.selfLink' <<< "$GCP_BODY") || return 1
        gcp_wait "$operation" || return 1
    fi
    rule="$base/$GCP_NETWORK_PROJECT/global/firewalls/$GCP_RULE"
    if gcp_request GET "$rule"; then
        jq -e --arg network "$GCP_NETWORK" --arg tag "$GCP_TAG" --arg port "$PORT" '
            .network == $network and .direction == "INGRESS" and (.disabled != true)
            and .targetTags == [$tag] and .sourceRanges == ["0.0.0.0/0"]
            and any(.allowed[]?; .IPProtocol == "tcp" and .ports == [$port])' <<< "$GCP_BODY" >/dev/null || {
                warn '같은 이름의 GCP 방화벽 규칙이 예상 설정과 다릅니다. 콘솔에서 확인하세요.'; return 1;
            }
    else
        [[ $GCP_HTTP == 404 ]] || return 1
        payload=$(jq -nc --arg name "$GCP_RULE" --arg network "$GCP_NETWORK" --arg tag "$GCP_TAG" --arg port "$PORT" \
            '{name:$name,network:$network,direction:"INGRESS",priority:1000,sourceRanges:["0.0.0.0/0"],targetTags:[$tag],allowed:[{IPProtocol:"tcp",ports:[$port]}]}') || return 1
        gcp_request POST "$base/$GCP_NETWORK_PROJECT/global/firewalls" "$payload" || return 1
        operation=$(jq -er '.selfLink' <<< "$GCP_BODY") || return 1
        gcp_wait "$operation" || return 1
    fi
}
configure_gcp() {
    local zone_path instance_id
    if ! GCP_PROJECT=$(metadata project/project-id 2>/dev/null); then return; fi
    GCP_STATUS='GCP 방화벽 미완료: 아래 Cloud Shell 명령을 실행하세요.'
    GCP_INSTANCE=$(metadata instance/name) || return 0
    zone_path=$(metadata instance/zone) || return 0
    GCP_ZONE=${zone_path##*/}
    instance_id=$(metadata instance/id) || return 0
    GCP_NETWORK=$(metadata instance/network-interfaces/0/network) || return 0
    normalize_gcp_network "$GCP_NETWORK" || { warn 'GCP 네트워크 정보를 읽지 못했습니다.'; return 0; }
    GCP_TAG="mc-${instance_id}-${PORT}"
    GCP_RULE=$GCP_TAG
    EXTERNAL_IP=$(metadata instance/network-interfaces/0/access-configs/0/external-ip 2>/dev/null) || EXTERNAL_IP=
    gcp_fallback "$FIREWALL_COMMAND_FILE"
    log 'GCP VM 네트워크 태그 및 VPC 방화벽 자동 설정 중...'
    if gcp_apply; then
        GCP_STATUS="GCP VPC 허용 규칙 설정 완료: TCP $PORT (상위 정책은 별도 적용)"
    else
        warn 'GCP 자동 설정에 실패했습니다. VM 서비스 계정의 IAM 권한과 API 액세스 범위를 확인하세요.'
    fi
    unset GCP_TOKEN
}

wait_for_server() {
    local i
    log '서버 초기 시작을 확인합니다. 월드 생성에 시간이 걸릴 수 있습니다.'
    for ((i=0; i<90; i++)); do
        if [[ -f $SERVER_DIR/logs/latest.log ]] && grep -qE 'Done \([0-9.,]+s\)!' "$SERVER_DIR/logs/latest.log"; then
            log '서버 시작 완료!'; return 0
        fi
        if systemctl is-failed --quiet "$SERVICE"; then
            journalctl -u "$SERVICE" -n 40 --no-pager
            warn '서버 시작에 실패했습니다. 위 로그를 확인하세요.'; return 1
        fi
        sleep 2
    done
    warn '아직 서버 시작 완료를 확인하지 못했습니다. 아래 로그 명령으로 진행 상황을 확인하세요.'
    return 1
}

main() {
    ((EUID == 0)) || die "sudo bash $0 로 실행하세요."
    select_server_type "$@"
    check_host
    WORK_DIR=$(mktemp -d /tmp/servermaker.XXXXXXXX)
    chmod 700 "$WORK_DIR"
    trap cleanup EXIT
    trap 'printf "\n[오류] 설치가 중단되었습니다 (줄 %s). 위 메시지를 확인하세요.\n" "$LINENO" >&2' ERR
    export DEBIAN_FRONTEND=noninteractive
    log '필수 패키지 설치 중...'
    apt-get update
    apt-get install -y ca-certificates curl jq tar gzip ufw iproute2 libfontconfig1 python3
    choose_server
    resolve_download
    choose_settings
    install_java
    install_server
    install_console
    configure_ubuntu_firewall
    configure_gcp
    systemctl start "$SERVICE"
    local ready=0
    wait_for_server || ready=1
    printf '\n=== 설치 결과 ===\n종류/버전: %s %s\n서버 폴더: %s\n' "$SERVER_TYPE" "$MC_VERSION" "$SERVER_DIR"
    printf '방화벽: %s\n' "$GCP_STATUS"
    if [[ -n $EXTERNAL_IP ]]; then printf '접속 주소: %s:%s\n' "$EXTERNAL_IP" "$PORT"
    else printf '접속 주소: VM의 외부 IPv4:%s (외부 IP가 없다면 먼저 할당하세요)\n' "$PORT"; fi
    if [[ $GCP_STATUS == *미완료* && -n ${GCP_COMMAND-} ]]; then
        printf '\nGoogle Cloud 콘솔의 Cloud Shell에서 다음 명령을 실행하세요:\n%s\n' "$GCP_COMMAND"
        printf '명령 재확인: sudo cat %s\n' "$FIREWALL_COMMAND_FILE"
    fi
    printf '\n대화형 콘솔: sudo %s\n로그: sudo journalctl -u %s -f\n정지: sudo systemctl stop %s\n재시작: sudo systemctl restart %s\n' "$CONSOLE_NAME" "$SERVICE" "$SERVICE" "$SERVICE"
    printf '설정: sudo nano %s/server.properties\n재부팅 후에도 자동 실행됩니다.\n' "$SERVER_DIR"
    if [[ $SERVER_TYPE == cobbleverse ]]; then printf '접속 PC에 설치할 Cobbleverse 버전: %s\n' "$PACK_VERSION"; fi
    return "$ready"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
