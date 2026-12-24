+++
title = "urls"
description = "빌드가 게시할 URL 미리보기"
weight = 9
toc = true
+++

`hwaro build`가 게시할 모든 URL을 템플릿 렌더링이나 파일 쓰기 없이 나열합니다. 배포 전에 URL 변경을 검토하거나, CI에서 두 커밋의 라우트를 비교할 때 사용합니다.

이 명령은 초안, 미래 날짜와 만료된 페이지, `slug`와 `path`, `[permalinks]`,
언어 접두사, 문서 버전, `[[content.generate]]`로 만든 페이지, 출력 경로 충돌을
빌드와 같은 규칙으로 처리합니다. 출력 경로가 중복되거나 별칭을 적용할 수 없을
때의 경고도 빌드와 마찬가지로 표준 오류(stderr)에 표시됩니다.

```bash
# 한 줄에 URL 하나, 정렬된 목록
hwaro tool urls

# `hwaro build --drafts`처럼 초안 포함
hwaro tool urls --drafts

# 다른 프로젝트 디렉터리와 환경 오버라이드
hwaro tool urls -i ./site -e production

# 종류와 소스 파일을 포함한 URL
hwaro tool urls --json
```

## 나열되는 항목

| 종류 | URL |
|------|------|
| `page` | 콘텐츠 페이지 (`[[content.generate]]` 페이지 포함) |
| `section` | 섹션 인덱스 페이지 (`_index.md`) |
| `alias` | `aliases`로 작성되는 리다이렉트 스텁. 실제로 쓰이는 파일의 URL로 표시됩니다(`/old/index.htm`은 `/old/`가 아니라 그대로 나옵니다) |
| `pagination` | 섹션과 택소노미 term의 페이저 페이지 (`/posts/page/2/`) |
| `taxonomy` | 택소노미 인덱스 페이지 (`/tags/`) |
| `term` | 택소노미 term 페이지 (`/tags/crystal/`) |
| `feed` | 사이트, 섹션, 언어, 택소노미 피드 (`/rss.xml`) |
| `reading` | [한 페이지 읽기 보기](/ko/features/output-formats/)의 `print.html` |
| `source` | `[markdown_source]` mode가 `copy`일 때 복사된 마크다운 (`/posts/hello/index.md`). repository 모드는 행을 추가하지 않음 |

URL은 사이트 루트 기준 경로(`/posts/hello/`)이며 빌드가 링크하는 표기 그대로입니다(파일 이름의 공백은 `%20`). `base_url`과 그 하위 경로는 포함되지 않으므로, 같은 콘텐츠를 쓰는 환경이라면 목록이 동일합니다.

그 자체로 라우트가 아닌 파일은 제외됩니다. 정적 파일과 페이지 번들 파일, `sitemap.xml`, `robots.txt`, `llms.txt`, 검색 인덱스, `404.html`, `[outputs]` 형식, AMP 미러가 해당합니다. 복사된 페이지 원문은 라우트이므로 `source`로 나열됩니다. `[markdown_source]` mode `repository`는 파일을 쓰지 않으므로 행을 추가하지 않습니다. `[build] hooks`는 실행되지 않으므로, `hooks.pre` 명령이 생성하는 콘텐츠는 디스크에 존재할 때만 나열됩니다. 다른 `hwaro tool` 명령과 마찬가지로 네트워크 요청을 하지 않습니다. `[[content.generate]]` 규칙이 [원격 데이터 소스](/ko/features/remote-data/)로 만드는 페이지는 나열되지 않으며, 해당 규칙을 알리는 경고가 출력됩니다.

## 옵션

| 플래그 | 설명 |
|------|-------------|
| -i, --input DIR | 프로젝트 디렉터리 (기본값: 현재 디렉터리) |
| -e, --env ENV | 환경 이름 (`config.<env>.toml` 로드), 기본값은 `HWARO_ENV` |
| -d, --drafts | 초안 콘텐츠 포함 |
| --include-expired | 만료된 콘텐츠 포함 |
| --include-future | 미래 날짜 콘텐츠 포함 |
| --at TIME | 시간대가 있는 ISO 8601 시각을 기준으로 게시할 URL 확인 |
| --diff FILE | 이전 `--json` 스냅샷과 현재 URL 계획 비교 |
| --fail-on-removal | `--diff`에서 삭제된 URL이 있으면 실패로 종료 |
| --check-redirects | 리다이렉트의 목적지 누락, 연쇄 이동, 순환 검사 |
| --strict | `--check-redirects`에서 연쇄 이동 경고도 실패로 처리 |
| -j, --json | 결과를 JSON으로 출력 |
| -h, --help | 도움말 표시 |

`config.toml`의 `[build] drafts`는 빌드와 동일하게 적용됩니다.

## 출력 예시

```
/
/about/
/old-about/
/posts/
/posts/hello-world/
/posts/page/2/
/posts/rss.xml
/rss.xml
/tags/
/tags/crystal/
```

## JSON 출력

`source`는 URL의 원본 콘텐츠 파일이며 프로젝트 디렉터리 기준 상대 경로입니다. 작성된 파일이 없는 URL(택소노미 페이지, 피드, `[[content.generate]]` 페이지)은 `null`입니다.

```json
{
  "count": 3,
  "urls": [
    {"url": "/", "kind": "page", "source": "content/index.md"},
    {"url": "/old-about/", "kind": "alias", "source": "content/about.md"},
    {"url": "/tags/", "kind": "taxonomy", "source": null}
  ]
}
```

## 예약 발행 시점 비교

`hwaro build --at`과 같은 시각을 지정해 사이트를 렌더링하지 않고도 예약 발행을 확인할 수 있습니다. 시각에는 `Z` 또는 UTC 오프셋을 포함하세요. 페이지는 `date` 시각부터 게시 대상에 들어가고 `expires` 시각부터 빠집니다.

```bash
hwaro tool urls --at 2030-06-15T08:59:59+09:00 --json > before.json
hwaro tool urls --at 2030-06-15T09:00:00+09:00 --diff before.json
```

사라지는 URL이 있을 때 CI를 실패로 처리하려면 `--fail-on-removal`을 추가하세요. `--at`과 `--check-redirects`를 함께 쓰면 해당 시점의 리다이렉트 목적지를 검사합니다. 빌드 훅과 원격 데이터에는 기존의 제외 규칙을 적용합니다.

## CI에서 라우트 비교

```bash
# main을 풀 리퀘스트 옆에 체크아웃한 상태에서 실행
hwaro tool urls -i ../base --json > before.json
hwaro tool urls --diff before.json --json --fail-on-removal
```

비교 결과에는 `added`, `removed`, `redirected` 목록이 들어갑니다. 기준 스냅샷의 URL이 [별칭](/ko/writing/pages/)으로 유지되면 `redirected`에 표시됩니다. 동일한 소스 파일에서 만든 신규 페이지나 섹션이 하나로 좁혀지면 `removed` 항목의 `target`에 별칭을 추가할 후보를 표시합니다. `--fail-on-removal`을 지정하면 `removed`에 항목이 있을 때 코드 1로 종료하며, 결과는 그대로 출력합니다.

기준 파일의 상대 경로는 `--input`이 가리키는 프로젝트가 아닌 명령을 실행한 디렉터리에서 해석합니다. 두 스냅샷에서 같은 환경, 게시 옵션, 공개 사이트 경로를 사용하세요. 비교에는 URL 계획에 포함된 라우트만 사용합니다.

## 리다이렉트 검사

```bash
hwaro tool urls --check-redirects
hwaro tool urls --check-redirects --strict --json
```

`aliases`와 `redirect_to`로 이어지는 사이트 내부 경로를 검사합니다. 상대 주소, `@/` 콘텐츠 링크, 사이트와 같은 오리진 및 배포 경로의 절대 URL을 확인합니다. 외부 사이트에는 요청하지 않습니다. 쿼리와 앵커는 페이지 경로 비교에서 제외합니다. 빌드 결과는 URL 계획에 포함되지 않은 비HTML 파일에 한해 참고하고, 오래된 출력은 제외합니다.

여러 URL이 같은 파일에 기록되는 경우 마지막 출력이 기준입니다. 사용자 정의 404 페이지도 검사하며, 전체 검색 인덱스는 색인할 페이지가 있을 때만 대상으로 봅니다.

- `redirect-target-missing`은 목적지가 게시 예정 URL에 없고 정적 파일이나 빌드 결과로도 찾을 수 없을 때 표시합니다.
- `redirect-cycle`은 독자가 같은 경로로 돌아오는 순환을 한 번씩 표시합니다.
- `redirect-chain`은 목적지까지 여러 내부 리다이렉트를 거치는 경로를 표시합니다.

JSON의 각 항목에는 규칙 ID, 심각도, 처음 경로, 원본 콘텐츠 파일(있을 경우), 이동 경로가 들어갑니다. 누락과 순환은 코드 1로 종료합니다. 연쇄 이동 경고도 CI에서 실패로 처리하려면 `--strict`를 사용합니다.
