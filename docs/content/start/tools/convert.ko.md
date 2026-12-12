+++
title = "convert"
description = "프론트 매터를 TOML, YAML, JSON 형식 간에 변환"
weight = 1
toc = true
+++

콘텐츠 파일 전체의 프론트 매터를 TOML, YAML, JSON 형식 간에 변환합니다.

```bash
# 모든 프론트 매터를 YAML로 변환
hwaro tool convert to-yaml

# 모든 프론트 매터를 TOML로 변환
hwaro tool convert to-toml

# 모든 프론트 매터를 JSON으로 변환
hwaro tool convert to-json

# 특정 디렉터리만 변환
hwaro tool convert to-yaml -c content/posts

# 아무것도 바꾸지 않고 어떤 파일이 변환될지 미리보기
hwaro tool convert to-yaml --dry-run

# 결과를 JSON으로 출력
hwaro tool convert to-yaml --json
```

이 명령은 형식 인자(`to-yaml`, `to-toml`, `to-json`) 하나만 받습니다.
추가 위치 인자는 오류로 거부되므로 다른 옵션은 `--content-dir` 같은 플래그를
사용하세요.

## 옵션

| 플래그 | 설명 |
|------|-------------|
| -c, --content-dir DIR | 특정 콘텐츠 디렉터리로 변환 범위 제한 |
| --dry-run | 파일을 변경하지 않고 변환 대상만 미리보기 |
| -j, --json | 결과를 JSON으로 출력 |
| -h, --help | 도움말 표시 |

변환은 파일을 제자리에서 다시 쓰며 프론트 매터 주석을 보존할 수 없으므로,
중요한 트리에는 `--dry-run`을 먼저 실행하세요. 파일을 쓰지 않을 뿐 파일별
"dropping N comment line(s)" 경고를 포함한 전체 파이프라인이 동일하게
동작합니다.

TOML에는 null이 없으므로 `to-toml`은 YAML/JSON의 null 값을 빌드가 같은 의미로
읽는 형태로 씁니다. `title`, `description`, `slug`, `image`, `date` 같은 기본 키
(값 없이 끝나는 `description:`, `slug: ~`, `"image": null`)는 키를 생략합니다.
빈 문자열을 쓰면 제목이나 slug가 빈 값으로 설정되기 때문입니다. 섹션의
`[cascade]`가 설정할 수 있는 키(`draft`, `tags`, `template` 등), `extra` 값,
사용자 정의 키는 `""`가 됩니다. 이런 키는 null이어도 선언된 것으로 취급되어
캐스케이드를 계속 막고, 빌드는 null 사용자 정의 값을 이미 빈 문자열로 읽습니다.

## 타입이 바뀌는 값

세 형식은 타입 체계가 달라 변환 시 텍스트는 유지되지만 값의 타입이 바뀔 수
있습니다. 값이 조용히 사라지지는 않지만 다음 매핑은 손실이 있습니다.

- `to-toml`은 날짜와 날짜시간을 TOML 네이티브 값(`date = 2024-01-15`)으로
  기록하며, 배열 안에서도 마찬가지입니다. JSON에는 날짜 타입이 없으므로
  `to-json`은 문자열(`"date": "2024-01-15"`)로, `to-yaml`은 따옴표로 감싼 값
  (`date: "2024-01-15"`)으로 기록합니다. 빌드는 둘 다 같은 방식으로 읽지만,
  다른 도구로 JSON이나 YAML 파일을 다시 읽으면 네이티브 날짜가 아닌 문자열입니다.
- `inf`/`nan`은 JSON 표기가 없으므로 `to-json`은 해당 파일을 거부하고 이름을
  알려 줍니다.
- 일반 단어가 아닌 키(숫자로 시작, 앞쪽 `-`, `inf`, `nan`, 공백, 점)는 TOML에서
  따옴표로 감싸고, 따옴표 없는 YAML 날짜 키(`2024-01-01: v`)는 문자열 키
  `"2024-01-01"`이 됩니다.
- `1`과 `"1"`처럼 서로 다른 YAML 키가 JSON이나 TOML에서 같은 문자열이 되면,
  변환은 키 충돌을 보고하고 원본 파일을 그대로 둡니다.
- YAML 매핑에 같은 스칼라 키가 여러 번 나오면 JSON이나 TOML로 변환할 때
  콘텐츠 오류를 보고하고 원본 파일을 그대로 둡니다.
- JSON을 YAML이나 TOML로 변환할 때 객체에 중복 키가 있으면 콘텐츠 오류를
  보고하고 원본 파일을 그대로 둡니다.
- 맨 앞의 UTF-8 BOM은 제거됩니다.

## JSON 출력

```json
{
  "success": true,
  "message": "Converted 5 files to YAML",
  "converted_count": 5,
  "skipped_count": 2,
  "error_count": 0,
  "dry_run": false
}
```

파일을 읽기도 전에 실패한 경우(콘텐츠 디렉터리 없음)에는 위 페이로드 대신 표준 오류
envelope(`{"status": "error", "error": {"code", "category", "message", "hint"}}`)가
출력됩니다. 개별 파일이 실패한 경우에는 `"success": false`와 0보다 큰 `error_count`가
담긴 위 페이로드가 출력됩니다. 두 경우 모두 종료 코드는 0이 아니며, 사람이 읽는 출력과
같은 코드입니다.

## 건너뛴 파일

사람이 읽는 요약에는 건너뛴 개수가 이유별(`already TOML`,
`without front matter`, `not front matter`)로 나뉘어 표시됩니다.

```
converted: 5 files · 2 skipped (1 already TOML, 1 not front matter)
```

이 중 `not front matter`를 눈여겨보세요. 파일 첫머리의 `---`/`+++` 쌍 안이
키/값 매핑이 아니라 본문(예: 수평선)이라는 뜻입니다. 그대로 변환하면 작성자의
글이 지워지므로 파일을 건드리지 않고 stderr에 파일명을 남깁니다.

## 예시

변환 전:

```markdown
+++
title = "My Post"
date = "2024-01-15"
tags = ["crystal", "tutorial"]
+++

Content here.
```

`hwaro tool convert to-yaml` 실행 후:

```markdown
---
title: My Post
date: "2024-01-15"
tags:
- crystal
- tutorial
---

Content here.
```

`hwaro tool convert to-json` 실행 후:

```markdown
{
  "title": "My Post",
  "date": "2024-01-15",
  "tags": [
    "crystal",
    "tutorial"
  ]
}

Content here.
```
