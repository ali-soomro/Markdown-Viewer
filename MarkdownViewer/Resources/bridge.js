(function () {
  const md = window.markdownit({
    html: false,
    linkify: true,
    typographer: false,
    breaks: false,
    highlight: function (str, lang) {
      if (lang === 'mermaid') {
        return '<pre class="mermaid-src">' + escapeHtml(str) + '</pre>';
      }
      if (lang && hljs.getLanguage(lang)) {
        try {
          return '<pre><code class="hljs language-' + lang + '">' +
            hljs.highlight(str, { language: lang, ignoreIllegals: true }).value +
            '</code></pre>';
        } catch (_) {}
      }
      return '<pre><code class="hljs">' + escapeHtml(str) + '</code></pre>';
    }
  });

  md.use(window.markdownitTaskLists, { enabled: false, label: true }); // read-only, like the viewer
  if (window.markdownItAnchor) md.use(window.markdownItAnchor.default || window.markdownItAnchor, { slugify: headingId });

  // The same as GitHub's, so that links in a table of contents find their heading. One character is lowercased at a
  // time, because GitHub does not use the special form of sigma at the end of a word.
  function headingId(title) {
    return Array.from(title, character => character.toLowerCase()).join('')
      .replace(/[^\p{Alphabetic}\p{M}\p{Nd}\p{Pc}\p{Join_Control}\- ]/gu, '').replace(/ /g, '-');
  }

  // Without a scheme only www. addresses and email addresses become links, as on GitHub. Linkify also finds
  // other domains, which would turn file names such as README.md or setup.py into web links.
  const findLinks = md.linkify.match.bind(md.linkify);
  md.linkify.match = text => findLinks(text).filter(link => link.schema.endsWith(':') || /^www\./i.test(link.text));

  function escapeHtml(s) {
    return s.replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  }

  function currentMermaidTheme() {
    return window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'default';
  }

  let mermaidInitialized = false;
  function ensureMermaid() {
    if (!window.mermaid) return;
    window.mermaid.initialize({ startOnLoad: false, theme: currentMermaidTheme(), securityLevel: 'strict' });
    mermaidInitialized = true;
  }

  async function renderMermaid(root) {
    if (!window.mermaid) return;
    if (!mermaidInitialized) ensureMermaid();
    const blocks = root.querySelectorAll('pre.mermaid-src');
    let i = 0;
    for (const block of blocks) {
      const src = block.textContent;
      const id = 'mermaid-' + (++i) + '-' + Math.floor(performance.now());
      const container = document.createElement('div');
      container.className = 'mermaid';
      try {
        const { svg } = await window.mermaid.render(id, src);
        container.innerHTML = svg;
      } catch (e) {
        container.innerHTML = '<pre style="color:#b00">Mermaid error: ' + escapeHtml(String(e && e.message || e)) + '</pre>';
      }
      block.replaceWith(container);
    }
  }

  let pendingRestore = 0;
  function preserveScroll(fn) {
    const y = window.scrollY;
    const max = document.documentElement.scrollHeight - window.innerHeight;
    const ratio = max > 0 ? y / max : 0;
    fn();
    cancelAnimationFrame(pendingRestore);
    pendingRestore = requestAnimationFrame(() => {
      const newMax = document.documentElement.scrollHeight - window.innerHeight;
      window.scrollTo(0, Math.round(ratio * newMax));
    });
  }

  // The page has the address of the document's folder, so WebKit would follow a link such as "#setup" to that folder.
  document.addEventListener('click', event => {
    const link = event.target.closest('a[href^="#"]:not(.mermaid *)');
    // While Mermaid draws, the diagram is outside the document.
    if (!link || !document.getElementById('content').contains(link)) return;
    event.preventDefault();
    scrollToHeading(md.utils.lib.mdurl.decode(link.getAttribute('href').slice(1)));
  });

  // Looks only at the document's own headings, because the element around them and the parts of diagrams have ids too.
  function scrollToHeading(id) {
    const el = document.getElementById('content');
    const headings = el.querySelectorAll(':is(h1, h2, h3, h4, h5, h6):not(.mermaid *)');
    // A heading without letters or digits has an empty id, but "#" always means the top.
    const heading = Array.from(headings).find(h => h.id !== '' && h.id === id);
    const isTop = id === '' || id.toLowerCase() === 'top';
    if (!heading && !isTop) return;
    cancelAnimationFrame(pendingRestore);
    if (heading) heading.scrollIntoView(); else window.scrollTo(0, 0);
  }

  window.render = function (markdown) {
    const el = document.getElementById('content');
    preserveScroll(() => {
      el.innerHTML = md.render(markdown || '');
    });
    renderMermaid(el);
  };

  window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
    mermaidInitialized = false;
    if (window.__lastMarkdown != null) window.render(window.__lastMarkdown);
  });

  const _origRender = window.render;
  window.render = function (markdown) {
    window.__lastMarkdown = markdown;
    _origRender(markdown);
  };

  window.webkit?.messageHandlers?.ready?.postMessage('ready');
})();
