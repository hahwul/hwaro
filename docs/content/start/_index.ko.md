+++
title = "시작하기"
description = "Hwaro 설치부터 첫 실행까지"
weight = 1
sort_by = "weight"
+++

[운영체제별 설치](/ko/start/installation/) · [첫 사이트 만들기](/ko/start/first-site/)

## Hwaro란?

Hwaro는 [Crystal](https://crystal-lang.org)로 만든 정적 사이트 생성기입니다. TOML, YAML, JSON 프론트 매터가 포함된 마크다운을 읽고, Jinja2 호환 엔진인 Crinja로 템플릿을 렌더링해 HTML을 생성합니다.

템플릿과 CSS는 직접 작성하거나 스캐폴드로 시작할 수 있습니다. Hwaro는 병렬 빌드와 증분 캐시를 지원합니다. 개발 서버를 실행하면 파일을 수정할 때 브라우저가 자동으로 새로고침됩니다.

## 빠른 시작

```bash
# 설치 (전체 방법은 설치 문서 참고)
brew tap hahwul/hwaro && brew install hwaro

# 새 사이트 생성
hwaro init my-site --scaffold blog
cd my-site

# 라이브 리로드가 켜진 개발 서버 시작
hwaro serve
```

`http://localhost:3000`을 열어 사이트를 확인합니다.

## 왜 "Hwaro"인가?

Hwaro는 ‘화로’를 로마자로 적은 이름입니다. 마인크래프트 한국어판에서도 Furnace 블록을 ‘화로’라고 부릅니다.

![마인크래프트의 화로](/images/hwaro-minecraft.webp)
