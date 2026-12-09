+++
title = "마크다운 원문"
description = "페이지의 마크다운을 HTML 옆에 게시하거나 저장소 링크로 연결"
weight = 13
+++

페이지가 작성된 마크다운을 렌더링된 HTML 옆에 제공하면, 문서나 기술 글에서 원문으로 링크할 수 있습니다. 이 기능은 켜기 전까지 동작하지 않습니다. 끄고 두면 사이트가 게시하는 파일은 이전과 같습니다.

## 설정

```toml
[markdown_source]
enabled = true
mode = "copy"          # "copy" 또는 "repository"
repository = ""        # mode가 "repository"일 때 필수
```

| 키 | 타입 | 기본값 | 설명 |
|-----|------|---------|-------------|
| enabled | bool | false | 대상 페이지의 원문 URL을 게시 |
| mode | string | `"copy"` | `"copy"`는 파일을 씀. `"repository"`는 링크만 만듦 |
| repository | string | `""` | 절대 `http` 또는 `https` URL. `mode`가 `"repository"`이면 필수이고, `"copy"`이면 무시됨 |

`mode = "copy"`는 작성된 파일을 `index.html` 옆의 `index.md`로 복사합니다. `/blog/hello/` 페이지는 `/blog/hello/index.md`를 게시합니다. 홈 페이지는 `/index.md`를 게시합니다. 복사본은 프론트 매터를 포함한 파일 바이트 그대로입니다.

`mode = "repository"`는 파일을 쓰지 않습니다. `page.source_url`은 `repository`에서 끝의 슬래시 하나를 뺀 뒤 `/`와 콘텐츠 경로를 붙인 값입니다. 경로의 각 구간은 퍼센트 인코딩됩니다. `repository = "https://github.com/user/repo/blob/main/content"`이고 파일이 `content/blog/hello.md`이면 결과는 `https://github.com/user/repo/blob/main/content/blog/hello.md`입니다.

`repository`는 호스트가 있고 사용자 정보, 쿼리, 프래그먼트가 없는 `http` 또는 `https` URL이어야 합니다. `javascript:`, `file:`, 프로토콜 상대 `//` URL은 설정을 읽는 시점에 거부됩니다.

## 게시되는 페이지

페이지가 원문 URL을 갖고, copy 모드에서는 파일도 가지려면 다음이 모두 맞아야 합니다.

- `[markdown_source]`가 켜져 있다.
- 페이지가 게시된다. 초안, 미게시 페이지, `render = false`, `redirect_to`, 출력 경로를 빼앗긴 페이지는 빠집니다.
- 페이지가 `content/` 아래의 작성된 마크다운(`.md` 또는 `.markdown`)이다. 섹션 `_index.md`도 포함됩니다.
- 디스크의 파일이 그 페이지의 원문이다. 프로젝트 밖, `content/` 밖, `.git/`, `.hwaro/`, dotenv 파일로 이어지는 심볼릭 링크는 복사하지 않습니다.

다음은 원문 URL이 없습니다.

- 택소노미 term과 그 밖의 생성된 목록 페이지
- `[[content.generate]]`로 만든 페이지
- 작성된 마크다운 파일이 없는 페이지

이것은 페이지의 원문이지, 프로젝트의 모든 파일을 복사하는 기능이 아닙니다. 정적 파일, 페이지 번들 에셋, 데이터 파일은 그대로 둡니다.

복사 모드에서 다른 페이지, 별칭, 페이지 나누기, 또는 게시 대상 파일이 `index.md`를 디렉터리로 사용하면 해당 페이지의 `source_url`은 비어 있습니다. 피드, 검색 인덱스 또는 에셋 번들이 `index.md`에 파일을 쓰는 경우에도 생성물이 우선합니다. 언어 접두사를 포함한 택소노미 URL을 디코딩한 결과가 이 경로와 같으면 택소노미 디렉터리가 우선합니다. 개발 서버는 Markdown 콘텐츠, 템플릿 또는 원본 경로에 영향을 주는 에셋 번들이 바뀌면 사이트 전체의 출력 경로를 다시 확인합니다.

## 템플릿 변수

| 변수 | 타입 | 설명 |
|----------|------|-------------|
| page.source_url | String | copy 모드: `page.url`과 같은 모양의 루트 상대 경로(`/blog/hello/index.md`)이며 `base_url`은 포함하지 않음. repository 모드: 절대 `http` 또는 `https` URL. 게시할 원문이 없으면 `""` |

목록에서 순회하는 페이지(`section.pages`, `site.pages`)에도 같은 값이 있습니다.

copy 모드는 `page.url`과 같으므로 `base_url`을 직접 붙입니다. repository 모드는 이미 절대 URL입니다. 값이 `http://` 또는 `https://`로 시작하면 `base_url`을 붙이지 마세요.

```jinja
{% if page.source_url %}
  {% if page.source_url is startswith("http://") or page.source_url is startswith("https://") %}
  <a href="{{ page.source_url }}">원문 보기</a>
  {% else %}
  <a href="{{ base_url }}{{ page.source_url }}">원문 보기</a>
  {% endif %}
{% endif %}
```

`hwaro tool urls`는 복사된 파일을 종류 `source`로 나열합니다. repository 모드는 빌드가 파일을 쓰지 않으므로 URL을 추가하지 않습니다.
