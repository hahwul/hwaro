+++
title = "템플릿"
description = "Jinja2 템플릿으로 사이트를 디자인합니다"
weight = 3
sort_by = "weight"
+++

템플릿은 콘텐츠가 HTML로 바뀌는 방식을 정의합니다. Hwaro는 Jinja2 호환 엔진인 Crinja를 사용합니다.

## 템플릿 디렉터리

```
templates/
├── base.html           # Base layout
├── page.html           # Regular pages
├── section.html        # Section index pages
├── index.html          # Homepage (optional)
├── taxonomy.html       # Taxonomy listing
├── taxonomy_term.html  # Taxonomy term page
├── 404.html            # Error page
├── shortcodes/         # Shortcode templates
└── hooks/              # Markdown render-element overrides (link/image/heading/codeblock/blockquote/table)
```

선택 사항인 `templates/404.html`은 출력 디렉터리 최상위에 `404.html` 파일을 생성합니다. 이전 빌드에서 해당 경로의 디렉터리에 게시한 파일이 모두 더 이상 필요하지 않으면 `build --cache`가 디렉터리를 파일로 교체합니다. 아직 게시 중인 콘텐츠나 빌드가 생성하지 않은 파일이 있다면 404 페이지를 생성하기 전에 옮기세요.

생성된 오류 페이지가 `/404.html` 별칭보다 우선합니다. 템플릿을 제거하면 다음 빌드에서 다시 리디렉션을 게시하며, `--cache`를 사용해도 동일합니다.

`shortcodes/` 디렉터리에는 마크다운에 삽입할 수 있는 재사용 컴포넌트를 둡니다. 사용법과 커스텀 숏코드 만드는 방법은 [콘텐츠 작성: 숏코드](/ko/writing/shortcodes/)를 참고합니다.

HTML 외에도 페이지/섹션은 `[outputs]` 설정으로 활성화한 형제 파일 `templates/page.<fmt>.jinja` / `templates/section.<fmt>.jinja`(JSON, XML, TXT, CSV)를 추가로 렌더링할 수 있습니다. [출력 포맷](/ko/features/output-formats/)을 참고합니다.

`hooks/` 디렉터리는 개별 마크다운 요소가 렌더링되는 방식을 재정의합니다. [렌더 훅](/ko/templates/render-hooks/)을 참고합니다.

## 템플릿 선택

| 콘텐츠 | 템플릿 |
|---------|----------|
| content/index.md | index.html 또는 page.html |
| content/about.md | page.html |
| content/blog/_index.md | section.html |
| content/blog/post.md | 섹션의 `page_template`, 없으면 page.html |
| 택소노미 인덱스 | taxonomy.html, 없으면 page.html |
| 택소노미 항목 | taxonomy_term.html, 없으면 taxonomy.html, 그것도 없으면 page.html |

페이지나 섹션 프론트 매터의 `template` 키는 이 선택을 덮어씁니다. 지정한 템플릿이 없으면 빌드가 경고를 남기고 위의 기본값으로 돌아갑니다.

## 간단한 예시

```jinja
{% extends "base.html" %}

{% block content %}
<article>
  <h1>{{ page.title | e }}</h1>
  <time>{{ page.date }}</time>
  {{ content | safe }}
</article>
{% endblock %}
```
