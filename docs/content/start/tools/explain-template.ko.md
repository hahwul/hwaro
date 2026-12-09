+++
title = "explain-template"
description = "페이지나 섹션에 적용되는 레이아웃을 설명합니다"
weight = 10
+++

`hwaro tool explain-template`에 콘텐츠 경로나 공개 URL을 주면 빌드가 선택할
레이아웃을 확인할 수 있습니다. 확인한 후보를 순서대로 표시하고, 프론트 매터,
캐스케이드, 섹션 기본값 중 어떤 설정이 영향을 주었는지 설명합니다. 이 명령은
사이트 파일을 쓰지 않습니다.

```bash
hwaro tool explain-template content/guide/install.md
hwaro tool explain-template /guide/install/
hwaro tool explain-template -i ./site -e production /guide/install/ --json
```

| 플래그 | 설명 |
|------|------|
| -i, --input DIR | 프로젝트 디렉터리 (기본값은 현재 디렉터리) |
| -e, --env ENV | 설정 오버레이. 기본값은 `HWARO_ENV` |
| -j, --json | 결과를 JSON으로 출력 |
| -h, --help | 도움말 표시 |

```text
content/guide/install.md → /guide/install/
Layout: templates/guide.html
  templates/missing.html · template, content/guide/install.md (front matter) · missing
  templates/guide.html · page_template, content/guide/_index.md · selected
```

JSON 결과에는 `source`, `url`, `status`, `candidates`가 들어갑니다. 레이아웃이
선택되면 `selected`에 해당 후보와 설정의 출처, 템플릿 파일이 들어갑니다.
그 밖의 상태는 `redirect`, `unpublished`, `raw-content`입니다. 선택한 빌드에서
해당 경로나 URL에 대응하는 콘텐츠 페이지 또는 섹션을 찾지 못하면 코드 5로
종료합니다.

페이지, 섹션, 별칭, 섹션 페이지네이션 URL과 한 페이지 읽기 보기, 로컬 데이터에서 생성한 페이지를 설명합니다.
헤드리스 페이지는 콘텐츠 경로로 조회하세요. 분류 인덱스처럼 다른 출력이 같은 URL에 게시되면 해당 콘텐츠 경로에는 `unpublished`가 표시됩니다. 초안이나 예약 글은 선택한 빌드
설정에서 포함한 경우에 조회할 수 있습니다.
