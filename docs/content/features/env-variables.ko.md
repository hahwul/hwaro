+++
title = "환경 변수"
description = "설정 파일과 템플릿에서 환경 변수를 참조합니다"
weight = 21
toc = true
+++

Hwaro는 `config.toml`과 템플릿 양쪽에서 환경 변수 치환을 지원합니다. CI/CD 파이프라인, 시크릿 관리, 개발자별 설정 같은 동적 구성이 가능합니다.

## 설정 치환

`config.toml`의 환경 변수는 TOML 파싱 전에 해석됩니다.

큰따옴표 문자열 안에 넣은 값은 변수가 가진 문자 그대로 들어갑니다. 따옴표, 백슬래시, 줄바꿈은 자동으로 이스케이프되므로 `SITE_TITLE='Say "hi"'`나 Windows 경로도 그대로 읽힙니다. 문자열 밖의 플레이스홀더(`paginate = ${PER_PAGE}`)는 TOML로 삽입되어 숫자와 불리언도 쓸 수 있고, `${VAR:-default}`의 기본값은 파일에 적은 그대로 사용됩니다. `#` 주석 안의 플레이스홀더는 치환하지 않습니다.

### 문법

| 패턴 | 설명 |
|---------|-------------|
| `${VAR}` | `VAR`의 값으로 치환 |
| `$VAR` | 동일(축약형) |
| `${VAR:-default}` | `VAR`가 없거나 비어 있으면 `default` 사용 |

### 예시

```toml
# CI/CD용 동적 base URL
base_url = "${SITE_URL:-http://localhost:3000}"

# 축약형
title = "$SITE_TITLE"

# 기본값
description = "${SITE_DESC:-My awesome site}"

[og]
fb_app_id = "${FB_APP_ID:-}"
```

기본값이 없는 미설정 변수는 그대로 남고 빌드 시 경고가 출력됩니다.

```
[WARN] Environment variable 'SITE_URL' is not set (referenced in config.toml)
```

문자열 안에서 값은 언제나 글자일 뿐입니다. 문자열 밖(`per_page = ${PER_PAGE}`)에서는 줄바꿈까지 포함해 TOML로 읽으므로, 이 형태는 내용을 직접 관리하는 변수에만 쓰고 브랜치 이름이나 커밋 제목에는 쓰지 마세요.

### 훅과 배포 명령

[빌드 훅](/ko/features/build-hooks/)(`hooks.pre`, `hooks.post`)과 [배포 대상](/ko/deploy/config/)의 `command`는 셸 명령이므로, 그 안의 변수는 Hwaro가 치환하지 않고 셸이 풉니다. 명령은 현재 환경 변수를 그대로 받으며, `$(…)`나 `a; b` 같은 값도 명령의 일부가 되지 않고 데이터로 남습니다. 로그에는 값이 아니라 변수 이름이 나옵니다.

```toml
[build]
hooks.pre = ["curl -fsS -H \"Authorization: Bearer $API_TOKEN\" https://api.example.com/team -o data/team.json"]
```

- 셸 규칙을 그대로 따르므로 작은따옴표 안의 변수는 풀리지 않습니다. 설정된 변수가 그 안에 있으면 경고합니다.
- `${VAR:-default}`의 변수가 설정되지 않았거나 비어 있으면, 기본값을 따옴표까지 쓴 그대로 명령에 넣습니다.
- 값에 공백이 들어갈 수 있는 변수는 `"$DIR"`처럼 따옴표로 감싸세요.
- 설정되지 않았고 명령이 직접 만들지도 않는 변수는 위와 같은 경고를 냅니다.
- Windows의 `cmd.exe`는 `$VAR`를 읽지 못하므로 Hwaro가 값을 명령에 써넣습니다. 값에 `&`, `|`, `<`, `>`, `^`, `"`, `%`, `!`, 줄바꿈이 있으면 써넣지 않고 경고합니다. 그런 변수는 스크립트에서 읽으세요.

## 템플릿 함수

템플릿 안에서 환경 변수를 읽으려면 `env()` 함수를 사용합니다.

```jinja
{{ env("ANALYTICS_ID") | e }}
{{ env("API_KEY", default="none") | e }}
```

| 파라미터 | 타입 | 설명 |
|-----------|------|-------------|
| name | String | 변수 이름 |
| default | String? | 미설정이거나 비어 있을 때의 대체값. `${VAR:-default}`와 같음(선택) |

변수가 설정되어 있지 않고 기본값도 없으면 빈 문자열이 반환되고 경고가 기록됩니다(빌드마다 변수당 한 번).

### 예시

**조건부 애널리틱스 스니펫:**

```jinja
{% if env("GA_ID") %}
<script async src="https://www.googletagmanager.com/gtag/js?id={{ env("GA_ID") | e }}"></script>
<script>
  window.dataLayer = window.dataLayer || [];
  function gtag(){dataLayer.push(arguments);}
  gtag('js', new Date());
  gtag('config', {{ env("GA_ID") | tojson }});
</script>
{% endif %}
```

**대체값이 있는 API 엔드포인트:**

```jinja
<script>
  const API_URL = {{ env("API_URL", default="https://api.example.com") | tojson }};
</script>
```

`<script>` 안에서는 값을 `| tojson`으로 출력하세요. 따옴표로 감싼, 스크립트에 넣어도 안전한 JavaScript 문자열이 됩니다. 따옴표 안에 `{{ env(...) }}`를 그대로 쓰면 자동 이스케이프가 `&`를 `&amp;`로 바꿔 URL이 깨집니다.

## 활용 사례

### CI/CD 파이프라인

배포 환경별로 base URL을 지정합니다.

```bash
SITE_URL=https://staging.example.com hwaro build
SITE_URL=https://example.com hwaro build
```

### 시크릿 관리

API 키와 트래킹 ID를 버전 관리 바깥에 둡니다.

```toml
# config.toml
[og]
fb_app_id = "${FB_APP_ID}"
```

```bash
export FB_APP_ID="123456789"
hwaro build
```

### 개발자별 설정

`config.toml`을 수정하지 않고도 각 개발자가 자기 셸 환경에서 값을 로컬로 재정의할 수 있습니다.

```bash
export SITE_URL="http://localhost:3000"
hwaro serve
```

## 함께 보기

- [설정](/ko/start/config/) — 설정 전체 참조
- [함수](/ko/templates/functions/) — 템플릿 함수 전체 목록
