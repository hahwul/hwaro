+++
title = "GitHub Pages"
description = "Hwaro 사이트를 GitHub Pages에 배포"
weight = 2
+++

GitHub Pages에 Hwaro 사이트를 배포해 무료로 호스팅합니다.

## 사전 준비

- GitHub 저장소
- 빌드할 수 있는 Hwaro 사이트

## 방법 1: GitHub Actions (권장)

공식 [`hahwul/hwaro`](https://github.com/hahwul/hwaro) 액션을 사용하면 Hwaro를 직접 설치하지 않고도 빌드와 배포를 처리할 수 있습니다.

### 워크플로 생성

다음 명령으로 워크플로 파일을 자동 생성합니다:

```bash
hwaro tool platform github-pages
```

또는 `.github/workflows/deploy.yml`을 직접 작성합니다:

```yaml
---
name: Hwaro CI/CD

on:
  push:
    branches: [main]
  pull_request:
    branches: [main]
  workflow_dispatch:

permissions:
  contents: write

jobs:
  build:
    runs-on: ubuntu-latest
    if: github.event_name == 'pull_request'
    steps:
      - name: Checkout
        uses: actions/checkout@v6

      - name: Build Only
        uses: hahwul/hwaro@v1
        with:
          build_only: true

  deploy:
    runs-on: ubuntu-latest
    if: (github.event_name == 'push' || github.event_name == 'workflow_dispatch') && github.ref == 'refs/heads/main'
    steps:
      - name: Checkout
        uses: actions/checkout@v6

      - name: Build and Deploy
        uses: hahwul/hwaro@v1
        with:
          token: ${{ secrets.GITHUB_TOKEN }}
```

### 액션 입력값

| 입력 | 설명 | 기본값 |
|-------|-------------|---------|
| `build_dir` | Hwaro 사이트가 있는 디렉터리 | `.` (저장소 루트) |
| `build_only` | 배포 없이 빌드만 수행 | `false` |
| `pages_branch` | 빌드된 사이트를 푸시할 브랜치 | `gh-pages` |
| `output_dir` | 액션이 빌드하고 배포할 출력 디렉터리 | `public` |
| `build_flags` | `hwaro build`에 추가로 넘길 플래그 | — |
| `repository` | 배포할 저장소 | 현재 저장소 |
| `github_hostname` | GitHub 호스트 이름 (GitHub Enterprise용) | `github.com` |
| `token` | 배포에 사용할 GitHub 토큰 | 배포 시 워크플로 토큰, `build_only` 실행에서는 없음 |

Hwaro 사이트가 하위 디렉터리(예: `docs/`)에 있다면 `build_dir`를 지정합니다:

```yaml
- name: Build and Deploy
  uses: hahwul/hwaro@v1
  with:
    build_dir: "docs"
    token: ${{ secrets.GITHUB_TOKEN }}
```

### 버전 고정

`@v1`은 1.x 릴리스를 따라갑니다. 수정과 새 기능은 받고, 릴리스되지 않은 빌드나 다음 메이저 버전은 받지 않습니다([안정성](/ko/start/stability/#내-사이트가-따라갈-릴리스-고르기) 참고). 특정 릴리스에 고정하려면 그 태그(`hahwul/hwaro@v1.0.0`)나 그 태그의 전체 커밋 SHA(`hahwul/hwaro@<40자 SHA> # v1.0.0`)를 사용합니다. `@main`은 개발 브랜치를 따라갑니다. 액션은 해당 릴리스용으로 퍼블리시된 Docker 이미지를 실행합니다. 이미지는 릴리스에만 있으므로, 릴리스 커밋이 아닌 SHA를 지정하면 오류로 실패합니다.

### OG 이미지 캐시

이 액션은 배포 사이에 OG 이미지를 자동으로 캐시합니다. 매 빌드 전에 `gh-pages` 브랜치에서 이전에 생성한 이미지를 복원하고 `--cache` 모드를 켭니다. 제목·설명·URL 같은 콘텐츠가 바뀌었거나 OG 설정이 갱신된 페이지만 이미지를 다시 생성하므로, 규모가 큰 사이트에서 빌드가 크게 빨라집니다.

### GitHub Pages 설정

1. 저장소 **Settings** → **Pages**로 이동
2. "Build and deployment"에서 **Deploy from a branch** 선택
3. `gh-pages` 브랜치와 `/ (root)` 폴더 선택
4. `main` 브랜치에 푸시하면 배포가 시작됩니다

### Base URL 설정

`config.toml`을 수정합니다:

```toml
# 사용자/조직 사이트 (username.github.io)
base_url = "https://username.github.io"

# 프로젝트 사이트 (username.github.io/repo)
base_url = "https://username.github.io/repo"
```

## 방법 2: `hwaro deploy`로 배포

로컬 Git 체크아웃에서 `config.toml`에 배포 대상을 추가합니다. 아래 설정은
`main` 같은 소스 브랜치에서 사이트를 빌드해 `origin`의 `gh-pages`에 게시합니다.
게시 전용 브랜치를 만들고 GitHub 저장소의 **Settings → Pages**에서
**Deploy from a branch**를 선택한 뒤 그 브랜치의 **/ (root)**를 지정하세요.
[GitHub의 게시 소스 설정 문서](https://docs.github.com/ko/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site)

```toml
[deployment]
target = "pages"

[[deployment.targets]]
name = "pages"
type = "github-pages"
remote = "origin"
branch = "gh-pages"
build = true
```

```bash
hwaro deploy
hwaro deploy --dry-run
```

빌드 결과는 `[build] output_dir`(기본 `public/`)에서 가져옵니다. 이미 빌드한
결과를 배포하려면 `build = false`로 설정하거나 `hwaro deploy --source dist`를
실행하세요. `--source`를 지정하면 해당 디렉터리를 바로 배포합니다.

Hwaro는 기존 Git 인증 정보로 게시 브랜치에 fast-forward 푸시합니다. 출력에
`.nojekyll`이 없으면 빈 파일을 추가하며, 출력의 `CNAME`과 숨김 파일을 포함하고
더 이상 출력에 없는 파일은 게시 브랜치에서 제거합니다. 사용자 지정 도메인을
사용한다면 빌드에 포함되도록 `static/CNAME`에 도메인을 적으세요. 게시 트리가
같으면 커밋을 만들지 않습니다. 배포 중 다른 푸시로 브랜치가 업데이트되면
`hwaro deploy`를 다시 실행하세요.

## 방법 3: 브랜치 수동 배포

```bash
hwaro build

# orphan 브랜치 생성
git checkout --orphan gh-pages

# 모든 파일 제거
git rm -rf .

# 빌드된 사이트 복사
cp -r public/* .

# 커밋 후 푸시
git add .
git commit -m "Deploy site"
git push origin gh-pages --force

# main 브랜치로 복귀
git checkout main
```

## 커스텀 도메인

### DNS 설정

`username.github.io`를 가리키는 CNAME 레코드를 추가합니다:

| 타입 | 이름 | 값 |
|------|------|-------|
| CNAME | www | username.github.io |
| A | @ | 185.199.108.153 |
| A | @ | 185.199.109.153 |
| A | @ | 185.199.110.153 |
| A | @ | 185.199.111.153 |

### CNAME 파일 추가

`static/CNAME` 파일을 만듭니다:

```
www.yourdomain.com
```

### 설정 변경

```toml
base_url = "https://www.yourdomain.com"
```

### HTTPS 활성화

1. 저장소 **Settings** → **Pages**로 이동
2. **Enforce HTTPS** 체크

## 문제 해결

### 404 오류

- `base_url`이 GitHub Pages URL과 일치하는지 확인합니다
- CNAME 파일이 `static/` 디렉터리에 있는지 확인합니다
- 배포가 완료될 때까지 몇 분 기다립니다

### 에셋이 로드되지 않을 때

- `base_url` 끝에 슬래시가 없는지 확인합니다
- 에셋 경로가 `{{ base_url }}` 접두사를 사용하는지 확인합니다

### 빌드 실패

- Actions 로그에서 오류 메시지를 확인합니다
- `build_dir`가 올바른 디렉터리를 가리키는지 확인합니다

## 저장소 구조 예시

```
my-site/
├── .github/
│   └── workflows/
│       └── deploy.yml
├── content/
├── templates/
├── static/
│   └── CNAME
├── config.toml
└── README.md
```

## 함께 보기

- [배포 설정](/ko/deploy/config/) — 타깃 설정과 매처
- [CLI](/ko/start/cli/) — 배포 명령 옵션 전체
- 다른 플랫폼: [GitLab CI](/ko/deploy/gitlab-ci/) | [Netlify](/ko/deploy/netlify/) | [Vercel](/ko/deploy/vercel/) | [Codeberg Pages](/ko/deploy/codeberg-pages/)
