# OneServer

Ubuntu에서 **Minecraft Java Edition** 서버를 대화형으로 설치합니다. 기본(Vanilla), Paper 또는 Cobbleverse 모드팩과 버전을 선택하면 Java 설치, 서버 다운로드, 서비스 등록, 방화벽 설정을 진행합니다.

## Ubuntu에서 바로 실행

Ubuntu **22.04 이상**, x86_64 또는 ARM64, sudo 권한과 systemd가 필요합니다. 최신 버전은 RAM 4GB 이상의 VM을 권장합니다. GCP VM에 SSH로 접속해서 실행하세요.

```bash
sudo apt-get update && sudo apt-get install -y curl ca-certificates
curl -fL https://raw.githubusercontent.com/inw2st/OneServer/main/install.sh -o "$HOME/oneserver-install.sh" && sudo bash "$HOME/oneserver-install.sh"
```

다음 순서로 입력합니다.

1. `1` 기본(Vanilla) / `2` Paper / `3` Cobbleverse
2. 목록 번호 또는 정확한 버전명 (`a`를 입력하면 전체 목록 표시). Cobbleverse는 마크 버전 대신 **팩 버전**을 선택합니다.
3. TCP 포트 (기본 `25565`)
4. 최대 메모리 MB (VM의 여유 메모리에 맞춰 기본값 제안)
5. 설정 및 [Minecraft EULA](https://aka.ms/MinecraftEULA)를 확인하고 `yes`

정식 릴리스 목록을 실행 시 조회합니다. Paper는 선택한 버전의 최신 **STABLE** 빌드만 설치하며, 해당 버전에 안정 빌드가 없으면 중단합니다. Vanilla는 공식 메타데이터에 서버 다운로드가 있는 버전만 설치할 수 있습니다. 자동으로 다른 버전을 대신 설치하지 않습니다.

## Cobbleverse 모드 서버

GCP VM의 SSH에서 아래 명령을 실행하세요. 곧바로 Cobbleverse 팩 버전 선택 화면으로 들어갑니다.

```bash
sudo apt-get update && sudo apt-get install -y curl ca-certificates
curl -fL https://raw.githubusercontent.com/inw2st/OneServer/main/install.sh -o "$HOME/oneserver-install.sh" && sudo bash "$HOME/oneserver-install.sh" --cobbleverse
```

[공식 Cobbleverse Modrinth 프로젝트](https://modrinth.com/modpack/cobbleverse)의 릴리스 목록에서 설치할 **팩 버전**을 고릅니다. Minecraft 버전과 Fabric Loader 버전은 선택한 팩에 맞춥니다. 모드팩 파일은 Modrinth의 SHA-512로 검증하고, [mrpack-install v0.23.1](https://github.com/nothub/mrpack-install/tree/v0.23.1)이 서버 파일을 구성합니다. 설치 도구도 배포처의 SHA-256 체크섬을 확인합니다.

팩에 포함된 모드·설정·데이터팩·공유 리소스를 설치하며, 팩에서 `server: unsupported`로 표시한 파일은 기본적으로 제외합니다. 단, CobbleFurnies/Rechiseled가 요구하는 **Athena와 Fusion** 라이브러리는 팩의 서버 제외 표시와 실제 서버 의존성이 맞지 않아 예외로 복원합니다. 팩에 있는 동일한 버전·SHA-512의 파일만 사용하고, JAR의 Fabric 메타데이터가 서버 지원(`*` 또는 `server`)인지 확인합니다. 다른 클라이언트 전용 모드를 임의로 추가하지 않습니다.

다운로드와 팩 설치는 별도의 `cobbleverse` 계정으로 실행합니다. 재부팅할 때 팩 버전을 자동 업데이트하지 않습니다. Cobbleverse 1.8.1은 Java 21에서 모드 로딩과 `--help` 실행을 확인했습니다. 실제 GCP VM에서의 월드 생성 및 외부 접속은 사용자의 설치 환경에서 확인해야 합니다.

| 항목 | Cobbleverse 설정 |
| --- | --- |
| 서버 폴더 | `/opt/cobbleverse` |
| 서비스 / 계정 | `cobbleverse.service` / `cobbleverse` |
| 기본 포트 | `25566` (설치 중 변경 가능) |
| 콘솔 | `sudo cobbleverse-console` |
| RAM | 서버 힙 최소 4096MB, 기본 최대 6144MB를 제안. 실제 여유 메모리에 맞춰 제한 |
| 버전 기록 | `/opt/cobbleverse/install-info.txt` |

기존 `/opt/minecraft` 서버를 덮어쓰거나 정지하지 않고 새 Cobbleverse 서버를 추가합니다. 두 서버를 함께 켜면 두 서버의 메모리가 모두 필요합니다. 기존 서버를 끄고 Cobbleverse만 사용할 경우 `sudo systemctl stop minecraft`로 정지할 수 있습니다. 이미 `/opt/cobbleverse`가 있으면 덮어쓰지 않고 중단합니다.

```bash
# Cobbleverse 콘솔: Ctrl+C로 콘솔만 종료
sudo cobbleverse-console

# 정지 / 시작 / 재시작 / 로그
sudo systemctl stop cobbleverse
sudo systemctl start cobbleverse
sudo systemctl restart cobbleverse
sudo journalctl -u cobbleverse -f
```

접속할 PC에도 **서버와 같은 Cobbleverse 팩 버전**을 Modrinth App 등으로 설치해야 합니다. Minecraft 버전만 같아서는 충분하지 않습니다. 설치 마지막에 표시되는 외부 IP와 포트(기본 `외부IP:25566`)로 접속하세요. GCP 방화벽 자동 설정에 실패하면 출력된 Cloud Shell 명령도 실행해야 합니다. 그 명령은 `sudo cat /root/cobbleverse-gcp-firewall-command.txt`로 다시 확인할 수 있습니다.

이 기능은 신규 Cobbleverse 서버 구성용입니다. 기존 월드 이전과 기존 모드팩 업데이트는 자동 수행하지 않습니다.

## 자동으로 설정하는 내용

다음 표는 기본(Vanilla)/Paper 서버 기준입니다. Cobbleverse의 별도 경로와 명령은 위 표를 참고하세요.

| 항목 | 설정 |
| --- | --- |
| Java | Vanilla 공식 메타데이터 / Paper 권장 버전에 맞는 Temurin JRE |
| 설치 경로 | `/opt/minecraft` |
| Java 경로 | `/opt/minecraft-java/temurin-버전` (시스템 기본 Java 유지) |
| 실행 계정 | 로그인 불가 시스템 계정 `minecraft` |
| 서비스 | `minecraft.service`, 재부팅 후 자동 실행 |
| 대화형 콘솔 | `sudo minecraft-console`, 실시간 로그 및 서버 명령어 입력 |
| 포트 | 입력한 TCP 포트, 기본 `25565` |
| 인증 | `online-mode=true` |
| 원격 콘솔 | RCON 비활성화 |
| 다운로드 검증 | Vanilla 공식 SHA-1, Paper 및 Java 공식 SHA-256 |

선택한 서버의 폴더, 계정 또는 서비스가 이미 있으면 덮어쓰지 않고 중단합니다. 이 스크립트는 신규 설치용입니다. 기존 월드 업데이트나 Vanilla/Paper 전환은 별도 백업 후 진행하세요. 아주 오래된 버전이나 CPU 조합은 Temurin 런타임을 제공하지 않아 설치할 수 없을 수 있습니다.

## GCP 포트 개방

Ubuntu UFW에 선택한 TCP 포트를 허용합니다. UFW가 꺼져 있으면 허용 규칙만 저장하고, SSH 접속 유지를 위해 자동으로 켜지 않습니다. Java Edition 접속에는 UDP 포트 개방이 필요하지 않습니다.

GCP에서는 다음 설정도 시도합니다.

1. 메타데이터에서 현재 프로젝트, VM, 존, 첫 번째 NIC의 VPC를 확인합니다.
2. 해당 VM ID와 포트로 만든 네트워크 태그를 추가합니다. 기존 태그는 유지합니다.
3. 해당 태그를 대상으로 `0.0.0.0/0 → 선택한 TCP 포트` 인바운드 허용 규칙을 생성합니다.
4. GCP 비동기 작업의 완료 및 오류를 확인합니다.

자동 설정에는 VM 서비스 계정의 IAM 권한과 OAuth 액세스 범위가 모두 필요합니다. 필요한 주요 권한은 `compute.instances.get`, `compute.instances.setTags`, `compute.firewalls.get`, `compute.firewalls.create`, `compute.networks.updatePolicy`, `compute.globalOperations.get`, `compute.zoneOperations.get`이며, Shared VPC의 방화벽은 호스트 프로젝트 권한이 필요합니다. 액세스 범위는 `cloud-platform` 또는 `compute`가 필요합니다. 서비스 계정 권한은 자동으로 변경하지 않습니다.

권한이 부족하면 서버 설치는 계속하고, 마지막에 **현재 VM 정보가 채워진 `gcloud` 명령**을 출력합니다. [Google Cloud 콘솔](https://console.cloud.google.com/)의 **Cloud Shell**에서 프로젝트 방화벽과 VM 태그를 변경할 수 있는 계정으로 그 명령을 실행하세요. 출력했던 명령은 다음으로 다시 확인할 수 있습니다.

```bash
sudo cat /root/minecraft-gcp-firewall-command.txt
```

VM에 외부 IPv4가 있어야 인터넷에서 접속할 수 있습니다. 조직/계층 방화벽의 상위 거부 정책이나 별도로 구성한 nftables/iptables 규칙은 이 설치기가 변경하지 않습니다. 설치 마지막에 표시한 주소로 같은 버전의 Java Edition 클라이언트에서 접속하세요. GCP 규칙 생성만으로 외부 접속 테스트를 완료한 것은 아닙니다.

## 서버 관리

### 대화형 콘솔

새로 설치한 서버는 아래 명령으로 콘솔을 엽니다.

```bash
sudo minecraft-console
```

실시간 로그를 보면서 `op 닉네임`, `list`, `say 안녕하세요`, `save-all` 등을 입력하세요. 맨 앞 `/`는 생략해도 됩니다. 방향키로 이전 명령을 불러오고 Tab으로 기본 명령을 완성할 수 있습니다.

**`Ctrl+C`, `Ctrl+D` 또는 `:quit`는 콘솔 연결만 닫습니다.** SSH를 종료해도 서버는 계속 실행됩니다. `stop`을 입력하면 서버가 정지합니다. 다시 켜려면 `sudo systemctl start minecraft`를 실행하세요.

콘솔을 열지 않고 명령어 하나만 보낼 수도 있습니다.

```bash
sudo minecraft-console op 닉네임
sudo minecraft-console say 서버에 오신 것을 환영합니다
```

### 이미 설치한 서버에 콘솔 추가

기존 서버에서는 설치 스크립트를 다시 실행하지 말고 아래 업데이트를 한 번 실행하세요.

```bash
curl -fL https://raw.githubusercontent.com/inw2st/OneServer/main/enable-console.sh -o "$HOME/oneserver-console-update.sh" && sudo bash "$HOME/oneserver-console-update.sh"
sudo minecraft-console
```

적용할 때 실행 중인 서버를 **한 번 정상 정지 후 재시작**합니다. 서버가 꺼져 있으면 정지 상태를 유지합니다. 월드, 플러그인, 포트, Java 버전, 메모리 설정은 그대로 사용하고, 기존 서비스 설정은 `/var/backups/oneserver-console`에 저장합니다.

콘솔은 VM 내부의 권한 제한된 FIFO로 서버 표준입력에 연결합니다. 인터넷에 추가 포트를 열거나 RCON을 켜지 않으며, sudo 권한으로 사용합니다. Java 프로세스는 기존과 같이 systemd가 직접 관리하고 로그는 journal에 남습니다.

### 상태 및 설정

```bash
# 로그 확인 (Ctrl+C로 나와도 서버는 계속 실행)
sudo journalctl -u minecraft -f

# 상태 / 정지 / 시작 / 재시작
sudo systemctl status minecraft
sudo systemctl stop minecraft
sudo systemctl start minecraft
sudo systemctl restart minecraft

# 서버 설정 편집 후 재시작
sudo nano /opt/minecraft/server.properties
sudo systemctl restart minecraft
```

Paper 플러그인은 `/opt/minecraft/plugins`에 설치합니다. 서버 계정이 읽을 수 있는 파일 권한이 필요합니다. 월드와 설정을 백업할 때는 서버를 정상 정지한 뒤 `/opt/minecraft`를 복사하세요. 설치 스크립트를 다시 실행해서 기존 서버를 업데이트하지 마세요.

첫 월드 생성은 몇 분 걸릴 수 있습니다. 설치기는 최대 3분간 `Done (...)!` 로그를 기다립니다. 그 안에 시작을 확인하지 못하면 완료로 표시하지 않고 로그 확인을 안내합니다.

## 개발 및 검증

Ubuntu에서 아래 명령으로 문법, ShellCheck와 네트워크/시스템 변경 없는 동작 테스트를 실행합니다.

```bash
sudo apt-get install -y shellcheck jq python3 python3-prompt-toolkit
bash -n install.sh && bash -n enable-console.sh && bash -n console/start-server.sh
shellcheck install.sh enable-console.sh console/start-server.sh
python3 -m unittest discover -s tests -v
```

GitHub Actions에서도 같은 검사를 실행합니다. 테스트는 버전별 다운로드 선택, Java 매핑, 입력 검증, GCP 태그 보존, 비동기 작업 및 권한 오류 처리와 콘솔 명령 전달, 연결 종료 후 서버 유지, 기존 실행 설정 보존을 확인합니다. 실제 GCP VM 생성이나 방화벽 변경은 테스트에 포함하지 않습니다.

공식 참고 문서: [Paper 다운로드 API](https://docs.papermc.io/misc/downloads-service/), [Paper Java 요구 사항](https://docs.papermc.io/paper/getting-started/), [Temurin API](https://adoptium.net/installation/ci-scripts/), [GCP 서비스 계정 인증](https://docs.cloud.google.com/compute/docs/access/authenticate-workloads), [GCP 방화벽](https://docs.cloud.google.com/firewall/docs/using-firewalls).
