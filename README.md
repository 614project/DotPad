# DotPad

C#, F#, VB.NET 코드를 바로 써 보고 실행할 수 있는 가벼운 크로스플랫폼 IDE입니다.
파일 하나가 곧 프로젝트이며, 별도의 프로젝트 설정이나 패키지 설치 없이 `Ctrl+P` 로 프로젝트를 빠르게 오가며 작업합니다.

- **언어**: C# · F# · VB.NET (.NET 11: 설치된 것을 쓰고, 없으면 처음 실행할 때 내려받음)
- **편집기**: 문법 강조, 자동 완성(문서 미리 보기 포함), 실시간 문법 검사(물결 밑줄 · 문제 목록, 휴대폰은 코드 화면 아래 문제 막대), 찾기/바꾸기, 괄호·따옴표 자동 닫기
- **언어 버전 선택**: C# 7.3 ~ 15 / preview, F# 4.6 ~ 11 / preview, VB 14 ~ 17.13
- **빌드 구성**: 프로젝트마다 Debug / Release, 그리고 .NET Native AOT(네이티브 실행 파일로 빌드해서 실행) 선택
- **디버거**: 중단점, 한 단계씩 실행(한 단계씩 코드 실행 · 프로시저 단위 실행 · 프로시저 나가기), 일시 중지, 지역 변수(컬렉션 · 객체 펼쳐 보기)와 호출 스택, 처리되지 않은 예외에서 멈춤 (C# · VB)
- **코드 조각**: 언어별 기본 코드 조각 + 직접 등록한 코드 조각. 자동 완성 목록에서 고르고 `Tab` 으로 다음 자리로 이동
- **콘솔**: 실행 중 그때그때 입력(대화형 stdin) 또는 미리 지정한 입력 데이터로 실행, 입력 종료(EOF), 강제 중지
- **플랫폼**: Windows · macOS · Linux 데스크톱, Android, 웹(서버 배포)
- **글꼴**: ASCII 는 Outfit, 그 외 문자(한글 등)는 SUIT, 콘솔은 Consolas

## 구조

```
┌──────────── Flutter 클라이언트 (app/) ────────────┐        ┌──────── DotPad.Server (server/) ────────┐
│ 데스크톱 · Android · 웹                           │  HTTP  │ ASP.NET Core (.NET 11)                   │
│ 편집기(re_editor 기반) · 콘솔 · 프로젝트 관리      │ ─────▶ │ Roslyn (C#/VB) · F# Compiler Service     │
│                                                   │   WS   │ 메모리 내 컴파일 → dotnet exec 로 실행    │
└───────────────────────────────────────────────────┘        └──────────────────────────────────────────┘
```

| 실행 환경 | 서버 |
|---|---|
| 데스크톱 | 앱에 들어 있는 DotPad.Server 를 앱 시작과 동시에 이 컴퓨터의 .NET 11 로 띄움 (`127.0.0.1` 임의 포트, 앱 종료 시 함께 종료) |
| 웹 | 웹 페이지를 내려준 DotPad 서버를 그대로 사용 |
| Android | 처음 실행할 때 내려받은 Android 용 .NET 11 런타임으로 기기에서 서버를 띄움 (arm64 · x86_64). 원격 서버도 선택 가능 |

빠른 시작을 위해 클라이언트는 첫 화면을 그리기 전에 서버 프로세스를 먼저 띄우고, 서버는 `--desktop` 모드에서 약 1초 안에 요청을 받기 시작합니다.

**.NET 은 앱에 들어 있지 않습니다** (앱 크기와 업데이트 크기를 줄이기 위해):

- 데스크톱: 이 컴퓨터에 설치된 .NET 11 (ASP.NET Core 런타임 포함)을 찾아 씁니다 — `DOTNET_ROOT`, PATH 의 `dotnet`,
  표준 설치 위치(Windows `C:\Program Files\dotnet`, macOS `/usr/local/share/dotnet`, Linux `/usr/share/dotnet`, `/usr/lib/dotnet`, `~/.dotnet` 등).
  .NET 11 SDK 가 있는 쪽을 먼저 고릅니다 (Native AOT 에 필요).
- 없으면 처음 실행할 때 Microsoft 공식 배포본(ASP.NET Core 런타임 약 50MB + 참조 어셈블리 8MB)을 내려받아 앱 데이터 폴더의
  `dotnet` 에 풀어 둡니다 (Linux `~/.local/share/dev.dotpad.dotpad/dotnet`, Windows `%APPDATA%\DotPad\DotPad\dotnet`,
  macOS `~/Library/Application Support/dev.dotpad.dotpad/dotnet`).
- Android: 처음 실행할 때 nuget.org 에서 Microsoft 의 Android(bionic)용 .NET 패키지(약 60MB)를 내려받아 앱 내부 저장소에 풉니다.
  앱을 업데이트해도 .NET 버전이 같으면 그대로 다시 씁니다.
- 내려받는 동안 위쪽 막대에 진행률이 나오고, 파일마다 SHA-256 을 확인합니다. 끊기면 `다시 시도` 에서 이어 받습니다.
언어 서비스 예열(warm-up)은 백그라운드에서 진행되며, 예열 뒤 컴파일 + 실행은 보통 0.1~0.3초입니다.

```
app/                Flutter 앱 (lib/: core · services · platform · ui)
app/third_party/    수정한 re_editor (변경 사항: DOTPAD_CHANGES.md)
server/             DotPad.Server (C#) · DotPad.FSharp (F# 언어 서비스)
scripts/            데스크톱 · Android · 서버 빌드 스크립트 (Android 용 .NET 준비: prepare-android-runtime.sh)
app/android/dotnet/ Android 에서 .NET 을 띄우는 네이티브 호스트
assets/             아이콘 원본
Dockerfile          웹 배포 이미지 (웹 클라이언트 + 서버 + .NET SDK)
```

## 사용법

프로젝트는 데스크톱에서는 `문서/DotPad` 폴더(`DOTPAD_PROJECTS` 로 변경 가능)에 `이름.cs` / `.fs` / `.vb` 파일로 저장되고,
언어 버전 · 미리 지정한 입력 · 중단점은 같은 폴더의 `.dotpad.json` 에 저장됩니다. 웹에서는 브라우저 저장소에 저장됩니다.

| 단축키 | 동작 |
|---|---|
| `Ctrl+Enter`, `Ctrl+F5` | 실행 |
| `F5` | 실행 (중단점이 있으면 디버그) · 디버그 중 멈춰 있으면 계속 |
| `Shift+F5` | 중지 |
| `F9` | 커서 줄에 중단점 두기 / 없애기 (줄 번호 왼쪽을 눌러도 됨) |
| `F10` / `F11` / `Shift+F11` | 프로시저 단위 실행 / 한 단계씩 코드 실행 / 프로시저 나가기 (실행 중이 아니면 첫 문장에서 멈춘 채 디버그 시작) |
| `Ctrl+Shift+F5` | 다시 시작 |
| `Ctrl+P` | 프로젝트 전환 (없는 이름이면 새로 만들기) |
| `Ctrl+Tab` | 직전 프로젝트로 전환 |
| `Ctrl+N` | 새 프로젝트 |
| `Ctrl+S` | 저장 (자동 저장도 됨) |
| `Ctrl+F` / `Ctrl+H` | 찾기 / 바꾸기 |
| `Tab` | 자동 완성 선택 (입력하거나 `.` 을 치면 자동으로 표시 · `설정 → Enter 로도 자동 완성 선택` 을 켜면 `Enter` 도) |
| `Tab` (코드 조각을 넣은 직후) | 코드 조각의 다음 자리로 이동 |
| `Ctrl+B` | 사이드바 |
| `Ctrl+J` | 콘솔 패널 |
| `Ctrl+=` / `Ctrl+-` | 글꼴 크기 |
| `Ctrl+,` | 설정 |
| 콘솔에서 `Ctrl+D`, `Ctrl+Z` | 입력 종료(EOF) |

macOS 에서는 `Ctrl` 대신 `Cmd` 도 쓸 수 있습니다.

**편집기 단축키 (Visual Studio 기준)**: Windows · Linux 에서는 편집기 키가 Visual Studio 와 같습니다.
`Ctrl+K, Ctrl+C` 같은 두 단계 키는 첫 키를 누르면 편집기 왼쪽 아래에 "두 번째 키를 기다리는 중" 이 표시되고,
두 번째 키는 `Ctrl` 을 떼고 눌러도 됩니다 (`Ctrl+K, C`).

| 단축키 | 동작 |
|---|---|
| `Shift+Alt+↑/↓/←/→`, `Alt`+드래그 | 상자(열) 선택 · 여러 줄에 커서 늘리기 — 그대로 입력 · 삭제 · 붙여넣기하면 모든 줄에 적용 |
| `Ctrl+Alt+클릭` | 커서 추가 |
| `Ctrl+Shift+드래그`, 더블클릭 후 드래그 | 단어 단위로 선택 |
| `Shift+Alt+.` / `Shift+Alt+;` / `Shift+Alt+,` | 다음 일치 항목에 커서 추가 / 모든 일치 항목에 커서 / 마지막 커서 빼기 |
| `Esc` | 자동 완성 목록 닫기 · 여러 커서 해제 |
| `Ctrl+R, Ctrl+R` 또는 `F2` | 이름 바꾸기 (모든 참조에 미리 보기 → `Enter` 적용 · `Esc` 취소) |
| `F12` | 정의로 이동 |
| `Shift+F12`, `Ctrl+K, Ctrl+R` | 모든 참조 찾기 (아래 패널 `참조` 탭) |
| `Ctrl+K, Ctrl+I` | 요약 정보 (형식 · 문서 주석) |
| `Ctrl+K, Ctrl+D`, `Ctrl+E, Ctrl+D` | 문서 서식 (C#, VB) |
| `Ctrl+K, Ctrl+F`, `Ctrl+E, Ctrl+F` | 선택 영역 서식 |
| `Ctrl+K, Ctrl+C` / `Ctrl+K, Ctrl+U` | 선택 줄 주석 처리 / 주석 해제 (`Ctrl+E, Ctrl+C` / `Ctrl+E, Ctrl+U` 도 같음) |
| `Ctrl+/`, `Ctrl+K, Ctrl+/` | 줄 주석 토글 |
| `Ctrl+D` | 줄(또는 선택 영역) 복제 |
| `Ctrl+L` / `Ctrl+Shift+L` | 줄 잘라내기 / 줄 삭제 |
| `Alt+↑` / `Alt+↓` | 줄 위 / 아래로 이동 |
| `Ctrl+Shift+Enter` / `Ctrl+Alt+Enter` | 아래 / 위에 빈 줄 삽입 (`Ctrl+Enter` 는 실행) |
| `Ctrl+←/→`, `Ctrl+Shift+←/→` | 단어 단위 이동 / 선택 |
| `Ctrl+Backspace` / `Ctrl+Delete` | 단어 삭제 |
| `Ctrl+W` | 단어 선택 |
| `Shift+Alt+=` / `Shift+Alt+-` | 선택 영역 확장 / 축소 |
| `Ctrl+]` / `Ctrl+Shift+]` | 짝 괄호로 이동 / 짝 괄호까지 선택 |
| `Ctrl+U` / `Ctrl+Shift+U` | 소문자로 / 대문자로 |
| `Ctrl+M, Ctrl+M` | 커서 위치 블록 접기 / 펼치기 |
| `Ctrl+M, Ctrl+L` / `Ctrl+M, Ctrl+O` / `Ctrl+M, Ctrl+P` | 모두 접기·펼치기 / 정의로 축소 / 모두 펼치기 |
| `Ctrl+G` | 줄로 이동 |
| `Ctrl+T` | 모두 이동 (프로젝트 전환) |
| `F3` / `Shift+F3` / `Ctrl+F3` | 다음 찾기 / 이전 찾기 / 커서 단어 찾기 |
| `Ctrl+↑` / `Ctrl+↓` | 한 줄 스크롤 |
| `Ctrl+Z` / `Ctrl+Y` | 실행 취소 / 다시 실행 |
| `Ctrl+E, Ctrl+W` | 자동 줄 바꿈 |
| `Ctrl+Shift+F9` | 모든 중단점 삭제 |

이름 바꾸기 · 정의로 이동 · 참조 찾기 · 요약 정보는 서버의 Roslyn(C#, VB) · F# 컴파일러 서비스로 동작하며, 지금 파일 안의 기호만 바꿉니다.
웹에서는 브라우저가 가로채는 `Ctrl+W` · `Ctrl+T` · `Ctrl+N` 이 동작하지 않을 수 있습니다.

**화면**: 데스크톱에서는 앱 화면이 제목 표시줄 자리까지 넓어지고(맨 위 막대의 빈 곳을 끌면 창이 움직이고, 두 번 누르면 최대화),
Windows · Linux 에서는 오른쪽 끝에 최소화 · 최대화 · 닫기 단추가 있습니다. Android 에서는 상태 표시줄을 숨기고
카메라 구멍(노치) 영역까지 화면 전체를 씁니다 (가로 화면 · 태블릿도 마찬가지, 위에서 쓸어내리면 잠시 나타남). 둘 다 `설정 → 화면` 에서 끌 수 있습니다
(Linux 는 다시 시작하면 적용). 전체 화면일 때 `설정 → 화면 → 카메라 구멍 위치` 를 고르면(자동 · 없음 · 가운데 · 왼쪽 · 오른쪽)
맨 위 막대의 단추들이 카메라를 피해 놓이고, 휴대폰에서는 언어 버전과 빌드 구성 메뉴가 단추 하나로 합쳐집니다.
`자동` 은 기기가 알려 주는 카메라 위치를 따릅니다.

**입력 데이터**: 아래 패널의 `입력` 탭에서 스위치를 켜면 그 내용이 실행할 때 표준 입력으로 전달되고 끝에 EOF 가 보내집니다.
끄면 실행 중 `콘솔` 탭 아래 입력 줄에서 직접 입력합니다.

**빌드 구성 · Native AOT**: 위쪽 막대의 `Debug` 단추에서 고릅니다 (프로젝트마다 저장).

- Debug: 최적화 없이 `DEBUG` · `TRACE` 정의 / Release: 최적화하고 `TRACE` 만 정의
- Native AOT: 먼저 보통처럼 컴파일해서 오류를 바로 보여 주고, 오류가 없으면 `dotnet publish -p:PublishAot=true` 로
  네이티브 실행 파일을 만들어 실행합니다. 빌드에 몇 초 걸리고, 처음 한 번은 NuGet 에서 컴파일러 패키지를 내려받습니다.
  필요한 것: .NET 11 SDK(설치하거나 `--offline` 빌드) + 네이티브 도구 — Linux 는 `clang`(또는 `gcc`)과 `zlib1g-dev`,
  macOS 는 Xcode 명령줄 도구, Windows 는 Visual Studio 의 "C++를 사용한 데스크톱 개발". Android 에서는 쓸 수 없습니다.
  F# 의 `printf` 계열은 리플렉션을 써서 Native AOT 에서 동작하지 않을 수 있습니다 (`Console.WriteLine`, 보간 문자열 권장).

**디버거**: 줄 번호 왼쪽(거터)을 누르거나 `F9` 로 중단점을 두고, 위쪽 막대의 `디버그` 단추(또는 `F5`)로 실행합니다.
멈추면 그 문장이 노랗게 표시되고, 아래 패널의 `디버그` 탭에 지역 변수와 호출 스택이 나옵니다. 컬렉션 · 객체는 눌러서 펼칩니다.
디버그 중에는 위쪽에 계속 · 일시 중지 · 단계 실행 · 다시 시작 · 중지 단추가 있는 막대가 나타나며, 실행 중에도 중단점을 바꿀 수 있습니다.

- 동작 방식: 서버가 프로그램을 컴파일할 때 문장마다 디버거 호출을 끼워 넣고(줄 번호는 그대로), 프로그램은 로컬 소켓으로
  서버와 통신하며 멈춥니다. 네이티브 디버거가 필요 없어서 Android 와 웹 서버에서도 똑같이 동작합니다.
- 문장 단위로 멈추므로 `for` 의 조건 · 증감식이나 식 중간에서는 멈추지 않습니다. 예외에서 멈췄을 때는 변수를 보여 주지 않습니다.
- `async` 메서드와 반복기(`yield`) 안에서도 멈추고 단계 실행되지만, 호출 스택에서는 부른 쪽 프레임 자리에 표시되고 프로시저 나가기는 그 바깥까지 실행됩니다.
- F# 은 지원하지 않습니다 (디버그로 실행하면 그냥 실행). 디버그 실행은 Native AOT 대신 JIT 로 실행합니다.

**코드 조각**: `설정 → 코드 조각 → 관리` 에서 추가 · 편집합니다. 편집기에서 코드를 선택한 채로 열면 그 코드가 새 코드 조각의 본문이 됩니다.
본문 문법은 `$1`, `${1:기본값}`, `$0`(마지막 커서), `\$`(문자 $). 같은 접두어의 기본 코드 조각보다 내 코드 조각이 우선입니다.

## 빌드

필요한 것: [Flutter](https://flutter.dev) 3.50 이상, Python 3, (서버 개발 시) .NET 11 SDK.
데스크톱 빌드 스크립트는 서버를 빌드할 .NET SDK 를 자동으로 내려받습니다.

### 데스크톱

```bash
scripts/build-desktop.sh               # Linux / macOS → dist/DotPad-linux-x64.tar.gz, dist/DotPad-macos-arm64.zip
pwsh scripts/build-desktop.ps1         # Windows       → dist\DotPad-windows-x64.zip
```

.NET 없이 앱과 서버만 묶습니다 (Linux 기준 약 70MB 압축). 내려받을 런타임 목록과 해시는 `server/dotnet-runtime.json`
(`scripts/runtime-manifest.py` 가 생성). 인터넷 없이 쓸 패키지가 필요하면 `--offline`(Windows `-Offline`)으로 .NET 11 SDK 전체를
넣습니다 (약 260MB, Native AOT 바로 사용 가능).

개발 중에는 서버를 빌드해 두면(`dotnet build server/DotPad.slnx`) `flutter run -d linux|macos|windows` 로 실행한 앱이
`server/DotPad.Server/bin/` 의 서버와 PATH 의 `dotnet` 을 찾아 사용합니다.

### Android

Android 앱은 기기에서 .NET 11 로 바로 컴파일 · 실행합니다 (처음 한 번만 .NET 을 내려받고, 그 뒤로는 인터넷 없이).

- APK 에 들어 있는 것: DotPad.Server(Roslyn · F# 컴파일러), 네이티브 호스트, NDK 로 빌드한 OpenSSL, 내려받을 런타임 목록.
- 내려받는 것: Microsoft 가 배포하는 Android(bionic)용 CoreCLR (`Microsoft.NETCore.App.Runtime.linux-bionic-*`) + ASP.NET Core +
  참조 어셈블리 (nuget.org, 약 60MB → 내부 저장소에 약 150MB). 앱 업데이트 뒤에도 같은 버전이면 그대로 씁니다.
- Android 는 앱 데이터 폴더의 파일을 실행하지 못하게 하므로, `dotnet exec` 역할을 하는 작은 네이티브 호스트
  (`app/android/dotnet/dotpadhost.c`)를 `libdotpadhost.so` 로 넣어 네이티브 라이브러리 폴더에서 실행합니다.
- .NET 이 32비트 ARM 용 런타임을 제공하지 않으므로 `armeabi-v7a` 기기에서는 원격 서버(설정)를 사용합니다.

```bash
scripts/build-android.sh                               # dist/DotPad-android-{arm64-v8a,x86_64,armeabi-v7a}.apk
scripts/build-android.sh https://dotpad.example.com    # 원격 서버 기본 주소도 넣어서 빌드
```

필요한 것: Flutter, .NET 11 SDK, Android SDK + NDK. 런타임 준비만 따로 하려면 `scripts/prepare-android-runtime.sh`.

서명 키를 쓰려면 `app/android/key.properties` 를 만듭니다 (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`). 없으면 디버그 키로 서명됩니다.

### 웹 / 서버 배포

```bash
docker compose up -d --build          # http://localhost:8080
# 또는
docker build -t dotpad . && docker run -p 8080:8080 dotpad
```

이미지 하나에 웹 클라이언트, DotPad.Server, .NET 11 SDK, Native AOT 용 clang 과 컴파일러 패키지가 들어 있습니다. Docker 없이 실행하려면 `scripts/run-server.sh [포트]`.
같은 서버를 Android 앱과 다른 데스크톱 앱에서도 원격 서버로 쓸 수 있습니다(설정 → 컴파일 서버 → 원격 서버).

| 환경 변수 / 옵션 | 기본값 (서버 / 데스크톱) | 설명 |
|---|---|---|
| `ASPNETCORE_URLS`, `--urls` | `http://0.0.0.0:8080` | 수신 주소 |
| `DOTPAD_TOKEN`, `--token` | 없음 | 설정하면 모든 API 요청에 토큰 필요 (앱 설정의 `접속 토큰`) |
| `DOTPAD_RUN_TIMEOUT`, `--run-timeout` | 120 / 0 | 실행 한 번의 제한 시간(초), 0 은 무제한 |
| `DOTPAD_RUN_MEMORY_MB`, `--run-memory` | 512 / 0 | 사용자 프로그램 GC 힙 한도(MB) |
| `DOTPAD_MAX_OUTPUT`, `--max-output` | 2000000 / 0 | 실행 한 번에 보내는 최대 출력 글자 수 |
| `DOTPAD_MAX_RUNS` | 8 / 64 | 동시에 실행할 수 있는 프로그램 수 |
| `DOTPAD_WEB_ROOT`, `--web-root` | `<서버>/wwwroot` | 웹 클라이언트 폴더 |
| `DOTPAD_CONSOLAS` | 없음 | 브라우저 · Android 에 내려줄 Consolas 글꼴 파일 경로 |
| `DOTPAD_DOTNET_ROOT` | 실행 중인 런타임 | 참조 어셈블리를 찾을 .NET 설치 위치 |
| `DOTPAD_NATIVE_AOT` | 켜짐 | `0` 이면 Native AOT 빌드를 끔 (실행마다 빌드에 CPU 를 쓰므로 공용 서버에서 고려) |

> **보안**: DotPad 서버는 접속한 사람이 보낸 코드를 그대로 실행합니다. 공개된 곳에 배포할 때는 반드시
> 컨테이너 격리와 자원 제한(`docker-compose.yml` 참고: 읽기 전용 파일 시스템, 권한 제거, 메모리 · CPU · 프로세스 수 제한),
> HTTPS 리버스 프록시, `DOTPAD_TOKEN` 을 함께 사용하고, 필요하면 컨테이너의 외부 네트워크를 막으세요.

### GitHub Actions

- `CI` (`.github/workflows/ci.yml`): push · PR 마다 서버 빌드와 스모크 테스트, `dart format` · `flutter analyze` · 웹 빌드
- `Release` (`.github/workflows/release.yml`): `v*` 태그를 push 하면 Windows · macOS · Linux 데스크톱, Android APK 를 빌드해
  GitHub Release 에 올리고 Docker 이미지를 `ghcr.io/<owner>/dotpad` 에 올립니다. Actions 화면에서 직접 실행할 수도 있으며,
  이때 `version`(예: `v1.0.0`)을 넣으면 그 버전의 초안(draft) 릴리스를 만들고(GitHub 에서 게시하면 태그가 생김),
  비우면 워크플로 아티팩트만 남깁니다. 아티팩트는 설치 파일마다 따로(압축하지 않은 파일 그대로) 올라가므로
  필요한 것만 받으면 됩니다 (예: `DotPad-android-arm64-v8a.apk`).
  Android 서명 키는 `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` 시크릿으로 넣습니다.
  **이 시크릿이 없으면 빌드할 때마다 임시 키로 서명되어 새 APK 가 설치된 앱을 업데이트하지 못합니다** (워크플로가 경고를 띄움).
  키 만들기: `keytool -genkeypair -keystore dotpad-release.jks -storetype PKCS12 -keyalg RSA -keysize 4096 -validity 36500 -alias dotpad`
  → `base64 -w0 dotpad-release.jks` 결과를 `ANDROID_KEYSTORE_BASE64` 에, 비밀번호를 두 비밀번호 시크릿에, `dotpad` 를 `ANDROID_KEY_ALIAS` 에.
  키 파일은 따로 안전하게 보관하세요(잃어버리면 더는 업데이트할 수 없음). 저장소에는 절대 올리지 마세요.
  Android 버전 코드는 릴리스 워크플로 실행 번호라서 릴리스마다 커지고, 버전 이름은 입력한 `version` 을 따릅니다.

## 글꼴과 라이선스

- [Outfit](https://github.com/Outfitio/Outfit-Fonts) (SIL OFL 1.1): ASCII 범위(U+0020–U+007E)만 남긴 정적 400/500/600/700 굵기
- [SUIT](https://github.com/sun-typeface/SUIT) (SIL OFL 1.1): Regular / Bold
- **Consolas** 는 Microsoft 글꼴이라 함께 배포하지 않습니다. Windows 에서는 시스템 글꼴을 사용하고,
  다른 플랫폼에서는 연결된 서버가 `DOTPAD_CONSOLAS` 로 글꼴을 제공하면(사용 권한이 있는 경우) 내려받아 쓰고, 없으면 대체 글꼴을 씁니다.
- [re_editor](https://github.com/reqable/re-editor) (MIT): `app/third_party/re_editor` 에 수정본 포함
- Roslyn (MIT), F# Compiler Service (MIT), .NET (MIT)
