# Proxy Switch

[English](README.md)

운영 중인 웹사이트의 주소는 그대로 두고, 고른 HTTPS 요청만 로컬 개발 서버나 다른 서버로 보내는 macOS용 프록시 앱입니다.

메뉴 막대에서 켜고 끄며, 터미널에서 쓰는 명령줄 도구 `pxs` 가 함께 들어 있습니다.

![규칙 목록](docs/images/panel.ko.png)

## 이럴 때 씁니다

- **로컬 개발:** 브라우저에서 `app.example.com` 을 열면 `localhost:3000` 에서 돌고 있는 화면이 뜹니다.
- **특정 경로만 바꾸기:** 고른 경로의 요청만 스테이징 서버로 보냅니다.
- **요청 헤더 붙이기:** 서버와 주소는 그대로 두고 요청에 헤더만 더합니다.

규칙에 걸린 사이트만 프록시를 거치고, 나머지 트래픽은 건드리지 않습니다.

## 설치

macOS 26 이상, Apple Silicon 과 Intel 모두 됩니다.

1. [릴리즈](https://github.com/ukkiee/proxy-switch/releases)에서 `.dmg` 를 받아 Proxy Switch 를 응용 프로그램 폴더로 옮깁니다.
2. 처음 열 때 macOS 가 막으면 시스템 설정 → 개인정보 보호 및 보안 → 그래도 열기를 누릅니다.
3. 안내에 따라 인증서를 승인합니다. 한 번만 하면 됩니다.

HTTPS 요청을 다루려면 인증서가 필요합니다. 인증서는 이 Mac 에서 만들고 밖으로 내보내지 않습니다.

## 사용 방법

메뉴 막대의 Proxy Switch 아이콘을 눌러 규칙을 추가하고 스위치를 켭니다. 앱은 Mac 의 선호 언어 첫 항목이 한국어면 한국어, 아니면 영어로 나옵니다.

![규칙 편집](docs/images/edit.ko.png)

| 항목 | 설명 | 예시 |
|---|---|---|
| 패턴 | 규칙을 적용할 도메인이나 경로 | `app.example.com`, `*.example.com/api` |
| 대상 | 요청을 보낼 서버 주소나 포트 | `3000`, `localhost:3000`, `https://staging.example.com` |
| 메모 | 규칙 목록에서 패턴 위에 보이는 이름 | 로컬 개발, 스테이징 테스트 |

원래 서버로 보내면서 헤더만 바꾸려면 대상에서 "실서버 유지"를 고릅니다.

## 명령줄 도구

터미널에서도 `pxs` 로 규칙을 추가하고 프록시를 켜고 끕니다.

```sh
pxs map app.example.com 3000  # 로컬 서버로 보내는 규칙 추가
pxs on                        # 켜기
pxs status                    # 상태 확인
pxs off                       # 끄기
```

전체 명령과 옵션은 `pxs --help` 로 봅니다. 모든 명령에 `--json` 을 붙일 수 있어 스크립트나 AI 에이전트에 물리기 좋습니다.

## 소스에서 빌드하기

```sh
swift test          # 테스트 실행
scripts/bundle.sh   # 앱 빌드
```

빌드가 끝나면 `dist/Proxy Switch.app` 이 생깁니다.
