+++
title = "unused-assets"
description = "참조되지 않는 정적 파일 찾기"
weight = 9
toc = true
+++

정적 파일과 콘텐츠 옆에 함께 두는 에셋을 스캔해, 어떤 콘텐츠나 템플릿에서도 참조하지 않는 파일을 보고합니다.

```bash
# 사용하지 않는 에셋 찾기
hwaro tool unused-assets

# 디렉터리 지정
hwaro tool unused-assets -c posts -s assets

# 사용하지 않는 파일 삭제 (확인 프롬프트 표시)
hwaro tool unused-assets --delete

# 프롬프트 없이 삭제 (스크립트/CI)
hwaro tool unused-assets --delete --force

# JSON으로 출력
hwaro tool unused-assets --json

# JSON 모드에서 삭제 (프롬프트가 없으므로 --force 필요)
hwaro tool unused-assets --delete --force --json
```

## 옵션

| 플래그 | 설명 |
|------|-------------|
| -c, --content-dir DIR | 콘텐츠 디렉터리 (기본값: content) |
| -s, --static-dir DIR | 정적 파일 디렉터리 (기본값: static) |
| -t, --templates-dir DIR | 참조 스캔 대상 템플릿 디렉터리 (기본값: templates) |
| --delete | 사용하지 않는 파일 삭제 (확인 프롬프트 표시) |
| -f, --force | 삭제 시 확인 프롬프트 생략 (`--json`에서 삭제하려면 필수) |
| -j, --json | 결과를 JSON으로 출력 |
| -h, --help | 도움말 표시 |

## 스캔 대상

**에셋 소스:**
- `static/` 디렉터리의 파일 (이미지, CSS, JS, 폰트, 미디어 등)
- 콘텐츠 디렉터리에 함께 있는 에셋 (`.md` 파일 옆의 마크다운 이외 파일)

**참조 소스:**
- 모든 콘텐츠 파일 (`.md`, `.markdown`)
- 템플릿 파일 (`.html`, `.j2`, `.jinja`, `.jinja2`, `.ecr`, 그리고 `.css`, `.js`, `.xml`, `.json`, `.webmanifest`, `.svg`, `.txt`) 및 템플릿 디렉터리의 SCSS 소스
- 다른 정적 파일을 참조할 수 있는 정적 소스 (`.css`, `.scss`, `.sass`, `.js`, `.json`, `.webmanifest`, `.xml`, `.svg`, `.txt`, `.html`, `.htm`)
- 데이터·번역 파일 (`data/`, `i18n/`의 `.yml`, `.yaml`, `.json`, `.toml`)
- 파일을 지정하는 `config.toml`과 환경별 덮어쓰기 파일(`config.production.toml`)의 값
- 에셋 파이프라인의 `[assets] source_dir`(`static/`이 아닐 때) 아래 스타일시트와 스크립트
- 빌드가 직접 연결하는 파일. `[auto_includes]` 에셋과 `[highlight] use_cdn = false`일 때 자체 호스팅하는 highlight.js 테마 및 스크립트가 포함됩니다.

기본 설정과 각 `config.<env>.toml`을 병합한 설정을 모두 확인해, 어느 빌드
환경에서든 사용하는 파일은 보존합니다. `/images/red&amp;blue.png`처럼 HTML
문자 참조로 표기한 파일명과, 유니코드 조합형·분해형을 퍼센트 인코딩한
파일명도 인식합니다. `[auto_includes]`로 연결된 파일에도 같은 유니코드 정규화를 적용합니다.
`logo%2Epng`처럼 확장자 부분을 인코딩한 경로도 인식합니다. 템플릿, 데이터,
번역, 정적 소스의 확장자는 대소문자를 구분하지 않으며 `static/.well-known/`
같은 숨김 디렉터리도 스캔합니다. 콘텐츠와 정적 디렉터리가 겹치면 같은 파일은
한 번만 셉니다.

템플릿이 `templates/` 밖에 있다면 `--templates-dir`로 스캔 위치를 알려주세요.
그렇지 않으면 해당 템플릿의 에셋 참조가 보이지 않아, 실제로 쓰이는 에셋이
미사용으로 보고되고 `--delete`로 삭제될 수 있습니다.
명시적으로 전달한 `--templates-dir`은 반드시 존재해야 하며(경로는 현재
디렉터리 기준), 없는 경로면 템플릿 0개를 조용히 스캔하는 대신 실행을
거부합니다. 명시적으로 전달한 `--content-dir`, `--static-dir`도 마찬가지입니다.

마크업에서 참조하지 않아도 브라우저가 고정 URL로 요청하는 파일은 미사용으로
보고하지 않습니다. 정적 디렉터리 루트에 있는 `favicon.ico`,
`apple-touch-icon.png`, `apple-touch-icon-precomposed.png`와 그 `-WxH` 크기
변형이 해당합니다.

**지원 에셋 확장자:**
이미지(png, jpg, jpeg, gif, svg, webp, avif, ico, bmp, tiff, tif), 스타일시트(css), 스크립트(js), 폰트(woff, woff2, ttf, eot, otf), 미디어(mp4, webm, ogg, mp3, wav), 문서(pdf, zip).

## 출력 예시

```
hwaro: unused-assets static
total: 24
referenced: 20
unused: 4
unused files:
  - static/old-logo.png
  - static/unused-banner.jpg
  - content/blog/my-post/draft-image.png
  - static/deprecated.css
  [info] dynamic references (e.g. template variables) may cause false positives
found: 4 unused assets
```

색상 터미널에서는 정렬된 행으로 구성된 `hwaro unused-assets` 영수증과
`✦ found` 결과 줄로 표시됩니다(모두 참조 중이면 `found: no unused assets`).
`--delete`를 쓰면 확인 후 결과 줄이 `deleted: N files`로 바뀌고, 취소하면
`cancelled: no files deleted`가 됩니다. 확인 프롬프트에는 터미널이 필요합니다. stdin이나
stdout이 파이프/리다이렉트된 경우(CI, 스크립트) `--force` 없는 `--delete`는 답을 기다리지 않고
사용법 오류(종료 코드 2)로 거부됩니다.

소스 파일이나 디렉터리, 설정을 읽을 수 없으면(권한 없음, 깨진 링크, UTF-16 텍스트, TOML
오류) 거기서 쓰는 에셋이 미사용으로 보입니다. 스캔은 이를 경고하고, `--delete`는 아무것도
지우지 않고 오류(`HWARO_E_IO`)로 멈춥니다.

## JSON 출력

```json
{
  "unused_files": [
    "static/old-logo.png",
    "static/unused-banner.jpg"
  ],
  "total_assets": 24,
  "referenced_count": 22,
  "unused_count": 2
}
```

## 제한 사항

- 템플릿 변수 등으로 동적으로 참조되는 에셋 파일명(예: `{{ page.image }}`)은 감지되지 않아 오탐(false positive)이 생길 수 있습니다. 경로를 계산해서 읽는 파일(`load_data(path=file)`)도 마찬가지입니다.
- 감지는 파일명 매칭 기반입니다. 서로 다른 디렉터리의 두 파일이 이름이 같으면, 실제로는 하나만 쓰이더라도 둘 다 참조된 것으로 간주될 수 있습니다.
