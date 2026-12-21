+++
title = "graph"
description = "본문 링크와 다른 글에서 참조하지 않은 페이지 확인"
weight = 11
+++

글을 서로 연결할 때 `hwaro tool graph`로 본문에서 참조하지 않은 글을 찾아보세요. 메뉴나 템플릿에서 접근할 수 있는 페이지도 이 목록에 포함됩니다.

```bash
hwaro tool graph
hwaro tool graph -i ./site -e production --language ko --json
hwaro tool graph --orphans-only
hwaro tool graph --follow-aliases --orphans-only
hwaro tool graph --orphans-only --language ko --json
```

`--orphans-only`는 다른 본문에서 참조하지 않는 URL을 한 줄에 하나씩 출력합니다. `--json`을 함께 쓰면 `without_incoming`만 반환합니다. 노드와 링크 목록을 저장하거나 정렬하지 않으며 `--language`와 함께 사용할 수 있습니다.

`--follow-aliases`를 사용하면 배포되는 별칭 링크를 원래 페이지나 섹션으로 연결합니다. 예를 들어 `/guide/`에 `aliases = ["/old/"]`가 있으면 한 글에서 두 URL을 모두 참조해도 `/guide/`로 가는 링크 하나로 셉니다. 별칭은 노드로 추가되지 않습니다. `--language`, `--orphans-only`와 함께 사용할 수 있으며 `redirect_to`를 따라가거나 네트워크 요청을 보내지 않습니다.

빌드의 URL 계획으로 공개되는 페이지와 섹션을 찾고 백링크 규칙으로 같은 언어의 본문 링크를 연결합니다. `@/` 링크, 페이지 URL을 가리키는 Markdown·HTML 링크, `[markdown] wikilinks = true`인 경우 위키 링크를 인식합니다. 같은 대상에 여러 번 링크해도 한 번만 집계합니다. Markdown 자동 링크와 실제로 사용한 참조 링크는 포함하며, 이미지와 사용하지 않은 참조 정의, HTML `data-href` 속성은 제외합니다. 자기 링크, 초안, 리디렉션, 메뉴, 템플릿과 숏코드가 생성한 링크는 제외합니다.

그래프는 링크와 별칭의 HTML 문자 참조, 퍼센트 인코딩된 경로, `index.html` 링크, 사이트의 `base_url` 범위 안에 있는 절대 URL도 인식합니다.

`[content] backlinks`를 따로 켤 필요가 없습니다. 사이트를 렌더링하거나 원격 데이터를 가져오지 않습니다. `--language CODE`로 기본 언어 또는 설정된 언어를 선택합니다.

JSON의 `nodes`에는 URL, 언어, 제목, 종류와 원본 파일(있는 경우)이 담깁니다. `edges`는 `from`에서 `to`로 향하는 링크입니다. `without_incoming`은 다른 본문에서 참조하지 않은 URL 목록입니다. 세 목록은 URL 순서로 정렬됩니다.
