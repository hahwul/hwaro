+++
title = "첫 사이트 만들기"
description = "Hwaro로 블로그를 만들고 미리 보기"
weight = 2
toc = true
+++

이 가이드에서는 블로그 스캐폴드로 사이트를 만들고 로컬에서 미리 봅니다.

## 1. 프로젝트 생성

```bash
hwaro init my-site --scaffold blog
cd my-site
```

내장 스캐폴드:

| 스캐폴드 | 설명 |
|----------|-------------|
| `simple` | 랜딩 페이지, 소규모 사이트 (기본값) |
| `bare` | 시맨틱 HTML만 있는 최소 구조 |
| `blog` | 태그, 읽기 시간, 이전/다음 글 이동이 있는 포스트 |
| `docs` | 사이드바와 이전/다음 페이지 이동이 있는 문서 |
| `book` | 챕터, 이전/다음 이동, 키보드 단축키가 있는 책 |

스타일이 있는 네 가지 스캐폴드는 제목에 Charter 글꼴을 쓰고 사이트 이름 옆에
작은 화로 문양을 표시합니다. `simple`에서는 **Explore the project files**를
펼치면 레이아웃과 설정 파일의 위치를 볼 수 있습니다. 작은 화면에서 메뉴 버튼을
누르면 `blog`는 글 탐색 메뉴를, `docs`는 전체 문서 목차를 엽니다. `book`에서는
목차에서 언어를 바꾸거나 장 끝의 링크로 이전 장과 다음 장을 오갈 수 있습니다.

색상을 바꾸려면 `simple`은 `templates/header.html`에서, 나머지 세 스캐폴드는
`static/css/style.css`에서 `--bg`, `--text`, `--primary` 값을 수정하세요.
`light-dark()`의 첫 번째 색은 라이트 모드에, 두 번째 색은 다크 모드에 쓰입니다.
화로 문양을 없애려면 `simple`은 `templates/header.html`에서, 나머지는
`templates/partials/nav.html`에서 `class="hearth"`가 붙은 SVG를 삭제하세요.

기본 테마는 독자의 시스템 설정을 따릅니다. 헤더의 테마 버튼으로 자동, 라이트,
다크 모드를 차례로 선택할 수 있습니다. 브라우저는 선택한 모드를 `localStorage`에
저장하고 화면을 그리기 전에 적용합니다.

스타일이 포함된 스캐폴드에는 반투명 고정 헤더가 있습니다. 지원하는
브라우저에서는 페이지를 이동할 때 뷰 전환 효과가 적용됩니다. 블로그 글과
책의 각 장에서는 CSS로 읽기 진행률을 표시합니다. 애니메이션에는 독자의
`prefers-reduced-motion` 설정을 반영합니다.

{% preview_gallery() %}
<a class="preview-item" href="/images/scaffolds/scaffold-simple.png" target="_blank" rel="noopener"><img src="/images/scaffolds/scaffold-simple.png" alt="simple 스캐폴드" width="1280" height="800" loading="lazy"><div class="preview-label"><code>simple</code> — 랜딩 페이지, 소규모 사이트</div></a>
<a class="preview-item" href="/images/scaffolds/scaffold-bare.png" target="_blank" rel="noopener"><img src="/images/scaffolds/scaffold-bare.png" alt="bare 스캐폴드" width="1280" height="800" loading="lazy"><div class="preview-label"><code>bare</code> — 시맨틱 HTML만 있는 최소 구조</div></a>
<a class="preview-item" href="/images/scaffolds/scaffold-blog.png" target="_blank" rel="noopener"><img src="/images/scaffolds/scaffold-blog.png" alt="blog 스캐폴드" width="1280" height="800" loading="lazy"><div class="preview-label"><code>blog</code> — 태그와 카테고리가 있는 포스트</div></a>
<a class="preview-item" href="/images/scaffolds/scaffold-docs.png" target="_blank" rel="noopener"><img src="/images/scaffolds/scaffold-docs.png" alt="docs 스캐폴드" width="1280" height="800" loading="lazy"><div class="preview-label"><code>docs</code> — 사이드바가 있는 문서</div></a>
<a class="preview-item" href="/images/scaffolds/scaffold-book.png" target="_blank" rel="noopener"><img src="/images/scaffolds/scaffold-book.png" alt="book 스캐폴드" width="1280" height="800" loading="lazy"><div class="preview-label"><code>book</code> — 챕터가 있는 책</div></a>
{% end %}

사이트 예제를 가져다 쓰려면 [Hwaro Examples](https://examples.hwaro.hahwul.com/)를 참고합니다.

## 2. 개발 서버 시작

```bash
hwaro serve
```

`http://localhost:3000`을 엽니다. 변경 사항은 자동으로 다시 로드됩니다.

## 3. 프로젝트 구조

```
my-site/
├── config.toml      # Site configuration
├── content/         # Markdown content
│   ├── index.md     # Homepage
│   ├── about.md
│   └── posts/       # Blog section
│       ├── _index.md
│       └── hello-world.md
├── templates/       # Jinja2 templates
├── static/          # Static files (CSS, JS, images)
├── archetypes/      # Front matter templates for hwaro new
├── AGENTS.md        # AI 코딩 에이전트용 안내 (--skip-agents-md로 생략)
├── data/            # 선택: site.data로 노출되는 JSON/YAML/TOML (CSV는 load_data()로)
└── public/          # Generated output
```

### 파일을 어디에 둘까

두 가지만 기억하면 됩니다.

**`data/`는 프로젝트 루트에 둡니다.** `content/` 안이 아니라 `config.toml` 옆입니다. 이 디렉터리의 파일은 자동으로 로드되고 파일 이름이 키가 되므로, `data/team.json`은 어느 템플릿에서든 `site.data.team`으로 쓸 수 있습니다.

```jinja
{% for member in site.data.team %}
  <li>{{ member.name | e }}</li>
{% endfor %}
```

하위 디렉터리는 중첩됩니다(`data/users/alice.yml` → `site.data.users.alice`). `hwaro init`은 이 디렉터리를 만들지 않으니 필요할 때 직접 추가하세요. 자세한 규칙은 [데이터 모델](/ko/templates/data-model/)을 참고하세요.

**이미지 같은 정적 파일은 `static/`에 둡니다.** `static/images/photo.jpg`는 출력물에서 `/images/photo.jpg`로 복사되므로, 앞에 슬래시를 붙여 참조합니다.

```
{{ figure(src="/images/photo.jpg", caption="A photo") }}
```

`example.com/my-site/`처럼 하위 경로에 배포할 때도 앞의 `/`를 그대로 두세요. Hwaro가 빌드 시점에 루트 상대 `src`와 `href`에 `base_url`의 하위 경로를 붙여 주기 때문에, 같은 콘텐츠가 양쪽에서 모두 동작합니다.

이미 하위 경로로 시작하는 값(`/my-site/about/`)은 쓴 그대로 둡니다. 예외는 하위 경로와 이름이 같은 최상위 섹션입니다. `base_url = "https://example.com/docs"`에 `content/docs/intro.md`가 있으면 `/docs/intro/`가 가리킬 수 있는 페이지는 그것뿐이므로 `/docs/docs/intro/`로 바뀝니다. `/intro/`도 함께 있으면 링크를 쓴 그대로 두니, 헷갈리지 않게 하려면 `@/docs/intro.md`로 링크하세요.

에셋을 그 파일을 쓰는 페이지 옆, 즉 `content/` 안에 두는 것도 가능하지만 이는 선택 기능입니다. 먼저 [콘텐츠 파일](/ko/features/content-files/)을 활성화하세요.

```toml
[content.files]
allow_extensions = ["jpg", "png", "svg", "pdf"]
```

## 4. 설정 수정

`config.toml`을 엽니다:

```toml
title = "My Site"
description = "A site built with Hwaro"
base_url = "https://example.com"
```

## 5. 페이지 만들기

```bash
hwaro new content/contact.md
```

> **팁:** 인자 없이 `hwaro new`를 실행하면 대화형 위저드가 열립니다.
> 경로를 추천해 주고 제목, 설명, 태그 등을 대신 받아 줍니다.

`content/contact.md`를 수정합니다:

```markdown
+++
title = "Contact"
+++

Reach me at hello@example.com.
```

`http://localhost:3000/contact/`에서 확인합니다.

## 6. 섹션 만들기

섹션은 관련 콘텐츠를 묶는 단위입니다. 블로그 섹션을 만들어 봅니다:

```bash
mkdir -p content/blog
```

`content/blog/_index.md`를 만듭니다:

```markdown
+++
title = "Blog"
sort_by = "date"
+++

My blog posts.
```

`content/blog/first-post.md`를 만듭니다:

```markdown
+++
title = "My First Post"
date = "2024-01-15"
tags = ["hello"]
+++

Hello, world!
```

`http://localhost:3000/blog/`에서 확인합니다.

## 7. 프로덕션 빌드

```bash
hwaro build
```

`public/` 디렉터리를 아무 정적 호스트에나 배포하면 됩니다. 간단한 설정 방법은 [GitHub Pages](/ko/deploy/github-pages/) 배포 가이드에 있습니다.

## 선택: AI 에이전트와 함께 만들기

Claude Code, Cursor, Codex 같은 스킬 지원 에이전트를 쓴다면, Hwaro가 제공하는
두 개의 [에이전트 스킬](/ko/integrations/skills/)로 방금 만든 프로젝트를 다루는
방법을 에이전트에게 가르칠 수 있습니다:

| 스킬 | 하는 일 |
|-------|--------------|
| `hwaro` | `init`, `new`, `serve`, `build`, `doctor`와 콘텐츠 도구를 제대로 실행합니다. 텍스트 출력을 추측하는 대신 `--json` 출력 규약과 `HWARO_E_*` 종료 코드를 사용합니다. |
| `hwaro-design` | Hwaro의 Crinja 템플릿과 `light-dark()` 디자인 토큰 안에서 사이트를 디자인하고 리테마합니다. 전형적인 AI 느낌의 레이아웃을 피하는 안티슬롭 원칙을 따릅니다. |

명령 하나로 둘 다 설치합니다:

```bash
npx skills add hahwul/hwaro
```

이후 *"이 Hwaro 사이트에 projects 섹션을 추가해 줘"* 나 *"이 블로그를 따뜻한
다크 팔레트로 리테마해 줘"* 처럼 요청하면 에이전트가 알아서 맞는 스킬을
불러옵니다. 수동 설치 경로와 에이전트별 디렉터리는
[에이전트 스킬](/ko/integrations/skills/)을, 에이전트가 먼저 따라야 할
프로젝트별 규칙을 기록해 두려면 [AGENTS.md](/ko/start/tools/agents-md/)를
참고합니다.

## 다음 단계

- [CLI](/ko/start/cli/) — 사용 가능한 모든 명령
- [설정](/ko/start/config/) — 전체 설정 레퍼런스
- [콘텐츠 작성](/ko/writing/) — 페이지, 섹션, 택소노미
- [에이전트 스킬](/ko/integrations/skills/) — AI 에이전트에게 사이트 제작과 디자인 맡기기
- [배포](/ko/deploy/) — 호스팅과 배포 가이드
