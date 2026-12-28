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

  // Raw HTML stays off, so markdown-it shows comments as text. This hides everything from "<!--" to the next "-->" in
  // the same paragraph, heading or table cell. It comes before addresses in angle brackets, which can look alike.
  md.inline.ruler.before('autolink', 'comment', (state, silent) => {
    if (!state.src.startsWith('<!--', state.pos)) return false;
    // Looking for the end only once keeps text with many unfinished comments fast.
    if (state.lastCommentEnd === undefined) state.lastCommentEnd = state.src.lastIndexOf('-->');
    if (state.lastCommentEnd < state.pos + 2) return false; // "<!-->" is a complete comment
    if (!silent) state.push('html_inline', '', 0); // empty, but keeps the text around it from becoming one web address
    state.pos = state.src.indexOf('-->', state.pos + 2) + 3;
    return true;
  });

  // On GitHub, "<" always ends an address that is not in angle brackets. Here at least "<!--" does.
  const addressAtStart = md.linkify.matchAtStart.bind(md.linkify);
  md.linkify.matchAtStart = text => {
    const address = addressAtStart(text);
    const end = address ? address.raw.indexOf('<!--') : -1;
    return end < 0 ? address : addressAtStart(text.slice(0, end));
  };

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

  function preserveScroll(fn) {
    const y = window.scrollY;
    const max = document.documentElement.scrollHeight - window.innerHeight;
    const ratio = max > 0 ? y / max : 0;
    fn();
    requestAnimationFrame(() => {
      const newMax = document.documentElement.scrollHeight - window.innerHeight;
      window.scrollTo(0, Math.round(ratio * newMax));
    });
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
