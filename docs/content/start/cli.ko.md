+++
title = "CLI"
description = "사이트를 만들고, 빌드하고, 서빙하는 명령"
weight = 3
toc = true
+++

Hwaro는 사이트를 만들고, 빌드하고, 서빙하는 명령을 제공합니다.

## 전역 플래그

이 플래그들은 모든 최상위 명령에서 동작하며 CLI가 터미널에 출력하는
방식을 제어합니다. 스크립트, CI 로그, 깔끔한 출력이 필요한 AI 에이전트에
특히 유용합니다.

| 플래그 / 환경 변수 | 설명 |
|----------------|-------------|
| `-q`, `--quiet` | 정보성 출력과 시작 배너를 숨김. 경고와 오류는 stderr에 계속 표시. 명령이 출력하려는 결과(`--help`, `tool list` / `tool stats` / `tool unused-assets` / `tool urls` / `--list-*` 같은 목록, 버전, 자동 완성 스크립트)는 `--quiet`에서도 stdout에 출력됨 |
| `NO_COLOR` (env) | 비어 있지 않은 값이면 모든 명령 출력에서 ANSI 색상 코드를 제거. [no-color.org](https://no-color.org)의 도구 공통 규약을 따름 |
| `GC_MARKERS` (env) | GC 마커 스레드 수. `hwaro build`에 한해 Hwaro가 `1`을 기본값으로 지정합니다. 직접 export 하면 덮어쓸 수 있습니다. 다른 명령은 가비지 컬렉터의 기본 동작을 그대로 씁니다 |
| `GC_INITIAL_HEAP_SIZE` (env) | GC 초기 힙 크기. `hwaro build`에 한해 Hwaro가 `40M`을 기본값으로 지정하며 힙은 필요에 따라 더 커질 수 있습니다. 직접 export 하면 덮어쓸 수 있습니다. `--memory-limit` / `HWARO_MEMORYLIMIT`가 설정되어 있으면 자동으로 건너뜁니다 |

stdout이 TTY가 아니면(예: `cat`으로 파이프, 파일로 리디렉션, 대부분의
CI 환경) 색상은 자동으로 꺼집니다. 어디서든 색상을 강제로 끄려면
`NO_COLOR=1`만 설정하면 됩니다. 별도 플래그는 필요 없습니다.

```bash
# 스크립트·CI용 무음 빌드 — 경고와 오류만 표시됨
hwaro build --quiet

# stdout이 TTY여도 ANSI 이스케이프 없는 일반 텍스트 출력
NO_COLOR=1 hwaro doctor
```

### 오류 분류

분류된 실패 경로는 안정적인 오류 코드와 그에 대응하는 프로세스 종료
코드를 함께 내보냅니다. 스크립트, CI, 에이전트가 사람 대상 메시지를
파싱하지 않고도 안정적으로 분기할 수 있습니다.

텍스트 모드에서는 오류 줄 앞에 코드가 붙습니다:

```
Error [HWARO_E_USAGE]: missing <path> argument
```

`--json`에서는 분류된 오류가 대신 stdout에 구조화된 페이로드로
출력됩니다. (`--quiet`는 정보성 출력만 숨깁니다. 오류는 그대로
stderr에 사람이 읽는 `Error [CODE]: …` 형태로 남으므로, 기계가 읽을
수 있는 실패 출력이 필요하면 `--json`과 함께 사용합니다.)

`init`, `build`, `serve`는 `-qj`처럼 짧은 플래그를 묶어서 사용할 수
있습니다. 이 플래그를 지정하면 인자와 옵션의 검증 오류도 JSON으로 출력됩니다.

```json
{
  "status": "error",
  "error": {
    "code": "HWARO_E_USAGE",
    "category": "usage",
    "message": "missing <path> argument",
    "hint": "Usage: hwaro new <path> [options] — run 'hwaro new --help' for details."
  }
}
```

분류되지 않은 실패는 기존 `Error: <message>` 형식과 종료 코드 `1`을
그대로 유지하므로, 이 규약은 기존 동작에 순수하게 추가만 됩니다.

| 코드 | 분류 | 종료 코드 | 설명 |
|------|----------|------|-------------|
| `HWARO_E_USAGE` | usage | 2 | 잘못되거나 누락된 플래그, 필수 인자 누락, 알 수 없는 명령 |
| `HWARO_E_CONFIG` | config | 3 | `config.toml` 누락, 파싱 불가 또는 유효하지 않음 |
| `HWARO_E_TEMPLATE` | template | 4 | Crinja 템플릿 렌더링 오류 |
| `HWARO_E_CONTENT` | content | 5 | 콘텐츠 파일 파싱 오류, 유효하지 않은 프론트 매터 |
| `HWARO_E_IO` | io | 6 | 파일시스템 접근 오류 (디렉터리 없음, 권한 거부), 배포 명령 또는 동기화 실패 |
| `HWARO_E_NETWORK` | network | 7 | 원격 스캐폴드 또는 원격 데이터 가져오기 실패 |
| `HWARO_E_INTERNAL` | internal | 70 | 복구 불가능한 버그 또는 예기치 않은 상태 |
| *(미분류)* | — | 1 | 기존/일반 실패 경로 |
| *(성공)* | — | 0 | 명령 정상 완료 |

## 명령

### init

새 사이트를 만듭니다:

```bash
hwaro init                    # 기본값으로 즉시 초기화
hwaro init my-site            # my-site/에 초기화
hwaro init --wizard           # 대화형 위저드(TTY): 스캐폴드, 제목
hwaro init my-site --wizard   # 위저드; 디렉터리 프롬프트 생략 (경로는 인자 사용)
hwaro init my-site --scaffold blog
hwaro init my-site --scaffold docs
hwaro init my-site --scaffold book
```

`hwaro init my-site`로 사이트를 만든 뒤에는 `cd my-site`로 이동하여
`hwaro build`나 `hwaro serve`를 실행합니다.

`init`이 `.gitignore`를 만들 때는 `config.toml`에 지정된 프로젝트 내부의 빌드 출력
디렉터리도 추가합니다. `--force`로 기존 설정을 보존할 때도 해당 설정을 읽습니다.
무시 규칙을 만들 때 환경변수와 기본값을 해석합니다.
절대 경로가 프로젝트 안을 가리키면 프로젝트 기준 상대 경로로 기록합니다.

**대화형 모드:**

대화형 터미널에서 `--wizard`를 주면 안내 흐름이 열립니다. 디렉터리,
스캐폴드, 사이트 제목을 차례로 묻고, 요약을 보여 준 뒤 확인을 받고
나서야 파일을 씁니다. 경로 인자를 함께 주면(`hwaro init my-site --wizard`)
위저드는 디렉터리 프롬프트를 건너뛰고 그 경로를 그대로 사용합니다.
제목이 올바른 UTF-8이 아니면 요약을 보여 주기 전에 다시 입력받습니다.
`$SITE_NAME`처럼 제목에 입력한 달러 기호는 그대로 보존됩니다.
원격 스캐폴드를 사용하거나 `--force`로 기존 `config.toml`을 보존할 때는
요약에 설정 출처를 표시하고 제목 입력을 건너뜁니다.

`--wizard` 없이 실행하면 `hwaro init`은 기본값으로 즉시 초기화합니다.
스크립트와 CI가 기존에 의존하던 동작 그대로입니다.

모든 스캐폴드는 읽는 사람의 OS 색상 모드를 자동으로 따릅니다(공유 토큰
시스템이 CSS `light-dark()` 쌍을 사용). 스타일이 있는 스캐폴드에는
auto → light → dark로 순환하며 선택을 `localStorage`에 기억하는 헤더
테마 전환 버튼이 들어 있습니다. 한 가지 모드로 고정하려면
`css/style.css` 끝에 `:root { color-scheme: dark; }`(또는 `light`)를
추가합니다.

GitHub 저장소의 원격 스캐폴드도 사용할 수 있습니다:

```bash
# GitHub 축약형
hwaro init my-site --scaffold github:user/repo
hwaro init my-site --scaffold github:user/repo/docs

# 전체 URL
hwaro init my-site --scaffold https://github.com/user/repo
hwaro init my-site --scaffold https://github.com/user/repo/tree/main/docs
```

원격 URL 형식이 잘못되면 파일을 만들기 전에 `HWARO_E_USAGE` 오류로 종료합니다.
Hwaro는 스캐폴드를 내려받기 전에 로컬 대상 경로를 확인합니다. `--clean`을 지정해도 다운로드가 성공한 뒤에만 기존 파일을 삭제합니다.

원격 스캐폴드는 저장소에서 `config.toml`, `templates/`, `static/`,
`data/`, `i18n/`, `archetypes/`, 콘텐츠 구조를 가져옵니다. TOML, YAML 또는 JSON
프론트 매터가 있는 페이지는 메타데이터를 유지하고 본문을 생략합니다.
프론트 매터가 없는 페이지는 마크다운을 그대로 유지합니다. `/tree/<branch>/` URL은 해당 브랜치를
가져오고, 그 외에는 저장소의 기본 브랜치를 사용합니다. 파일 하나라도
내려받지 못하면 아무것도 쓰지 않고 `HWARO_E_NETWORK`로 종료합니다.
API 요청 제한을 피하거나 비공개 저장소에서 가져오려면 `GITHUB_TOKEN`
환경 변수를 설정합니다.

`templates/shortcodes/` 아래에 있는 파일의 하위 디렉터리 구조도 유지합니다.
저장소 파일명의 퍼센트 표기가 유지되므로 `logo%20dark.svg`와 `logo dark.svg`는 별개의 파일로 생성됩니다.

원격 스캐폴드는 파일 2,000개, 모두 합쳐 100MiB, 파일당 20MiB까지 받을 수 있고 10분 안에 내려받아야 합니다. 하나라도 넘으면 `init`은 아무것도 쓰지 않고 멈춥니다. 하위 디렉터리(`github:owner/repo/path`)를 지정하면 덜 받습니다.

Hwaro는 선택한 브랜치나 태그를 커밋으로 해석합니다. 다운로드 중 브랜치가 바뀌어도 모든 스캐폴드 파일을 같은 커밋에서 가져옵니다.
GitHub가 재귀 파일 목록을 잘라 보내면 Hwaro는 선택한 스캐폴드의 디렉터리를 하나씩 조회합니다. 개별 디렉터리 목록도 불완전하면 파일을 쓰기 전에 초기화를 중단합니다.

원격 스캐폴드에 `config.toml`이 있으면 원본 언어 설정과 번역 파일을
유지합니다. `--include-multilingual`은 Hwaro가 원격 스캐폴드의 설정을
생성할 때 적용되며, 없는 번역 파일을 채웁니다.

**옵션:**

| 플래그 | 설명 |
|------|-------------|
| --scaffold TYPE | 내장 스캐폴드(`simple`, `bare`, `blog`, `docs`, `book`) 또는 원격 소스(`github:user/repo[/path]`, URL). 여러 번 지정하면 마지막 값을 사용 |
| --wizard | 대화형 위저드 실행 (TTY 전용) |
| --agents MODE | AGENTS.md 콘텐츠 모드: `remote`(가벼움, 기본값) 또는 `local`(전체 레퍼런스 내장) |
| -f, --force | 디렉터리가 비어 있지 않아도 강제로 생성 (기존 파일은 유지) |
| --clean | 스캐폴드 전에 대상의 기존 파일을 삭제 (`--force` 포함. 파일시스템 루트, 홈 디렉터리, Git 메타데이터 경로, 하위 디렉터리를 포함해 `.git` 항목이 있는 대상은 거부) |
| --skip-agents-md | AGENTS.md 파일 생성 생략 |
| --skip-sample-content | 샘플 콘텐츠 생략. 스캐폴드 내비게이션이 가리키는 페이지(홈, 섹션 인덱스, About 등)는 프론트 매터만 있는 스텁으로 생성 |
| --skip-taxonomies | 택소노미 설정과 템플릿 생략 |
| --include-multilingual LANGS | 두 개 이상의 언어 코드로 다국어 지원 활성화 (예: `en,ko,ja`). 빈 목록은 사용법 오류입니다. 중복 코드는 경고와 함께 제거됩니다 |
| --minimal-config | 주석과 선택 섹션 없는 최소 `config.toml` 생성 (`--full-config`와 함께 쓸 수 없음) |
| --full-config | 모든 주석과 선택 섹션을 포함한 전체 `config.toml` 생성 (탐색성 최대). `--force`로 유지되는 기존 `config.toml`은 수정하지 않음 |
| --list-scaffolds | 사용 가능한 내장 스캐폴드 목록 출력 후 종료 |
| -q, --quiet | 정보 출력과 배너 숨김 (오류는 stderr로 계속 출력) |
| -j, --json | 기계가 읽을 수 있는 JSON 출력: `--list-scaffolds`와 함께면 스캐폴드 목록, 그 외에는 `{"status","path","scaffold","files_created"}` 결과 |

짧은 옵션은 묶어서 쓸 수 있습니다. 예를 들어 `hwaro init my-site -fj`는
강제 초기화 결과를 JSON으로 출력합니다.

경로에 올바른 UTF-8로 해석할 수 없는 바이트가 있으면 JSON 출력에서 대체 문자로
표시합니다. 파일시스템 경로에는 원래 바이트를 사용합니다.

대상 디렉터리가 이미 있으면 `--clean`은 삭제 전에 실제 경로를 확인하고 같은
디렉터리에 스캐폴드를 생성합니다. 심볼릭 링크나 `..`를 포함한 경로에도
이 규칙이 적용됩니다. JSON 결과의 `path`는 스캐폴드를 생성한 디렉터리를
가리킵니다.

`--clean`이 항목 삭제를 완료하지 못하면 실패한 항목과 이미 삭제한 최상위
항목 수를 표시하고 스캐폴드를 만들기 전에 중단합니다. 표시된 파일 시스템
오류를 해결한 뒤 명령을 다시 실행하면 작업을 마칠 수 있습니다.

`init`은 심볼릭 링크를 따라 대상 디렉터리 밖으로 이어지는 스캐폴드 파일이나 디렉터리는
만들지 않습니다. 쓰기 전에 모든 대상 경로를 먼저 확인하므로 거부된 실행은 대상 디렉터리를
건드리지 않습니다. 이미 있는 항목은 그대로 두므로, 예를 들어 `templates/`가 외부의 공용 테마를
가리키더라도 그 링크를 통해 새로 쓸 파일이 없으면 `init --force`는 정상 동작합니다.

필요한 디렉터리 경로에 파일이 있거나, 스캐폴드 파일을 만들 경로에 디렉터리나
일반 파일이 아닌 항목이 있으면 파일을 쓰기 전에 충돌을 알립니다.

### new

새 콘텐츠 파일을 만듭니다:

```bash
hwaro new                                     # 대화형 위저드(TTY): 모든 항목을 프롬프트로 입력
hwaro new content/about.md
hwaro new content/blog/my-post.md
hwaro new posts/my-post.md -a posts
hwaro new my-post.md --section blog --draft --tags "go,web" --date 2026-03-22
```

프론트 매터 템플릿이 채워진 마크다운 파일을 만듭니다. 커스터마이즈
가능한 템플릿인 **아키타입**을 지원합니다.

**대화형 모드:**

대화형 터미널에서 `<path>` 없이 `hwaro new`를 실행하면 안내 위저드가 열립니다.
제목, 설명, (제목과 섹션에서 만들어 낸) **추천 경로**, 태그, 날짜, 초안 여부,
아키타입을 차례로 묻고, 요약을 보여 준 뒤 확인을 받고 나서 파일을 씁니다.
이미 넘긴 플래그는 해당 프롬프트를 미리 채우므로 `hwaro new -t "My Post"`는
나머지만 묻습니다. 마지막 확인에서 `Ctrl-D`를 누르거나 `n`으로 답하면 아무것도
만들지 않고 취소합니다.

위저드는 비대화형 컨텍스트(파이프, CI, 에이전트, `--json`, `--quiet`)에서는
절대 실행되지 않고 대신 분류된 `HWARO_E_USAGE` 오류를 출력하므로, 스크립트
호출은 예측 가능하게 유지됩니다. `<path>`를 주면 위저드를 건너뜁니다. 대화형
터미널에서는 일치하는 [콘텐츠 스키마](/ko/writing/schema/)에 필요한 필드가
빠져 있으면 해당 값을 묻습니다. `--field`로 필요한 값을 넘기면 바로 생성합니다.

**옵션:**

| 플래그 | 설명 |
|------|-------------|
| -t, --title TITLE | 콘텐츠 제목 |
| --date DATE | 콘텐츠 날짜 (기본값: 현재, 예: `2026-03-22`) |
| --draft | 초안으로 표시 |
| --tags TAGS | 쉼표로 구분한 태그 |
| --field KEY=VALUE | 일치하는 콘텐츠 스키마의 필드 값 설정 (반복 사용 가능) |
| -s, --section NAME | 섹션 디렉터리 (예: `blog`, `docs`) |
| -a, --archetype NAME | 사용할 아키타입 |
| --bundle | 단일 파일 대신 리프 번들 디렉터리(`foo/index.md`) 생성 |
| --no-bundle | 단일 파일(`foo.md`) 강제; `[content.new].bundle = true`보다 우선 |
| --list-archetypes | 현재 프로젝트의 아키타입 목록 출력 후 종료 |
| -j, --json | 기계가 읽을 수 있는 JSON 출력 (아키타입 목록과 분류된 오류) |

`hwaro new`는 `content/` 안에서 확인할 수 없는 경로(디렉터리 밖으로 이어지는 심볼릭 링크 포함)를 거부합니다.

다국어 사이트에서는 번역 접미사를 인식합니다. `hwaro new posts/hello.ko.md`는 페이지 제목을 "Hello"로 하고, `--bundle`과 함께 쓰면 `hello` 번들의 번역인 `posts/hello/index.ko.md`를 만듭니다.

**아키타입:**

아키타입은 새 콘텐츠의 기본 프론트 매터를 정의하는 `archetypes/` 디렉터리의 템플릿 파일입니다:

- `archetypes/default.md` - 모든 콘텐츠의 기본 템플릿
- `archetypes/posts.md` - `hwaro new posts/...`에 사용
- `archetypes/tools/develop.md` - `hwaro new tools/develop/...`에 사용

아키타입 파일은 플레이스홀더를 지원합니다: `{{ title }}`, `{{ date }}`, `{{ draft }}`, `{{ tags }}`, `{{ description }}`

아키타입 예시 (`archetypes/posts.md`):
```
---
title: "{{ title }}"
date: {{ date }}
draft: false
tags: []
---

# {{ title }}
```

아키타입 매칭 우선순위:
1. 명시적 `-a` 플래그 (예: `-a posts`는 `archetypes/posts.md` 사용)
2. 경로 기반 매칭 (예: `posts/hello.md`는 `archetypes/posts.md` 확인)
3. 중첩 경로는 상위 아키타입을 시도 (예: `tools/dev/x.md`는 `tools/dev.md`, 그다음 `tools.md`)
4. `archetypes/default.md`로 대체
5. 아키타입이 없으면 내장 템플릿 사용

### build

사이트를 `public/`으로 빌드합니다:

```bash
hwaro build
hwaro build --drafts
hwaro build --minify
hwaro build -i /path/to/my-site
hwaro build -i /path/to/my-site -o ./dist
```

**옵션:**

| 플래그 | 설명 |
|------|-------------|
| -i, --input DIR | 빌드할 프로젝트 디렉터리 (기본값: 현재 디렉터리) |
| -o, --output DIR | 출력 디렉터리 (기본값: public) |
| --base-url URL | `config.toml`의 `base_url`을 일시적으로 오버라이드. `base_url`이 기본값 없이 설정되지 않은 환경 변수(`"${SITE_URL}"`)를 가리키면 이 플래그 없이는 빌드가 `HWARO_E_CONFIG`로 멈춥니다 |
| -e, --env ENV | 환경 이름 (`config.<env>.toml` 오버라이드 로드, `HWARO_ENV`로도 지정) |
| -d, --drafts | 초안 콘텐츠 포함 |
| --include-expired | 만료된 콘텐츠 포함 |
| --include-future | 미래 날짜 콘텐츠 포함 |
| --at TIME | 시간대가 있는 ISO 8601 시각을 기준으로 발행 미리보기 |
| --minify | 출력 파일 압축(minify) (아래 참고) |
| --no-parallel | 병렬 처리 끄기 |
| --jobs N | 동시 렌더 워커 수. 기본값은 자동이며 사이트의 리스팅 fan-out에서 산정 (아래 참고) |
| --cache | 증분 빌드 캐시 사용 (아래 참고) |
| --explain-cache | 다시 렌더링할 페이지와 첫 번째 캐시 무효화 사유 표시 |
| --full | 캐시를 비우고 전체 재빌드 강제 |
| --skip-highlighting | 구문 강조 끄기 |
| --skip-og-image | 자동 OG 이미지 생성 생략 |
| --skip-image-processing | 이미지 리사이즈와 LQIP 생성 생략 |
| --skip-cache-busting | CSS/JS 리소스의 캐시 버스팅 쿼리 파라미터 끄기 |
| --stream | 메모리 사용을 줄이는 스트리밍 빌드 사용 |
| --memory-limit SIZE | 스트리밍 빌드 메모리 제한 (예: `2G`, `512M`) |
| -v, --verbose | 상세 출력 |
| --profile | 단계별·템플릿별 빌드 시간 출력 |
| --debug | 빌드 후 디버그 정보 출력 |
| -j, --json | 로그 대신 JSON 요약 하나(`{"status","pages_generated","duration_ms","cache_hits","raw_files_processed","pages_not_published"}`)를 stdout에 출력. `--quiet` 포함 |

`--at`을 지정하면 선택한 시각을 표시합니다. JSON 결과 또는 준비 이벤트에는 `publication_at` 필드가 추가됩니다. 예제는 [예약 발행 미리보기](/ko/writing/pages/#preview-scheduled-content)를 참고하세요.

**출력 디렉터리에 대해:** 전체 빌드는 빈 출력 디렉터리에서 시작하지만, hwaro는
자신이 책임질 수 있는 디렉터리만 비웁니다. 프로젝트 옆의 관례적인 `public/`,
`hwaro serve`가 쓰는 `.hwaro/serve`, 그리고 이전 빌드에서 hwaro가 직접 만들었거나
비어 있는 상태로 발견한 디렉터리입니다. 다른 파일이 이미 들어 있는 디렉터리를
`-o`로 지정하면(`-o ~/Documents/site`, 번들러와 공유하는 `dist/` 등) 그 파일들은
그대로 두고 사이트를 그 안에 씁니다. 이때 이전 빌드의 파일이 남아 있을 수 있다는
경고가 출력됩니다. 한 번 디렉터리를 비워 주면 이후부터는 hwaro가 관리합니다.
파일시스템 루트, 홈 디렉터리, 프로젝트 자체와 입력 디렉터리(`content/`,
`templates/`, `static/` 등)는 아예 거부됩니다.

**`--stream` / `--memory-limit` (스트리밍 빌드):**

페이지가 수천 개인 사이트에서는 렌더링된 HTML을 전부 메모리에 올리면 메모리 사용량이 커질 수 있습니다. 스트리밍 빌드는 Render 단계에서 페이지를 배치 단위로 처리하고, 각 배치를 디스크에 쓴 뒤 렌더링된 HTML을 해제합니다.

- `--stream`은 기본 배치 크기 500페이지로 스트리밍을 켭니다.
- `--memory-limit SIZE`는 스트리밍을 켜고 주어진 제한에 맞춰 배치 크기를 자동 계산합니다(휴리스틱: 페이지당 약 50KB). `G`, `M`, `K` 접미사를 받습니다(예: `2G`, `512M`, `256K`).
- 대체 수단으로 `HWARO_MEMORYLIMIT` 환경 변수도 설정할 수 있습니다. CLI 플래그가 환경 변수보다 우선합니다.

| `--stream` | `--memory-limit` | `HWARO_MEMORYLIMIT` | 결과 |
|---|---|---|---|
| - | - | - | 일반 빌드 |
| yes | - | - | 스트리밍, 배치=500 |
| - | 2G | - | 스트리밍, 배치≈20000 |
| - | - | 1G | 스트리밍, 배치≈10000 |
| yes | 512M | - | 스트리밍, 배치≈5000 |
| - | 2G | 1G | CLI 우선 (2G) |

빌드 결과물은 동일합니다. 스트리밍은 빌드 중 메모리 사용량에만 영향을 줍니다.

**`--minify`:**

이 플래그는 생성된 파일을 줄이되 압축 전 출력과 시각적으로 동일하게 유지합니다:

- **HTML**: 주석을 제거하고(조건부 주석, SSI 지시문, `<!-- more -->`는 보존), 줄 끝 공백을 지우고, 태그 내부 공백을 접고(속성 사이 연속 공백은 한 칸으로, 따옴표로 감싼 속성 값은 그대로), 태그 사이 공백은 이웃 요소 분류에 따라 접습니다. 어느 한쪽 이웃이라도 블록 레벨 요소면 공백을 완전히 제거합니다(블록 형제의 시작·끝·사이 공백은 어차피 브라우저가 접습니다). 양쪽 이웃이 *모두* 인라인일 때만 한 칸을 남겨 `<a>x</a> <a>y</a>`처럼 눈에 보이는 간격을 보존합니다. 아무것도 렌더링하지 않는 요소(`<script>`, `<style>`, `<noscript>`, `<meta>`, `<link>`, `<base>`, `<source>`, `<track>`)는 어느 쪽에도 속하지 않습니다. 옆의 공백이 인라인 내용을 구분하면 남기고(두 단어 사이에 이런 요소가 연달아 있어도 단어 사이 간격은 유지), 그 밖의 경우에는 `<head>`의 태그 줄처럼 제거합니다.
- **JSON**: 원본 JSON 파일에서 서식용 공백과 줄바꿈을 제거하고 숫자의 정밀도를 유지합니다.
- **XML**: 자식 요소 사이의 들여쓰기를 제거합니다. 혼합 콘텐츠, 처리 지시문, `xml:space="preserve"` 범위의 공백은 유지합니다.

공백에 민감한 요소(`<pre>`, `<code>`, `<textarea>`, `<script>`, `<style>`, `<svg>`, `<math>`, `<noscript>`, `<title>`, `<iframe>`)는 공백 처리 전에 추출했다가 그대로 복원하므로 내용을 절대 건드리지 않습니다.
중첩 요소는 가장 바깥쪽 닫는 태그까지 보존합니다. 따옴표로 감싼 속성 값, 스크립트 등의 원시 텍스트, CDATA 안에 있는 닫는 태그 모양의 문자열은 무시합니다.
이 요소를 찾을 때 일반 HTML 주석 안에 있는 태그 모양의 텍스트는 주석의 일부로 처리합니다.

더 공격적인 축소(속성 따옴표 처리, 엔티티 축약 등)가 필요하면 `html-minifier-terser`나 `minify-html` 같은 전용 도구로 `public/`을 후처리합니다.

**`--cache` (증분 빌드):**

켜면 Hwaro가 파일 수정 시각과 콘텐츠 체크섬을 프로젝트 루트의 `.hwaro_cache.json` 파일에 기록합니다. 이후 빌드에서는 지난 빌드 이후 바뀐 파일만 다시 렌더링합니다. 캐시는 템플릿·설정·`data/` 체크섬도 추적합니다. `config.toml`(또는 `--env` 오버라이드)이나 `data/` 파일이 바뀌면 모든 항목이 무효화되어 전체 페이지가 재빌드되고, 템플릿을 고치면 그 파일을 쓰는 페이지만 재빌드됩니다(`[build] template_deps = false`이거나 템플릿이 동적 `include`/`extends`를 쓰면 전체 페이지).

`--full`을 `--cache`와 함께 쓰면 깨끗하게 재빌드하면서도 다음 실행을 위한 캐시는 저장합니다:

```bash
hwaro build --cache --full
```

**재빌드 사유 확인**

`hwaro build --cache --explain-cache`는 렌더링 대상으로 선택한 페이지마다 처음 일치한 사유 한 가지와 사유별 개수를 보여줍니다. `[build] cache = true`라면 `--cache`를 생략할 수 있습니다.

`--json`을 추가하면 `cache_explanation`에 전체 캐시 무효화 사유인 `global_reason`(없으면 `null`), 사유별 `counts`, `content/` 기준 경로순으로 정렬한 `pages`(`path`, `reason`)가 포함됩니다. `render = false`인 페이지와 출력 경로 충돌로 제외된 페이지는 집계하지 않습니다. 캐시가 모두 적중하면 `pages`는 비어 있습니다. 이 옵션을 끄면 기존 JSON 형식이 유지됩니다.

`template_changed`인 페이지의 `changed_templates`에는 중첩된 include를 비롯해 현재 페이지가 사용하는 템플릿 중 변경된 파일이 표시됩니다. 사이트 전체가 `templates_changed`로 무효화되면 `cache_explanation`에 목록을 한 번만 표시합니다. 경로는 프로젝트 기준으로 정렬됩니다. 캐시 빌드는 `--explain-cache` 사용 여부와 관계없이 사이트당 한 벌의 템플릿 해시를 저장합니다. 이전 캐시에 해시가 없거나 변경된 템플릿을 특정할 수 없으면 목록을 생략합니다.

처음 보는 파일은 `no_entry`, 본문 변경은 `source_changed`, 의존 템플릿 변경은 `template_changed`, 관련 페이지 변경은 `relations_changed`로 표시합니다. 출력 파일이 사라지면 `output_missing`, 크기가 바뀌면 `output_size_changed`가 표시됩니다. 크기가 같아도 출력 경로나 함께 생성하는 파일 형식이 바뀌면 `output_path_changed`가 표시될 수 있습니다. 캐시 파일이 비었거나 형식이 잘못됐거나 같은 소스가 여러 번 기록돼 있으면 전체를 다시 빌드합니다. `config_changed`는 설정, 데이터, 렌더링 옵션을 함께 검사한 결과입니다.

자세한 내용은 [증분 빌드](/ko/features/incremental-build/)를 참고합니다.

**`--jobs` (렌더 동시성):**

기본적으로 Hwaro는 사이트의 **리스팅 fan-out**(페이지 하나를 렌더링할 때 사이트 전역 컬렉션에서 만들어내는 페이지 객체 수)을 기준으로 동시 렌더 워커 수를 정합니다. `--jobs N`은 그 값을 직접 지정합니다. 생성 결과물은 절대 바뀌지 않고, 한 번에 렌더링하는 페이지 수만 달라집니다.

유효한 병렬성의 상한을 결정하는 건 코어 수가 아니라 이 fan-out입니다. `{% for p in site.pages %}`나 `{% for p in section.pages %}` 반복은 항목마다 객체를 하나씩 할당하는데, 워커가 일정 수를 넘어가면 가비지 컬렉터의 전역 할당 락이 이 작업을 직렬화해서 추가 워커는 경합만 늘립니다. 그래서 자동 산정 값은 다음과 같습니다.

| 페이지 렌더 1회당 만들어지는 항목 수 | 워커 |
|---|---|
| 500 이상 (예: 대형 사이트에서 `page` 템플릿이 전체 페이지를 나열) | 1 |
| 100–499 | 2 |
| 100 미만 (대부분의 사이트) | 최대 4 |

전체 페이지를 나열하는 홈페이지 한 장은 여기에 걸리지 않습니다. 추정치는 렌더링되는 페이지들의 평균이라, 값싼 페이지 수천 장 사이에 비싼 리스팅 페이지가 하나 있어도 사이트는 빠른 경로에 남습니다.

```bash
hwaro build --jobs 4   # 자동 산정 값을 직접 지정
```

자동 모드로 새 출력 디렉터리에 빌드할 때는 처음에 최대 두 워커가 동시에 페이지 디렉터리를 만들고 기본 출력 파일을 씁니다. 쓰기가 꾸준히 빠르면 세 워커까지 허용하고, 지연이 이어지면 다시 두 워커로 줄입니다. 다른 워커는 템플릿 렌더링을 계속할 수 있습니다. `--jobs N`을 직접 지정하면 이 쓰기 제한은 적용되지 않습니다. `--no-parallel`과 함께 쓰면 `--jobs`는 효과가 없습니다.

**`-i, --input`:**

지정하면 Hwaro가 빌드 전에 작업 디렉터리를 해당 경로로 바꿉니다. 먼저 `cd`하지 않고도 다른 디렉터리에 있는 사이트를 빌드할 수 있습니다.

- 모든 사이트 소스(`config.toml`, `content/`, `templates/`, `static/`)를 입력 디렉터리에서 읽습니다.
- **`-o` 없이:** 기본 출력 디렉터리 `public/`은 입력 디렉터리 안에 만들어집니다(즉, 그 사이트 자신의 `public/` 폴더). 이것이 자연스러운 동작입니다. `hwaro build -i ../my-site`는 `../my-site/public/`을 만듭니다.
- **`-o`와 함께:** 출력 경로는 (입력 디렉터리가 아니라) **현재 디렉터리** 기준으로 해석되므로, `hwaro build -i ../my-site -o ./dist`는 셸의 CWD에 있는 `./dist`에 출력합니다.
- `-i`를 생략하면 동작은 그대로이며 현재 디렉터리를 사용합니다.

### serve

라이브 리로드(기본 활성화)가 있는 개발 서버를 시작합니다. `hwaro build`와 마찬가지로 프로젝트 디렉터리에 `config.toml`이 필요하며, 없으면 아무것도 만들지 않고 설정 오류(종료 코드 3)로 종료합니다:

```bash
hwaro serve
hwaro serve --port 8080
hwaro serve --open
hwaro serve --access-log
hwaro serve --no-live-reload
hwaro serve -i /path/to/my-site
hwaro serve -i /path/to/my-site -p 8080
```

> **serve 출력은 개발용 산출물입니다. 절대 배포하지 마세요.** `hwaro serve`는 전용 디렉터리 `.hwaro/serve/`에 빌드하고, 설정된 `output_dir`(기본 `public/`)은 전혀 건드리지 않습니다. 따라서 serve 세션이 배포 가능한 빌드를 덮어쓰는 일은 생기지 않습니다. `.hwaro/serve/`의 페이지들은 모든 링크에 개발 서버의 `base_url`(예: `http://127.0.0.1:3000`)이 박혀 있고, 디렉터리에는 `hwaro deploy`가 거부하는 `.hwaro-dev` 마커가 찍힙니다. 배포할 사이트는 `hwaro build`로 만드세요. `.hwaro/`는 알아서 버전 관리에서 빠집니다. hwaro가 디렉터리를 만들 때 자기 자신을 무시하는 `.hwaro/.gitignore`를 함께 쓰고, `hwaro init`도 출력 디렉터리·`.hwaro/`·`.hwaro_cache.json`을 포함한 프로젝트 `.gitignore`를 스캐폴드합니다.

**옵션:**

| 플래그 | 설명 |
|------|-------------|
| -i, --input DIR | 서빙할 프로젝트 디렉터리 (기본값: 현재 디렉터리) |
| -b, --bind HOST | 바인드 주소 (기본값: 127.0.0.1). IPv6 리터럴을 지원하며, 생성되는 모든 URL에서 대괄호로 감싸 표시됩니다(`-b ::1` → `http://[::1]:3000`) |
| -p, --port PORT | 포트 번호 (기본값: 3000) |
| --base-url URL | `config.toml`의 `base_url`을 일시적으로 오버라이드. URL에 경로가 있으면 개발 서버가 그 경로 아래에 사이트를 마운트합니다(아래 참고) |
| -e, --env ENV | 환경 이름 (`config.<env>.toml` 오버라이드 로드, `HWARO_ENV`로도 지정) |
| --minify | 압축된 출력 서빙 |
| --jobs N | 동시 렌더 워커 수. 기본값은 자동이며 사이트의 리스팅 fan-out에서 산정 |
| --open | 시작 후 브라우저 열기 |
| --no-open | 브라우저를 열지 않음(기본값. 앞선 `--open`을 덮어씀) |
| -d, --drafts | 초안 콘텐츠 포함 |
| --include-expired | 만료된 콘텐츠 포함 |
| --include-future | 미래 날짜 콘텐츠 포함 |
| --at TIME | 시간대가 있는 ISO 8601 시각을 기준으로 발행 미리보기 |
| -v, --verbose | 상세 출력 |
| --debug | 재빌드마다 디버그 정보 출력 |
| --access-log | HTTP 접근 로그를 stdout에 표시합니다. `--json`과 함께 쓰면 stderr에 표시합니다. 각 줄에는 쿼리 문자열을 포함한 원래 요청 경로가 기록됩니다 |
| --no-error-overlay | 브라우저 내 오류 오버레이 끄기 (기본값: 활성화) |
| --no-live-reload | 파일 변경 시 브라우저 라이브 리로드 끄기 (기본값: 활성화) |
| --allow-host HOST | `Host`가 이 이름인 요청도 응답 (반복 가능; `*.example.dev`는 접미사 일치, `*`는 Host 검사 해제). `[serve] allowed_hosts`와 병합. |
| --header "NAME: VALUE" | 커스텀 응답 헤더 추가 (반복 가능). `config.toml`의 `[serve.headers]`와 병합 (CLI 우선). `hwaro serve`에만 적용 |
| --cache | 빌드 캐시 사용 (변경 없는 파일 생략). `hwaro build --cache`와 별도로 `.hwaro/serve_cache.json`에 저장 |
| --stream | 메모리 사용을 줄이는 스트리밍 빌드 사용 |
| --memory-limit SIZE | 스트리밍 빌드 메모리 제한 (예: `2G`, `512M`) |
| --fast-start | 홈페이지 + 최신 N개 페이지를 먼저 렌더링하고 나머지는 백그라운드에서 렌더링 |
| --fast-start-count N | `--fast-start`로 먼저 렌더링할 최근 페이지 수 (기본값: 20) |
| --skip-cache-busting | CSS/JS 리소스의 캐시 버스팅 쿼리 파라미터 끄기 |
| --skip-og-image | 자동 OG 이미지 생성 생략 |
| --skip-image-processing | 이미지 리사이즈와 LQIP 생성 생략 |
| --profile | 단계별·템플릿별 빌드 시간 출력 |
| --fast | 빠른 개발 모드: OG 이미지 생성과 이미지 처리를 생략(`--skip-og-image --skip-image-processing`와 동일. `[serve] fast = true`로 기본 적용) |
| -j, --json | 준비 이벤트를 `hwaro serve: ready url=… pid=…` 대신 JSON 한 줄(`{"event":"ready","url",…,"pid"}`)로 출력. `--quiet` 포함 |

`--at`을 지정하면 선택한 시각을 표시합니다. JSON 결과 또는 준비 이벤트에는 `publication_at` 필드가 추가됩니다. 예제는 [예약 발행 미리보기](/ko/writing/pages/#preview-scheduled-content)를 참고하세요.

> **대규모 사이트의 빠른 개발 서버:** `config.toml`에 `[og.auto_image] lazy_generate = true`를 설정하면 `hwaro serve` 중 일괄 OG 생성을 생략합니다. 이미지는 첫 요청 시 생성됩니다. 전체 설명과 `--fast-start`를 곁들인 권장 워크플로는 [개발 서버 속도 개선](/ko/features/og-images/#개발-서버-속도-개선) 절을 참고합니다.

서버는 파일 변경을 감시해 자동으로 재빌드합니다. 무엇이 바뀌었는지에 따라 **스마트 재빌드 전략**을 사용합니다:

| 변경 유형 | 전략 | 설명 |
|-------------|----------|-------------|
| `config.toml`(또는 `--env` 오버라이드), `data/`, `i18n/` | 전체 재빌드 | 사이트 전체 재빌드 |
| 새 파일 / 삭제된 파일 | 전체 재빌드 | 사이트 전체 재빌드 |
| `content/`만 | 증분 | 영향받는 콘텐츠 페이지만 재빌드 |
| `templates/`만 | 템플릿 재렌더링 | 수정한 파일을 쓰는 페이지를 기존 콘텐츠로 재렌더링 |
| `content/` + `templates/` | 증분 + 재렌더링 | 수정한 페이지를 재빌드한 뒤 위와 같이 재렌더링 |
| `static/`만 | 정적 복사 | 변경된 정적 파일만 복사 |

`templates/`나 `content/`와 함께 `static/`을 고쳐도 전체 재빌드가 아니라 위의 템플릿 재렌더링이나 증분 경로를 탑니다. 정확한 규칙은 [serve 모드](/ko/features/incremental-build/#serve-모드)를 참고합니다.

파일 감시기는 연달아 일어난 저장을 한 번의 변경으로 묶어 최종 파일 상태를 기준으로 재빌드합니다. 같은 묶음 안에서 생성됐다가 삭제된 임시 파일은 재빌드를 일으키지 않습니다.

Linux에서 감시 중인 디렉터리에 파일을 저장하면 다음 정기 검사 전에 변경 사항을 확인할 수 있습니다. 알림을 사용할 수 없거나 놓쳐도 500ms마다 변경 사항을 확인합니다. 감시기는 보통 변경을 감지한 뒤 300ms를 기다렸다가 추가 변경이 있는지 확인합니다. Linux에서는 저장 알림 한 건과 검사 결과가 일치하고 기존 Markdown 페이지 하나만 바뀐 경우 75ms 뒤에 다시 확인할 수 있습니다. 파일이 비었거나 읽기에 실패한 경우, 같은 묶음에서 추가 변경을 감지한 경우에는 300ms를 기다립니다.

파일 감시기는 `.git`, `.obsidian`, `.idea`, `.vscode` 디렉터리를 건너뛰며 `static/.well-known/` 안의 파일은 계속 감시합니다. `static/`이 심볼릭 링크라면 프로젝트 안의 다른 디렉터리로 대상을 바꿀 때 파일 크기와 수정 시각이 같아도 변경 사항을 반영합니다. `content/`나 `static/`이 프로젝트 밖을 가리키면 빌드가 멈춥니다.

`[build]`의 `drafts`, `cache`, `parallel` 변경은 다음 재빌드에 반영되며, 명시한 CLI 옵션이 우선합니다. `[serve]`의 `allowed_hosts`, `headers`, `fast` 변경을 적용하려면 서버를 재시작해야 합니다.

`hwaro serve --cache`는 재빌드 결과를 모두 쓴 뒤 캐시를 저장합니다. HTML 통계를 켜면 통계 파일까지, `--fast-start`를 사용하면 백그라운드 렌더링까지 마친 뒤 저장합니다. 출력 도중 프로세스가 중단되면 다음에 캐시를 켜고 시작할 때 사이트 전체를 다시 빌드합니다.

시작 빌드에 실패하면 오류를 고치는 동안 서버가 이전 세션의 출력을 계속 보여줄 수 있습니다. 첫 재빌드에 성공하면 시작 빌드와 같은 정리 규칙을 적용해 소스가 삭제된 페이지를 정리합니다.

게시된 `static/` 심볼릭 링크가 빌드에서 건너뛰는 대상을 가리키도록 바뀌면, 서버는 재빌드하여 이전 출력 파일을 제거합니다.

재빌드할 때 서버는 새 내용을 모두 복사한 뒤 기존 정적 파일을 교체합니다. 이미 시작된 다운로드는 이전 파일의 내용으로 계속됩니다.

**라이브 리로드:**

라이브 리로드는 **기본으로 켜져 있습니다**. 서버가 모든 HTML 응답에 작은 WebSocket 클라이언트 스크립트를 주입하고, 재빌드가 성공할 때마다 연결된 브라우저가 자동으로 페이지를 새로 고치므로 수동 새로 고침이 필요 없습니다. `.html`과 `.htm` 확장자는 대소문자와 관계없이 인식하며, 요청 URL에서 확장자를 퍼센트 인코딩해도 스크립트를 주입합니다. 클라이언트는 재연결에 지수 백오프(1초~30초)를 사용합니다. 연결할 때마다 현재 페이지의 빌드 버전을 확인합니다. 페이지를 받은 뒤 첫 연결 전에 새 빌드가 끝났거나, 연결이 끊긴 동안 빌드가 성공했거나 서버가 재시작됐다면 페이지를 새로 고칩니다.

저장한 변경이 **스타일시트뿐**이라면(`static/` 아래의 `.css` 파일, Sass 소스, CSS 에셋 번들 소스) 브라우저는 해당 `<link rel="stylesheet">` 태그를 그 자리에서 교체해 스크롤 위치와 페이지 상태를 유지할 수 있습니다. 일반 정적 CSS는 경로로 대응시키고, Sass와 번들 출력은 같은 출처의 스타일시트를 모두 새로 불러옵니다. 변경된 경로와 일치하는 링크가 하나라도 없으면 `@import`로 가져온 스타일도 갱신되도록 페이지를 새로 고칩니다. HTML, JS, 이미지, 새 번들 파일명 등의 변경이 섞여도 전체 페이지를 새로 고칩니다. 빌드 오류는 오버레이에 표시됩니다.

`/myblog/` 서브패스로 미리 보면 `/myblog/css/main.css`와 `/css/main.css`는 같은 스타일시트를 가리킵니다. `/theme/css/main.css`는 별개의 스타일시트입니다.

이 동작을 끄려면 `--no-live-reload`를 줍니다(프로덕션과 비슷한 전달 방식을 로컬에서 테스트할 때 유용합니다).

`-i`를 지정하면 서버는 해당 디렉터리로 `cd`한 것처럼 동작하여 그 프로젝트 루트를 감시하고 서빙합니다.

**서브패스 미리보기 (`--base-url`에 경로 지정):**

```bash
hwaro serve --base-url http://localhost:3000/myblog/
```

Hwaro는 링크에 `/myblog/`를 붙여 빌드하고 같은 경로에서 사이트를 제공합니다. GitHub Pages나 GitLab Pages의 프로젝트 사이트를 배포할 경로에서 미리 확인할 수 있습니다.

- `/`는 `/myblog/`로 리디렉션됩니다.
- `/docs%2Bteam/`처럼 퍼센트 인코딩된 접두사는 생성된 링크, 리디렉션, 서버 준비 URL에서 그대로 유지됩니다.
- 접두사가 없는 요청도 그대로 해석되므로, 직접 입력한 에셋 경로가 계속 동작합니다.
- 라이브 리로드, 파일 감시, WebSocket 엔드포인트 모두 접두사 아래에서 동작합니다.

**요청 처리:**

- 서버는 `GET`, `HEAD`, `OPTIONS`에 응답합니다. 그 외 메서드는 디렉터리나 서브패스 리디렉션을 처리하기 전에 `Allow: GET, HEAD, OPTIONS` 헤더와 함께 `405 Method Not Allowed`를 반환합니다.
- 동시에 최대 128개의 연결을 처리합니다. 그 이상은 `503 Service Unavailable`로 거절하므로, 연결을 붙잡고 있는 클라이언트가 재빌드에 필요한 파일 디스크립터를 다 써 버릴 수 없습니다.
- 잘못된 형식의 요청 경로(예: 퍼센트 인코딩된 NUL 바이트)는 `400 Bad Request`를 반환합니다.
- `HEAD`는 대응하는 `GET`과 정확히 같은 헤더(라이브 리로드가 주입된 HTML의 `Content-Length`까지 포함)를 반환하며, 본문은 없습니다.
- 기본 응답은 `Cache-Control: no-store`를 사용합니다. 연속해서 저장해도 최신 내용을 받아볼 수 있도록 정적 파일 응답에는 수정 시각 기반 캐시 검증 헤더를 보내지 않습니다. `Cache-Control`을 직접 설정하면 정적 파일의 수정 시각 기반 재검증을 사용할 수 있습니다.
- 텍스트 응답(`.txt`, `.json`, `.xml`, `.js`, `.css`, `.svg`, …)은 파일 크기와 관계없이 항상 `; charset=utf-8`을 포함합니다.
- 디렉터리 리디렉션은 퍼센트 인코딩된 `Location`을 보냅니다(`/my%20page/`, `/%ED%95%9C%EA%B8%80/`). 백슬래시나 인코딩된 구분자(`%2F`, `%5C`)가 포함된 경로는 정적 호스트와 동일하게 서빙하지 않습니다.
- macOS와 Windows에서도 경로는 대소문자를 구분합니다. 페이지가 `/about/`에 있으면 `/About/`은 대소문자를 구분하는 정적 호스트에서처럼 404입니다.

**hwaro serve 보안 모델:**

- `-b`를 주지 않으면 `127.0.0.1`에서만 수신합니다. `-b 0.0.0.0`(또는 LAN 주소)을 쓰면 빌드 결과 전체(`--drafts`를 켰다면 초안 포함)가 해당 네트워크에 노출되며 인증은 없습니다.
- 방문한 웹 페이지가 DNS 리바인딩으로 사이트를 읽지 못하도록, `Host`가 IP 리터럴, `localhost`/`*.localhost`, 이 머신의 호스트 이름, 바인드 주소, `--base-url`의 호스트, `--allow-host`(또는 `[serve] allowed_hosts`)로 준 이름인 요청에만 응답하고 그 외에는 `403`을 반환합니다. 터널, Codespaces 방식 포트 포워딩, 리버스 프록시 뒤에서는 해당 호스트 이름을 추가하세요. `--allow-host '*'`는 검사를 끕니다.
- 교차 출처 읽기는 거부되며(CORS는 루프백 출처만), 라이브 리로드 WebSocket은 루프백 또는 동일 호스트 출처만 허용합니다. 상태를 변경하는 엔드포인트는 없습니다.

**커스텀 응답 헤더 (`--header` / `[serve.headers]`):**

프로덕션 리버스 프록시, CDN, 정적 호스팅이 설정하는 헤더(보안 헤더, `Cache-Control`, 커스텀 CORS 등)를 재현해, 정적 출력을 배포하기 전에 로컬에서 테스트하는 용도입니다.

```toml
[serve.headers]
X-Frame-Options = "SAMEORIGIN"
X-Content-Type-Options = "nosniff"
Referrer-Policy = "strict-origin-when-cross-origin"
# Cache-Control = "public, max-age=3600"
```

```bash
hwaro serve --header "X-Custom: foo" --header "Cache-Control: no-store"
```

- CLI `--header` 값이 `config.toml`의 같은 헤더보다 우선합니다. 헤더 이름은 대소문자를 구분하지 않으며, 같은 헤더를 CLI에서 여러 번 지정하면 마지막 값이 적용됩니다.
- 헤더는 **모든** 개발 서버 응답(HTML, 에셋, 404, 리디렉션, 라이브 리로드가 주입된 페이지, CORS 프리플라이트(`OPTIONS`) 응답)에 붙습니다.
- 이 기능은 `hwaro serve`에만 적용됩니다. 빌드가 디스크에 쓰는 파일은 그대로입니다.

### deploy

사이트를 설정된 대상에 배포합니다. `[deployment] build = true` 또는
대상별 `build = true`로 빌드와 배포를 한 명령으로 실행합니다.
[배포 설정](/ko/deploy/config/)

```bash
hwaro deploy [target ...]
hwaro deploy --target prod
hwaro deploy --dry-run
hwaro deploy --check
```

**옵션:**

| 플래그 | 설명 |
|------|-------------|
| -s, --source DIR | 배포할 소스 디렉터리 (기본값: deployment.source_dir 또는 public) |
| -t, --target NAME | 배포 대상 이름 (반복 지정 가능, 위치 인자와 동일) |
| --dry-run | 원격 접속 없이 배포 계획 표시 |
| --check | 빌드나 게시 없이 설정, CLI, Git 브랜치 접근 확인 |
| --confirm | 배포 전 확인 요청 |
| --force | 강제 업로드/복사 (파일 비교 무시). 빈 소스로 대상을 비우는 것도 허용 |
| --max-deletes N | 최대 삭제 수 (기본값: deployment.max_deletes 또는 256, -1이면 제한 없음) |
| --list-targets | 설정된 배포 대상 목록 출력 후 종료 |
| -j, --json | 기계가 읽을 수 있는 JSON 출력 (`--dry-run`이면 계획, 아니면 대상별 요약, `--list-targets`면 대상 목록) |
| -e, --env NAME | 불러올 설정 환경 (`HWARO_ENV`로도 지정) |
| -q, --quiet | 사람이 읽는 로그 출력 억제 |

**안전 규칙.** `deploy`는 정합성을 맞출 수 없는 대상을 파괴하는 대신 거부합니다.

- 소스 디렉터리가 비어 있거나 `include`/`exclude`가 아무 파일도 고르지 못하면
  대상을 지우지 않고 중단합니다. 먼저 `hwaro build`를 실행하거나, 의도적으로
  비우려면 `--force`를 넘기세요. `{source}`를 쓰지 않는 `command` 타깃은 소스를
  읽지 않으므로 이 검사에서 제외됩니다.
- `--max-deletes`는 삭제 단계를 제한합니다(기본 256, 음수면 해제). 내장
  로컬 디렉터리와 Git 브랜치 대상에 적용됩니다. 커맨드 대상의 삭제는
  해당 도구가 정합니다.
- 대상에 있는 심볼릭 링크를 **따라가서** 쓰거나 지우지 않습니다. 파일이나
  디렉터리가 있어야 할 자리의 링크는 교체하고, 오래된 링크는 가리키는 대상을
  건드리지 않은 채 링크만 제거합니다.
- 디렉터리 동기화는 프로젝트나 소스 안을 가리키는 링크를 따라갑니다.
  Git 브랜치 대상은 소스 내부의 링크를 건너뜁니다. 두 대상 모두 `public/` 자체가
  외부 출력 디렉터리를 가리키는 링크인 경우를 지원합니다.
- `--json`은 비대화형입니다. `--confirm`과 함께 쓰면 JSON 문서에 프롬프트를
  섞어 넣는 대신 오류로 실패합니다.
- 템플릿에 셸 메타문자(`|`, `;`, `&`, `` ` ``, `$`, `sudo`, `rm -rf`)가 있는
  명령은 먼저 확인을 요청하며, `--force`로 이 프롬프트를 건너뜁니다. 검사는
  작성한 템플릿을 대상으로 합니다. `{source}`/`{url}` 값은 작은따옴표로 감싸지므로
  `r&d/` 같은 경로는 걸리지 않습니다. 플레이스홀더를 직접 따옴표로 감싸면
  (`"{source}"`) 이 보호가 풀리므로 확장된 값도 검사합니다.
- `--dry-run`은 아무것도 쓰지 않습니다. 없는 대상 디렉터리도 만들지 않습니다.

### doctor

설정, 템플릿, 구조 문제를 진단합니다 (최상위 단축 명령):

```bash
hwaro doctor               # 설정, 템플릿, 구조 문제 진단
hwaro doctor --fix         # 설정 값 정규화 (base_url 끝 슬래시, sitemap priority…)
hwaro doctor --approve     # 권장 설정 섹션을 config.toml에 추가
hwaro doctor --full        # 둘 다 (--fix --approve와 동일)
hwaro doctor --fix --dry-run  # config.toml 변경 사항을 쓰지 않고 미리 보기
hwaro doctor -e production    # config.production.toml을 병합한 설정으로 검사
hwaro doctor --translation-review  # 마지막 검토 이후 원문이 바뀐 번역 확인
hwaro doctor -c site/content  # 기본값이 아닌 콘텐츠 디렉터리 검사
```

**종료 코드.** `doctor`는 보고된 가장 심각한 문제를 기준으로 분류된
종료 코드를 반환하므로, CI 파이프라인이 이 값으로 바로 게이트를 걸 수
있습니다:

| 결과 | 종료 코드 |
|---|---|
| 문제 없음, 경고만, 또는 info 수준 발견 | `0` |
| 설정 오류 (`config.toml` 누락/손상) | `3` (`HWARO_E_CONFIG`) |
| 템플릿 오류 (`page.html` 누락, 닫히지 않은 태그) | `4` (`HWARO_E_TEMPLATE`) |
| 콘텐츠 오류 (잘못된 프론트 매터, 읽을 수 없는 파일) | `5` (`HWARO_E_CONTENT`) |
| 그 외 error 수준 문제 | `1` |

경고(빈 `base_url`, 끝 슬래시, 중복 택소노미 이름 등)는 참고용이며
`--strict`나 `--max-warnings N`을 주지 않는 한 종료 코드를 바꾸지 않습니다.

콘텐츠 검증에는 `hwaro tool validate`를 사용합니다. 자세한 내용은 [doctor](/ko/start/tools/doctor/)를 참고합니다.

### tool

콘텐츠 관리를 위한 유틸리티 도구:

```bash
# 콘텐츠 도구
hwaro tool list all             # 전체 콘텐츠 파일 목록
hwaro tool list drafts          # 초안 파일 목록
hwaro tool convert to-yaml      # 프론트 매터를 YAML로 변환
hwaro tool convert to-toml      # 프론트 매터를 TOML로 변환
hwaro tool convert to-json      # 프론트 매터를 JSON으로 변환
hwaro tool check-links          # 죽은 외부 링크 검사
hwaro tool stats                # 콘텐츠 통계 표시
hwaro tool validate             # 콘텐츠 프론트 매터와 마크업 검증
hwaro tool unused-assets        # 참조되지 않는 정적 파일 찾기
hwaro tool urls                 # 빌드가 게시할 URL 미리보기

# 사이트 도구
hwaro tool platform netlify       # Netlify 설정 생성
hwaro tool platform vercel        # Vercel 설정 생성
hwaro tool platform cloudflare    # Cloudflare Pages 설정 생성
hwaro tool platform github-pages  # GitHub Pages 배포 워크플로 생성
hwaro tool platform gitlab-ci     # GitLab CI 설정 생성
hwaro tool platform codeberg-pages # Codeberg Pages(Forgejo Actions) 워크플로 생성
hwaro tool import hugo /path      # Hugo에서 가져오기
hwaro tool import jekyll /path    # Jekyll에서 가져오기
hwaro tool export hugo            # Hugo 형식으로 내보내기
hwaro tool export jekyll          # Jekyll 형식으로 내보내기
hwaro tool agents-md --write      # AGENTS.md를 파일로 쓰기

# JSON 출력
hwaro tool list all --json
hwaro tool convert to-yaml --json
hwaro tool stats --json
hwaro tool validate --json
hwaro tool unused-assets --json
hwaro tool urls --json
hwaro tool check-links --json
hwaro tool import jekyll /path --json
hwaro tool export hugo --json

# 파괴적/대량 작업을 쓰기 없이 미리보기
hwaro tool convert to-yaml --dry-run
hwaro tool import jekyll /path --dry-run
hwaro tool export hugo --dry-run
```

`list`와 `convert` 명령은 사용법에 표시된 위치 인자만 받습니다.
`check-links`, `stats`, `validate`, `unused-assets`, `urls`는 위치 인자를 받지 않습니다.
`--` 뒤의 인자를 포함한 추가 위치 인자는 사용법 오류로 거부되므로, 경로나
다른 옵션에는 문서에 나온 플래그를 사용하세요.

`tool platform`과 `tool agents-md`는 보고서가 아니라 생성된 파일을 출력하므로
`--json`을 받지 않습니다. 나머지 `tool` 하위 명령은 모두 받습니다.

**서브커맨드:**

| 분류 | 서브커맨드 | 설명 |
|----------|------------|-------------|
| 콘텐츠 | [list](/ko/start/tools/list/) | 상태별 콘텐츠 파일 목록 (all, drafts, published) |
| 콘텐츠 | [convert](/ko/start/tools/convert/) | 프론트 매터를 TOML, YAML, JSON 형식 간 변환 |
| 콘텐츠 | [check-links](/ko/start/tools/check-links/) | 콘텐츠 파일의 죽은 링크 검사 |
| 콘텐츠 | [stats](/ko/start/tools/stats/) | 콘텐츠 통계 표시 |
| 콘텐츠 | [validate](/ko/start/tools/validate/) | 콘텐츠 프론트 매터와 마크업 검증 |
| 콘텐츠 | [unused-assets](/ko/start/tools/unused-assets/) | 참조되지 않는 정적 파일 찾기 |
| 콘텐츠 | [urls](/ko/start/tools/urls/) | 빌드가 게시할 URL 미리보기 |
| 콘텐츠 | [explain-template](/ko/start/tools/explain-template/) | 페이지에 적용되는 템플릿과 선택 이유 표시 |
| 콘텐츠 | [graph](/ko/start/tools/graph/) | 본문 링크와 다른 글에서 참조하지 않은 페이지 확인 |
| 사이트 | [platform](/ko/start/tools/platform/) | 플랫폼 설정과 CI/CD 워크플로 파일 생성 |
| 사이트 | [import](/ko/start/tools/import/) | WordPress, Jekyll, Hugo, Notion, Obsidian, Hexo, Astro, Eleventy에서 콘텐츠 가져오기 |
| 사이트 | [export](/ko/start/tools/export/) | 콘텐츠를 Hugo 또는 Jekyll로 내보내기 |
| 사이트 | [agents-md](/ko/start/tools/agents-md/) | AGENTS.md 파일 생성 또는 갱신 |

**공통 옵션:**

| 플래그 | 설명 |
|------|-------------|
| -c, --content-dir DIR | 특정 콘텐츠 디렉터리로 제한 |
| -j, --json | 결과를 JSON으로 출력 |
| -h, --help | 도움말 표시 |

자세한 사용법은 [도구와 자동 완성](/ko/start/tools/)을 참고합니다.

`import`는 지정한 사이트 디렉터리 안을 가리키는 파일 심볼릭 링크는 따라가고,
그 밖이나 `.git/`, `.hwaro/`, dotenv 파일을 가리키는 링크는 건너뛰고 건너뛴
파일 수에 포함합니다.
`export`와 `convert`는 프로젝트 내부의 링크는 따르고 프로젝트 밖의 링크는
건너뜁니다. `agents-md --write`는
`AGENTS.md`가 프로젝트 안을 가리키는 심볼릭 링크(예: `AGENTS.md -> CLAUDE.md`)이면 링크 대상에
쓰고, 프로젝트 밖을 가리키는 링크이면 쓰기를 거부합니다.
`tool platform`도 출력 파일에 같은 규칙을 적용합니다. 출력 경로가 다른 심볼릭 링크를 거쳐도
상대 경로로 지정한 대상은 링크가 실제로 있는 디렉터리를 기준으로 찾습니다.

### completion

셸 자동 완성 스크립트를 생성합니다:

```bash
hwaro completion bash    # Bash 자동 완성 스크립트
hwaro completion zsh     # Zsh 자동 완성 스크립트
hwaro completion fish    # Fish 자동 완성 스크립트
```

**설치:**

```bash
# Bash (~/.bashrc에 추가)
eval "$(hwaro completion bash)"

# Zsh (~/.zshrc에서 compinit 실행 후 추가)
eval "$(hwaro completion zsh)"

# Fish (~/.config/fish/config.fish에 추가)
hwaro completion fish | source
```

자세한 설치 방법은 [도구와 자동 완성](/ko/start/tools/)을 참고합니다.

## 예시

```bash
# 개발 워크플로
hwaro serve --drafts --verbose

# HTTP 접근 로그를 켠 개발
hwaro serve --access-log

# 라이브 리로드 없는 개발 (프로덕션과 비슷한 서빙)
hwaro serve --no-live-reload

# 프로덕션 빌드
hwaro build

# 커스텀 출력 디렉터리
hwaro build -o dist

# 특정 포트에서 미리 보기
hwaro serve -p 8000 --open

# 다른 디렉터리의 사이트 빌드
hwaro build -i ~/projects/my-blog

# 다른 위치의 프로젝트를 빌드해 현재 디렉터리에 출력
hwaro build -i ~/projects/my-blog -o ./output

# 증분 빌드 (변경 없는 파일 생략)
hwaro build --cache

# 전체 재빌드 강제 + 캐시 재생성
hwaro build --cache --full

# 대규모 사이트용 스트리밍 빌드
hwaro build --stream
hwaro build --memory-limit 512M

# 환경 변수로 스트리밍 빌드
HWARO_MEMORYLIMIT=1G hwaro build

# 다른 디렉터리의 사이트 서빙
hwaro serve -i ~/projects/my-blog --open
```

## 전역 옵션

| 플래그 | 설명 |
|------|-------------|
| -h, --help | 도움말 표시 (명령별 도움말은 `hwaro <command> --help`) |
| -v, -V, --version | 버전을 출력하고 종료 (`hwaro version`과 동일) |

## 함께 보기

- [설정](/ko/start/config/) — CLI 플래그가 오버라이드하는 설정 옵션
- [빌드 훅](/ko/features/build-hooks/) — 빌드 전/후 명령
- [도구와 자동 완성](/ko/start/tools/) — 유틸리티 서브커맨드
