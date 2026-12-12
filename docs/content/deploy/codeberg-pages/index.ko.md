+++
title = "Codeberg Pages"
description = "Hwaro 사이트를 Codeberg Pages에 배포"
weight = 7
toc = true
+++

Codeberg Pages는 `pages` 저장소의 사이트를 `https://USERNAME.codeberg.page/`에,
다른 저장소의 사이트를 `https://USERNAME.codeberg.page/REPO/`에 게시합니다.
`config.toml`의 `base_url`에 실제 사이트 주소를 지정하세요.

## Forgejo Actions로 자동 배포

저장소 **Settings → Actions**에서 Actions를 활성화하고 워크플로를 생성합니다.

```bash
hwaro tool platform codeberg-pages
```

`.forgejo/workflows/deploy.yml`을 커밋해 기본 브랜치에 푸시합니다.
생성된 워크플로는 사이트를 빌드한 뒤 Forgejo가 제공하는 토큰과 공식
`git-pages` 액션으로 결과물을 게시합니다. 호스팅 러너나 저장소에 연결된
러너가 필요합니다. [Codeberg의 Forgejo Actions 배포 가이드](https://docs.codeberg.org/codeberg-pages/forgejo-actions/)

## 로컬에서 `hwaro deploy`로 배포

1. 공개 저장소에 게시용 `pages` 브랜치를 만듭니다.
2. 저장소의 **Settings → Webhooks → Add webhook**에서 **git-pages**를 선택합니다.
   사이트 URL을 확인하고 브랜치 필터에 `pages`를 지정합니다.
3. 로컬 Git 체크아웃의 `config.toml`에 아래 설정을 추가합니다.

```toml
[deployment]
target = "pages"

[[deployment.targets]]
name = "pages"
type = "codeberg-pages"
remote = "origin"
branch = "pages"
build = true
```

```bash
hwaro deploy --check
hwaro deploy
```

`remote`와 `branch`의 기본값은 `origin`과 `pages`입니다. 사용자 및 조직
사이트도 `pages` 브랜치를 사용합니다. `--check`로 브랜치를 읽을 수 있는지
확인한 뒤 배포하세요. 이미 빌드한 파일은 `hwaro deploy --source dist`로
게시합니다. [Codeberg의 웹훅 설정](https://docs.codeberg.org/codeberg-pages/)

## 커스텀 도메인

Codeberg 공식 가이드에 따라 DNS와 저장소 인증을 설정합니다. 웹훅 방식은
사이트 URL을 바꾸고, Forgejo Actions 방식은 배포 단계의 `site`를 커스텀
도메인으로 지정한 뒤 `server: codeberg.page`를 추가합니다. Hwaro의
`base_url`도 같은 주소로 설정하세요.
[Codeberg 커스텀 도메인 가이드](https://docs.codeberg.org/codeberg-pages/using-custom-domain/)

기존 Pages v2 사이트는 [마이그레이션 안내](https://docs.codeberg.org/codeberg-pages/migrating-from-pages-v2/)를 참고하세요.
