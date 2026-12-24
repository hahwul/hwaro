+++
title = "데이터 모델"
description = "템플릿에서 사용하는 Site, Section, Page 데이터 타입"
weight = 2
toc = true
+++

템플릿에서 사이트, 섹션, 페이지 정보를 읽을 때 사용하는 속성을 정리했습니다.
콘텐츠 파일과 프론트 매터 작성 방법은 [콘텐츠 작성](/ko/writing/)을 참고합니다.

## 계층 구조

```
Site
├── Config (title, base_url, ...)
├── Pages[] (standalone pages)
├── Sections[]
│   ├── Pages[] (pages in section)
│   └── Subsections[]
│       ├── Pages[]
│       └── Subsections[] (recursive)
└── Taxonomies{}
    └── Terms{}
        └── Pages[]
```

### 관계

- **Site**는 여러 **Section**과 독립 **Page**를 포함합니다
- **Section**은 **Page**와 자식 **Subsection**을 포함합니다
- **Subsection**은 제한 없이 중첩됩니다
- **Taxonomy**는 항목별로 **Page**를 묶습니다

## Site

최상위 컨테이너입니다. `config.toml`에서 설정합니다.

### 속성

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| site.title | String | 사이트 제목 |
| site.description | String | 사이트 설명 |
| site.base_url | String | 기본 URL(끝 슬래시 없음) |
| site.pages | Array\<Page> | 섹션 인덱스와 `unlisted` 글을 제외한 모든 페이지 |
| site.sections | Array\<Section> | 모든 섹션 인덱스 페이지 |
| site.taxonomies | Object | 모든 택소노미 그룹과 항목 |
| site.data | Object | `data/` 디렉터리에서 불러온 데이터 |
| site.authors | Object | 집계된 작성자 데이터 |
| site.menus | Object | **기본 언어**의 이름 있는 메뉴([메뉴](#메뉴) 참고) |

### 플랫 별칭

| 변수 | 동일 표현 |
|----------|------------|
| site_title | site.title |
| site_description | site.description |
| base_url | site.base_url |

### 데이터 디렉터리

보조 데이터는 `data/` 디렉터리에 둡니다. `.yml`, `.yaml`, `.json`, `.toml`로 끝나는 파일은 자동으로 로드되어 `site.data`로 노출됩니다.
프로젝트 밖의 파일이나 `.git/`, `.hwaro/`, 비공개 dotenv 파일처럼 보호되는 경로를 가리키는 링크는 건너뜁니다.
빌드할 때 프로젝트 밖 파일을 가리키는 심볼릭 링크는 건너뜁니다.

#### 파일 구조

```text
data/
├── authors.yml
├── products.json
├── config.toml
└── users/
    ├── alice.yml
    ├── bob.yml
    └── cho.yml
```

#### 데이터 접근

데이터는 확장자를 뺀 파일 이름으로 접근합니다.

예를 들어 `data/products.json`이 다음과 같다면:

```json
[
  {"name": "Widget", "price": 10},
  {"name": "Gadget", "price": 20}
]
```

템플릿에서 이렇게 접근합니다.

```jinja
{% for product in site.data.products %}
  <h2>{{ product.name | e }}</h2>
  <p>{{ product.price | e }}</p>
{% endfor %}
```

#### 하위 디렉터리

`data/` 아래의 하위 디렉터리는 중첩된 맵이 됩니다. 각 파일은 확장자를 뺀 파일 이름을 키로 하는 자식이 되고, 부모 디렉터리 자체는 순회할 수 있습니다.

위 구조에서 `data/users/alice.yml`, `data/users/bob.yml`, `data/users/cho.yml`은 다음과 같이 노출됩니다.

- `site.data.users.alice`, `site.data.users.bob`, `site.data.users.cho` — 개별 파일 내용
- `site.data.users` — 모든 사용자를 순회할 수 있는 맵

```jinja
{% for name, user in site.data.users %}
  <h3>{{ name }}</h3>
  <p>{{ user.bio | e }}</p>
{% endfor %}
```

디렉터리는 얼마든지 중첩됩니다: `data/users/admins/root.yml` → `site.data.users.admins.root`.

**충돌.** 디렉터리와 파일이 같은 이름을 공유하면(예: `data/users.yml`과 `data/users/`가 나란히 있는 경우) **디렉터리가 우선**하고 파일은 무시됩니다. 가려진 파일이 조용히 사라지지 않도록 Hwaro는 빌드 중에 경고를 출력합니다.

### 원격 데이터 소스

`site.data`는 `config.toml`에 선언한 HTTP(S) 엔드포인트에서도 채울 수 있습니다. 각 소스는 **빌드당 한 번, 렌더링이 시작되기 전에** 가져옵니다. 템플릿은 네트워크 요청을 일으키지 않고, 빌드가 접근하는 모든 엔드포인트를 한곳에서 볼 수 있습니다.

캐시 동작, 오프라인 오류 정책, 타임아웃, 보안 범위를 포함한 독립 설정 안내는
[원격 데이터 소스](/ko/features/remote-data/)를 참고하세요.

```toml
[[data.remote]]
key = "team"                # site.data.team으로 노출
url = "https://api.example.com/team"
format = "json"             # json | toml | yaml | csv (생략 가능, 아래 추론 참고)
headers = { Authorization = "Bearer ${API_TOKEN}" }
cache = "1h"                # 캐시된 사본이 이 시간보다 오래되지 않았으면 요청을 건너뜀
on_error = "fail"           # fail | warn-and-use-cache | warn-and-skip
```

템플릿에서는 로컬 데이터 파일과 똑같이 `site.data.team`으로 사용합니다. 따라서 어떤 키를 `data/team.json`과 원격 소스 사이에서 옮겨도 템플릿은 손댈 필요가 없습니다. 레코드를 템플릿에 공급하는 대신 페이지 자체로 만들려면 [콘텐츠 생성](/ko/features/content-generation/)을 참고하세요.

| 필드 | 필수 | 의미 |
|------|------|------|
| `key` | 예 | `site.data` 아래의 이름. 문자, 숫자, `_`, `-`만 허용하며 각 키는 한 번만 선언할 수 있습니다. 키는 대소문자를 구분하지 않고 비교합니다. macOS와 Windows에서는 `Team`과 `team`이 같은 캐시 파일을 쓰게 되므로 중복으로 거부됩니다. |
| `url` | 예 | 절대 `http://` 또는 `https://` URL. 다른 스킴은 설정을 읽는 시점에 거부됩니다. |
| `format` | 아니요 | `json`, `toml`, `yaml`, `csv`. 생략하면 응답의 `Content-Type`, 그다음 (리디렉션을 모두 따라간 뒤) 실제로 도달한 URL의 파일 확장자에서 추론합니다. 둘 다 실패하면 `format`을 명시하라는 안내와 함께 가져오기가 실패합니다. |
| `headers` | 아니요 | 추가 요청 헤더. 자격 증명으로 취급되어 로그에 남지 않으며, 리디렉션이 원래 출처(origin)를 벗어나면 전송하지 않습니다. |
| `cache` | 아니요 | `"90s"`, `"30m"`, `"1h"`, `"7d"` 같은 디스크 캐시 TTL(`"1h30m"`처럼 조합 가능). 캐시가 만료되기 전에는 요청을 보내지 않습니다. `cache`가 없으면 매 빌드마다 다시 가져오지만, 마지막 페이로드는 `warn-and-use-cache`를 위해 항상 저장됩니다. |
| `on_error` | 아니요 | 가져오기나 파싱이 실패했을 때의 동작. `fail`(기본값)은 빌드를 중단하고, `warn-and-use-cache`는 경고 후 만료 여부와 관계없이 마지막으로 가져온 데이터로 빌드하며, `warn-and-skip`은 경고 후 이번 빌드에서 `site.data.<key>`를 비워 둡니다. |

CSV 페이로드는 행의 배열로 파싱되며 각 행은 공백을 제거한 문자열 셀의 배열입니다. `load_data()`가 `.csv` 파일에 대해 만드는 것과 같은 모양입니다.

**환경 변수.** `url`과 `headers` 값의 `${VAR}`는 환경 변수로 치환됩니다. 참조한 변수가 설정되어 있지 않으면 변수 이름을 명시한 오류와 함께 빌드가 실패합니다(`config.toml`의 다른 곳에서는 경고에 그칩니다). 기본값이 필요하면 `${VAR:-default}`를 쓰세요. 이 오류는 소스를 실제로 가져오는 시점에 발생하므로, 네트워크를 쓰지 않는 `hwaro deploy`, `hwaro new`, `hwaro tool ...`은 변수를 내보내지 않아도 그대로 동작합니다.

**캐싱.** 페이로드는 `.hwaro/remote_data/` 아래에 캐시됩니다. `data/`를 비롯해 `hwaro serve`가 감시하는 어떤 디렉터리에도 속하지 않으므로, TTL 안의 serve 재빌드는 API를 다시 호출하는 대신 캐시를 재사용하고, 캐시 기록이 재빌드를 유발하지도 않습니다. 이 캐시는 `hwaro build --full`에도 지워지지 않으며(페이지 캐시만 초기화됩니다), `on_error = "warn-and-use-cache"`와 함께 오프라인 빌드를 가능하게 하는 것도 이 캐시입니다. `.hwaro/`는 생성 시 자기 자신을 무시하는 `.hwaro/.gitignore`가 함께 쓰이므로 캐시가 `git status`에 나타나지 않습니다. 긴 `hwaro serve` 세션에서는 각 소스를 한 번 가져와 메모리에서 재사용합니다. `cache` TTL이 있는 항목은 TTL이 만료된 뒤 첫 전체 재빌드에서 다시 가져오고, TTL이 없는 항목은 저장할 때마다가 아니라 세션당 한 번만 가져옵니다. 세션이 이미 페이로드를 갖고 있는 상태에서 재요청이 실패하면 `on_error` 설정과 무관하게 경고를 남기고 기존 페이로드를 계속 사용하므로, 오프라인에서도 편집을 이어갈 수 있습니다. `hwaro build`는 빌드마다 별도 프로세스이므로 영향이 없으며 `cache`/`on_error`를 그대로 따릅니다. 페이로드가 바뀌면 `data/` 파일을 편집했을 때와 같은 방식으로 캐시된 페이지가 무효화됩니다.

**타임아웃.** 소스마다 연결 10초, 읽기 1회당 30초, 그리고 전체 120초가 주어집니다. 마지막 제한은 모든 리디렉션 구간과 본문 전체를 아우르므로, 읽기 타임아웃을 아슬아슬하게 피하며 바이트를 흘려보내는 소스가 빌드를 붙잡아 둘 수 없습니다. 어느 하나라도 초과하면 다른 실패와 마찬가지로 `on_error`가 처리합니다.

**충돌.** 원격 `key`가 디스크에도 존재하면(예: `key = "team"` 옆에 `data/team.json`) 두 소스를 모두 명시한 설정 오류가 발생합니다. 하나의 키는 정확히 하나의 소스만 가져야 하므로, `site.data.team`이 어느 쪽이 이기는지에 따라 조용히 달라지는 일은 없습니다.

원격 소스는 의도적으로 설정 전용입니다. `load_data()`와 숏코드는 URL을 받을 수 없습니다. 소스마다 GET 요청 하나 이상이 필요하다면(페이지네이션, POST 본문, 응답 가공) [사전 빌드 훅](/ko/features/build-hooks/#api에서-데이터-가져오기)으로 `data/`에 받아 두세요.

### 사이트 작성자

Hwaro는 프론트 매터의 `authors` 필드(`authors = ["id"]`)에 정의된 모든 작성자를 `site.authors`로 자동 집계합니다.

#### 작성자 정의

`data/authors.yml`(또는 `.json`, `.toml`) 파일을 만들어 작성자 데이터를 보강할 수 있습니다. 키는 페이지 프론트 매터에서 쓴 작성자 ID와 일치해야 합니다. ID는 앞뒤 공백을 제거하고 소문자로 바꾸며, 데이터 키도 같은 방식으로 비교하므로 `authors = ["John-Doe"]`는 `john-doe:`나 `John-Doe:` 항목을 모두 찾습니다(대소문자만 다른 키가 함께 있으면 정확히 소문자인 키가 우선합니다).

**content/my-post.md**

```yaml
---
title: "My Post"
authors: ["john-doe"]
---
```

**data/authors.yml**

```yaml
john-doe:
  name: "John Doe"
  bio: "Creator of things."
  avatar: "/images/john.jpg"
```

#### 템플릿에서 사용

`site.authors` 객체는 목록에 나오는 페이지가 참조하는 모든 작성자를 소문자 ID를 키로 담습니다. 초안, 헤드리스(`render = false`) 페이지, 생성된 페이지, `redirect_to` 리다이렉트 페이지는 `/authors/` 택소노미와 마찬가지로 건너뛰며, 어느 페이지도 참조하지 않는 `data/authors.yml` 항목은 추가되지 않습니다. 각 작성자 객체는 다음을 갖습니다.
- `key`: 소문자로 바꾼 작성자 ID(예: "john-doe")
- `name`: 작성자 이름(데이터에서 가져오거나, 없으면 처음 쓰인 그대로의 ID)
- `pages`: 이 작성자가 쓴 페이지 목록(최신순). 각 항목에는 `title`, `url`, `date`, `description`, `image`, `summary`, `summary_truncated`, `tags`, `reading_time`, `word_count`, `language`가 있습니다
- `data/authors.yml`에 정의한 모든 커스텀 필드

```jinja
{% for id, author in site.authors %}
  <div class="author">
    <img src="{{ author.avatar | e }}" alt="{{ author.name | e }}">
    <h3>{{ author.name | e }}</h3>
    <p>{{ author.bio | e }}</p>

    <h4>Recent Posts</h4>
    <ul>
    {% for p in author.pages %}
      <li><a href="{{ base_url }}{{ p.url }}">{{ p.title | e }}</a></li>
    {% endfor %}
    </ul>
  </div>
{% endfor %}
```

### 예시

```jinja
<title>{{ site.title | e }}</title>
<link rel="canonical" href="{{ site.base_url }}{{ page.url }}">
```

---

## Section

관련 콘텐츠를 묶는, `_index.md`가 있는 디렉터리입니다.

### 속성

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| section.title | String | 섹션 제목 |
| section.description | String? | 섹션 설명 |
| section.pages | Array\<Page> | 이 섹션의 페이지 (페이지네이션된 섹션에서는 현재 페이지에 보이는 페이지) |
| section.pages_count | Int | `section.pages`의 항목 수 |
| section.list | String | 미리 렌더링된 HTML 목록(`section_list`) |
| section.subsections | Array\<Section> | 자식 섹션(`weight`, 경로 순으로 정렬) |
| section.assets | Array\<String> | 섹션의 정적 파일 |
| section.page_template | String? | 페이지 기본 템플릿 |
| section.paginate_path | String | 페이지네이션 URL 패턴 |
| section.redirect_to | String? | 리다이렉트 URL |

`section.html`에서 현재 섹션의 URL이 필요하면 `page.url`을 사용합니다.

### 플랫 별칭

| 변수 | 동일 표현 |
|----------|------------|
| section_title | section.title |
| section_description | section.description |
| section_list | 미리 렌더링된 페이지 HTML 목록 |

### 목록 속 섹션 객체

`section.subsections`, `site.sections`, `get_section()` 결과의 섹션 객체는 현재 페이지의 `section`과 필드 구성이 다르며 더 많습니다(`list`, `page_template`, `paginate_path`, `redirect_to`는 없습니다).

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| title, description, url | String | 섹션 페이지와 동일 |
| path | String | 소스 경로(`blog/_index.md`) |
| name | String | 섹션 이름(`blog`, `docs/guides`, 루트는 빈 문자열) |
| top_level | Bool | `name`에 `/`가 없음 |
| date | String | 섹션 날짜(YYYY-MM-DD, 없으면 빈 문자열) |
| draft, is_index, transparent | Bool | 프론트 매터 값 |
| language | String | 적용된 언어 코드 |
| weight | Int | 섹션 가중치 |
| sort_by | String | 프론트 매터의 `sort_by`(없으면 빈 문자열이며 날짜순으로 정렬) |
| reverse | Bool | 프론트 매터의 `reverse` |
| paginate | Int | 페이지당 항목 수(없으면 `0`) |
| pagination_enabled | Bool? | 프론트 매터의 `pagination_enabled`(없으면 `none`) |
| pages, pages_count | Array\<Page>, Int | 섹션의 정렬 순서대로 나열된 페이지와 그 수 |
| assets | Array\<String> | 함께 둔 파일 |
| subsections | Array\<Section> | 같은 형태의 하위 섹션(루트 섹션 자신의 항목에서는 빈 배열) |
| version | Object? | 버전 문서 사이트에서만 |
| translation_key | String? | 프론트 매터의 `translation_key`(없으면 정의되지 않음) |

### 페이지 순회

```jinja
{% for p in section.pages %}
<article>
  <h2><a href="{{ base_url }}{{ p.url }}">{{ p.title | e }}</a></h2>
  <time>{{ p.date }}</time>
  {% if p.description %}
  <p>{{ p.description | e }}</p>
  {% endif %}
</article>
{% endfor %}
```

### 하위 섹션 순회

```jinja
{% for sub in section.subsections %}
<div class="category">
  <a href="{{ base_url }}{{ sub.url }}">{{ sub.title | e }}</a>
  <span>({{ sub.pages_count }} articles)</span>
</div>
{% endfor %}
```

### section_list 사용

단순한 목록에는 미리 렌더링된 HTML을 사용합니다.

```jinja
<ul>{{ section_list | safe }}</ul>
```

마크업을 직접 구성하려면 `section.pages`를 순회합니다.

```jinja
<ul>
{% for p in section.pages %}
  <li>
    <a href="{{ base_url }}{{ p.url }}">{{ p.title | e }}</a>
    {% if p.date %}<time>{{ p.date }}</time>{% endif %}
  </li>
{% endfor %}
</ul>
```

---

## Page

개별 콘텐츠 파일(`.md`)입니다.

### 핵심 속성

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| page.title | String | 페이지 제목 |
| page.description | String? | 페이지 설명 |
| page.url | String | 사이트 기준 상대 URL 경로(`/blog/my-post/`). `base_url`의 경로는 들어 있지 않으므로 하위 경로 배포에서도 동작하도록 `{{ base_url }}{{ page.url }}` 형태로 링크합니다 |
| page.permalink | String? | base_url을 포함한 절대 URL |
| page.section | String | 부모 섹션 이름 |
| page.date | String? | 발행일(YYYY-MM-DD) |
| page.updated | String? | 마지막 수정일 |
| page.language | String | 적용된 언어 코드 |
| page.translations | Array\<TranslationLink> | 언어별 번역본 |
| page.translation_key | String | 페이지 프론트 매터의 `translation_key`. 지정하지 않은 페이지에서는 정의되지 않음(빈 값으로 출력) |
| page.version | Object? | 문서 버전 (어느 버전에도 속하지 않는 페이지는 `nil`, `[[versions.list]]`가 없는 사이트에서는 정의되지 않음) — [page.version](#pageversion) 참고 |
| page.version_links | Array\<VersionLink> | 버전 전환기 행 (`[[versions.list]]`가 없는 사이트에서는 정의되지 않으므로 순회해도 아무것도 출력되지 않음) |

렌더링된 HTML 콘텐츠는 최상위 `content` 변수로 제공됩니다.

### URL 형태

`page.url`, `page.permalink`, `section.url`, `search.json`의 `url`은 경로를 **작성한 그대로** 유지합니다. `content/posts/C++ Tips.md`는 `/posts/C++ Tips/`가 되고, 디스크의 출력 디렉터리 이름도 같습니다(`public/posts/C++ Tips/`). 예외는 경로를 끝내거나 `href="…"`를 벗어나게 하는 문자, 그리고 제어 문자입니다. `#`, `?`, `"`, `<`, `>`는 항상 `%23`, `%3F`, `%22`, `%3C`, `%3E`로 쓰고, ASCII 제어 문자(탭, 줄 바꿈, 0x20 미만의 다른 바이트, DEL)는 `%09`처럼 `%XX` 이스케이프로 씁니다(디렉터리 이름은 원래 그대로입니다). 반면 엄격한 URI를 요구하는 곳에 쓰는 URL은 **퍼센트 인코딩**됩니다. `<link rel="canonical">`과 `og:url`(`canonical_tag`, `seo.canonical_url`), `sitemap.xml`, RSS/Atom 피드, `llms.txt`, JSON-LD, `aliases`로 생성되는 리다이렉트 페이지가 모두 `/posts/C%2B%2B%20Tips/`로 출력합니다. 한글 등 비ASCII도 마찬가지입니다. `/posts/한글/`은 사이트맵에서 `/posts/%ED%95%9C%EA%B8%80/`가 됩니다.

콘텐츠 경로에서 가져온 이름은 파일 시스템이 어떤 형태로 저장했든 유니코드 **NFC**(조합형)로 씁니다(macOS 도구는 파일 이름을 분해형인 NFD로 쓰는 경우가 많습니다). 그래서 `content/한글.md`는 어느 체크아웃에서나 `/한글/`에 게시되고, 출력 디렉터리, 페이지 번들 파일, 이미지 변형, 검색 샤드도 NFC 이름을 받습니다. `slug`와 `path`도 같은 방식으로 맞추지만, `aliases`는 적은 그대로 쓰고 `static/` 아래 파일은 저장된 이름을 유지합니다.

브라우저는 `href="{{ page.url }}"`처럼 인코딩하지 않은 값도 알아서 인코딩하므로 일반 링크에는 별도 처리가 필요 없습니다. 기계가 읽는 용도로 템플릿에서 URL을 직접 만든다면 경로를 인코딩하세요: `{{ site.base_url }}{{ page.url | urlencode }}`. [`urlencode`](/ko/templates/filters/) 필터는 `/`를 유지하지만 이미 있는 `%XX`를 인식하지 못하므로, `page.permalink`나 이미 인코딩된 값이 아니라 `page.url`에 적용합니다.

### 메타데이터 속성

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| page.draft | Bool | 초안 여부 |
| page.weight | Int | 정렬 가중치 |
| page.image | String? | 대표 이미지 경로 |
| page.authors | Array\<String> | 프론트 매터에 쓴 그대로의 작성자 ID([사이트 작성자](#사이트-작성자) 참고) |
| page.tags | Array\<String> | 프론트 매터의 태그 |
| page.taxonomies | Object | 이 페이지의 택소노미 항목(`page.taxonomies.tags`, `page.taxonomies.<name>`) |
| page.extra | Object | 커스텀 프론트 매터 필드 |

### 계산 속성

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| page.word_count | Int | 단어 수. `include_md`, `include_code`, `![[note]]`로 가져온 텍스트도 포함. 중국어/일본어(한자, 히라가나, 가타카나)는 글자 하나를 한 단어로 세고, 한국어를 포함한 나머지 문자는 공백으로 구분된 단어를 셈 |
| page.reading_time | Int | 읽기 시간(분, 올림): 분당 약 200단어, 중국어/일본어 글자는 분당 약 500자 |
| page.summary | String? | 요약 HTML: `<!-- more -->` 앞부분, 없으면 `page.description`, 그것도 없으면 렌더링된 본문의 자동 발췌문(`[content] summary_length`, 이스케이프된 `<p>` 하나). 삽입할 때는 `\| safe`와 함께 사용(예: `{{ page.summary \| safe }}`). `<meta name="description">`에는 `page.description`을 직접 사용 |
| page.summary_truncated | Bool | `page.summary`가 잘린 자동 발췌문일 때만 `true` ("더 읽기" 링크에 유용) |
| page.assets | Array\<String> | 페이지 번들의 정적 파일 |
| page.path | String | `content/` 기준 소스 경로(`blog/my-post.md`) |
| page.series | String | 프론트 매터의 시리즈 이름(없으면 빈 문자열) |
| page.series_index | Int | 시리즈 안에서 1부터 시작하는 순번(`[series]` 활성화 필요) |
| page.series_pages | Array\<Page> | 같은 시리즈의 모든 페이지(`series_weight` 순 정렬) |
| page.related_posts | Array\<Page> | 택소노미 항목을 공유하는 페이지(`[related]` 활성화 필요) |
| page.backlinks | Array\<Page> | 이 페이지로 링크하는 같은 언어의 게시된 페이지, 최신순(`[content] backlinks = true` 필요, [백링크](/ko/writing/obsidian/#백링크) 참고) |
| page.git | Object? | 소스 파일의 커밋 메타데이터(`[git]` 활성화 필요, 커밋되지 않았거나 생성된 페이지는 `nil`). 필드: `hash`, `short_hash`, `lastmod`(Time), `first_commit`(Time), `author_name`, `author_email` — [Git 메타데이터](/ko/features/git-info/) 참고 |
| page.source_url | String | `[markdown_source]` mode가 `copy`일 때 복사된 마크다운의 루트 상대 경로(`/blog/hello/index.md`). `page.url`과 같은 모양이며 `base_url`은 없음. `repository` 모드에서는 절대 `http` 또는 `https` URL. 게시할 원문이 없으면 `""`. [마크다운 원문](/ko/features/markdown-source/) 참고 |

### 불리언 플래그

| 속성 | 타입 | 기본값 | 설명 |
|----------|------|---------|-------------|
| page.toc | Bool | false | 목차 표시 여부 |
| page.render | Bool | true | 렌더링 여부 |
| page.is_index | Bool | — | 인덱스 파일 여부: 섹션의 `_index.md`, 홈 페이지, 페이지 번들의 `index.md` |
| page.is_section | Bool | — | 섹션의 `_index.md` 여부. `section.pages`에서 페이지 번들은 남기고 하위 섹션 항목만 빼려면 `rejectattr("is_section")`을 사용하세요 |
| page.generated | Bool | false | 자동 생성된 페이지 여부 |
| page.synthesized | Bool | false | [`[[content.generate]]`](/ko/features/content-generation/)로 만들어진 페이지 여부 |
| page.unlisted | Bool | 미설정 | 자동 목록에서 제외한 페이지에서만 `true` |
| page.in_sitemap | Bool | true | 사이트맵 포함 여부 |
| page.in_search_index | Bool | true | 검색 인덱스 포함 여부 |

### 내비게이션 속성

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| page.lower | Page? | 읽기 순서상 이전 페이지 |
| page.higher | Page? | 읽기 순서상 다음 페이지 |
| page.ancestors | Array\<Object> | 부모 섹션 체인(각 항목은 `title`과 `url`을 가짐) |
| page.translations | Array\<TranslationLink> | 언어별 번역본 |

### 커스텀 메타데이터

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| page.extra | Object | 커스텀 프론트 매터 필드 |

### 플랫 별칭

| 변수 | 동일 표현 |
|----------|------------|
| page_title | page.title |
| page_description | page.description, 없으면 site.description |
| page_url | page.url |
| page_section | page.section |
| page_date | page.date |
| page_image | page.image, 없으면 `[og] default_image` |
| page_summary | page.summary |
| page_word_count | page.word_count |
| page_reading_time | page.reading_time |
| page_permalink | page.permalink |
| page_authors | page.authors |
| page_tags | page.tags |
| page_weight | page.weight |
| page_language | page.language |
| page_translations | page.translations |
| lang_prefix | 기본 언어면 `""`, 다른 언어면 `"/<code>"`(예: `{{ base_url }}{{ lang_prefix }}/posts/`) |
| taxonomy_name | 현재 택소노미 이름(택소노미 페이지) |
| taxonomy_term | 현재 택소노미 항목(택소노미 항목 페이지) |
| content | 렌더링된 HTML 콘텐츠 |

---

## 내비게이션 객체

### page.lower / page.higher

내비게이션은 mdBook이나 Docusaurus처럼 사이트 전체를 하나로 펼친 읽기 순서를 따릅니다. 페이지는 섹션 트리를 깊이 우선으로 순회하는 순서로 정렬됩니다: **섹션 인덱스 → 섹션 페이지 → 하위 섹션(재귀)**. 각 섹션 안에서는 그 섹션의 `sort_by` 설정(weight, date, title)에 따라 정렬됩니다. `_index.md`가 없는 디렉터리의 페이지는 섹션 트리 뒤에 디렉터리별로 모여 섹션 페이지처럼(날짜, 다음으로 경로 순) 정렬됩니다. 홈페이지(루트 `index.md` 또는 `_index.md`)는 항상 맨 앞에 옵니다. 루트 `_index.md`는 섹션이므로 루트에 있는 페이지가 그 바로 뒤, 다른 섹션보다 앞에 옵니다.

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| .title | String | 페이지 제목 |
| .url | String | 페이지 URL |
| .description | String? | 페이지 설명 |
| .date | String? | 페이지 날짜 |

둘 다 `section.pages` 항목과 같은 형태의 전체 페이지 객체이므로 `page.lower.summary`나 `page.lower.extra`도 쓸 수 있습니다.

```jinja
<nav class="post-nav">
  {% if page.lower %}
  <a href="{{ base_url }}{{ page.lower.url }}">← {{ page.lower.title | e }}</a>
  {% endif %}
  
  {% if page.higher %}
  <a href="{{ base_url }}{{ page.higher.url }}">{{ page.higher.title | e }} →</a>
  {% endif %}
</nav>
```

### page.ancestors

브레드크럼에 쓰는 부모 섹션 목록. `title`이 없는 상위 섹션(예: `transparent`
연도 폴더)은 디렉터리 이름(`2022`)을 사용하며, JSON-LD `BreadcrumbList`도
마찬가지입니다:

```jinja
<nav class="breadcrumbs">
  <a href="{{ base_url }}/">Home</a>
  {% for ancestor in page.ancestors %}
  / <a href="{{ base_url }}{{ ancestor.url }}">{{ ancestor.title | e }}</a>
  {% endfor %}
  / <span>{{ page.title | e }}</span>
</nav>
```

### page.version

`[[versions.list]]`가 있는 사이트에서만 제공됩니다([버전별 문서](/ko/features/versioned-docs/) 참고). 어떤 버전 디렉터리에도 속하지 않는 페이지에서는 `nil`입니다.

| 속성 | 타입 | 설명 |
|------|------|------|
| .name | String | 버전 이름 (URL 세그먼트, 예: "v2") |
| .label | String | 표시 라벨 |
| .latest | Bool | 최신 버전인지 |
| .url | String | 페이지 언어 기준 버전 루트 URL |

### page.version_links

설정된 버전마다 한 행씩, 설정 순서대로.

| 속성 | 타입 | 설명 |
|------|------|------|
| .name | String | 버전 이름 |
| .label | String | 표시 라벨 |
| .latest | Bool | 최신 버전인지 |
| .url | String | 그 버전에 같은 페이지가 있으면 그 URL, 없으면 그 버전의 루트 |
| .exists | Bool | 대응 페이지 존재 여부 |
| .current | Bool | 현재 페이지의 버전인지 |

```jinja
{% for v in page.version_links %}
<a href="{{ base_url }}{{ v.url }}"{% if v.current %} aria-current="page"{% endif %}>{{ v.label | e }}</a>
{% endfor %}
```

전역 `versions` 리스트(`{% for v in versions %}`, `versions.latest`, `versions.all`)는 현재 페이지 언어 기준 모든 버전의 루트 URL을 노출합니다.

### page.translations

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| .code | String | 언어 코드(예: "en") |
| .url | String | 번역된 페이지 URL |
| .title | String | 해당 언어의 제목 |
| .is_current | Bool | 현재 페이지의 언어인지 |
| .is_default | Bool | 기본 언어인지 |

```jinja
{% if page.translations %}
<nav class="lang-switcher">
{% for t in page.translations %}
  {% if t.is_current %}
  <span>{{ t.code | upper }}</span>
  {% else %}
  <a href="{{ base_url }}{{ t.url }}">{{ t.code | upper }}</a>
  {% endif %}
{% endfor %}
</nav>
{% endif %}
```

---

## page.extra 접근

프론트 매터의 커스텀 메타데이터:

```markdown
+++
title = "Review"

[extra]
rating = 4.5
featured = true
pros = ["Fast", "Reliable"]
+++
```

```jinja
{% if page.extra.featured %}
<span class="badge">Featured</span>
{% endif %}

<div class="rating">{{ page.extra.rating | e }} / 5</div>

<ul>
{% for pro in page.extra.pros %}
  <li>{{ pro | e }}</li>
{% endfor %}
</ul>
```

프론트 매터 최상위에 쓴 `outputs = ["json"]`도 마찬가지로 알려지지 않은 일반 키로 취급되어 `page.extra.outputs`에 들어가며, 해당 페이지/섹션에 한해 `[outputs]` 설정 기본값을 재정의합니다. [출력 포맷](/ko/features/output-formats/)을 참고합니다.

---

## 시간 변수

| 변수 | 타입 | 설명 |
|----------|------|-------------|
| current_year | Int | 현재 연도(예: 2025) |
| current_date | String | 현재 날짜(YYYY-MM-DD) |
| current_datetime | String | 현재 날짜와 시간 |

```jinja
<footer>&copy; {{ current_year }} {{ site.title | e }}</footer>
```

---

## SEO 변수

**미리 렌더링된 HTML**(하위 호환):

| 변수 | 설명 |
|----------|-------------|
| og_tags | OpenGraph 메타 태그 |
| twitter_tags | Twitter Card 메타 태그 |
| og_all_tags | OG와 Twitter 태그 전부 |
| canonical_tag | 캐노니컬 링크 태그 |
| hreflang_tags | Hreflang 대체 링크 태그(다국어) |
| pagination_seo_links | `<link rel="prev/next">` 태그 |
| alternate_output_tags | 페이지에 활성화된 [출력 포맷](/ko/features/output-formats/)의 `<link rel="alternate">` 태그 |
| jsonld | JSON-LD 구조화 데이터(`jsonld_article`, `jsonld_breadcrumb`, `jsonld_website` 등도 제공, [구조화 데이터](/ko/features/structured-data/) 참고) |

```jinja
<head>
  {{ og_all_tags | safe }}
  {{ canonical_tag | safe }}
  {{ hreflang_tags | safe }}
  {{ pagination_seo_links | safe }}
</head>
```

메타 태그 마크업을 직접 구성할 때 쓰는 **구조화된 데이터**:

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| seo.canonical_url | String | 전체 캐노니컬 URL(base_url + 페이지 URL) |
| seo.og_type | String | OpenGraph 타입(기본: "article") |
| seo.og_image | String | 절대 경로로 해석된 이미지 URL |
| seo.twitter_card | String | Twitter 카드 타입(기본: "summary_large_image") |
| seo.twitter_site | String | Twitter 사이트 핸들 |
| seo.twitter_creator | String | Twitter 작성자 핸들 |
| seo.fb_app_id | String | Facebook 앱 ID |
| seo.hreflang | Array | `page.translations`와 동일 |
| seo.noindex | Bool | 버전 문서 사이트에서만: 이전 버전 페이지면 `true`(`[versions] noindex_old = false`이면 `false`) |

페이지 제목, 설명, URL, 이미지는 `page.title`, `page.description`, `page.url`, `page.image`로 얻습니다. `seo` 객체는 SEO에 특화된 계산 값(해석된 URL, 설정 값)을 제공합니다.

```jinja
<head>
  <link rel="canonical" href="{{ seo.canonical_url }}">
  <meta property="og:title" content="{{ page.title | e }}">
  <meta property="og:type" content="{{ seo.og_type }}">
  <meta property="og:url" content="{{ seo.canonical_url }}">
  {% if page.description %}
  <meta property="og:description" content="{{ page.description | e }}">
  {% endif %}
  {% if seo.og_image %}
  <meta property="og:image" content="{{ seo.og_image | e }}">
  {% endif %}
  <meta name="twitter:card" content="{{ seo.twitter_card }}">
  {% if seo.twitter_site %}
  <meta name="twitter:site" content="{{ seo.twitter_site }}">
  {% endif %}
</head>
```

---

## 에셋 변수

편의를 위해 미리 렌더링된 `<link>`·`<script>` 태그입니다. `config.toml` 설정에서 생성됩니다.

| 변수 | 설명 |
|----------|-------------|
| highlight_css | 구문 강조 CSS `<link>` 태그 |
| highlight_js | 구문 강조 JS `<script>` 태그 |
| highlight_tags | CSS와 JS 태그 전부 |
| auto_includes_css | 자동 인클루드된 CSS `<link>` 태그 |
| auto_includes_js | 자동 인클루드된 JS `<script>` 태그 |
| auto_includes | 모든 자동 인클루드 태그 |
| math_tags | `[markdown] math`용 KaTeX/MathJax 태그(math가 꺼져 있으면 빈 문자열) |
| mermaid_tags | Mermaid 스크립트 태그(`[markdown] mermaid`가 꺼져 있으면 빈 문자열) |
| pwa_tags | PWA manifest 링크, theme-color 메타, 서비스 워커 등록 태그(`[pwa]` 비활성 시 빈 문자열) |
| search_tags | [내장 검색 UI](/ko/features/search/#내장-ui)의 스타일시트와 스크립트 태그(`[search] ui = true`가 아니면 빈 문자열) |

```jinja
<head>
  {{ highlight_css | safe }}
  {{ auto_includes_css | safe }}
</head>
<body>
  ...
  {{ highlight_js | safe }}
  {{ auto_includes_js | safe }}
</body>
```

---

## 목차

프론트 매터에 `toc = true`가 있을 때만 사용할 수 있습니다.

**미리 렌더링된 HTML**(하위 호환):

| 변수 | 타입 | 설명 |
|----------|------|-------------|
| toc | String | 생성된 목차 HTML |
| toc_obj.html | String | 같은 목차 HTML의 객체 형태 |

```jinja
{% if page.toc %}
<aside class="toc">
  {{ toc | safe }}
</aside>
{% endif %}
```

목차 마크업을 직접 구성할 때 쓰는 **구조화된 데이터**:

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| toc_obj.headers | Array | 구조화된 목차 헤더 객체 |
| toc_obj.headers[].level | Int | 헤딩 레벨(2-6) |
| toc_obj.headers[].id | String | 앵커 ID |
| toc_obj.headers[].title | String | 헤딩 텍스트 |
| toc_obj.headers[].permalink | String | 헤딩으로 가는 프래그먼트 링크(`#id`) |
| toc_obj.headers[].children | Array | 중첩된 자식 헤더(같은 구조) |

```jinja
{% if page.toc %}
<nav class="toc">
  <ul>
  {% for h in toc_obj.headers %}
    <li>
      <a href="{{ h.permalink }}">{{ h.title }}</a>
      {% if h.children %}
      <ul>
        {% for child in h.children %}
        <li><a href="{{ child.permalink }}">{{ child.title }}</a></li>
        {% endfor %}
      </ul>
      {% endif %}
    </li>
  {% endfor %}
  </ul>
</nav>
{% endif %}
```

---

## Paginator

섹션·택소노미 항목 템플릿에서 페이지네이션이 활성화된 경우([섹션 프론트 매터](/ko/writing/sections/#프론트-매터)의 `paginate`, 택소노미는 `paginate_by`) 사용할 수 있습니다. 1페이지는 섹션 URL에, 이후 페이지는 `{url}/{paginate_path}/{n}/`에 생성됩니다. 이 URL은 `page.url`처럼 사이트 기준 상대 경로이므로 링크에서는 `{{ base_url }}`을 앞에 붙입니다.

| 속성 | 타입 | 설명 |
|----------|------|-------------|
| paginator.paginate_by | Int | 페이지당 항목 수 |
| paginator.base_url | String | 페이저 기본 URL(`{url}/{paginate_path}/`) |
| paginator.number_pagers | Int | 전체 페이지 수 |
| paginator.first | String | 첫 페이지 URL |
| paginator.last | String | 마지막 페이지 URL |
| paginator.previous | String? | 이전 페이지 URL(첫 페이지에서는 nil) |
| paginator.next | String? | 다음 페이지 URL(마지막 페이지에서는 nil) |
| paginator.pages | Array\<Page> | 현재 페이저의 페이지 목록 |
| paginator.current_index | Int | 현재 페이지 번호(1부터 시작) |
| paginator.total_pages | Int | `number_pagers`와 동일 |

같은 데이터를 `pagination_obj` 변형으로도 쓸 수 있습니다. `previous_url`, `next_url`, `first_url`, `last_url`, `current_page`, `total_pages`, `total_items`, `per_page`, `has_previous`, `has_next`, 그리고 `html`(미리 렌더링된 내비게이션, 플랫 변수 `pagination`으로도 제공)을 노출합니다.

```jinja
{% if paginator is defined and paginator.number_pagers > 1 %}
<nav>
  {% if paginator.previous %}<a href="{{ base_url }}{{ paginator.previous }}">Prev</a>{% endif %}
  <span>{{ paginator.current_index }} / {{ paginator.number_pagers }}</span>
  {% if paginator.next %}<a href="{{ base_url }}{{ paginator.next }}">Next</a>{% endif %}
</nav>
{% endif %}
```

---

## 택소노미 변수

택소노미 템플릿에서 사용할 수 있습니다.

| 변수 | 타입 | 설명 |
|----------|------|-------------|
| taxonomy_name | String | 택소노미 이름(예: "tags") |
| taxonomy_term | String | 현재 항목 이름(인덱스 페이지에서는 빈 문자열) |
| content | String | 미리 렌더링된 목록 HTML(항목 또는 페이지) |
| term_content | String | 항목의 `content/<taxonomy>/<slug>/_index.md` 본문을 렌더링한 HTML(항목 페이지 전용, 파일이 없으면 빈 문자열) |

`_index.md`가 있는 항목 페이지에서는 `page.title`, `page.description`, `page.image`, `page.extra`가 그 파일의 값을 따릅니다. [콘텐츠로 항목 페이지 꾸미기](/ko/writing/taxonomies/#콘텐츠로-항목-페이지-꾸미기)를 참고합니다.

목록을 직접 구성하려면 `get_taxonomy()`를 사용합니다. [택소노미](/ko/writing/taxonomies/)를 참고합니다.

---

## 메뉴

`site.menus`는 **기본 언어**의 이름 있는 메뉴(설정의 `[[menus.*]]` + 프론트 매터의 `menus`/`menu` 등록)를 노출합니다. 템플릿 안에서는 `site.menus.<name>`보다 `get_menu(name="...")`을 권장합니다. **현재 페이지**의 언어를 기준으로 해석하고, 없으면 기본 언어로 폴백합니다.

```jinja
{% for item in get_menu(name="main") %}
<a href="{{ item.href }}"{% if item.url | active_path %} aria-current="page"{% endif %}>{{ item.name | e }}</a>
{% endfor %}
```

### 엔트리 속성

| 속성 | 타입 | 설명 |
|----------|------|--------------|
| name | String | 표시 레이블 |
| url | String | 아무것도 붙지 않은 루트 상대 경로, 또는 손대지 않은 외부 URL — `page.url`과 비교 가능. `url` 없이 적은 엔트리(그룹 제목)는 빈 문자열이므로 링크 없이 렌더링하세요 |
| href | String | 내부 링크면 `url`에 사이트 `base_path`를 적용한 값, 외부면 그대로 — `<a href>`에는 이 값을 사용 |
| identifier | String | 메뉴 안에서 고유한 키 |
| weight | Int | 정렬 순서 |
| external | Bool | `http://`, `https://`, `//` URL이면 `true` |
| children | Array\<Entry\> | `parent`가 이 엔트리의 `identifier`와 일치하는 중첩 엔트리 |
| page | Page? | 등록한 페이지의 데이터(프론트 매터로 등록된 엔트리만; 설정으로만 등록됐거나 섹션에서 등록된 엔트리는 nil) |

전체 설정/프론트 매터 레퍼런스, 계층 구조, 언어별 동작은 [메뉴](/ko/features/menus/)를 참고합니다.

## HTML 값

다음 변수에는 hwaro가 렌더링한 HTML(또는 이미 이스케이프한 텍스트)이 들어 있습니다. 이들은 *안전(safe)* 값이라 그대로 출력되며, [`[templates] autoescape`](/ko/templates/syntax/#html-이스케이프)에서도 다시 이스케이프되지 않습니다.

- 콘텐츠: `content`, `term_content`, `page.summary` / `page_summary`(`<!-- more -->` 요약이나 자동 발췌. `page.description`으로 대체될 때는 HTML이 아니라 그 텍스트입니다), `section.list` / `section_list`, 목록 속 모든 페이지 객체의 `summary`
- 내비게이션: `toc`, `toc_obj.html`, `toc_obj.headers[].title`, `.id`, `.permalink`(태그를 뺀, 이미 이스케이프된 제목 텍스트. 자동 이스케이프에서는 HTML로 직접 쓴 헤딩의 따옴표, `<`, `&`도 이스케이프됩니다), `pagination`, `pagination_obj.html`
- head 태그: `og_tags`, `twitter_tags`, `og_all_tags`, `canonical_tag`, `hreflang_tags`, `alternate_output_tags`, `pagination_seo_links`, `jsonld`와 모든 `jsonld_*`, `highlight_css`, `highlight_js`, `highlight_tags`, `math_tags`, `mermaid_tags`, `pwa_tags`, `search_tags`, `auto_includes`, `auto_includes_css`, `auto_includes_js`
- 렌더 훅: 헤딩의 `id`와 코드 블록의 `copy`를 뺀 모든 훅 변수([렌더 훅](/ko/templates/render-hooks/#컨텍스트-변수) 참고). 숏코드: `[markdown] safe = false`(기본값)일 때 블록 숏코드(`{% sc() %}…{% end %}`)의 `body`. 인라인 `{{ sc(body="…") }}` 인자와 `safe = true`일 때의 블록 본문은 텍스트입니다([블록 숏코드](/ko/writing/shortcodes/#블록-숏코드) 참고)
- 피드 템플릿: `content_html`, 그리고 `content_is_html`일 때의 `content`

그 밖의 값은 텍스트나 URL(제목, 설명, 이름, `page.extra`, `site.data`, i18n 문자열, `page.url`, `permalink`)이며 자동 이스케이프에서는 이스케이프됩니다. 일부러 HTML을 넣은 텍스트 필드는 출력하는 곳에 `| safe`가 필요합니다.

---

## 타입 레퍼런스

### 요약표

| 타입 | 설명 |
|------|-------------|
| String | 텍스트 값 |
| String? | 선택적 텍스트(nil 가능) |
| Int | 정수 |
| Bool | true/false |
| Array\<T> | T 타입의 목록 |
| Object | 키-값 맵 |

### 템플릿에서 확인

```jinja
{# Check for nil #}
{% if page.description %}...{% endif %}

{# Check for empty array #}
{% if page.authors %}...{% endif %}

{# Check for empty string #}
{% if page.description is present %}...{% endif %}

{# Default value #}
{{ page.description | default(value=site.description) | e }}
```

---

## IndieWeb

blog, docs, book, simple 스캐폴드는 이미 렌더하는 HTML에 [microformats2](https://microformats.org/wiki/microformats2) 클래스를 붙입니다. 이 클래스는 일반 HTML 클래스입니다. 켜는 설정 플래그는 없습니다. JSON-LD 출력은 바뀌지 않습니다. [구조화 데이터](/ko/features/structured-data/)를 참고합니다.

`bare`에는 이 클래스가 없습니다. 이미 자기 템플릿을 가진 사이트는 바뀌지 않습니다. `hwaro init`으로 새로 만든 blog, docs, book, simple 사이트에 클래스가 들어갑니다.

글이나 페이지는 자기 요소에 `h-entry`를 답니다. 제목은 `p-name`입니다. 템플릿이 이미 출력하는 발행 `<time>`은 `dt-published`입니다. 템플릿이 이미 출력하는 수정 시각은 `dt-updated`입니다. 이 스캐폴드들은 수정 시각을 출력하지 않으므로 `dt-updated`를 내지 않습니다. 본문은 `e-content`를 단 자식 요소에 있습니다. 페이지 주소를 가리키는 자식 링크는 `u-url`입니다. 템플릿이 이미 출력하는 용어 링크는 `p-category`입니다. blog 스캐폴드는 글의 태그에 이 클래스를 붙입니다. docs, book, simple은 용어 목록을 출력하지 않습니다.

목록은 페이지 `h-entry` 바깥의 별도 `h-feed`입니다. blog 홈, blog 아카이브, 그리고 blog, docs, book, simple의 섹션 인덱스가 해당합니다. 템플릿이 직접 렌더하는 각 항목은 `h-entry`입니다. 그 제목 링크는 `u-url`과 `p-name`입니다. 항목에 이미 있는 `<time>`은 `dt-published`입니다.

스캐폴드가 이미 출력하는 사이트 제목 블록은 `h-card`입니다. 이름은 `p-name`이고, 홈 링크는 `u-url`입니다.

택소노미 인덱스와 용어 페이지는 `h-entry`입니다. `content` 안의 링크는 템플릿 마크업이 아니라 생성된 HTML이므로 이 페이지는 `h-feed`가 아닙니다.

## 함께 보기

- [문법](/ko/templates/syntax/) — Jinja2 기본
- [함수](/ko/templates/functions/) — 데이터 조회 함수
- [필터](/ko/templates/filters/) — 값 변환
