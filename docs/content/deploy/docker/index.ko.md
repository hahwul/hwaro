+++
title = "Docker"
description = "Docker로 Hwaro 사이트 배포"
weight = 8
+++

Docker로 Hwaro 사이트를 배포합니다.

## 공식 이미지

공식 Docker 이미지는 `ghcr.io/hahwul/hwaro`에서 받을 수 있습니다.

```bash
docker pull ghcr.io/hahwul/hwaro:latest
```

## 멀티 스테이지 빌드

멀티 스테이지 빌드로 사이트를 빌드한 뒤 Nginx 같은 경량 웹 서버로 서비스할 수 있습니다.

프로젝트 루트에 `Dockerfile`을 만듭니다:

```dockerfile
# 1단계: 사이트 빌드
FROM ghcr.io/hahwul/hwaro:latest AS builder

WORKDIR /site
COPY . .

# 사이트 빌드
RUN hwaro build

# 2단계: Nginx로 서비스
FROM nginx:alpine

# 빌더 스테이지에서 빌드 결과 복사
COPY --from=builder /site/public /usr/share/nginx/html

# 80 포트 노출
EXPOSE 80

CMD ["nginx", "-g", "daemon off;"]
```

### 빌드 및 실행

```bash
# 이미지 빌드
docker build -t my-hwaro-site .

# 컨테이너 실행
docker run -d -p 8080:80 my-hwaro-site
```

`http://localhost:8080`에 접속해 사이트를 확인합니다.

## CLI 사용

Crystal이나 Hwaro를 로컬에 설치하지 않고도 Docker 이미지로 Hwaro 명령을 바로 실행할 수 있습니다.

```bash
# 사이트 빌드
docker run --rm -v $(pwd):/site -w /site ghcr.io/hahwul/hwaro build

# 대화형 셸
docker run --rm -it -v $(pwd):/site -w /site --entrypoint /bin/sh ghcr.io/hahwul/hwaro
```

## OG 이미지에 한글 폰트 사용하기

기본 이미지는 용량을 줄이기 위해 CJK 폰트를 포함하지 않습니다. [Open Graph 미리보기](/ko/features/og-images/)에 한국어, 일본어, 중국어를 표시하려면 호스트의 **폰트 파일 하나**를 `/usr/local/share/fonts/hwaro/cjk`에 읽기 전용으로 마운트하세요. Hwaro가 파일을 직접 읽으므로 컨테이너 안에 폰트를 설치할 필요가 없습니다.

`config.toml`에서 PNG 생성을 켜고 `font_path`는 설정하지 않습니다.

```toml
[og.auto_image]
enabled = true
format = "png"
```

사이트 루트에서 `CJK_FONT`에 호스트의 폰트 파일 절대 경로를 지정합니다. 아래 예시는 Debian과 Ubuntu의 `fonts-noto-cjk` 패키지에 포함된 Noto Sans CJK를 사용합니다.

```bash
CJK_FONT=/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc
docker run --rm -v "$PWD:/site" -w /site \
  --mount "type=bind,src=$CJK_FONT,dst=/usr/local/share/fonts/hwaro/cjk,readonly" \
  ghcr.io/hahwul/hwaro:main build --cache
```

빌드할 때마다 마운트를 유지하세요. 폰트를 추가·교체·제거하면 `--cache`를 사용해도 영향을 받는 PNG가 다시 생성됩니다. `public/og-images/`에서 제목과 설명이 제대로 표시되는지 확인하세요. `font_path`를 지정하면 해당 폰트가 우선하므로 한글을 지원하는 파일을 선택해야 합니다.

[GitHub Pages 액션](/ko/deploy/github-pages/#액션-입력값)을 쓸 때는 Linux 러너에 `fonts-noto-cjk`를 설치하고 `hahwul/hwaro@main` 단계의 `with`에 `mount_cjk_font: true`를 추가하세요.

## 함께 보기

- [배포 설정](/ko/deploy/config/) — 타깃 설정과 매처
- [CLI](/ko/start/cli/) — 빌드/배포 옵션 전체
- 다른 플랫폼: [GitHub Pages](/ko/deploy/github-pages/) | [Netlify](/ko/deploy/netlify/) | [Vercel](/ko/deploy/vercel/)
