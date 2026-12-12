+++
title = "stats"
description = "콘텐츠 통계 표시"
weight = 7
toc = true
+++

글 개수, 단어 수 지표, 태그 분포, 월별 발행 빈도 등 콘텐츠 통계를 표시합니다.

`published`는 기본 `hwaro build`가 실제로 내보내는 파일 수입니다. 빌드가 제외하는
파일은 각각의 이유로 따로 집계됩니다. `drafts`(자체 또는 상위 섹션에서 캐스케이드),
`future`(`date`가 미래), `expired`(`expires`가 지남). 단어 수·태그 분포·월별 차트는
발행되는 파일만 대상으로 합니다. 태그는 최상위 `tags` 목록에서 읽고, 없으면
`[taxonomies] tags` 테이블로 대체합니다. 빌드와 동일한 규칙입니다.
`[[content.generate]]`로 생성되는 페이지는 합계, 태그 분포, 월별 차트에 포함됩니다.
빌드 전에는 읽을 본문이 없으므로 단어 수에서는 제외됩니다.

```bash
# 콘텐츠 디렉터리 통계 표시
hwaro tool stats

# 사용자 지정 콘텐츠 디렉터리 사용
hwaro tool stats -c posts

# 기본 15개 대신 상위 30개 태그 차트
hwaro tool stats --top 30

# JSON으로 출력
hwaro tool stats --json
```

## 옵션

| 플래그 | 설명 |
|------|-------------|
| -c, --content-dir DIR | 콘텐츠 디렉터리 (기본값: content) |
| --top N | 태그 또는 한도 초과 파일을 상위 N개까지 표시 (기본값 15) |
| --budgets | 빌드 산출물 파일의 바이트 제한 검사 |
| --strict | `--budgets`에서 한도 초과 시 코드 1로 종료 |
| -o, --output DIR | `--budgets`로 검사할 출력 디렉터리 |
| -e, --env ENV | `--budgets`에서 사용할 설정 오버레이 |
| -j, --json | 결과를 JSON으로 출력 |
| -h, --help | 도움말 표시 |

## 출력 예시

```
hwaro: stats content
total: 42 files, 4 drafts, 1 future
words: 28,500 total, 678 avg
range: 120 min, 3,200 max

tags:
      crystal     12  ####################
      web          8  #############
      tutorial     5  ########

monthly:
      2024-01      3  ############
      2024-02      5  ####################
      2024-03      2  ########

counted: 42 files, 37 published, 4 drafts, 1 future
```

색상 터미널에서는 같은 보고서가 `hwaro stats` 헤딩, 정렬된 영수증 형식 행,
비례 막대 차트, `✦ counted` 결과 줄로 표시됩니다. 태그가 차트 예산을 넘으면
상위 N개만 차트로 그립니다(기본 `tags: top 15`, `--top N`으로 조정). JSON
출력은 `--top`과 무관하게 항상 모든 태그를 담습니다.

## JSON 출력

```json
{
  "total": 42,
  "published": 37,
  "drafts": 4,
  "future": 1,
  "expired": 0,
  "word_count": {
    "total": 28500,
    "average": 678,
    "min": 120,
    "max": 3200
  },
  "tags": {
    "crystal": 12,
    "web": 8,
    "tutorial": 5
  },
  "monthly": {
    "2024-01": 3,
    "2024-02": 5,
    "2024-03": 2
  }
}
```

## 산출물 크기 제한

`[[build.budgets]]`에 출력 디렉터리 기준의 파일 경로나 글로브와 파일당 최대 바이트를 지정합니다. 여러 규칙이 한 파일과 일치하면 첫 번째 규칙을 적용하므로, 경로별 예외를 더 넓은 글로브보다 앞에 두세요.

```toml
[[build.budgets]]
pattern = "search.json"
max_bytes = 204800

[[build.budgets]]
pattern = "**/*.{css,js}"
max_bytes = 102400

[[build.budgets]]
pattern = "**/*.html"
max_bytes = 51200

[[build.budgets]]
pattern = "**/*.{png,jpg,webp}"
max_bytes = 307200
```

```bash
hwaro build
hwaro tool stats --budgets
hwaro tool stats --budgets --strict --json
```

빌드 파일의 디스크상 바이트를 읽습니다. 예를 들어 빌드가 만든 축소 파일은 축소된 크기로 검사합니다. 전송 압축 크기나 페이지가 요청하는 파일의 합계는 계산하지 않습니다. 심볼릭 링크는 따라가지 않으며, 개발 서버 출력은 검사할 수 없습니다.

출력 위치는 `[build].output_dir` 또는 기본 `public/`입니다. 빌드할 때 `--output`을 사용했다면 검사에도 같은 값을 지정하세요. `--env`와 `HWARO_ENV`로 빌드와 같은 설정을 선택할 수 있습니다.

한도를 가장 많이 초과한 파일부터 표시합니다. `--top N`으로 텍스트 출력 개수를 지정할 수 있고, JSON은 모든 위반을 포함합니다. `--strict`를 지정하면 위반이 있을 때 결과를 출력하고 코드 1로 종료합니다.
