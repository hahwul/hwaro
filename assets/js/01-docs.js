/* =============================================================================
   Hwaro Documentation - Interactive Features
   ============================================================================= */

(function() {
  var ko = document.documentElement.lang === 'ko';

  // SVG icons
  var linkIcon = '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M4.715 6.542 3.343 7.914a3 3 0 1 0 4.243 4.243l1.828-1.829A3 3 0 0 0 8.586 5.5L8 6.086a1.002 1.002 0 0 0-.154.199 2 2 0 0 1 .861 3.337L6.88 11.45a2 2 0 1 1-2.83-2.83l.793-.792a4.018 4.018 0 0 1-.128-1.287z"/><path d="M6.586 4.672A3 3 0 0 0 7.414 9.5l.775-.776a2 2 0 0 1-.896-3.346L9.12 3.55a2 2 0 1 1 2.83 2.83l-.793.792c.112.42.155.855.128 1.287l1.372-1.372a3 3 0 1 0-4.243-4.243L6.586 4.672z"/></svg>';
  var checkIcon = '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M13.854 3.646a.5.5 0 0 1 0 .708l-7 7a.5.5 0 0 1-.708 0l-3.5-3.5a.5.5 0 1 1 .708-.708L6.5 10.293l6.646-6.647a.5.5 0 0 1 .708 0z"/></svg>';
  var copyIcon = '<svg xmlns="http://www.w3.org/2000/svg" width="14" height="14" viewBox="0 0 16 16" fill="currentColor"><path d="M4 2a2 2 0 0 1 2-2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V2zm2-1a1 1 0 0 0-1 1v8a1 1 0 0 0 1 1h8a1 1 0 0 0 1-1V2a1 1 0 0 0-1-1H6zM2 5a1 1 0 0 0-1 1v8a1 1 0 0 0 1 1h8a1 1 0 0 0 1-1v-1h1v1a2 2 0 0 1-2 2H2a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h1v1H2z"/></svg>';

  // Theme switcher: dark is the default scheme; "light" pins the light side
  // of every light-dark() token via data-theme on <html>. The pre-paint
  // script in header.html applies the stored choice before first render.
  function initThemeToggle() {
    var btn = document.querySelector('.theme-toggle');
    if (!btn) return;
    var html = document.documentElement;

    function apply(mode) {
      if (mode === 'light') {
        html.setAttribute('data-theme', 'light');
      } else {
        html.removeAttribute('data-theme');
      }
      btn.setAttribute('data-mode', mode);
      btn.setAttribute('aria-label', mode === 'light'
        ? (ko ? '다크 테마로 전환' : 'Switch to dark theme')
        : (ko ? '라이트 테마로 전환' : 'Switch to light theme'));
    }

    apply(html.getAttribute('data-theme') === 'light' ? 'light' : 'dark');

    btn.addEventListener('click', function() {
      var mode = btn.getAttribute('data-mode') === 'light' ? 'dark' : 'light';
      apply(mode);
      try { localStorage.setItem('hwaro-docs-theme', mode); } catch (e) {}
    });
  }

  // Add anchor links to headings
  function addHeadingAnchors() {
    var headings = document.querySelectorAll('.docs-main h1[id], .docs-main h2[id], .docs-main h3[id], .docs-main h4[id], .docs-main h5[id], .docs-main h6[id]');

    headings.forEach(function(heading) {
      var anchor = document.createElement('a');
      anchor.className = 'heading-anchor';
      anchor.href = '#' + heading.id;
      anchor.innerHTML = linkIcon;
      anchor.setAttribute('aria-label', ko ? '이 절의 링크 복사' : 'Copy link to this section');
      anchor.setAttribute('title', anchor.getAttribute('aria-label'));

      anchor.addEventListener('click', function(e) {
        e.preventDefault();
        var url = window.location.origin + window.location.pathname + '#' + heading.id;

        if (!navigator.clipboard) {
          window.location.hash = heading.id;
          return;
        }
        navigator.clipboard.writeText(url).then(function() {
          anchor.classList.add('copied');
          anchor.innerHTML = checkIcon;

          setTimeout(function() {
            anchor.classList.remove('copied');
            anchor.innerHTML = linkIcon;
          }, 2000);
        }).catch(function() {
          // Fallback: just navigate to the anchor
          window.location.hash = heading.id;
        });
      });

      heading.appendChild(anchor);
    });
  }

  // Wrap code blocks and add copy buttons
  function addCodeCopyButtons() {
    var codeBlocks = document.querySelectorAll('.docs-main pre');

    codeBlocks.forEach(function(pre) {
      // Skip if already wrapped, and skip mermaid sources
      if (pre.parentNode.classList.contains('code-wrapper')) return;
      if (pre.classList.contains('mermaid')) return;

      // Create wrapper
      var wrapper = document.createElement('div');
      wrapper.className = 'code-wrapper';
      pre.parentNode.insertBefore(wrapper, pre);
      wrapper.appendChild(pre);

      var bar = document.createElement('div');
      bar.className = 'code-actions';
      var code = pre.querySelector('code') || pre;
      var language = code.className.match(/\blanguage-([\w+-]+)/);
      var filename = wrapper.previousElementSibling;
      if (!filename || !filename.matches('.code-filename')) filename = null;
      var command = !filename && language && /^(bash|sh|shell|zsh|powershell)$/.test(language[1]) &&
        !code.textContent.trim().includes('\n');
      if (command) {
        wrapper.classList.add('code-command');
      } else {
        if (filename) bar.appendChild(filename);
        else if (language) bar.textContent = language[1];

        var wrap = document.createElement('button');
        wrap.type = 'button';
        wrap.textContent = ko ? '줄바꿈' : 'Wrap';
        wrap.setAttribute('aria-pressed', 'false');
        wrap.addEventListener('click', function() {
          wrap.setAttribute('aria-pressed', String(pre.classList.toggle('is-wrapped')));
        });
        bar.appendChild(wrap);
      }

      var btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'code-copy-btn';
      btn.setAttribute('aria-live', 'polite');
      var reset;
      function resetLabel() {
        btn.classList.remove('copied');
        btn.title = ko ? '코드 복사' : 'Copy code';
        btn.innerHTML = copyIcon + '<span>' + (ko ? '복사' : 'Copy') + '</span>';
      }
      resetLabel();
      btn.addEventListener('click', async function() {
        clearTimeout(reset);
        try {
          await navigator.clipboard.writeText(code.textContent);
          btn.classList.add('copied');
          btn.title = ko ? '복사 완료' : 'Copied';
          btn.innerHTML = checkIcon + '<span>' + btn.title + '</span>';
        } catch (err) {
          btn.textContent = ko ? '복사 실패' : 'Copy failed';
        }
        reset = setTimeout(resetLabel, 2000);
      });
      bar.appendChild(btn);
      wrapper.prepend(bar);
    });
  }

  // Keep horizontal scrolling local. Only hint at content still off screen.
  function initOverflow() {
    var frames = document.querySelectorAll('.code-wrapper pre, .table-scroll');
    function update(frame) {
      var more = frame.scrollWidth > frame.clientWidth + 1;
      frame.classList.toggle('more-right', more && frame.scrollLeft + frame.clientWidth < frame.scrollWidth - 1);
      if (frame.tagName === 'PRE') {
        var wrap = frame.parentNode.querySelector('[aria-pressed]');
        if (wrap) wrap.hidden = !more && !frame.classList.contains('is-wrapped');
      }
    }
    var observer = new ResizeObserver(function(entries) {
      entries.forEach(function(entry) { update(entry.target); });
    });
    frames.forEach(function(frame) {
      var headers = frame.querySelectorAll('thead th');
      if (headers.length === 2 && /^(Description|설명)$/i.test(headers[1].textContent.trim())) {
        frame.classList.add('reference-table');
      }
      if (headers.length === 3 && /^(Key|키)$/i.test(headers[0].textContent.trim()) &&
          /^(Type|타입)$/i.test(headers[1].textContent.trim()) &&
          /^(Description|설명)$/i.test(headers[2].textContent.trim())) {
        frame.classList.add('option-table');
      }
      observer.observe(frame);
      frame.addEventListener('scroll', function() { update(frame); });
    });
    document.fonts.ready.then(function() { frames.forEach(update); });
  }

  // Reuse the rendered TOC, including its anchors, across breakpoints.
  function initTocScrollSpy() {
    var toc = document.querySelector('.docs-toc');
    if (!toc || !toc.querySelector('a')) return;
    var main = document.querySelector('.docs-main');
    var directory = toc.classList.contains('feature-index');
    var compact = matchMedia('(max-width: 1180px)');
    var menu = document.createElement('details');
    menu.className = 'toc-menu';
    var summary = document.createElement('summary');
    var label = toc.querySelector('.toc-title').textContent;
    var current = document.createElement('span');
    summary.append(label, current);
    menu.appendChild(summary);

    var headings = [];
    toc.querySelectorAll('a').forEach(function(link) {
      var el = document.getElementById(link.getAttribute('href').slice(1));
      if (el) headings.push({ el: el, link: link });
    });
    if (!headings.length) return;
    var observer;
    var readingLine;
    var active;
    function reveal() {
      if (!active || (compact.matches && !menu.open)) return;
      var box = toc.getBoundingClientRect();
      var row = active.link.getBoundingClientRect();
      if (row.top < box.top || row.bottom > box.bottom) {
        toc.scrollTop += row.top - box.top - box.height / 2;
      }
    }
    function update() {
      var next = headings[0];
      for (var i = 0; i < headings.length; i++) {
        if (headings[i].el.getBoundingClientRect().top > readingLine) break;
        next = headings[i];
      }
      if (next === active) return;
      if (active) {
        active.link.classList.remove('active');
        active.link.removeAttribute('aria-current');
      }
      active = next;
      current.textContent = active ? active.link.textContent : '';
      if (active) {
        active.link.classList.add('active');
        active.link.setAttribute('aria-current', 'location');
        reveal();
      }
    }
    function layout() {
      menu.open = false;
      if (directory && compact.matches) {
        main.querySelector('h1 + p').after(toc);
      } else if (compact.matches && !main.classList.contains('start-guide')) {
        var intro = main.querySelector('h1 + p') || main.querySelector('h1');
        intro.after(menu);
        menu.appendChild(toc);
      } else {
        main.after(toc);
        menu.remove();
      }
      readingLine = compact.matches ? 145 : 110;
      if (observer) observer.disconnect();
      observer = new IntersectionObserver(update, {
        rootMargin: '-' + readingLine + 'px 0px 0px 0px', threshold: [0, 1]
      });
      headings.forEach(function(h) { observer.observe(h.el); });
      update();
      reveal();
    }
    menu.addEventListener('toggle', reveal);
    menu.addEventListener('keydown', function(e) {
      if (e.key === 'Escape') {
        menu.open = false;
        summary.focus();
      }
    });
    document.addEventListener('click', function(e) {
      if (!menu.contains(e.target)) menu.open = false;
    });
    toc.addEventListener('click', function(e) {
      var link = e.target.closest('a');
      if (!link || !menu.open || e.metaKey || e.ctrlKey || e.shiftKey) return;
      menu.open = false;
      var target = document.getElementById(link.getAttribute('href').slice(1));
      if (target) {
        target.tabIndex = -1;
        target.focus({ preventScroll: true });
      }
    });
    compact.addEventListener('change', layout);
    layout();
    // Anchor jumps can skip every observed heading in a single frame.
    window.addEventListener('scrollend', update);
    window.addEventListener('resize', update);
  }

  // A native modal keeps the background inert and restores trigger focus.
  function initMobileMenu() {
    var btn = document.querySelector('.mobile-menu-btn');
    var sidebar = document.querySelector('.docs-sidebar');
    if (!btn || !sidebar) return;
    var drawer = document.createElement('dialog');
    drawer.className = 'sidebar-drawer';
    drawer.setAttribute('aria-label', ko ? '문서 탐색' : 'Documentation navigation');
    sidebar.before(drawer);
    btn.addEventListener('click', function() {
      drawer.appendChild(sidebar);
      drawer.showModal();
      btn.setAttribute('aria-expanded', 'true');
    });
    drawer.addEventListener('close', function() {
      if (drawer.open) return;
      drawer.after(sidebar);
      btn.setAttribute('aria-expanded', 'false');
    });
    drawer.addEventListener('click', function(e) {
      if (e.target === drawer || e.target.closest('a, .sidebar-close')) drawer.close();
    });
    matchMedia('(max-width: 768px)').addEventListener('change', function() {
      drawer.close();
    });
  }

  // Language switcher: close the <details> dropdown on outside click / Escape
  function initLangSwitch() {
    var switches = document.querySelectorAll('.lang-switch');
    if (switches.length === 0) return;

    function closeAll(except) {
      switches.forEach(function(el) {
        if (el !== except) el.removeAttribute('open');
      });
    }

    document.addEventListener('click', function(e) {
      closeAll(e.target.closest('.lang-switch'));
    });
    document.addEventListener('keydown', function(e) {
      if (e.key === 'Escape') closeAll(null);
    });
  }

  function init() {
    initThemeToggle();
    addHeadingAnchors();
    addCodeCopyButtons();
    initOverflow();
    initTocScrollSpy();
    initMobileMenu();
    initLangSwitch();
  }

  // Initialize on DOM ready
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
