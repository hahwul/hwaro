+++
title = "페이지"
description = "프론트 매터 메타데이터가 있는 마크다운으로 페이지 생성"
weight = 1
toc = true
+++

페이지는 사이트의 HTML 페이지가 되는 마크다운 파일입니다. 이 문서는 **콘텐츠 작성 방법**, 즉 프론트 매터 필드, 마크다운 문법, 파일 구성을 다룹니다. 이 필드를 템플릿에서 읽는 방법은 [데이터 모델](/ko/templates/data-model/#page)을 참고합니다.

## 기본 구조

```markdown
+++
title = "My Page"
date = "2024-01-15"
+++

Your content in **Markdown**.
```

`+++` 블록이 TOML 프론트 매터입니다. YAML(`---` 구분자)과 JSON(파일 맨 앞의 최상위 `{...}` 객체)도 지원합니다. 그 아래 내용이 HTML로 변환됩니다.

```markdown
---
title: "My Page"
date: "2024-01-15"
---

Your content in **Markdown**.
```

```markdown
{
  "title": "My Page",
  "date": "2024-01-15"
}

Your content in **Markdown**.
```

JSON은 파일 맨 앞에서 처음으로 짝이 맞는 `{...}`가 프론트 매터가 되며, 별도 구분자가 필요 없습니다. 파일은 반드시 `{`로 시작해야 합니다(앞 공백 불가).

`content/` 아래의 `.md`, `.markdown` 파일은 프론트 매터가 없어도 모두 페이지가 됩니다. `README.md`나 노트 템플릿처럼 사이트에 넣지 않을 파일은 [`[content] ignore`](/ko/start/config/#콘텐츠-파일-제외)에 적으세요.

## 프론트 매터

### 필수

| 필드 | 타입 | 설명 |
|-------|------|-------------|
| title | string | 페이지 제목 |

### 주요 필드

| 필드 | 타입 | 기본값 | 설명 |
|-------|------|---------|-------------|
| date | string | — | 발행일. `YYYY-MM-DD`, 시간 포함 가능(`YYYY-MM-DD HH:MM:SS` 또는 RFC 3339 datetime). 따옴표 없는 TOML/YAML 날짜도 허용. 오프셋이 없는 날짜는 TOML·YAML·JSON 모두 빌드 머신의 로컬 시간대로 해석. 적어 둔 UTC 오프셋(`Z`, `+09:00`, `+0900`, `+09` 또는 공백 뒤의 `2024-01-15 10:00:00 +0900` 형태도 포함)은 유지되므로 TOML과 YAML 모두 적은 날짜 그대로 표시. TOML 오프셋 날짜는 날짜 퍼머링크 토큰(`:year`/`:month`/`:day`)과 연/월 그룹에도 적은 그대로 쓰이므로, 이전 버전에서 UTC 날짜로 만든 URL이 바뀔 수 있음(예: `/2024/02/29/` → `/2024/03/01/`). 예전 URL을 유지하려면 `aliases`에 추가. 그 밖의 형식(초 없는 시각, `20240115`, `KST` 같은 시간대 이름, 뒤에 붙은 문자)은 날짜가 아니며, 빌드가 파일과 값을 알려 주는 경고를 내고 날짜 없는 페이지로 처리 |
| description | string | — | SEO 설명 |
| draft | bool | false | 프로덕션 빌드에서 제외 |
| template | string | "page" | 사용할 템플릿 |
| weight | int | 0 | 정렬 순서(낮을수록 앞) |
| image | string | — | 소셜 공유용 대표 이미지. 페이지 번들 안의 파일을 가리키는 상대 경로(`index.md` 옆의 `image = "cover.png"`)는 그 파일로 해석됨 |
| tags | array | [] | 태그 택소노미 항목. 문자열과 정수(`tags = [2024, "crystal"]`)는 유지되고(`2024`), `3.10` 같은 실수는 경고와 함께 건너뛰므로 따옴표로 감싸세요(`"3.10"`). 항목은 NFC로 정규화되어 NFD와 NFC 표기가 같은 항목이 됨 |
| categories | array | [] | 카테고리 택소노미 항목 |

### 전체 필드

| 필드 | 타입 | 설명 |
|-------|------|-------------|
| updated | string | 마지막 수정일 |
| slug | string | 커스텀 URL 슬러그. 슬러그화하지 않고 그대로 사용합니다. [슬러그](#슬러그) 참고 |
| path | string | 커스텀 URL 경로 |
| aliases | array | 이 페이지로 리다이렉트할 URL 목록 |
| authors | array | 작성자 ID, `data/authors.*`와 대조([사이트 작성자](/ko/templates/data-model/#사이트-작성자) 참고) |
| toc | bool | 목차 표시 |
| in_search_index | bool | 검색 포함 여부 |
| unlisted | bool | 직접 URL을 유지하고 자동 목록에서 제외 (기본값 `false`) |
| in_sitemap | bool | 사이트맵 포함 여부 |
| insert_anchor_links | bool | 헤딩 앵커 추가 |
| redirect_to | string | 페이지를 이 URL 또는 `@/` 경로로 지정한 콘텐츠 파일(`@/blog/post.md`)로 리다이렉트(리다이렉트 페이지는 사이트맵, 피드, 검색 인덱스, llms.txt와 모든 목록에서 빠짐: `section.pages`와 페이지네이션, 이전/다음, 택소노미 용어, 시리즈, 관련 글, 백링크, `site.authors`. `get_page()`와 `site.pages`에는 그대로 나옴) |
| render | bool | 페이지를 출력으로 렌더링(기본값: true) |
| expires | date | 이 날짜부터 자동 제외 |
| series | string | 묶음용 시리즈 이름 |
| series_weight | int | 시리즈 내 정렬 순서 |
| translation_key | string | 파일 이름이 다른 번역을 연결. 키가 같은 페이지끼리 서로의 번역이 됨. [번역 키](/ko/features/multilingual/#번역-키) 참고 |
| menus | string / array / table | 페이지를 내비게이션 메뉴에 등록(`menu`는 별칭). [메뉴](/ko/features/menus/) 참고 |
| taxonomies | table | Zola 스타일 택소노미 항목 테이블(`[taxonomies]` 아래 `tags = [...]`). [택소노미](/ko/writing/taxonomies/) 참고 |
| extra | table | 커스텀 메타데이터 |

타입이 틀린 필드(`draft = "true"`, `weight = "5"`, `date = 20240315`, `categories = "News"`)는 변환 없이 무시되며, 빌드가 파일과 키를 담아 경고합니다. 특히 `draft = "true"`는 초안이 아니므로 발행됩니다. `draft = true`로 쓰세요.

### 자동 목록에서 제외한 페이지

워크숍 자료처럼 URL로 직접 공유할 페이지에 `unlisted = true`를 설정하세요.

```toml
+++
title = "워크숍 자료"
unlisted = true
+++
```

Hwaro는 페이지와 별칭을 발행합니다. 직접 작성한 링크와 메뉴, `get_page()`, `hwaro tool urls`에는 계속 나타납니다. URL을 아는 누구나 열 수 있고 외부 검색엔진이 색인할 수도 있습니다. 민감한 정보를 게시하지 마세요.

이 페이지는 `site.pages`, 섹션 목록과 페이지네이션, 이전·다음 글, 분류, 관련 글, 시리즈, 역링크 목록, 작성자 집계, 언어·버전 전환 대상, 인쇄용 모음, 피드, 검색, 사이트맵, `llms.txt` 및 콘텐츠 그래프에서 빠집니다. 일반 페이지에 적용되며 섹션의 `_index.md`에서는 `[cascade]` 아래에 설정해 하위 글에 적용할 수 있습니다. 섹션 자체가 초안이거나 게시 기간 밖에 있어도 하위 글에는 설정이 상속됩니다. 개별 글의 `unlisted = false`가 상속값보다 우선합니다. 목록에서 제외한 글만 사용하는 태그에는 분류 페이지가 생성되지 않습니다. 기존 템플릿에서는 `{% if not page.unlisted %}`로 태그 링크를 감싸세요. 이전에 같은 이름의 사용자 정의 필드를 사용했다면 `[extra]` 아래로 옮기세요.

## 예시

### 블로그 글

```markdown
+++
title = "Getting Started with Crystal"
date = "2024-01-15"
description = "Learn Crystal programming basics"
tags = ["crystal", "tutorial"]
authors = ["Alice Smith"]
image = "/images/crystal-guide.png"
+++

Crystal is a fast, compiled language...
```

### 초안

```markdown
+++
title = "Work in Progress"
draft = true
+++

Not visible in production.
```

초안 포함 빌드: `hwaro build --drafts`

### 만료 콘텐츠

```markdown
+++
title = "Limited Time Offer"
expires = 2025-12-31
+++

만료 날짜에 도달하면 빌드에서 자동으로 제외됩니다.
```

만료된 콘텐츠 포함 빌드: `hwaro build --include-expired`

만료까지 7일 이내인 페이지는 빌드 경고를 냅니다.

### 미래 날짜 콘텐츠

`date`가 미래인 페이지는 빌드에서 자동으로 빠집니다. 콘텐츠 예약 발행에 유용합니다.

빌드는 `date`와 `expires`를 빌드 시작 시각과 하나의 시점으로 비교합니다. `date`가 그 시각보다 늦지 않으면 발행되고, `expires`가 그 시각보다 늦지 않으면 제외됩니다. 오프셋이 있는 값(`2024-03-05T09:00:00+09:00`)은 정확히 그 시점이고, 오프셋이 없는 값(`2024-03-05`처럼 날짜만 쓴 경우 포함)은 빌드 머신의 로컬 시간대 기준 자정 또는 적은 시각입니다. 그래서 UTC 러너에서는 서울 기준 "오늘" 날짜의 날짜만 쓴 페이지도 UTC 자정이 될 때까지는 미래입니다. 빌드하는 곳에 따라 일정이 달라지면 안 된다면 front matter에 오프셋을 적으세요.

따옴표로 감싼 날짜와 시각에는 UTC 오프셋 유무와 관계없이 `2024-03-05 09:00:00.5`처럼 소수 초를 적을 수 있습니다.

```markdown
+++
title = "Coming Soon"
date = 2099-01-01
+++

Published only after the date arrives.
```

미래 콘텐츠 포함 빌드: `hwaro build --include-future`

### 예약 발행 미리보기 {#preview-scheduled-content}

`--at`을 사용하면 지정한 시각에 사이트에 발행될 콘텐츠를 확인할 수 있습니다. `Z` 또는 숫자 오프셋을 포함한 ISO 8601 시각을 지정하세요.

```bash
hwaro build --at 2030-06-15T09:00:00+09:00 -o preview
hwaro serve --at 2030-06-15T09:00:00+09:00
```

`date`가 해당 시각 이전이거나 같으면 발행 대상이 되고, `expires`가 해당 시각 이전이거나 같으면 제외됩니다. 탐색 메뉴와 피드, 검색에도 같은 발행 기준을 적용합니다. 개발 서버는 콘텐츠를 다시 빌드할 때도 선택한 시각을 유지합니다. `--at`을 생략하면 현재 시각을 사용합니다.

### 시리즈 글

```markdown
+++
title = "Part 1: Introduction"
series = "Crystal Tutorial"
series_weight = 1
+++

First part of the series.
```

`config.toml`에서 `[series]`를 켜면 빌드 시점에 `page.series_index`(1부터 시작하는 위치)와 `page.series_pages`(시리즈의 전체 페이지)가 계산됩니다. 둘 다 템플릿 전용 값이며 프론트 매터 필드가 아닙니다. [데이터 모델](/ko/templates/data-model/#계산-속성)을 참고합니다.

### 커스텀 템플릿

```markdown
+++
title = "Landing Page"
template = "landing"
+++

Uses `templates/landing.html` instead of `page.html`.
```

### 가중치 정렬

```markdown
+++
title = "Introduction"
weight = 1
+++
```

```markdown
+++
title = "Getting Started"
weight = 2
+++
```

weight가 낮을수록 앞에 옵니다.

### 출력 경로 충돌

두 페이지가 같은 출력 경로를 각각 파일과 디렉터리로 써야 하는 경우(예를 들어
`/guide/`와 `/guide/index.html/chapter/`), Hwaro는 경고를 표시하고 소스 경로
순으로 먼저 나오는 페이지를 게시합니다. 직접 작성한 페이지는
`[[content.generate]]`로 생성한 페이지보다 우선합니다.

### URL 별칭

```markdown
+++
title = "New Page"
aliases = ["/old-url/", "/another-old-url/"]
+++

Redirects from old URLs to this page.
```

각 alias는 **이 사이트 안의 경로**입니다. 빌드가 해당 위치에 리다이렉트
스텁을 씁니다. 스텁에는 `<meta name="robots" content="noindex">`와 페이지의 절대
URL(`base_url` + 경로)을 가리키는 `<link rel="canonical">`이 들어가므로,
검색 엔진은 스텁을 색인하지 않고 옛 URL을 해당 페이지로 합칩니다.
절대 URL(`https://example.com/old/`)이나 프로토콜 상대
URL(`//example.com/old/`)은 이 빌드가 게시할 수 있는 대상이 아니므로
경고와 함께 건너뜁니다.
alias는 유니코드 형태까지 적은 그대로 쓰이므로, 이전 버전의 hwaro가 분해형(NFD)
파일 이름으로 게시한 옛 URL을 계속 응답하게 할 수 있습니다.
별칭이 페이지와 같은 출력 파일을 가리키면 페이지가 우선합니다. 파일 이름을
퍼센트 인코딩한 경우와 대소문자를 구분하지 않는 파일 시스템에서 대소문자만
다른 경우에도 적용됩니다. 페이지가 디렉터리로 게시되는 자리(`/legacy.html/`)를
파일로 가리키는 별칭(`/legacy.html`)도 마찬가지로 페이지에 양보합니다.
`/old/`처럼 디렉터리 형태인 별칭은 `old/index.html` 파일을 쓰므로,
`/old/index.html/` 아래에 게시되는 페이지가 있으면 그 페이지가 우선합니다.
한 페이지의 별칭에서 같은 경로에 파일과 디렉터리가 필요한 경우
(`"/legacy.html"`과 `"/legacy.html/sub/"`), `aliases`에 먼저 나온 별칭을
게시하고 나중에 나온 별칭에 대해 경고합니다.

### 커스텀 메타데이터

```markdown
+++
title = "Product Review"

[extra]
rating = 4.5
featured = true
pros = ["Fast", "Reliable"]
+++
```

템플릿에서 접근: `{{ page.extra.rating }}`

### 슬러그

프론트 매터의 `slug`는 URL의 마지막 세그먼트로 **그대로** 쓰입니다. `slug = "My Post"`는 `/posts/My Post/`에 게시되며(URL에 꼭 필요한 곳에서만 퍼센트 인코딩됩니다. [URL 형태](/ko/templates/data-model/#url-형태) 참고), `slug` 안의 `/`는 경로 단계를 추가합니다(`slug = "x/y"`는 `/posts/x/y/`). URL에 안전한 값을 직접 고르세요. 여기서 *그대로*는 슬러그화하지 않는다는 뜻입니다. 값은 다른 페이지 URL처럼 유니코드 NFC로 맞춰지지만, 눈에 보이는 글자는 바뀌지 않습니다([URL 형태](/ko/templates/data-model/#url-형태) 참고).

반면 택소노미 항목 URL과 [`[[content.generate]]`](/ko/features/content-generation/) 슬러그는 [`slugify`](/ko/templates/filters/) 필터와 같은 규칙으로 **슬러그화**됩니다. ASCII 영문·숫자는 소문자로 바뀌고, 다른 문자 체계의 글자(`한글`, `ü`)는 유지되며, 공백·`-`·`_`·`/`는 하나의 `-`가 되고, 그 외 문장부호는 제거되며, 앞뒤의 `-`는 잘립니다. 그래서 태그 `C++ Tips & Tricks`는 `/tags/c-tips-tricks/`에, 슬러그 필드가 `A/B c_d.e`인 생성 페이지는 `/<section>/a-b-c-de/`에 놓입니다. 기존 URL이 바뀌지 않도록 이 동작은 그대로 유지됩니다.

## 전체 프론트 매터 레퍼런스

모든 필드를 한 블록에 모았습니다. 복사한 뒤 필요 없는 항목을 지우면 됩니다.

```toml
+++
title = "Page Title"
date = "2024-01-15"
updated = "2024-02-01"
description = "SEO description"
draft = false
template = "page"
weight = 0
slug = "custom-slug"
path = "custom/path"
aliases = ["/old-url/"]
image = "/images/cover.png"
tags = ["tag1", "tag2"]
categories = ["category1"]
authors = ["Author Name"]
toc = true
in_search_index = true
in_sitemap = true
insert_anchor_links = true
render = true
redirect_to = ""
expires = 2025-12-31
series = "Series Name"
series_weight = 1

[extra]
custom_field = "value"
+++
```

## 콘텐츠 요약

`page.summary`는 목록 페이지, 피드, 소셜 카드에 표시되는 글의 요약입니다. 다음 소스 중 먼저 존재하는 것으로 채워집니다:

1. `<!-- more -->` 마커 앞의 콘텐츠 (HTML로 렌더링)
2. 프론트 매터의 `description` 필드
3. 렌더링된 본문에서 자동으로 잘라낸 발췌문

`<!-- more -->`로 요약 범위를 명시적으로 지정합니다:

```markdown
+++
title = "Long Article"
+++

This is the summary shown in listings.

<!-- more -->

The full article continues here...
```

요약은 본문과 같은 방식으로 렌더링되며 숏코드, Markdown 확장, 렌더 훅이 모두 적용됩니다. 블록 숏코드 본문(`{% note() %}` … `{% end %}`) 안에 마커를 두면 요약은 그 블록 안에서 끝나고, 요약 쪽에서 그 지점에서 블록을 닫습니다. 원시 HTML도 마찬가지입니다. `<details>` … `</details>`처럼 열린 요소 안에 마커를 두면 요약은 그 지점에서 끝나고 열린 요소를 닫으므로, 요약을 출력하는 목록 페이지가 닫히지 않은 태그에 묻히지 않습니다.

요약 속 링크는 요약이 어디에 출력되든 페이지에서와 같은 곳을 가리킵니다. 상대 링크(페이지 번들의 `![](photo.jpg)`)는 페이지를 기준으로 하고, 요약 안에 없는 `#fragment` 링크(마커 뒤의 제목을 가리키는 `[아래 참고](#details)`)도 페이지를 가리키게 바뀝니다. 요약 안에 있는 대상, 예를 들어 각주 내용이 요약에 들어 있는 각주 참조는 쓴 그대로 둡니다.

### 자동 요약

마커도 `description`도 없는 페이지에는 자동 요약이 생성됩니다. 렌더링된 본문의 처음 70단어를 `<p>` 하나로 감싸고, 텍스트가 잘린 경우에만 말줄임표(`…`)를 붙입니다. 발췌문은 렌더링된 HTML에서 만들어지므로 숏코드는 확장되고 코드 블록, 헤딩, 이미지, figure는 건너뛰어 자연스러운 산문으로 읽힙니다.

단어가 공백으로 구분되지 않는 CJK 위주 텍스트(한국어, 일본어, 중국어)는 설정값의 2배를 글자 수로 셉니다. `summary_length = 70`이면 최대 140자입니다. 절단은 단어 경계(CJK는 글자 경계)에서 이루어지며 엔티티나 멀티바이트 문자를 쪼개지 않습니다.

`config.toml`에서 조정하거나 끌 수 있습니다:

```toml
[content]
summary_length = 70      # 단어 수 (CJK: 글자 수 ×2); 0이면 자동 요약 비활성화
summary_ellipsis = "…"   # 텍스트가 실제로 잘린 경우에만 추가
```

`page.summary_truncated`는 자동 발췌문이 잘렸을 때만 `true`이므로, 필요한 곳에만 "더 읽기" 링크를 표시할 수 있습니다. 자동 요약은 마커나 `description`을 대체하지 않으므로 이미 요약이 있는 페이지의 출력은 그대로 유지됩니다.

발췌문을 만들려면 페이지마다 렌더링을 한 번 더 해야 하므로, hwaro는 이를 출력할 곳이 있을 때만 만듭니다. `summary`를 언급하는(또는 `| tojson`처럼 페이지 전체를 직렬화하는) 템플릿, OG/Twitter 태그, RSS/JSON 피드가 그런 경우입니다. 이 중 어느 것도 쓰지 않는 사이트는 출력은 그대로이면서 더 빨리 빌드됩니다.

## 마크다운 문법

마크다운은 UTF-8로 저장하세요. 마크다운 렌더러는 본문에서 잘못된 바이트 시퀀스를 대체 문자(`�`)로 바꿉니다.

### 텍스트

문단과 제목의 앞뒤에 쓴 줄 바꿈 없는 공백(`U+00A0`)과 전각 공백(`U+3000`)은 그대로 표시됩니다. 이런 공백만 있는 줄도 본문으로 처리됩니다. 문단을 나누려면 한 줄을 비우거나 일반 공백과 탭만 넣으세요.

문단 안에서 줄 끝에 일반 공백을 두 칸 이상 넣으면 강제로 줄을 바꿉니다. 줄 끝에 탭을 넣으면 탭은 본문에 남습니다. 링크 참조 정의 다음에 나오는 본문 첫 줄의 들여쓰기는 인용문과 목록 안에서도 제거됩니다.

```markdown
**bold** and *italic*
`inline code`
[link](https://example.com)
![image](/img.jpg)
```

표 셀과 정의 목록, 각주에서도 본문처럼 강조를 중첩할 수 있습니다. `**굵게 *기울임***`에서 마지막 단어에는 두 서식이 모두 적용됩니다. `하나_둘_셋`이나 `my__function__name`처럼 단어 안에 있는 밑줄은 그대로 표시됩니다.

링크 문구에 대괄호를 쓸 때는 `[그림 [1] 보기](/figure/)`처럼 짝을 맞추세요. 링크 주소와 제목은 다음 줄에 이어 쓸 수 있습니다. 주소와 제목 사이에 탭을 써도 됩니다. 링크 문구에는 서식이 적용되고, 주소와 제목 안의 확장 문법은 그대로 유지됩니다.

링크나 이미지 주소를 `<…>`로 감싸면 꺾쇠괄호 안쪽의 공백과 탭은 맨 앞과 맨 뒤에서도 주소에 포함됩니다. 예를 들어 `[지도]( <city map.pdf> )`의 주소는 `city%20map.pdf`입니다. 공백을 안쪽으로 옮겨 `[지도](< city map.pdf >)`로 쓰면 주소가 `%20city%20map.pdf%20`으로 바뀝니다.

주소 자체를 링크로 표시하려면 `<https://example.org/한글>`처럼 꺾쇠괄호로 감싸세요. 문단과 표에서 한글은 그대로 보이고 링크 주소에는 퍼센트 인코딩이 적용됩니다. 주소 안의 일반 공백은 `%20`으로 쓰세요.

```markdown
[~~이전~~ 안내서](
  /docs/~~archive~~
  "[^note]를 그대로 표시")
```

이미지의 대체 텍스트에는 코드의 내용만 표시됩니다. 예를 들어 `` ![실행 명령 `run`](demo.png) ``의 대체 텍스트는 `실행 명령 run`입니다. 링크 제목에 쓴 백틱은 그대로 표시됩니다. 표 셀과 정의 목록, 각주에서도 마찬가지입니다.

문단 안에서 강제로 줄을 바꾸려면 줄 끝에 공백 두 칸이나 백슬래시를 넣으세요. 목록 항목이나 인용문 안에서도 두 방식 모두 다음 줄의 들여쓰기를 무시합니다.

`<br>`이나 `<source>` 같은 태그만 있는 줄도 앞 문단에 이어질 수 있습니다. 아래 예시에서는 다음 줄에 `>`를 다시 쓰지 않아도 링크가 인용문 안에 남습니다.

```markdown
> 안내서 읽기
<br>
[다음 단계](/next/)
```

태그만 있는 줄 앞에 빈 줄을 넣으면 원시 HTML 블록이 시작됩니다. `<div>`나 `<search>` 같은 블록 태그는 빈 줄 없이도 블록을 시작합니다. 이 블록 안에서는 다음 빈 줄이 나오거나 해당 목록 항목이나 인용문이 끝날 때까지 마크다운 문법이 그대로 표시됩니다.

HTML 속성 사이는 일반 공백이나 탭으로 구분하세요. 태그 안에서 줄을 바꿔도 됩니다. `<span`과 `class` 사이에 줄 바꿈 없는 공백을 넣으면 태그가 텍스트로 표시됩니다. 같은 공백을 속성값 안에 넣으면 그 값에 그대로 남습니다.

### 목록

```markdown
- Unordered
- Items

1. Ordered
2. Items
```

### 코드 블록

````markdown
```javascript
console.log("Hello");
```
````

### 표

```markdown
| Header | Header |
|--------|--------|
| Cell   | Cell   |
```

표 셀에 세로줄을 표시하려면 `\|`를 쓰세요. 행 끝의 구분자를 생략한 경우에도 마지막 셀의 `\|`는 세로줄로 표시됩니다.

표 바로 다음에 제목, 목록 항목, 인용문, 코드 블록이 오면 그 안에 `|`가 있어도 표가 끝납니다. 첫 번째 셀을 `# 제목`이나 `- 항목` 같은 표기로 시작하려면 `| # 제목 | 값 |`처럼 행 맨 앞에 세로줄을 쓰세요.

표 셀 안에서도 인라인 마크다운이 동작합니다: **굵게**, *기울임*, `코드 스팬`, `[links](url)`, `![images](url)`, ~~취소선~~. 링크와 이미지는 본문과 같은 대상 형식을 받습니다: 괄호가 짝을 이루는 URL(`[W](https://en.wikipedia.org/wiki/Foo_(bar))`), 선택적 제목(`[T](/x/ "the title")`), `<angle>` 대상. 백슬래시는 구두점을 이스케이프합니다(`\*not emphasis\*`). 정의 목록과 각주 본문도 같습니다.

셀 안에 쓴 인라인 HTML 태그(`<br>`, `<kbd>`, `<span class="x">`)는 문단에서처럼 렌더링됩니다. 그래서 `one<br>two`는 셀 안에서 두 줄이 됩니다. 태그처럼 생긴 글자도 태그로 읽힙니다. `Array<Page>`를 그대로 보이려면 `Array\<Page>`로 쓰거나 코드 스팬에 넣으세요. `[markdown] safe = true`이면 태그가 이스케이프되어 글자 그대로 보입니다. 셀 안의 HTML 주석은 항상 이스케이프됩니다. 정의 목록과 각주 본문은 원시 HTML을 렌더링하지 않습니다. 거기에 쓴 태그는 `safe` 설정과 관계없이 이스케이프됩니다.

```markdown
| Feature        | Example                          |
|----------------|----------------------------------|
| Bold           | **important**                    |
| Italic         | *emphasis*                       |
| Code           | `config.toml`                    |
| Link           | [Hwaro](https://example.com)     |
| Image          | ![logo](/img/logo.png)           |
| Strikethrough  | ~~deprecated~~                   |
```

주소에 공백이 있으면 꺾쇠괄호로 감쌉니다. 예를 들어 `[안내](< /user guide/ >)`는 `/user%20guide/`로 연결됩니다. 괄호 안쪽 양 끝의 공백과 탭은 제거됩니다. 주소의 처음이나 끝에 공백이 필요하면 `%20`을 사용합니다.

### 내부 링크

`@/`를 사용하면 다른 콘텐츠 페이지를 소스 경로로 링크할 수 있습니다. Hwaro가 빌드 시점에 올바른 출력 URL로 변환합니다.

```markdown
[Read the post](@/blog/my-post.md)
[About section](@/about/_index.md)
[With anchor](@/blog/my-post.md#introduction)
```

최종 URL을 몰라도 된다는 점이 장점입니다. Hwaro가 콘텐츠 경로에서 URL을 계산합니다. 대상 페이지가 없으면 링크는 그대로 남고 빌드 중 경고가 기록됩니다.

`@/` 링크는 페이지 콘텐츠(Markdown, 그리고 그 안의 HTML이나 숏코드 출력)에서만 해석됩니다. 템플릿은 다시 쓰지 않으므로 `page.html`에 쓴 `<a href="@/about.md">`는 그대로 출력됩니다. 템플릿에서는 `{{ base_url }}{{ get_page(path="about.md").url }}`을 사용하세요.

| 문법 | 변환된 URL |
|--------|-------------|
| `@/blog/post.md` | `/blog/post/` |
| `@/blog/_index.md` | `/blog/` |
| `@/blog/post.md#section` | `/blog/post/#section` |

#### 엄격 모드

경고에서 그치지 않고 빌드를 실패시키려면 `config.toml`에서 켭니다:

```toml
[links]
broken_internal = "error"  # 기본값: "warn"
```

error 모드에서는 모든 페이지의 미해결 `@/` 링크를 모아 하나의 목록(`source.md → @/target (reason)`)으로 출력하며 빌드가 실패하고, CI용 종료 코드 5로 매핑됩니다. `hwaro serve` 중에는 실패가 에러 오버레이에 표시되고 서버는 계속 동작합니다.

`--cache` 사용 시 주의: 웜 빌드에서는 다시 렌더링된 페이지만 재검사하므로, 변경되지 않은 페이지 안의 깨진 링크는 그 페이지가 다시 렌더링될 때까지 드러나지 않습니다. 완전한 검사를 위해 CI에서는 `--cache` 없이 콜드 빌드를 실행합니다.

### 인용문

```markdown
> Quote text
```

인용문 안에 밑줄 제목을 쓰려면 제목과 밑줄 두 줄 모두에 `>`를 붙이세요. `===`는 1단계 제목, `---`는 2단계 제목을 만듭니다.

### 어드모니션

GitHub 스타일 알림 블록(admonition)이 스타일이 적용된 콜아웃으로 렌더링됩니다. 인식하는 타입: `NOTE`, `TIP`, `IMPORTANT`, `WARNING`, `CAUTION`.

```markdown
> [!NOTE]
> Pay attention to this paragraph.

> [!WARNING]
>
> Body can also live in its own paragraph.

> [!TIP] 커스텀 제목
> 마커와 같은 줄에 적은 텍스트는 제목이 됩니다(Obsidian / Hugo 문법).
```

출력은 `<div class="admonition admonition-{type}">`이며, 제목 문단(`<p class="admonition-title">`) 뒤에 본문이 이어집니다. 커스텀 제목이 없으면 타입 이름(`Note`, `Tip`, …)이 제목으로 쓰입니다. 스타일은 사이트 CSS에서 지정합니다. Hwaro는 시맨틱 마크업만 내보냅니다.

어드모니션과 일반 인용문 안에서도 테이블을 쓸 수 있습니다. 평소처럼 각 행 앞에 `>`를 붙이면 됩니다(`> | a | b |`, `> |---|---|`).

`config.toml`의 `[markdown]` 아래에 `admonitions = false`를 두면 비활성화됩니다.

어드모니션 본문 안에 중첩된 인용문(`> > quoted`)이나 다른 어드모니션(`> > [!TIP]`)을 넣을 수 있습니다.

제한 사항: 인라인 이스케이프는 없습니다. 백슬래시 이스케이프(`\[!NOTE\]`)도 같은 문자를 렌더링하면서 여전히 어드모니션을 발동시키므로, 토큰을 문자 그대로 출력해야 한다면 기능 자체를 끄면 됩니다.

### 커스텀 헤딩 ID

헤딩 줄 끝에 `{#custom-id}`를 붙이면 자동 생성 슬러그를 덮어씁니다. 제목을 고쳐도 깨지지 않는 안정적인 앵커 URL이 필요할 때 유용합니다.

```markdown
## Installation Guide {#install}
```

`<h2 id="install">Installation Guide</h2>`로 렌더링됩니다. 목차와 `[link](#install)` 링크 모두 커스텀 id를 사용합니다.
인용문과 목록 안의 헤딩에도 같은 문법을 사용할 수 있습니다. 닫는 `#`이 있다면 `- ## Setup {#install} ##`처럼 그 앞에 ID를 넣습니다.

원시 HTML 헤딩의 목차와 앵커 링크는 기존 `id`를 사용합니다. 작은따옴표로 감싼 값과 따옴표가 없는 값도 인식하며, 헤딩 태그의 대소문자를 구분하지 않습니다. HTML 주석이나 `script`, `style`, `textarea` 안의 헤딩 예시는 목차에 넣지 않습니다.

id에 허용되는 문자: 문자(모든 문자 체계), 숫자, `_`, `-`, `:`. id는 숫자로 시작해도 됩니다 — `{#1-create-a-project}`도 유효하며, 번호가 붙은 헤딩을 번역할 때 원문 앵커를 그대로 유지하려면 이 형태가 필요합니다. 다만 `-`나 `:`로 시작할 수는 없습니다. CommonMark는 ATX 헤딩 앞에 공백을 3칸까지 허용하며, 더 깊이 들여 쓰면 그 줄이 코드 블록이 되어 `{#id}`가 적용되지 않습니다.

`config.toml`의 `[markdown]` 아래에 `heading_ids = false`를 두면 비활성화됩니다.

커스텀 헤딩 ID에는 `markdown.safe = false`가 필요합니다. safe 모드에서는 `{#id}` 문법이 출력에서 제거되고 커스텀 id도 적용되지 않아 헤딩은 자동 생성된 id를 유지합니다(safe 모드는 raw HTML도 제거하므로 raw HTML 헤딩으로 우회할 수 없습니다). 한 페이지에 같은 `{#id}`를 두 번 쓰면 첫 번째 헤딩이 그 id를 갖고, 뒤의 헤딩은 숫자 접미사(`#id-1`)로 이름이 바뀌며 빌드 경고가 출력됩니다.

`{#id}` 단축 문법은 더 일반적인 `{#id .class key=val}` 속성 블록(`[markdown] attributes = true`)의 특수한 경우이며, 속성 블록은 인라인 이미지에도 적용됩니다. [마크다운 확장](/ko/features/markdown-extensions/)을 참고합니다.

### 정의 목록

```markdown
Term
: Definition body

Another term
: Definition with **bold**, *italic*, `code`, [a link](https://example.com), and ~~strikethrough~~
: A second definition for the same term
```

용어와 정의 양쪽에서 인라인 마크다운이 동작합니다. raw HTML은 안전을 위해 이스케이프됩니다.

## 에셋 코로케이션

이미지, PDF 같은 관련 에셋을 콘텐츠 파일과 같은 디렉터리에 함께 둘 수 있습니다. 이를 **페이지 번들**(Page Bundle)이라고 부릅니다.

이 기능을 쓰려면 마크다운 파일 이름을 `index.md`(일반 페이지) 또는 `_index.md`(섹션 페이지)로 바꾸고, 페이지 이름을 딴 디렉터리 안에 넣습니다.

**구조 예시:**

```text
content/
└── blog/
    ├── my-trip/
    │   ├── index.md        <-- The page content
    │   ├── photo.jpg       <-- Asset
    │   └── data.json       <-- Asset
    └── _index.md
```

Hwaro는 페이지 번들 디렉터리의 마크다운이 아닌 파일 전부를 상대 경로를 유지한 채 출력 디렉터리로 복사합니다. [`[content.files]`](/ko/features/content-files/)를 설정했다면(`hwaro init` 스캐폴드는 이미지 허용 목록을 설정함) 그 규칙이 허용하는 파일만 복사합니다.

번들 에셋과 `static/` 파일이 같은 경로에 게시되면 번들 에셋이 우선합니다. 번들 에셋을 삭제하면 다음 빌드에서 해당 경로에 `static/` 파일을 게시합니다.

번들 에셋과 출력 디렉터리의 경로가 같으면, 캐시 빌드는 이전 빌드에서 만들었으며 더 이상 필요하지 않은 파일만 들어 있는 디렉터리를 에셋으로 교체할 수 있습니다. 현재 빌드의 출력이나 Hwaro가 만들지 않은 파일이 들어 있으면 디렉터리를 보존하고 에셋을 건너뛰었다는 경고를 표시합니다.

마크다운에서는 상대 경로로 이 에셋에 링크하면 됩니다:

```markdown
![My Trip Photo](photo.jpg)

[Download Data](data.json)
```

### 템플릿에서 에셋 접근

템플릿에서는 `page.assets`로 함께 둔 에셋 목록에 접근합니다. `content/` 기준 경로(`blog/my-trip/photo.jpg`)의 배열을 반환합니다.

```jinja
{% for asset in page.assets %}
  {% if asset is matching("[.](jpg|png)$") %}
    <img src="{{ get_url(path=asset) }}" alt="Gallery Image">
  {% endif %}
{% endfor %}
```

## URL 매핑

| 파일 | URL |
|------|-----|
| content/index.md | `/` |
| content/about.md | `/about/` |
| content/blog/post.md | `/blog/post/` |

## 함께 보기

- [섹션](/ko/writing/sections/) — 관련 페이지 묶기
- [데이터 모델](/ko/templates/data-model/) — 템플릿에서의 페이지 속성
