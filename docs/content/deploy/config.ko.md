+++
title = "배포 설정"
description = "배포 타깃, 매처, 옵션 설정"
weight = 1
toc = true
+++

`hwaro deploy` 명령이 사용할 배포 타깃을 `config.toml`에 설정합니다.

## 전역 옵션

```toml
[deployment]
target = "prod"
build = false
source_dir = "public"
confirm = false
dry_run = false
max_deletes = 256
```

| 키 | 타입 | 기본값 | 설명 |
|-----|------|---------|-------------|
| target | string | — | 기본으로 배포할 타깃 이름 |
| source_dir | string | "public" | 빌드된 사이트가 있는 디렉터리 (이 키 없이 `[build] output_dir`만 지정하면 그 값을 따름) |
| build | bool | false | 배포 전에 한 번 빌드합니다. 대상별로 변경할 수 있습니다 |
| confirm | bool | false | 배포 전 확인 프롬프트 표시 |
| dry_run | bool | false | 실제 변경 없이 배포될 내용만 표시 |
| force | bool | false | 대상에 동일한 파일이 있어도 모든 파일을 복사(`--force`와 같음). 아래에 설명한 빈 소스 거부와 셸 메타문자 확인도 건너뜀 |
| max_deletes | int | 256 | 파일 삭제 개수의 안전 한도(음수를 지정하면 한도 해제) |
| workers | int | 10 | 받아들이지만 적용하지 않음 (아래 참고) |

camelCase 표기인 `dryRun`, `maxDeletes`, `source`(`source_dir` 대신)도
읽으며, 타깃의 `URL`·`stripIndexHTML`, 매처의 `cacheControl`·`contentType`도
마찬가지입니다.

`max_deletes`는 로컬 디렉터리와 Git 브랜치 대상에 적용됩니다. 커맨드
대상(`s3://`, `gs://`, `az://`, 또는 명시적 `command`)의 삭제는 외부
도구에서 제한합니다.

소스 디렉터리가 비어 있거나, `include`/`exclude`가 아무 파일도 고르지
못했는데 대상에는 파일이 남아 있는 경우에도 배포를 거부합니다. 이 조합은
대부분 "사이트를 빌드하지 않았다"는 뜻이고, 그대로 진행하면 대상을 통째로
지우게 됩니다. 의도적으로 비우려면 `--force`를 넘기세요. `{source}`를 사용하는
커맨드 대상은 하위 디렉터리 전체에 배포할 파일이 없는 경우에도 소스를 비어 있다고
판단합니다. `{source}`를 쓰지 않는
`command` 타깃은 소스를 읽지 않으므로 제외됩니다.

`.hwaro-dev` 마커가 있는 소스 디렉터리도 거부합니다. 이 마커는 해당
디렉터리가 `hwaro serve` 출력이라는 뜻이며, 모든 링크에 개발 서버의
`base_url`(예: `http://127.0.0.1:3000`)이 박혀 있습니다. `hwaro build`를
실행해 그 출력을 배포하세요. 우회 플래그는 없습니다(마커 파일을 직접
지우는 것이 의도적인 탈출구입니다).

`workers`는 향후 호환성을 위해 받아들이기만 하고 적용하지 않습니다. 내장 동기화는
순차적으로 복사하고, 커맨드 타깃은 각자 동시성을 관리합니다. 기본값 10이 아닌
값을 지정하면 경고가 출력됩니다.

대상의 `build`는 `[deployment] build`를 덮어씁니다. 빌드를 켠 대상은
선택한 환경으로 `[build] output_dir`(기본 `public`)에 빌드합니다.
여러 대상에서 같은 결과를 배포할 때는 한 번 빌드합니다. 빌드를 끈 대상은
`[deployment] source_dir`의 기존 결과를 배포합니다. `--source DIR`을
지정하면 모든 대상이 해당 경로의 결과물을 사용합니다.

실제 배포에 `--json`을 사용하면 빌드 설정 오류는 해당 대상의 결과에 표시됩니다. 기존 빌드 결과를 사용하는 대상은 계속 배포됩니다. 알 수 없는 대상의 오류도 대상을 지정한 순서대로 표시하며, 중복된 이름은 한 번만 표시합니다.

## 타깃

배포 타깃을 하나 이상 정의합니다:

```toml
[[deployment.targets]]
name = "prod"
url = "file:///var/www/mysite"

[[deployment.targets]]
name = "s3"
url = "s3://my-bucket"
# 자동 생성: aws s3 sync {source}/ s3://my-bucket --delete

[[deployment.targets]]
name = "custom"
url = "s3://my-bucket"
command = "aws s3 sync {source}/ {url} --delete --exclude '.git/*'"
# 사용자 지정 명령이 자동 생성보다 우선합니다
```

### GitHub Pages와 Codeberg Pages 브랜치 대상

```toml
[[deployment.targets]]
name = "pages"
type = "github-pages"
remote = "origin"
branch = "gh-pages"
build = true
```

| 키 | 기본값 | 설명 |
|----|--------|------|
| type | — | `github-pages` 또는 `codeberg-pages` |
| remote | "origin" | 푸시 URL이 하나인 Git 원격 저장소 이름 |
| branch | GitHub는 "gh-pages", Codeberg는 "pages" | 루트에서 게시하는 기존 브랜치 |

배포 결과에는 소스의 심볼릭 링크, 버전 관리 메타데이터, Hwaro 내부 상태 및
dotenv 비밀 파일이 포함되지 않습니다. `url`, `path`, `command`, `include`,
`exclude`, `strip_index_html`은 다른 배포 대상에서 사용합니다. 배포 매처도
Git 브랜치 대상에 적용되지 않습니다.

`--dry-run`은 빌드하거나 원격 저장소에 접속하지 않고 대상과 예정된 작업을
표시합니다. `--json`을 함께 쓰면 빌드가 설정된 경우 `build` 항목을 먼저 출력하고
`publish` 항목을 출력합니다. 실제 배포는 원격 브랜치의 트리와 빌드 결과를
비교하고, 커밋하기 전에 `max_deletes`를 확인합니다. `--force`로 빈 소스를
배포할 수 있으며 푸시는 fast-forward 방식으로 진행됩니다.
`hwaro deploy --check`는 Git 원격의 게시 브랜치를 읽을 수 있는지 확인합니다.
로컬 대상은 경로를, S3·GCS·Azure는 필요한 CLI를 점검합니다.
빌드, 푸시, 업로드는 실제 배포에서 수행됩니다.
[GitHub Pages 설정](/ko/deploy/github-pages/) · [Codeberg Pages 설정](/ko/deploy/codeberg-pages/)

### URL 및 커맨드 대상

`command`에 빈 문자열이나 공백만 지정하면 오류가 발생합니다. `url` 또는 `path`로 배포할 때도 목적지를 비워 둘 수 없습니다. `--check`와 `--dry-run`에서도 같은 검사를 수행합니다.

**URL 스킴별 자동 생성 명령:**

| 스킴 | 명령 | 필요 도구 |
|--------|---------|----------|
| `file://` | 내장 디렉터리 동기화 | — |
| `s3://` | `aws s3 sync {source}/ {url} --delete` | AWS CLI |
| `gs://` | `gsutil -m rsync -r -d {source}/ {url}` | Google Cloud SDK |
| `az://` | `az storage blob sync --source {source} --container <container> [--destination <path>]` | Azure CLI |

`az://container/sub/dir` 형태의 URL에서는 경로가 컨테이너 내부의 `--destination` 접두사가 됩니다.

Windows에서는 `file://` URL에 드라이브 경로를 씁니다: `file:///C:/www/site`(또는
`file://C:/www/site`). `path = "C:\\www\\site"`도 동작합니다.

`command` 필드를 지정하면 항상 자동 생성보다 우선합니다.

URL 스킴으로 시작하는 값은 로컬 경로로 취급하지 않습니다. 따라서 슬래시를
하나 빠뜨린 오타(`s3:/bucket`)는 `s3:`라는 디렉터리를 조용히 만드는 대신
지원하지 않는 스킴 오류로 실패합니다. `include`, `exclude`,
`strip_index_html`은 내장 `file://` 동기화에만 적용되며, 커맨드 타깃에서는
외부 도구가 소스 트리 전체를 받기 때문에 경고만 출력합니다.

**로컬 디렉터리 동기화와 심볼릭 링크.** 내장 동기화는 모든 쓰기를 대상
디렉터리 안에 가둡니다. 파일이나 디렉터리가 있어야 할 자리의 링크는 실제
파일/디렉터리로 교체하고, 소스에 대응하는 항목이 없는 링크는 제거합니다.
어느 쪽도 링크를 따라가서 읽거나 지우지 않으므로, 대상 밖에 있는 내용은
절대 건드리지 않습니다. 소스 안의 심볼릭 링크는
따라가므로, 실제 디렉터리와 그 별칭(`latest -> v2`)이 모두 배포됩니다. 프로젝트
밖으로 나가는 링크와 링크 뒤의 `.git`, `.hwaro`, `.env*`는 제외됩니다. 대소문자를
구분하지 않는 대상에서 대소문자만 바뀐 페이지(`Docs/Intro.html` →
`docs/intro.html`)는 삭제되지 않고 제자리에서 갱신됩니다.

**클라우드 대상과 심볼릭 링크.** 제공자 CLI는 소스를 직접 탐색하고 링크를
따라갑니다. 소스에 디렉터리 동기화가 제외하는 항목(버전 관리 메타데이터,
프로젝트 밖으로 나가는 링크, 링크 뒤의 `.git`, `.hwaro`, `.env*`)이 있으면
Hwaro는 경고하고, 이를 뺀 임시 사본을 CLI에 넘깁니다. 직접 지정한 `command`는
여전히 소스 디렉터리를 그대로 받습니다.

기존 파일이나 끊어진 심볼릭 링크가 대상 디렉터리 또는 상위 경로를 가로막으면 `--dry-run`과 실제 배포 모두 오류를 반환합니다.

**동기화가 건드리지 않는 것.** 대상 쪽에서는 `.well-known/`을 제외한 숨김
디렉터리를 탐색하지 않으므로 그 안의 내용은 삭제되지 않으며, `.git` 항목은
항상 유지됩니다. 따라서 `git worktree`나 서브모듈 체크아웃인 대상(흔한
gh-pages 구성)이 저장소에서 떨어져 나가지 않습니다. 소스 쪽에서는 빌드가
만든 숨김 디렉터리(`.well-known/`, `.circleci/` 등)를 모두 배포하되, 버전 관리
메타데이터(`.git/`, `.svn/`, `.hg/`, `.bzr/`)는 제외합니다. 빈 디렉터리는
동기화 자신의 삭제로 비게 된 경우에만 제거하며, 동기화가 고르지 않은 빈
디렉터리(예: `include` 밖의 `uploads/`)는 그대로 둡니다.

**파일 ↔ 디렉터리 전환.** `strip_index_html`을 켜거나 끄면 각 페이지가 파일
`foo`와 `index.html`을 담은 디렉터리 `foo/` 사이에서 바뀝니다. 걸리는 항목이
낡은 것이면(안의 내용이 어차피 모두 삭제 대상이면) 새 항목을 복사하기 전에
먼저 제거하고, 계획에는 삭제로 표시됩니다. 동기화가 유지하는 내용(숨김
디렉터리, `include`/`exclude` 밖의 경로)이 들어 있으면 아무것도 쓰기 전에
배포를 거부합니다.

**커맨드 타깃**은 `sh`(Windows에서는 `cmd.exe`)로 실행합니다. 도구가 실행되는 동안 stderr를 포함한
출력이 실시간으로 표시됩니다. 대화형 터미널에서는 도구가 입력(로그인이나 확인
프롬프트)을 읽을 수 있고, 파이프·CI·`--quiet`·`--json` 실행에서는 stdin이
닫힙니다. 명령의 환경에는 `HWARO_DEPLOY_TARGET`, `HWARO_DEPLOY_URL`,
`HWARO_DEPLOY_SOURCE`도 들어갑니다. 이 값들을 포함해 명령 안의
`$VAR`는 Hwaro가 아니라 셸이 풉니다
([훅과 배포 명령](/ko/features/env-variables/#훅과-배포-명령) 참고).

플레이스홀더 값은 작은따옴표로 감싸지므로, 플레이스홀더가 단독으로 쓰인
자리(`rsync -a {source}/ host:`)에서는 하나의 안전한 단어로 남습니다.
플레이스홀더를 직접 따옴표로 감싸지 마세요(`"{source}"`). 그러면 이 보호가
풀리므로, hwaro는 확장된 값에서 셸 메타문자를 검사하고 발견하면 확인을
요청합니다.

명령 자체에 셸 메타문자(`|`, `;`, `&`, 백틱, `$`, 또는 `sudo` / `rm -rf`)가
들어 있을 때도(예: `cd {source} && ./publish.sh`) 실행 전에 경고하고 확인을
요청합니다. 설정된 변수(`$BUCKET`)는 메타문자로 세지 않습니다. 응답할 터미널이 없으면(CI, 파이프) 이 확인 단계에서 사용 오류(종료
코드 2)로 배포가 실패합니다. 로직을 명령이 호출하는 스크립트로 옮기거나,
`--force`를 넘기거나 `force = true`를 설정해 이 검사를 건너뛰세요.

Windows에서는 명령이 `sh` 대신 `cmd.exe`로 실행됩니다. `cmd.exe`에는 작은따옴표가
없으므로 플레이스홀더 값은 큰따옴표로 감싸지고, `{source}`는 `\` 구분자를
씁니다. `cmd.exe`는 큰따옴표 안의 `%NAME%`도 확장하므로 Windows에서는 `%`와
`^`도 메타문자로 취급합니다.

| 키 | 타입 | 기본값 | 설명 |
|-----|------|---------|-------------|
| build | bool | `[deployment] build` | 이 대상에 배포하기 전에 빌드할지 지정 |
| name | string | — | 타깃 식별자(고유해야 합니다. 중복되면 경고하고 첫 번째만 사용) |
| url | string | — | 대상 URL (`file://`, `s3://`, `gs://`, `az://`) |
| path | string | — | 로컬 디렉터리로 배포할 때 쓰는 `url` 별칭 (`path = "~/public"`, `~`는 확장됨) |
| include | string | — | 포함할 파일의 글롭 패턴 (아래 참고) |
| exclude | string | — | 제외할 파일의 글롭 패턴 (아래 참고) |
| strip_index_html | bool | false | URL에서 `index.html` 제거 |
| command | string | — | 사용자 지정 명령(자동 생성보다 우선) |

사용자 지정 명령에서는 플레이스홀더를 사용할 수 있습니다:

| 플레이스홀더 | 설명 |
|-------------|-------------|
| `{source}` | 소스 디렉터리(기본값: `public`) |
| `{url}` | 타깃 URL |
| `{target}` | 타깃 이름 |

그 밖의 `{name}` 토큰은 오타로 보고 명령을 실행하기 전에 거부합니다.
`${NAME}`은 셸에 맡깁니다. `${source}`, `${url}`, `${target}`은 같은 이름의
변수가 설정되어 있지 않으면 플레이스홀더로 봅니다.

`include`와 `exclude`는 소스 디렉터리 기준 상대 경로(예:
`blog/post/index.html`)에 맞추는 글롭입니다. 글롭 문법이 잘못되면 내장 동기화가
파일을 쓰거나 삭제하기 전에 설정 오류를 반환합니다. `*`는 `/`를 넘지 않으므로 깊이와
상관없이 맞추려면 `**/`를 쓰세요. `exclude = "**/*.map"`은 모든 위치의 소스맵을
빼지만 `*.map`은 최상위만 맞춥니다. `strip_index_html`을 쓰면 잘린 페이지
`blog/post`는 소스 이름 `blog/post/index.html`로도 판단하며, 어느 쪽 이름이든
제외되면 이미 배포된 그 페이지를 낡은 것으로 보고 지우지 않습니다. HTML로 시작하는 대상 파일만
잘린 페이지로 취급하므로, 직접 둔 `CNAME`이나 낡은 `img/logo.png`는 자기
이름만으로 판단하고, `docs/v1.2`처럼 점이 든 슬러그는 두 이름 모두로 판단합니다.
확장자가 있는 이름은 doctype이나 `<html>`로 시작해야 하므로, `logo.svg`,
`feed.xml`, 직접 둔 `about.html`은 잘린 페이지로 취급하지 않습니다.

## 매처

패턴 매처로 파일별 배포 설정을 지정합니다:

```toml
[[deployment.matchers]]
pattern = "^.+\\.html$"
cache_control = "max-age=0, no-cache"
gzip = true

[[deployment.matchers]]
pattern = "^assets/.+\\.(css|js)$"
cache_control = "max-age=31536000, immutable"
force = true
```

| 키 | 타입 | 기본값 | 설명 |
|-----|------|---------|-------------|
| pattern | string | — | 소스 기준 상대 경로와 대상 이름에 매칭할 정규식 (`strip_index_html`에서는 둘이 다름) |
| force | bool | false | 대상에 동일한 파일이 있어도 매칭된 파일을 항상 복사 |
| cache_control | string | — | 매칭된 파일의 `Cache-Control` 헤더 (클라우드 대상) |
| content_type | string | — | 매칭된 파일의 `Content-Type` 헤더 (클라우드 대상) |
| gzip | bool | — | gzip으로 압축해 `Content-Encoding: gzip`으로 업로드(클라우드), 또는 `.gz` 파일을 옆에 생성(로컬) |

`force`는 패턴이 매칭되는 모든 매처에서 적용됩니다. 메타데이터 키
(`cache_control`, `content_type`, `gzip`)는 이 중 하나라도 설정하고 파일에
매칭되는 매처 중 설정 순서상 **첫 번째** 매처가 세 값을 모두 정합니다.
매처끼리 값을 합치지 않으므로 구체적인 패턴을 일반적인 패턴보다 앞에 둡니다.
`gzip = false`를 명시해도 설정한 것으로 보므로, 뒤에 오는 더 넓은 gzip
매처에서 특정 경로를 뺄 수 있습니다:

```toml
[[deployment.matchers]]
pattern = "\\.(png|jpg|woff2)$"
gzip = false

[[deployment.matchers]]
pattern = ".*"
gzip = true
```

### 클라우드 대상 (`s3://`, `gs://`, `az://`)

기본 동기화가 끝나면 매칭된 파일을 클라우드 CLI의 플래그로 헤더와 함께 다시
업로드합니다:

| 대상 | 명령 |
|--------|---------|
| `s3://` | `aws s3 cp FILE s3://… --cache-control … --content-type … --content-encoding gzip` |
| `gs://` | `gsutil -h "Cache-Control:…" -h "Content-Type:…" cp -Z FILE gs://…` |
| `az://` | `az storage blob upload --container-name … --file FILE --name … --overwrite --content-cache-control … --content-type … --content-encoding gzip` |

`gzip = true`일 때 `gsutil`은 `-Z`로 직접 압축합니다. `aws`와 `az`는
hwaro가 같은 이름의 임시 파일로 압축해 그 파일을 업로드합니다.
`--dry-run`은 예정된 업로드를 보여 주고, `--dry-run --json`은 파일마다
`headers` 객체를 담은 `upload` 항목을 추가합니다. 매칭된 파일은 배포할
때마다 다시 업로드됩니다.

`gsutil cp`는 파일 이름의 `[`, `]`, `*`, `?`를 와일드카드로 해석하며 이를
이스케이프할 방법이 없습니다. 그래서 `gs://` 대상에서는 경로에 이 문자가
들어간 매칭 파일을 경고와 함께 건너뜁니다(기본 동기화로는 배포되지만 추가
헤더는 붙지 않습니다). 소스 디렉터리 경로 자체에 이 문자가 있으면 해당 대상의
메타데이터 업로드를 경고 한 번과 함께 모두 건너뜁니다.

### 로컬 디렉터리 대상 (`file://`, `path`)

`gzip = true`이면 매칭된 파일마다 미리 압축한 `<file>.gz`를 옆에
만듭니다(nginx `gzip_static`, Caddy `precompressed`용). `.gz` 파일이 없거나
원본보다 오래되었거나 원본이 바뀌면 다시 씁니다. 압축본의 수정 시각이 원본과 같거나 더 최근이어도
압축을 푼 내용을 원본과 비교해 다르면 교체합니다. 소스에 이미 `<file>.gz`가 있으면 그
파일을 그대로 배포합니다. 원본이 배포되는 동안 `.gz` 파일은 낡은 파일로
삭제되지 않습니다. 페이지가 사라지면 `.gz` 파일도 (`include`가 `*.gz`에 맞지
않아도) 함께 삭제되며 `max_deletes`에 포함되지 않습니다. 그 밖의 `.gz` 파일은 평소처럼 개수에
포함됩니다. hwaro는 자신이 쓴 파일을 따로 기록하지 않으므로 이 판단은
추정입니다. gzip 매처에 걸리는 `X`와 함께 삭제되는 `X.gz`는 다른 도구가 만든
것이라도 제외됩니다. 대상의 `exclude`에 걸리는 `.gz` 파일은 만들지 않습니다.
`--dry-run --json`은 만들 `.gz` 파일마다 `gzip` 항목을 나열하며, 이 항목의
`source`는 압축할 대상 쪽 파일입니다.

로컬 복사본에는 HTTP 헤더가 없으므로 `cache_control`과 `content_type`을
설정하면 경고가 출력됩니다. 이 헤더는 웹 서버에서 설정합니다.

### 사용자 `command` 대상

`command`를 직접 지정한 대상에는 매처가 적용되지 않으며, 메타데이터 키를
설정하면 경고가 출력됩니다. 헤더는 명령에서 직접 지정합니다.

## 함께 보기

- [CLI](/ko/start/cli/) — 배포 명령줄 옵션 전체
- [배포 명령](/ko/features/deployment/) — 간단한 개요
