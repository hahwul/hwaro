+++
title = "platform"
description = "플랫폼 설정과 CI/CD 워크플로 파일 생성"
weight = 5
+++

주요 제공자용 플랫폼 설정과 CI/CD 워크플로 파일을 생성합니다. `config.toml`과 콘텐츠 별칭을 읽어 바로 쓸 수 있는 배포 설정을 만듭니다.

```bash
# 호스팅 플랫폼
hwaro tool platform netlify
hwaro tool platform vercel
hwaro tool platform cloudflare

# CI/CD 워크플로
hwaro tool platform github-pages
hwaro tool platform gitlab-ci
hwaro tool platform codeberg-pages

# 사용자 지정 경로로 출력
hwaro tool platform netlify -o deploy/netlify.toml

# 파일 대신 stdout으로 출력
hwaro tool platform vercel --stdout
```

> **참고:** `hwaro tool ci`는 제거되었습니다. `hwaro tool platform github-pages`가 같은 `.github/workflows/deploy.yml`을 생성합니다.

## 지원 플랫폼

| 플랫폼 | 출력 파일 | 설명 |
|----------|-------------|-------------|
| netlify | `netlify.toml` | 빌드 설정, 리다이렉트, 헤더 |
| vercel | `vercel.json` | 빌드 명령, 라우팅, 캐시 헤더 |
| cloudflare | `wrangler.toml` | Cloudflare Pages 설정 (`pages_build_output_dir`) |
| github-pages | `.github/workflows/deploy.yml` | GitHub Actions 빌드 + 배포 워크플로 |
| gitlab-ci | `.gitlab-ci.yml` | GitLab CI/CD 파이프라인 |
| codeberg-pages | `.forgejo/workflows/deploy.yml` | Codeberg Pages(Forgejo Actions) 배포 워크플로 |

## 옵션

| 플래그 | 설명 |
|------|-------------|
| -o, --output PATH | 출력 파일 경로 (기본값: 자동 감지) |
| --stdout | 파일 대신 stdout으로 출력 |
| -f, --force | 기존 파일을 경고 없이 덮어쓰기 |
| -h, --help | 도움말 표시 |

출력 파일이 이미 있으면 `--force`로 덮어씁니다. 프로젝트 안의 대상 경로가
프로젝트 밖으로 이어지는 심볼릭 링크이거나 그런 링크 디렉터리 아래에 있으면
`--force` 여부와 관계없이 거부합니다. 의도적으로 그곳에 쓰려면 `-o`로 실제
경로를 지정하세요.

## 생성되는 설정

각 설정에는 다음이 포함됩니다.

- **빌드 명령**: `hwaro build`
- **출력 디렉터리**: 설정한 `[build] output_dir` (기본값 `public/`). 값을
  바꾸면 생성되는 모든 설정 파일에 그대로 반영되므로, 호스팅 서비스가
  `hwaro build`가 실제로 쓰는 디렉터리를 배포합니다. `gitlab-ci`는 기본값이
  아닐 때 `pages` 잡에 `publish:`도 함께 추가합니다. 예외는 `github-pages`
  워크플로입니다. `hahwul/hwaro` 액션은 자체 `output_dir` 입력값(기본값
  `public`)으로 `-o`를 지정해 빌드하고 그 디렉터리를 배포하므로, 이 경우에는
  입력값을 설정하세요([액션 입력값](/ko/deploy/github-pages/#액션-입력값) 참고).

`netlify`와 `vercel`에는 다음도 포함됩니다.

- **리다이렉트** — 빌드가 게시하는 [별칭](/ko/writing/pages/)에 대한 301 리다이렉트(예: `aliases: ["/old-url/"]`). 별칭이 기존 페이지와 충돌하면 기존 페이지가 URL을 유지합니다. `cloudflare`에서는 `static/_redirects`에 옮길 수 있도록 같은 규칙을 주석으로 나열합니다.
- **캐시 헤더**: `[assets]` 출력 디렉터리에 1년짜리 `immutable` 규칙. 그 안의 모든 파일 이름이 내용 해시를 포함할 때만 생성됩니다. 즉 에셋 파이프라인이 `fingerprint = true`와 하나 이상의 `[[assets.bundles]]`로 활성화되어 있고, 같은 URL로 해시 없이 복사되는 `static/<output_dir>/` 디렉터리가 없어야 합니다

### Netlify 출력

```toml
[build]
  command = "hwaro build"
  publish = "public"

[build.environment]
  # Add environment variables here
  # HWARO_VERSION = "1.1.0"

[[redirects]]
  from = "/old-url/"
  to = "/posts/new-post/"
  status = 301
  force = true

[[headers]]
  for = "/assets/*"
  [headers.values]
    Cache-Control = "public, max-age=31536000, immutable"
```

### Vercel 출력

```json
{
  "buildCommand": "hwaro build",
  "outputDirectory": "public",
  "redirects": [
    {
      "source": "/old-url/",
      "destination": "/posts/new-post/",
      "statusCode": 301
    }
  ],
  "headers": [
    {
      "source": "/assets/(.*)",
      "headers": [
        {
          "key": "Cache-Control",
          "value": "public, max-age=31536000, immutable"
        }
      ]
    }
  ]
}
```

## 함께 보기

- [GitHub Pages](/ko/deploy/github-pages/) | [GitLab CI](/ko/deploy/gitlab-ci/) | [Netlify](/ko/deploy/netlify/) | [Vercel](/ko/deploy/vercel/) | [Cloudflare Pages](/ko/deploy/cloudflare-pages/) | [Codeberg Pages](/ko/deploy/codeberg-pages/) — 플랫폼별 배포 가이드
- [CLI](/ko/start/cli/#tool) — 전체 tool 명령
