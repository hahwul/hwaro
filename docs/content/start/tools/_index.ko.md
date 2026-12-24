+++
title = "도구와 자동 완성"
description = "콘텐츠 관리 유틸리티 도구와 셸 자동 완성"
weight = 8
toc = true
sort_by = "weight"
+++

Hwaro는 콘텐츠 관리를 돕는 유틸리티 도구와, CLI를 더 편하게 쓰기 위한 셸 자동 완성 스크립트를 제공합니다.

## 도구 명령

`hwaro tool` 명령은 콘텐츠 파일을 다루는 유틸리티 하위 명령을 제공합니다.

| 하위 명령 | 설명 |
|------------|-------------|
| [convert](/ko/start/tools/convert/) | 프론트 매터를 TOML·YAML·JSON 형식 간에 변환 |
| [list](/ko/start/tools/list/) | 상태별 콘텐츠 파일 목록 출력 |
| [check-links](/ko/start/tools/check-links/) | 콘텐츠 파일이나 빌드된 HTML의 링크 검사 |
| [stats](/ko/start/tools/stats/) | 콘텐츠 통계 표시 |
| [validate](/ko/start/tools/validate/) | 콘텐츠 프론트 매터와 마크업 검증 |
| [unused-assets](/ko/start/tools/unused-assets/) | 참조되지 않는 정적 파일 찾기 |
| [urls](/ko/start/tools/urls/) | 빌드가 게시할 URL 미리보기 |
| [explain-template](/ko/start/tools/explain-template/) | 페이지에 적용되는 템플릿과 선택 이유 표시 |
| [graph](/ko/start/tools/graph/) | 본문 링크와 다른 글에서 참조하지 않은 페이지 확인 |
| [platform](/ko/start/tools/platform/) | 호스팅 플랫폼 설정 파일 생성 |
| [import](/ko/start/tools/import/) | 다양한 플랫폼에서 콘텐츠 가져오기 |
| [export](/ko/start/tools/export/) | 다른 플랫폼으로 콘텐츠 내보내기 |
| [agents-md](/ko/start/tools/agents-md/) | AGENTS.md 파일 생성·갱신 |

설정·템플릿·구조 점검은 최상위 명령 [`hwaro doctor`](/ko/start/tools/doctor/)로 실행합니다.

값이 필요한 옵션 뒤에는 플래그처럼 보이는 인자도 값으로 처리합니다. 예를 들어 `hwaro tool list all -c -q -j`는 이름이 `-q`인 디렉터리의 목록을 JSON으로 출력합니다.

---

## 셸 자동 완성

Hwaro는 셸별 자동 완성 스크립트를 생성해 명령, 하위 명령, 플래그를 탭으로 완성할 수 있게 합니다.

### 지원 셸

| 셸 | 명령 |
|-------|---------|
| Bash | `hwaro completion bash` |
| Zsh | `hwaro completion zsh` |
| Fish | `hwaro completion fish` |

### 설치

#### Bash

`~/.bashrc`에 추가합니다:

```bash
eval "$(hwaro completion bash)"
```

Bash 기본 완성 기능으로 동작하며, 선택 사항인 `bash-completion` 패키지를 설치하지 않아도 됩니다.
하위 명령을 입력할 자리에서 `-`를 입력하면 명령 옵션도 완성할 수 있습니다(예: `hwaro tool --<TAB>`).

파일로 저장해도 됩니다:

```bash
hwaro completion bash > /etc/bash_completion.d/hwaro
```

#### Zsh

`~/.zshrc`에서 `compinit`으로 자동 완성을 초기화한 뒤 다음 줄을 추가합니다.

```zsh
eval "$(hwaro completion zsh)"
```

또는 스크립트를 `_hwaro` 파일로 저장할 수 있습니다.

```zsh
mkdir -p ~/.zsh/completions
hwaro completion zsh > ~/.zsh/completions/_hwaro
```

`~/.zshrc`에서 자동 완성을 초기화하기 전에 이 디렉터리를 `fpath`에 추가합니다.

```zsh
fpath=(~/.zsh/completions $fpath)
autoload -Uz compinit && compinit
```

#### Fish

`~/.config/fish/config.fish`에 추가합니다:

```fish
hwaro completion fish | source
```

completions 디렉터리에 저장해도 됩니다:

```bash
hwaro completion fish > ~/.config/fish/completions/hwaro.fish
```

### 완성 대상

자동 완성 스크립트는 다음을 탭으로 완성합니다.

- **명령**: `hwaro <TAB>` → `init`, `build`, `serve`, `new`, `deploy`, `tool`, `doctor`, `completion`, `version`, `help`
- **하위 명령**: `hwaro tool <TAB>` → `convert`, `list`, `stats`, `validate`, `export` 등
- **플래그**: `hwaro build <TAB>` → `--output`, `--drafts`, `--minify` 등
- **위치 인자**: `hwaro completion <TAB>` → `bash`, `zsh`, `fish`
- **위치 인자 선택지**: `hwaro tool convert <TAB>` → `to-yaml`, `to-toml`, `to-json`

### 자동 갱신

자동 완성 스크립트는 명령 메타데이터에서 동적으로 생성됩니다. 새 명령이나 플래그가 추가된 버전으로 Hwaro를 업데이트한 뒤 스크립트를 다시 생성하면 자동으로 반영됩니다.

```bash
# hwaro 업데이트 후 다시 생성
eval "$(hwaro completion bash)"
```

## 함께 보기

- [CLI](/ko/start/cli/) — 전체 CLI 명령 레퍼런스
- [설정](/ko/start/config/) — 사이트 설정
- [빌드 훅](/ko/features/build-hooks/) — 커스텀 빌드 명령
