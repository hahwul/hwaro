+++
title = "GitHub Pages"
description = "Hwaro 사이트를 GitHub Pages에 배포"
weight = 2
toc = true
+++

GitHub Pages에 Hwaro 사이트를 배포해 무료로 호스팅합니다.

## 사전 준비

- GitHub 저장소
- 빌드할 수 있는 Hwaro 사이트

## 방법 1: GitHub Actions (권장)

기본 브랜치에 푸시하면 GitHub Actions가 사이트를 빌드해 Pages에 게시합니다.
풀 리퀘스트에서는 빌드 결과를 확인할 수 있습니다.

1. 저장소의 **Settings → Pages → Build and deployment**에서 **GitHub Actions**를 선택합니다.
2. 사이트 디렉터리에서 워크플로를 생성합니다.

   ```bash
   hwaro tool platform github-pages
   ```

3. 생성된 `.github/workflows/deploy.yml`을 커밋해 기본 브랜치에 푸시합니다.
   배포 상태와 사이트 주소는 **Actions** 탭에서 확인합니다.

생성된 워크플로는 `[build] output_dir`을 빌드하고 같은 경로를 Pages 아티팩트로
업로드합니다. 예전 생성기를 사용했다면 새 워크플로와 비교해 이전 워크플로를
교체하고 Pages 게시 소스를 전환하세요.
[GitHub 공식 워크플로 가이드](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages)

### 액션 입력값

| 입력 | 설명 | 기본값 |
|-------|-------------|---------|
| `build_dir` | Hwaro 사이트가 있는 디렉터리 | `.` (저장소 루트) |
| `build_only` | 배포 없이 빌드만 수행 | `false` |
| `pages_branch` | 빌드된 사이트를 푸시할 브랜치 | `gh-pages` |
| `output_dir` | 액션이 빌드하고 배포할 출력 디렉터리 | `public` |
| `build_flags` | `hwaro build`에 추가로 넘길 플래그 | — |
| `mount_cjk_font` | [PNG 미리보기](/ko/deploy/docker/#og-이미지에-한글-폰트-사용하기)용 Noto Sans CJK Regular 폰트를 읽기 전용으로 마운트합니다. Linux 러너에 `fonts-noto-cjk`를 먼저 설치하세요. | `false` |
| `repository` | 배포할 저장소 | 현재 저장소 |
| `github_hostname` | GitHub 호스트 이름 (GitHub Enterprise용) | `github.com` |
| `token` | 배포에 사용할 GitHub 토큰 | 배포 시 워크플로 토큰, `build_only` 실행에서는 없음 |

사이트가 `docs/` 같은 하위 디렉터리에 있으면 빌드 단계에 `build_dir: docs`를
설정하고 업로드 단계의 `path`를 `docs/public`으로 바꾸세요. 출력 디렉터리를
바꿨다면 같은 경로를 두 단계에 맞춰 지정합니다.

### 빌드 훅과 토큰

배포 토큰은 빌드의 환경 변수에 넣지 않으므로 빌드 훅에서 보이지 않습니다.
다만 빌드와 배포는 같은 컨테이너에서 실행되어, 작정한 훅은 이후의
`git push`에 끼어들 수 있습니다. 훅이나 훅이 실행하는 패키지를 모두 관리하지
않는다면 `build_only: true`로 빌드하고, 위에서 생성된 워크플로처럼 별도의
작업에서 배포하세요.

### 버전 고정

`@v1`은 1.x 릴리스를 따라갑니다. 수정과 새 기능은 받고, 릴리스되지 않은 빌드나 다음 메이저 버전은 받지 않습니다([안정성](/ko/start/stability/#내-사이트가-따라갈-릴리스-고르기) 참고). 특정 릴리스에 고정하려면 그 태그(`hahwul/hwaro@v1.0.0`)나 그 태그의 전체 커밋 SHA(`hahwul/hwaro@<40자 SHA> # v1.0.0`)를 사용합니다. `@main`은 개발 브랜치를 따라갑니다. 액션은 해당 릴리스용으로 퍼블리시된 Docker 이미지를 실행합니다. 이미지는 릴리스에만 있으므로, 릴리스 커밋이 아닌 SHA를 지정하면 오류로 실패합니다.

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
hwaro deploy --check
hwaro deploy --dry-run
hwaro deploy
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

### 커스텀 도메인 등록

GitHub 저장소의 **Settings → Pages → Custom domain**에 도메인을 등록합니다.
브랜치 배포를 사용한다면 빌드할 때 `CNAME`이 함께 게시되도록
`static/CNAME`에도 같은 도메인을 한 줄로 적으세요.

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
- **Settings → Pages**의 게시 소스가 선택한 배포 방법과 일치하는지 확인합니다
- **Actions** 탭에서 최근 Pages 게시 작업의 상태와 URL을 확인합니다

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
