+++
title = "출력 포맷"
description = "HTML과 함께 페이지/섹션별 추가 출력 포맷(JSON, XML, TXT, CSV) 렌더링"
weight = 12
toc = true
+++

모든 페이지와 섹션이 항상 렌더링하는 HTML 페이지 외에, Hwaro는 나란히 놓이는 비HTML 파일도 추가로 렌더링할 수 있습니다. 글의 JSON 표현, 섹션의 피드 형태 XML 목록, 일반 텍스트 내보내기 같은 것들입니다. HTML 렌더링에는 영향이 없으며, 추가 포맷은 어디까지나 덧붙는 것입니다.

사이트의 RSS/Atom 피드 마크업을 커스터마이즈하려는 거라면, 그건 출력 포맷이 아니라 [커스텀 피드 템플릿](/ko/features/seo/#커스텀-피드-템플릿)(`templates/rss.xml.jinja`)입니다.

## 설정

```toml
[outputs]
page = []                 # 예: ["json"] — 모든 일반 페이지가 내보내는 포맷
section = ["json"]        # 모든 섹션 인덱스가 내보내는 포맷
sections = []              # 선택적 섹션 이름 허용 목록. 비어 있으면 전체
```

| 키 | 타입 | 기본값 | 설명 |
|-----|------|---------|-------------|
| page | array | [] | 모든 일반 페이지가 내보내는 포맷 |
| section | array | [] | 모든 섹션 인덱스가 내보내는 포맷 |
| print_sections | array | [] | 한 페이지 읽기 보기를 생성할 섹션 경로 |
| sections | array | [] | `section` 출력을 제한할 섹션 이름(과 그 하위). 비어 있으면 모든 섹션 |

지원되는 포맷은 네 가지뿐이며, 포맷 이름이 곧 파일 확장자입니다.

```
json  txt  xml  csv
```

`[outputs]`에 알 수 없는 포맷 이름이 있으면 조용히 아무것도 출력하지 않는 대신, 분류된 설정 오류와 함께 빌드가 즉시 실패합니다.

`sections`는 섹션 이름 자체 또는 그 하위 어느 것과도 매칭됩니다(`"posts"` 값은 `"posts/reviews"`에도 매칭). `[feeds].sections`와 같은 규칙입니다.

## 한 페이지 읽기 및 인쇄

`print_sections`에 섹션 경로를 지정하면 게시된 글을 하나의 HTML로 묶을 수 있습니다. 다음 예시는 `/guide/print.html`을 만듭니다.

```toml
[outputs]
print_sections = ["guide"]
```

값은 `content/` 아래 섹션의 정확한 경로입니다. 예를 들어 `"guide/v2"`는 해당 버전만 선택합니다. 루트 섹션은 빈 문자열로 지정합니다. 각 언어와 문서 버전의 읽기 페이지는 해당 섹션 경로에 생성됩니다.

섹션의 소개 글부터 시작해, 섹션 목록과 같은 순서로 게시된 본문과 하위 섹션을 이어 붙입니다. 묶음에 포함된 제목과 문서 링크는 읽기 페이지 안에서 이동하며, 상대 이미지 주소는 원래 문서를 기준으로 유지됩니다. 폼 입력 요소는 같은 글에 있는 폼과 자동완성 목록에 계속 연결됩니다. 각 글의 기존 URL도 사용할 수 있습니다.

브라우저에서 읽기 페이지를 열고 인쇄하거나 PDF로 저장할 수 있습니다. 섹션 템플릿에 `<a href="print.html">한 페이지로 읽기</a>`를 추가해 안내할 수 있습니다. 기본 레이아웃을 바꾸려면 `templates/section.print.html`을 만들고 `{{ content }}`를 삽입합니다. 이 템플릿에서 `page`는 원래 섹션입니다.

섹션의 `print.html`을 페이지나 별칭이 이미 사용하면 기존 경로를 우선합니다. 해당 경로를 제거하면 다음 빌드에서 읽기 페이지가 다시 생성됩니다. 게시 대상 정적 파일이 들어 있는 디렉터리도 우선합니다. 개발 서버는 읽기 페이지를 최신 상태로 유지하기 위해 해당 설정이 켜진 사이트에서 전체 리빌드를 사용합니다.

## 프론트 매터 오버라이드

페이지(또는 섹션)는 프론트 매터의 최상위 `outputs` 키로 설정 기본값을 덮어쓸 수 있습니다.

```toml
+++
title = "My Post"
outputs = ["json"]
+++
```

`outputs`는 일급 프론트 매터 필드가 아닙니다. 다른 알 수 없는 최상위 키처럼 `page.extra["outputs"]`에 담기고 템플릿에는 `page.extra.outputs`로 노출됩니다. 프론트 매터에 이 키가 *존재*하기만 하면 명시적인 빈 목록을 포함해 항상 설정 기본값을 이깁니다.

```toml
+++
title = "Opt this page out"
outputs = []
+++
```

이렇게 하면 `config.toml`의 `[outputs].page`가 비어 있지 않더라도 그 한 페이지의 모든 포맷이 억제됩니다. 키가 아예 없으면 설정 기본값(섹션의 경우 `sections` 허용 목록 포함)이 적용됩니다.

일반적인 `extra` 값이므로 다른 extra 필드처럼 섹션의 `[cascade.extra]` 테이블을 통해 캐스케이드되기도 합니다.

```toml
+++
title = "Blog"

[cascade.extra]
outputs = ["json"]
+++
```

이렇게 하면 페이지가 직접 설정하지 않는 한 모든 하위 페이지가 `outputs = ["json"]`을 갖습니다. 형식이 잘못된 오버라이드(배열이 아니거나 `json`/`txt`/`xml`/`csv` 밖의 이름을 포함)는 1회성 빌드 경고와 함께 무시됩니다. 빌드를 실패시키는 대신 해당 페이지는 추가 포맷 없음으로 처리됩니다.

## 템플릿

활성화된 각 포맷은 전용 Crinja 템플릿에서 렌더링됩니다. 템플릿 이름은 `page.html`/`section.html`과 같은 관례로 확장자를 따릅니다.

```
templates/page.json.jinja
templates/section.json.jinja
templates/page.xml.jinja
```

Hwaro가 템플릿을 로드할 때는 마지막의 인식되는 템플릿 확장자(`.html`, `.j2`, `.jinja2`, `.jinja`, `.ecr`)만 제거하고, `.json`/`.xml` 부분은 템플릿 이름의 일부로 남습니다. 예를 들어 `templates/page.json.jinja`는 `page.json`으로 로드됩니다.

페이지 자신의 본문 마크다운/콘텐츠, `toc`, 그리고 `page.html`/`section.html`에서 평소 쓸 수 있는 다른 모든 값(`page`, `section`, `site`, `base_url`, …)을 포맷 템플릿에서도 쓸 수 있습니다. 포맷에 필요한 것을 자유롭게 작성하면 됩니다. 예:

```jinja
{# templates/page.json.jinja #}
{
  "title": {{ page.title | tojson }},
  "url": "{{ page.url }}",
  "date": "{{ page.date }}"
}
```

```jinja
{# templates/section.json.jinja #}
{
  "title": {{ section.title | tojson }},
  "pages": [
    {% for p in section.pages %}
    "{{ p.url }}"{% if not loop.last %},{% endif %}
    {% endfor %}
  ]
}
```

### 템플릿 선택 체인

주어진 페이지/섹션과 활성화된 포맷 `<fmt>`에 대해 Hwaro는 다음 순서로 시도합니다.

1. `<entry-template>.<fmt>` — 페이지가 실제로 해석되는 템플릿의 포맷별 형제(프론트 매터가 `template = "post"`라면 `post.json`을 먼저 찾음)
2. `section.<fmt>` — 섹션만
3. `page.<fmt>` — 최종 폴백

**활성화된 포맷의 템플릿이 없으면 하드 빌드 오류입니다.** 후보가 하나도 없으면 빌드가 즉시 실패하고 시도한 템플릿 이름을 모두 나열합니다. 예:

```
Error [HWARO_E_TEMPLATE]: No template found for output format 'txt' on about.md. Tried: page.txt.
Create one of: templates/page.txt.jinja.
```

이는 의도된 동작입니다. 설정이나 프론트 매터에서 켠 포맷이 조용히 아무것도 만들지 않는 것이, 시끄럽게 실패하는 것보다 더 나쁜 실패 방식이기 때문입니다.

## 출력 위치

포맷은 페이지의 `index.html` 옆에 나란히 `index.<fmt>`로 렌더링됩니다.

```
public/
  posts/hello/index.html
  posts/hello/index.json   <- [outputs].page = ["json"]
```

다른 페이지가 포맷 파일 경로를 디렉터리로 사용하면 `hwaro build`는 렌더링
전에 충돌한 두 소스 파일을 알려줍니다. 예를 들어 `/guide/`의 JSON 출력은
`/guide/index.json/` 아래의 페이지와 충돌합니다. 하위 페이지의 출력
경로를 바꾸거나 `/guide/`에서 JSON 포맷을 제거하세요.

## 페이지네이션

포맷은 페이지/섹션당 한 번만, 즉 **1페이지에만** 적용됩니다. 페이지네이션된 섹션의 `/page/2/`, `/page/3/`, …는 평소처럼 HTML을 출력하지만 자체 `index.<fmt>`는 절대 생기지 않습니다. 섹션 자신의 URL에만 생성됩니다.

## `alternate_output_tags`

활성화된 모든 포맷은 `<link rel="alternate" type="…">` 태그를 얻으며, `page.html`/`section.html`에서 `{{ alternate_output_tags }}`로 쓸 수 있습니다(포맷이 없는 페이지에서는 빈 문자열).

```jinja
<head>
  {{ alternate_output_tags }}
</head>
```

`outputs = ["json"]`인 페이지에서는 다음과 같이 렌더링됩니다.

```html
<link rel="alternate" type="application/json" href="https://example.com/posts/hello/index.json">
```

href는 `canonical`/`hreflang` 링크와 같은 방식으로 `base_url`을 거쳐 해석되므로, 서브패스 배포(`base_url = "https://user.github.io/repo"`)에서도 올바릅니다.

## 결정성

포맷 템플릿은 `page.html`과 같은 렌더링 파이프라인을 거칩니다. 빌드 간에 바이트 단위로 동일한 출력을 원한다면 포맷 템플릿에서 `now()` 같은 비결정적 값을 피합니다([증분 빌드](/ko/features/incremental-build/) 참고).

## 포맷 비활성화

`[outputs]`(또는 페이지 프론트 매터)에서 포맷을 제거하면, 이전 빌드가 그 포맷으로 써 둔 `index.<fmt>` 파일은 다음에 빌드가 성공할 때 삭제됩니다. 증분 `--cache` 빌드와 `hwaro serve`의 재빌드에도 적용됩니다.

## 함께 보기

- [설정](/ko/start/config/) — 전체 설정 레퍼런스
- [섹션](/ko/writing/sections/#캐스케이드) — `[cascade.extra]`와 캐스케이드 가능한 키
- [데이터 모델](/ko/templates/data-model/) — `page.extra`
- [증분 빌드](/ko/features/incremental-build/) — `--cache` 의미론
