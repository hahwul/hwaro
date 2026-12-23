+++
title = "Sass/SCSS"
description = "순수 Crystal로 구현된 내장 SCSS 컴파일. 외부 도구가 필요 없습니다"
weight = 18
toc = true
+++

Hwaro는 빌드 시점에 순수 Crystal로 구현된 내장 컴파일러로 SCSS를 컴파일합니다. dart-sass 바이너리 설치도, npm 툴체인도, C 라이브러리도 필요 없습니다. 외부 의존성 없음이라는 Hwaro의 철학 그대로입니다.

## 빠른 시작

```toml
[sass]
enabled = true
```

SCSS 파일을 `static/` 아래에 둡니다.

```
static/
├── css/
│   ├── _variables.scss   # partial — never published
│   ├── _mixins.scss      # partial — never published
│   └── style.scss        # entry — compiles to /css/style.css
```

```scss
// static/css/style.scss
@use "variables";
@use "mixins";

.card {
  color: variables.$primary;
  &:hover { color: variables.$accent; }

  @include mixins.respond(768px) {
    padding: 2rem;
  }
}
```

파셜이 아닌 모든 `*.scss`는 출력에서 같은 경로의 `.css`로 컴파일되므로(`static/css/style.scss` → `/css/style.css`), 스타일시트 URL이 안정적으로 유지됩니다.

```html
<link rel="stylesheet" href="{{ url_for(path="/css/style.css") }}">
```

## 규칙

- **엔트리** — 이름이 `_`로 시작하지 않는 `*.scss` 파일은 출력의 같은 상대 경로에 `.css`로 컴파일됩니다.
- **생성 파일** — 사이트맵이나 피드와 컴파일된 스타일시트의 출력 경로가 같으면 전체 빌드, 캐시 빌드, 개발 서버 재빌드에서 사이트맵이나 피드를 우선합니다.
- **파셜** — `_*.scss` 파일은 단독으로 컴파일되지 않고 게시되지도 않습니다. `@use`/`@import`로만 접근할 수 있습니다.
- **원본 소스는 게시되지 않음** — `[sass]`가 활성화된 동안 `.scss` 파일은 정적 파일 그대로 복사되는 대상에서 제외됩니다.
- **번들** — `[[assets.bundles]]`의 `files` 항목에 `.scss` 파일을 지정할 수 있습니다. `[sass]`가 활성화된 동안에는 이어 붙이기 전에 컴파일된 뒤 일반적인 압축(minify) → 핑거프린트 파이프라인을 거칩니다. `[sass]`가 비활성화되면 번들 항목은 그대로 이어 붙입니다(미리 컴파일했거나 지원 범위를 벗어난 소스를 위한 탈출구).
- **감시** — `hwaro serve`는 감시 중인 디렉터리에서 `.scss` 파일이 변경되면 모든 Sass 엔트리와 번들을 다시 컴파일합니다. `content/`와 `templates/`의 파셜도 감시하며, `[content] ignore`로 콘텐츠에서 제외한 파일도 포함합니다. 기본 감시 디렉터리 밖의 중첩된 파셜과 프로젝트 내 디렉터리 심볼릭 링크를 통해 가져오는 파일도 감시합니다. 없던 가져오기 대상을 만들어도 다시 컴파일합니다. 컴파일 오류는 브라우저 오류 오버레이에 표시됩니다.

Sass 엔트리와 직접 작성한 `.css` 파일의 출력 경로가 같으면 Hwaro는 경고를 표시하고 Sass 엔트리를 우선합니다. 출력 디렉터리를 유지하는 재빌드에서 Sass 컴파일이 실패하면 마지막으로 컴파일된 스타일시트가 유지됩니다. Sass 엔트리를 삭제하거나 `[static] exclude`로 제외하면 같은 이름의 `.css` 파일은 일반 정적 에셋으로 게시됩니다.

캐시 빌드나 개발 서버 재빌드에서 컴파일된 스타일시트는 이전 빌드의 디렉터리를 대체하거나, 이전에 파일이었던 출력 경로 아래에 게시될 수 있습니다. Hwaro는 Sass 컴파일이 성공한 뒤 더 이상 쓰이지 않는 경로를 정리합니다.

## 설정

| 옵션 | 타입 | 기본값 | 설명 |
|--------|------|---------|-------------|
| `enabled` | bool | `false` | SCSS 컴파일 활성화 |
| `minify` | bool | `true` | 컴파일된 CSS 압축(에셋 파이프라인과 같은 압축기 사용) |

## 지원 범위

커스텀 속성 값에는 다른 토큰과 함께 중괄호 블록을 넣을 수 있습니다. 스타일 규칙, 믹스인, `@font-face` 같은 디스크립터 블록에서 사용할 수 있으며, `--#{$name}`처럼 이름의 `--` 뒤에 보간이 있어도 동작합니다. CSS를 압축할 때도 중괄호 블록이 포함된 값의 토큰과 공백을 유지합니다.

`--`로 시작하는 커스텀 속성 이름에는 CSS 이스케이프와 Sass 보간을 함께 사용할 수 있습니다.

`@function --accent(--color <color>) returns <color>`처럼 이름이 `--`로 시작하는 CSS 커스텀 함수는 브라우저로 전달됩니다. `result` 디스크립터는 CSS 토큰을 유지하며 Sass 보간(`#{...}`)을 지원합니다.

`@function --accent() {}`와 `@keyframes fade {}`처럼 본문이 비어 있는 CSS 정의도 출력에 남습니다. 빈 `@media`와 `@supports` 블록은 생략됩니다.

Hwaro는 실용적인 SCSS 부분집합을 구현합니다. 직접 작성하는 사이트 스타일시트에서 실제로 쓰이는 기능들입니다.

| 기능 | 지원 |
|---------|---------|
| `$variables` | ✅ `!default` / `!global`, 렉시컬 스코프와 섀도잉 지원 |
| 중첩 규칙 | ✅ 셀렉터 목록 포함(카테시안 조합) |
| `&` 부모 셀렉터 | ✅ `&:hover`, `&.mod`, BEM `&__elem` / `&--mod`, `:nth-child(… of &)`와 `:nth-last-child(… of &)`의 셀렉터 목록 |
| `#{...}` 보간 | ✅ 셀렉터, 속성 이름, 값, at-규칙 서두, 문자열, `url()`. 내부에서 전체 표현식 평가. 문자열은 리스트 안까지 모든 중첩 수준에서 따옴표를 벗겨 출력합니다(`#{("a", "b")}` → `a, b`) |
| 파셜 + `@use` | ✅ 네임스페이스(`colors.$primary`), `as x`, `as *`, 1회 로드, `with (...)` 설정 |
| `@forward` | ✅ `show` / `hide` 필터, `as prefix-*` |
| `@import`(Sass 파일) | ✅ 클래식 전역 병합 시맨틱. `@forward`만 하는 파셜(`@import "components"` → `components/_index.scss`)도 포함하며, 순수 CSS 형태는 그대로 통과 |
| `@mixin` / `@include` | ✅ 기본값, 키워드 인자, 가변 인자 `$args...`(남는 키워드는 `meta.keywords()`로 전달), 스프레드(키워드는 `$args...`를 통해 그대로 전달), 인자를 받는 `@content` 블록(`@content(1px)` / `@include m using ($a)`) |
| `@function` / `@return` | ✅ 값 안에서 호출 가능한 사용자 함수, 기본값/키워드/가변 인자, 재귀 |
| `@extend` + `%placeholders` | ✅ 단순 셀렉터 타깃, 컴파운드 통합, `!optional`. 확장되지 않은 플레이스홀더는 출력되지 않음(차이점 참고) |
| SassScript의 `&` | ✅ `if(&, "&", "")` 패턴. 부모 셀렉터를 값으로, 루트에서는 `null` |
| 제어 흐름 | ✅ `@if` / `@else if` / `@else`, `@each`(구조 분해 포함), `@for`(`through`/`to`, 내림차순), `@while` |
| SassScript 표현식 | ✅ 산술(`+ - * / %`, 클래식 슬래시 나눗셈 규칙), 비교, `and`/`or`/`not`, 문자열, 리스트, 맵(`/`는 차이점 참고) |
| 단위 변환 | ✅ `px`/`cm`/`mm`/`q`/`in`/`pt`/`pc`, `deg`/`grad`/`rad`/`turn`, `s`/`ms`, `Hz`/`kHz`, `dpi`/`dpcm`/`dppx`가 산술·비교·`==`·`math.*`에서 변환됨 |
| 중첩 속성 | ✅ `font: 12px serif { family: sans; }` → `font`, `font-family` (재귀 적용) |
| 내장 함수 | ✅ `sass:math`(`log` / `hypot` / 삼각함수 포함), `sass:string`(`insert` / `split` 포함), `sass:list`(`zip` / `set-nth` / `slash` / `is-bracketed` 포함), `sass:map`(`set` / `deep-merge` / `deep-remove` 포함), `sass:meta`(`keywords` / `variable-exists` / `function-exists` / `mixin-exists` / `content-exists` / `get-function` / `call` 포함), `sass:selector`(문자열 수준의 `parse` / `nest` / `append` / `unify` / `replace` / `is-superselector` / `simple-selectors` — `replace`는 `@extend` 부분집합과 같은 제약을 공유합니다: `$original`은 컴파운드만, 의사 클래스 재귀 없음, 첫 번째 접두 순서만), `sass:color` 부분집합(`channel` / `hwb` / `ie-hex-str` 포함) + 레거시 전역 이름(`map-get`, `nth`, `darken`, `if()` 등) |
| 모듈 상수 | ✅ `math.$pi`, `math.$e`, `math.$epsilon`, `math.$max-safe-integer`, `math.$min-safe-integer`, `math.$max-number`, `math.$min-number` |
| `@debug` / `@warn` / `@error` | ✅ `@error`는 위치 정보가 담긴 메시지로 빌드를 실패시킴 |
| `@at-root` | ✅ 셀렉터 형태와 블록 형태, `#{&}` 접미, `(with: ...)` / `(without: ...)` 쿼리 |
| 규칙 안의 `@media` / `@supports` | ✅ 중첩 밖으로 자동 버블링, 중첩된 `@media`는 `and`로 병합(쉼표 목록은 교차 조합), 피처 값에서 표현식 평가 |
| `@keyframes`, `@font-face`, 커스텀 속성 | ✅ 올바르게 통과 |
| 순수 CSS | ✅ 유효한 `.css`는 그대로 컴파일(공백 정규화) |

`@for` 반복 변수는 시작값의 단위를 사용합니다. Sass는 호환되는 끝값을 시작값의 단위로 변환한 뒤 정수인지 확인하고 반복 방향을 결정합니다.

CSS 계산식 안에 있는 Sass 함수 호출은 CSS 출력 전에 평가합니다. `sass:math`를 불러오면 `calc(100% - math.div(6px, 2))`는 `calc(100% - 3px)`가 됩니다. CSS 기능 검사에서는 바깥쪽 `calc()` 구문을 유지합니다.

끝나지 않는 반복이나 재귀처럼 스타일시트에 필요한 양을 크게 넘으면 오류와 함께 컴파일을 멈춥니다. 한도는 반복 1,000,000회, 믹스인·함수·`@content` 호출 500,000회, `@import` 100,000회, 이어 쓴 연산자 2,000개, 호출·블록·표현식 중첩 2,500단계, 리스트와 맵 중첩 512단계, 변수나 값, 셀렉터 하나에 16 MB, 규칙 하나에 셀렉터나 미디어 쿼리 8,192개, `@extend`가 읽고 쓰는 셀렉터 100 MB, CSS 약 100 MB, 메모리 2 GB, 시간 5분입니다. 사이트의 스타일시트를 모두 합한 CSS는 300 MB까지입니다. 경고와 `@debug` 메시지는 1 MB까지만 출력합니다.

변수가 미설정 상태이거나 `null`일 때 `!default` 값을 평가합니다. `false`나 `@use ... with (...)`에서 지정한 값처럼 기존 값이 있으면 기본값의 평가를 건너뜁니다.

`@use "theme" with ($gap: 2rem)`으로 설정할 변수는 값을 받는 모듈에서 `!default`로 선언합니다. `@forward`로 공개한 멤버의 이름은 접두사와 `show`/`hide` 필터에서도 밑줄과 하이픈을 같은 문자로 취급합니다.

기본 모듈 네임스페이스는 URL의 마지막 구성 요소에서 정합니다. `@use "theme"`은 `theme`, `@use "theme/_index.scss"`는 `index`, `@use "_theme.tokens.scss"`는 `theme`을 사용합니다. 이름이 유효하지 않으면 `as` 절로 별칭을 지정하세요.

알 수 없는 함수(`var()`, `clamp()`, `color-mix()` 등)는 손대지 않고 그대로 통과합니다. 인자는 평가되고(`translate($x * 2, -50%)` 동작), 정적인 `calc()`는 하나의 숫자로 접히며(차이점 참고), 토큰 전체를 이루는 `url($v)` / `url(ns.$img)`는 변수가 치환됩니다(`$`는 원시 URL에 쓸 수 없는 문자입니다). 더 큰 url 토큰 안에 `$`가 박혀 있는 형태(`url(plain$x.png)`)는 유효한 순수 CSS이므로 바이트 단위로 그대로 통과합니다. dart-sass는 여기서 오류를 내고, 반대로 `url($a + $b)`처럼 표현식이 들어간 내용은 dart-sass가 평가하지만 Hwaro는 원문 그대로 둡니다.

```scss
@use "sass:math";
$breakpoints: (sm: 640px, md: 768px, lg: 1024px);

@function rem($px, $base: 16px) { @return math.div($px, $base) * 1rem; }

@mixin respond($name) {
  @if not map-has-key($breakpoints, $name) { @error "unknown breakpoint #{$name}"; }
  @media (min-width: map-get($breakpoints, $name)) { @content; }
}

@each $name, $bp in $breakpoints {
  .container-#{$name} { max-width: $bp - 24px; }
}
@for $i from 1 through 12 {
  .col-#{$i} { width: math.percentage(math.div($i, 12)); }
}
.hero {
  font-size: rem(28px);
  @include respond(md) { font-size: rem(40px); }
}
```

### 색상

색상 함수는 hex 리터럴(`#rgb`, `#rgba`, `#rrggbb`, `#rrggbbaa`), CSS 색상 키워드(`red`, `rebeccapurple`, `transparent`), 그리고 레거시 콤마 철자 `rgb(…)` / `rgba(…)` / `hsl(…)` / `hsla(…)`에 동작합니다. `hsl()`로 만든 색상은 선언된 색조/채도를 기억하므로 `hue(hsl(221, 14%, 100%))`는 `221deg`를 답합니다.

```scss
$brand: #336699;

.button {
  background: $brand;
  border-color: darken($brand, 10%);      // #264d73
  color: scale-color($brand, $lightness: 60%);
  box-shadow: 0 1px 2px rgba($brand, 0.4); // rgba(51, 102, 153, 0.4)
}
```

| 분류 | 함수 |
|------|------|
| 명도 | `darken`, `lighten` |
| 채도 | `saturate`, `desaturate`, `grayscale` |
| 색상(Hue) | `adjust-hue`, `complement` |
| 혼합 | `mix`, `invert` |
| 알파 | `rgba($color, $alpha)`, `opacify` / `fade-in`, `transparentize` / `fade-out` |
| 복합 | `adjust-color`, `scale-color`, `change-color` |
| 성분 조회 | `red`, `green`, `blue`, `hue`, `saturation`, `lightness`, `alpha` / `opacity`, `color.channel` |
| 기타 | `ie-hex-str`, `color.hwb`(`color.hwb($h $w $b)`와 `color.hwb($h, $w, $b)` 모두) |

같은 함수들을 `sass:color` 모듈의 최신 이름으로도 쓸 수 있습니다. `color.adjust`, `color.scale`, `color.change`, `color.mix`, `color.complement`, `color.grayscale`, `color.invert`, 그리고 성분 조회 함수들입니다.

```scss
@use "sass:color";
.a { border-color: color.scale(#336699, $lightness: -20%); }
```

`color.adjust`, `color.scale`, `color.change`에는 `$space: rgb` 또는 `$space: hsl`을 전달할 수 있습니다. 색조를 조정할 때는 `deg`, `grad`, `rad`, `turn`을 도 단위로 변환합니다. `color.channel`은 CSS 출력 전에 소수점이 있는 RGB 성분을 읽을 수 있습니다.

계산된 색상은 불투명하면 `#rrggbb`로, 그렇지 않으면 `rgba(r, g, b, a)`로 직렬화됩니다. *수정하지 않은* 색상은 작성한 철자를 그대로 유지하므로 `#FFF`는 `#FFF`로 남습니다.

색상은 표기가 달라도 채널 값으로 비교됩니다. `#ffffff == #FFF`, `red == #f00`, `rgb(255, 0, 0) == #ff0000`은 모두 true입니다(dart-sass 시맨틱).

### @extend

`@extend`는 단순 셀렉터 타깃(클래스, `%placeholder`, id, 요소, 의사 클래스)에 동작합니다. Bootstrap을 포함한 실제 스타일시트의 사용 방식을 전부 커버합니다. 타깃이 속한 컴파운드는 확장자의 마지막 컴파운드와 통합되고, 조상 컴파운드는 앞에 붙으며, 확장되지 않은 `%placeholder` 규칙은 출력에 등장하지 않습니다.

```scss
%visually-hidden { position: absolute; clip: rect(0 0 0 0); }
.sr-only { @extend %visually-hidden; }
// → .sr-only { position: absolute; clip: rect(0 0 0 0); }
```

타깃을 찾지 못하면 위치 정보가 담긴 오류로 빌드가 실패합니다. `!optional`을 붙이면 허용됩니다. dart-sass의 전체 extend 알고리즘과의 차이는 아래 차이점 목록을 참고하세요.

셀렉터 목록을 받는 의사 클래스는 확장되지 않은 플레이스홀더가 있는 항목만 제거합니다. 예를 들어 `:is(%unused, .card)`는 `:is(.card)`가 되고 `.card:not(%unused)`는 `.card`가 됩니다.

### 미지원 (아직)

복합 단위(`px*em`, `px/s`처럼 분자·분모 단위 목록이 필요한 곱셈·나눗셈), `@forward ... with (...)`, `math.random` / `unique-id()`(빌드는 결정적이어야 합니다), 들여쓰기 방식의 `.sass` 문법, 소스맵은 지원하지 않습니다.

**미지원 지시문은 위치 정보가 담긴 오류와 함께 빌드를 실패시킵니다** — Hwaro는 조용히 깨진 CSS를 내보내지 않습니다.

```
Error [HWARO_E_CONTENT]: Sass: static/css/style.scss:14:3: @forward ... with (...) is not supported
```

### 표현식 시맨틱

Hwaro는 값에 쓰인 표현식과 제어문이나 모듈 설정에 쓰인 표현식을 다르게 처리합니다.

- **값 컨텍스트는 관대(lenient)합니다.** 선언이나 변수 값은 눈에 보이게 무언가를 계산할 때(숫자 사이의 연산자, 알려진 함수 호출)만 평가됩니다. 그 외의 값, 그리고 평가에 *실패*하는 값(단위가 안 맞는 `$a + 2em`, `min(100% - 10px, 20rem)`)은 이전과 똑같이 원문 텍스트를 유지합니다. 기존 스타일시트는 바이트 단위로 동일하게 컴파일됩니다.
- **새 구문은 엄격(strict)합니다.** `@if`/`@while` 조건, `@each`/`@for` 헤더, `@return`, `@use ... with`는 모든 실패를 위치 정보가 담긴 빌드 오류로 보고합니다.

### dart-sass와의 차이

- `/`는 클래식 Sass 나눗셈 규칙(dart-sass 1.x)을 따릅니다. 피연산자가 변수이거나 알려진 함수 호출이거나 괄호로 감싸여 있을 때, 또는 슬래시가 계산 문맥(인접한 산술, Sass 함수 인자, 변수 선언, 보간, 제어 흐름)에 놓일 때 나눗셈이 됩니다. 리터럴끼리의 슬래시(`font: 12px/1.5`, `grid-area: 1 / 2`)는 **작성자가 쓴 공백 그대로** 유지됩니다. dart-sass는 이를 붙여서(`1/2`) 다시 출력합니다.
- 값은 평가 사이에 CSS 텍스트로 저장되고 사용 시점에 타입이 다시 유도됩니다. 리스트처럼 *보이는* 따옴표 없는 문자열(`"a, b"`를 unquote한 값)은 리스트로 취급됩니다.
- 빈 맵은 변수에 저장해도 맵 타입을 유지합니다. 빈 리스트는 대괄호와 구분자를 유지하며, 항목 하나인 대괄호 쉼표 리스트도 구분자를 유지합니다. `string.split()`은 이스케이프가 해석된 문자를 기준으로 분리하고 입력의 따옴표 유무를 유지합니다.
- 비교할 때 빈 맵과 빈 리스트는 같습니다. 인자 없이 호출한 `list.zip()`은 쉼표 구분자를 가진 빈 리스트를 반환합니다. `list.join()`은 항목이 없거나 하나인 리스트의 쉼표와 슬래시 구분자도 적용합니다.
- 맵 키와 `list.index()`에서 `white`와 `#fff`처럼 같은 색을 나타내는 리터럴은 서로 일치합니다. 따옴표로 감싼 색 이름은 문자열 키로 처리합니다.
- 단위 산술은 표준 그룹(길이, 각도, 시간, 주파수, 해상도) 안에서 변환되며, 왼쪽 피연산자의 단위가 결과 단위가 됩니다. 복합 단위(`1px * 1em`, `math.div(1px, 1s)`)는 모델링하지 않고 원문 텍스트로 남습니다.
- *값* 위치의 `and`/`or`는 실제 불리언에만 동작하므로 `font-family: Franklin and Marshall`은 텍스트로 남습니다. 조건식에서는 Sass의 완전한 truthiness를 따릅니다.
- 전역 `min()`/`max()`/`round()`/`abs()`는 모든 인자가 정적으로 비교 가능한 숫자일 때만 평가됩니다. CSS 형태(`min(5vw, 100px)`, `round(up, 101px, 10px)`)는 그대로 통과합니다. 호환되지 않는 단위를 섞은 `min()`/`max()`/`clamp()`(`clamp(2rem, 1rem + 3vw, 4rem)`)는 불투명한 CSS 계산식으로 유지되므로 맵과 리스트에 담거나 `@function`에서 반환하고, 다른 함수에 넘길 수 있습니다.
- 숫자 비교와 동등 검사는 dart-sass처럼 1e-11 이내의 차이를 같은 값으로 봅니다(`0.1 * 3 == 0.3`은 `true`). `math.floor()`/`ceil()`/`round()`는 정확한 값으로 계산합니다.
- `@import`의 따옴표 없는 `url(...)`과 커스텀 프로퍼티 값 안의 `//`(`--api: https://example.com`)는 주석이 아닌 원문 그대로 처리됩니다.
- 문서 쿼리는 따옴표가 없는 `url-prefix(https://…)` 값을 그대로 유지합니다. 빈 `@keyframes` 정의도 컴파일 결과에 남아 같은 이름의 이전 애니메이션을 덮어쓸 수 있습니다.
- 셀렉터를 받는 의사 클래스(`:not(.a)`, `:is(.a)`) 안의 대상을 `@extend`하면 모든 확장자를 인자 목록에 덧붙인 셀렉터 하나를 추가합니다. Hwaro는 플레이스홀더가 없는 원래 셀렉터를 유지합니다. dart-sass는 원래 셀렉터를 대체하며 `:not()`을 연쇄 `:not()`으로 바꿀 수 있습니다.
- `rgb()`/`rgba()`/`hsl()`/`hsla()`는 CSS 형태 그대로 두고 접지 **않습니다**. dart-sass는 `rgb(0, 0, 0)`을 `black`으로 내보내지만 여기서는 원문이 유지됩니다(색상 *함수*가 그런 리터럴을 받으면 색상으로 읽기는 합니다). 유효한 CSS가 아닌 Sass 전용 `rgba($color, $alpha)` 철자만 평가됩니다. 마찬가지로 `grayscale()`, `invert()`, `saturate()`, `opacity()`는 색상을 받으면 색상 함수, 숫자를 받으면 순수 CSS 필터로 취급됩니다(`filter: grayscale(50%)`는 그대로 통과).
- 계산된 색상은 정수 채널로 직렬화됩니다. 반올림한 채널이 CSS 키워드와 정확히 일치하면 키워드로(`mix(red, blue)` → `purple`, 별칭은 dart의 표기를 따라 `aqua`, `gray`, `fuchsia`), 그렇지 않으면 hex/`rgba()`로 출력합니다. dart-sass 1.79+는 대신 소수 채널을 유지하므로(거기서 `mix(red, blue)`는 `rgb(50%, 0%, 50%)`) 키워드 형태는 계산 결과가 정확한 정수로 떨어질 때만 dart와 일치하며, 어느 쪽이든 채널당 최대 1 차이입니다.
- 내장 함수는 문서화된 키워드 이름을 받습니다(`list.append($l, x, $separator: comma)`, `string.slice($string: …, $start-at: 2)`, `darken($c, $amount: 10%)`, `map.get($map: …, $key: …)`). 키 하나를 수정할 때는 `map.set($map: …, $key: …, $value: …)`처럼 키워드를 사용할 수 있습니다. `math.min`, `list.zip`, `selector.nest`, `map.set($map, theme, spacing, 1rem)`, `map.merge($map, theme, (spacing: 1rem))`처럼 가변 인자를 넘길 때는 위치 인자를 사용합니다. 사용자 정의 `@mixin`과 `@function`에도 키워드 인자를 전달할 수 있습니다.
- `@extend`는 dart-sass 알고리즘의 실용적 부분집합입니다: 타깃은 단순 셀렉터여야 하고, 확장은 문서 전역에 적용되며(dart-sass는 모듈 단위로 스코프를 나누고 `@media` 경계를 넘는 확장을 금지), 확장 대상과 확장자 양쪽에 조상 컴파운드가 있으면 첫 번째 접두 순서만 출력합니다(dart-sass는 두 순서를 모두 "위빙"). 공유하는 선행 접두는 병합됩니다(`.nav %p`를 `.nav > .c`로 확장 → `.nav > .c`).
- 내용 전체가 하나의 정적 숫자로 접히는 `calc()`는 dart-sass와 같은 방식으로 단순화됩니다. `calc(10px + 5px * 2)` → `20px`, `calc(9 / 21 * 100%)` → `42.8571428571%`이며 중첩된 `calc`/`min`/`max`/`clamp`도 포함합니다(`clamp`는 경계값에서 경계가 이기고, 단위 표기도 유지됩니다). 완전히 접히지 않는 것은 원문 텍스트를 유지합니다: `calc(100% - 20px)`, `var()`, 보간이 들어간 `calc(#{…})`, 단위 없는 값과 단위 있는 값의 덧셈이나 clamp, 앞뒤 공백이 없는 `+`/`-`(dart-sass가 오류를 내는 잘못된 CSS), NaN이 나오는 나눗셈이 그렇습니다. 브라우저가 함수와 문법의 지원 여부를 검사할 수 있도록 `@supports`와 CSS 가져오기의 `supports()` 조건에서 `calc()`, `min()`, `round()` 같은 CSS 계산식을 유지합니다. 명시적인 Sass 함수 호출은 계속 평가합니다. 리터럴 `calc()` 뒤의 슬래시(`font: calc(16px)/1.5`)는 다른 리터럴 슬래시와 마찬가지로 그대로 유지됩니다.
- at-규칙 서두와 값 안의 변수는 직접 치환됩니다(`@media (min-width: $bp)` 동작). 셀렉터와 속성 이름에는 `#{...}` 보간이 필요합니다(dart-sass와 동일).
- `local()`, `env()`, `calc()` 같은 CSS 함수와 이름이 같은 사용자 정의 Sass 함수가 스코프 안에 있으면 Sass 함수를 호출합니다.
- at-규칙 서두에서는 `(feature: value)` 안의 표현식을 평가합니다. `@media` 범위 조건에서는 연쇄 비교의 양쪽 경계값도 SassScript로 평가합니다. 비교 연산자와 쿼리 구조는 유지합니다.
- `@supports`와 CSS 가져오기의 `supports()` 조건에서 이름이 `--`로 시작하는 사용자 정의 속성을 검사할 때는 `$name`이나 `1 + 2` 같은 값 토큰을 원문으로 유지합니다. `#{...}`는 보간합니다.
- `@container style()`은 `$name`이나 `calc(1px + 2px)` 같은 CSS 조건 토큰을 그대로 유지합니다. Sass 변수나 표현식은 `#{...}`로 삽입합니다.
- 디스크립터 블록은 `@page` 안의 여백 규칙처럼 중첩된 at-규칙 전후의 선언과 주석을 소스 순서대로 유지합니다.
- 중첩된 `@media`의 조건은 `and`로 병합합니다. 쉼표 목록은 바깥쪽 조건부터 조합하며, 미디어 타입이 충돌하는 조합은 제외합니다. 미디어 타입은 대소문자를 구분하지 않으며 `all`은 모든 타입과 일치합니다. 일치하는 조합이 하나도 없으면 해당 블록의 CSS를 출력하지 않습니다. 최상위 조건에 `not`이나 `or`가 있거나 중간에 `@supports` 같은 다른 at-규칙이 있으면 중첩을 유지합니다. 병합된 안쪽 쿼리도 병합할 수 없었던 바깥 조건 안에 남습니다.
- `&` 치환은 텍스트 기반이라 `&__elem`은 결합 셀렉터를 검증하지 않고 이어 붙입니다.
- 셀렉터의 이스케이프된 공백과 16진수 이스케이프 뒤의 공백은 유지됩니다. 자손 결합자를 나타내는 별도의 공백도 CSS를 압축할 때 보존됩니다.
- `[data-label="] &"]`처럼 따옴표로 감싼 속성 셀렉터의 앰퍼샌드는 문자 그대로 유지합니다. 중첩 셀렉터에 이런 앰퍼샌드만 있으면 바깥 셀렉터가 평소와 같이 붙습니다.
- 커스텀 속성 값에서는 중괄호 블록 안에서도 `$var`를 원문으로 유지하고 `#{...}`를 보간합니다. 값의 앞뒤 공백은 제거합니다.
- 앞부분에 선언된 `@layer` 순서문과 CSS `@import` 문의 상대적인 순서를 유지합니다. `@LAYER theme {}`처럼 내용이 없는 블록도 레이어 순서를 지정합니다. 뒤늦게 나타난 최상위 CSS `@import` 문은 브라우저가 이를 읽을 수 있도록 첫 번째 차단 규칙 앞으로 옮깁니다.
- Tailwind의 `@apply`처럼 블록 없이 끝나는 at-rule은 선택자와 바깥 조건 안에 유지됩니다. Sass는 이 지시문을 다음 CSS 처리기로 넘깁니다.
- Sass `@import` 문 하나에 로컬 파셜과 CSS 가져오기를 함께 나열할 수 있습니다. 컴파일러는 파셜을 펼치고 CSS 가져오기를 각각 별도 문으로 출력하며, 쉼표로 구분된 미디어 쿼리는 그대로 유지합니다.
- Sass의 `@import "theme"`는 일반 파일보다 `theme.import.scss` 또는 `_theme.import.scss`를 먼저 찾습니다. `@use "theme"`와 `@forward "theme"`는 일반 파일을 사용합니다. 파일이 디렉터리 인덱스보다 우선하며, 경로 끝에 `/`를 붙이면 디렉터리 인덱스를 바로 찾습니다.
- 따옴표로 감싼 Sass 가져오기 및 모듈 URL의 CSS 이스케이프는 경로를 찾을 때 해석됩니다. 로컬 스타일시트 URL에는 경로가 필요합니다. 일반 CSS 가져오기는 URL의 원래 표기를 유지합니다.
- `@forward`로 서로 다른 모듈의 변수, 믹스인, 함수가 같은 이름으로 공개되면 이름 충돌 오류가 발생합니다. 하나의 정의는 여러 경로로 다시 공개할 수 있습니다. 네임스페이스로 재공개된 변수를 읽으면 원래 모듈의 현재 값을 가져옵니다.
- 같은 파일을 여러 번 `@import`하면 그때마다 CSS를 다시 내보냅니다(클래식 Sass 동작). `@use`는 한 번만 로드합니다.
- 자체적으로 `@forward`를 사용하는 모듈을 설정(`@use "lib" with (...)`)하는 것은 조용히 무시되는 대신 오류입니다.
- `@at-root (without: media)` 안에서도 `@supports` 같은 다른 조건은 적용됩니다. `@at-root` 쿼리로 스타일 규칙의 중첩을 벗어나도 `&`와 `#{&}`는 원래 셀렉터를 참조합니다.
- 출력에 비ASCII 내용이 있으면 맨 앞에 `@charset "UTF-8";`가 한 번 붙습니다. 소스에 쓴 `@charset` 선언은 제거됩니다(dart-sass 동작).
- 값은 텍스트로 치환됩니다: 짝이 맞지 않는 따옴표 문자가 들어 있는 변수를 보간하면 이후의 공백/따옴표 처리가 꼬일 수 있습니다. 따옴표 문자는 따옴표로 감싼 문자열 안에만 둡니다.
- 소문자 `.scss` 확장자만 Sass 소스로 취급합니다. 다른 대소문자 조합은 일반 정적 파일처럼 그대로 게시됩니다.

## 오류

컴파일 실패는 콘텐츠 오류로 분류되며(종료 코드 5), `path:line:column` 위치 정보가 함께 표시됩니다.

```
Error [HWARO_E_CONTENT]: Sass: static/css/_mixins.scss:7:12: undefined variable: "$primry"
```

`hwaro serve` 중에는 오류가 브라우저 오버레이에 표시됩니다. 모든 독립 SCSS 엔트리의 컴파일이 성공한 뒤 각 CSS 파일을 교체합니다.

## 다른 기능과의 상호작용

- **에셋 파이프라인** — 단독으로 컴파일된 엔트리는 안정적인(핑거프린트 없는) URL을 유지하고 `asset()`의 패스스루로 해석됩니다. 핑거프린트가 필요하면 번들에서 `.scss` 파일을 참조합니다.
- **자동 포함** — `[auto_includes]`는 설정된 디렉터리에서 게시할 수 있는 SCSS 엔트리의 컴파일 결과인 `.css` 파일을 링크합니다. 숨김 경로에 있는 엔트리도 포함합니다.
- **빌드 훅** — Tailwind/PostCSS나 완전한 dart-sass 프로젝트는 여전히 `[build] hooks.pre`로 실행하고, 컴파일된 출력을 Hwaro가 사용하게 하면 됩니다.
- **캐시** — Sass는 전체 빌드마다 다시 컴파일됩니다(증분 페이지 캐시에 참여하지 않습니다). 엔트리 `.scss`를 삭제하거나 이름을 바꾸면 이전에 컴파일된 `.css`는 다음 `--cache` 빌드에서 다른 출력과 마찬가지로 제거됩니다.
