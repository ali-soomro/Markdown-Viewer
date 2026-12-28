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

  md.block.ruler.before('table', 'front_matter', showFrontMatter);

  // YAML at the very start of a file is shown as code. Markdown would make it a rule and a huge heading.
  // A file can also start with a rule, so the first line that is not empty or a YAML comment must look like "key: value".
  function showFrontMatter(state, startLine) {
    if (startLine > 0) return false;
    const found = /^---\n([^]*?)\n---(?:\n|$)/.exec(state.src);
    if (!found) return false;
    const lines = found[1].split('\n');
    const isBlank = line => /^[ \t]*$/.test(line);
    const first = lines.find(line => !isBlank(line) && !line.startsWith('#'));
    if (!first || !/^\p{L}/u.test(first) || !/:(?:[ \t]|$)/.test(first)) return false;
    if (isBlank(lines[0]) || isBlank(lines[lines.length - 1])) return false;
    if (lines.some(line => line.startsWith('...'))) return false; // also ends YAML, so the "---" below belongs to the text
    state.push('code_block', 'code', 0).content = found[1] + '\n'; // without colors, which can take long for long lines
    state.line = lines.length + 2;
    return true;
  }

  // Without a scheme only www. addresses and email addresses become links, as on GitHub. Linkify also finds
  // other domains, which would turn file names such as README.md or setup.py into web links.
  const findLinks = md.linkify.match.bind(md.linkify);
  md.linkify.match = text => findLinks(text).filter(link => link.schema.endsWith(':') || /^www\./i.test(link.text));

  // Footnotes are not supported, so "[^1]: Source" is shown as text. Markdown-it would make "[^1]" a link to "Source".
  const linkDefinition = md.block.ruler.__rules__.find(rule => rule.name === 'reference').fn; // there is no public getter
  md.block.ruler.at('reference', (state, startLine, endLine) => {
    const links = state.env.references;
    state.env.references = {};
    const found = linkDefinition(state, startLine, endLine);
    const [[label, link] = ['']] = Object.entries(state.env.references);
    state.env.references = links;
    const isFootnote = label.startsWith('^');
    if (link && !isFootnote) (state.env.references ??= {})[label] ??= link; // the first definition of a label counts
    if (isFootnote) {
      state.push('paragraph_open', 'p', 1);
      const text = state.push('inline', '', 0);
      text.content = state.getLines(startLine, state.line, state.blkIndent, false).trim();
      text.children = [];
      state.push('paragraph_close', 'p', -1);
      // Keeps it apart from the next text in a list without blank lines, which has no <p> tags.
      state.push('html_block', '', 0).content = '\n';
    }
    return found;
  });

  // Raw HTML stays off, so markdown-it shows comments as text. Hide the usual one at the end of a "#" heading, such
  // as "<!-- omit in toc -->". It must be the first in the heading, and nothing in it may belong to a link or code.
  md.core.ruler.before('inline', 'heading_comment', state => {
    state.tokens.forEach((heading, i) => {
      if (heading.type !== 'heading_open' || !heading.markup.startsWith('#')) return;
      const text = state.tokens[i + 1];
      const comment = text.content.indexOf('<!--');
      const isSpace = character => character === ' ' || character === '\t';
      if (comment < 0 || comment > 0 && !isSpace(text.content[comment - 1])) return;
      if (!/^<!--[^<>`\\[\]()]*-->$/.test(text.content.slice(comment))) return;
      let end = comment;
      while (isSpace(text.content[end - 1])) end--;
      text.content = text.content.slice(0, end);
    });
  });

  // The app reads local images for the page, see LocalImages.swift. It gets addresses that start at the document's folder,
  // because styles in a diagram can read what is in the page, and should not learn where that is. So WebKit works them out
  // for made-up folders with a name that is not in the address, and this counts how many of them are left.
  function localImage(address) {
    if (/^(?!file:)[a-z][a-z0-9+.-]*:/i.test(address)) return address; // It can hold a whole picture.
    // It cannot climb higher than it has parts, and no real path has as many parts as 1024.
    let depth = 1;
    for (let i = 0; i < address.length && depth < 1024 && address[i] !== '?' && address[i] !== '#'; i++) {
      if (address[i] === '/' || address[i] === '\\') depth++;
    }
    let madeUp, url;
    do madeUp = 'made-up' + Math.random(); while (address.includes(madeUp));
    madeUp += '/';
    try {
      url = new URL(address, 'file:///' + madeUp.repeat(depth));
    } catch { return address; }
    if (url.protocol !== 'file:') return address;
    const { search, hash } = url;
    url.search = url.hash = '';
    const parts = url.pathname.split(madeUp); // not the name of a server, which can be the made-up one in capitals
    const path = parts.length > 1 ? './' + '../'.repeat(depth - parts.length + 1) + parts.at(-1) : url.href;
    // With another "?v=2" WebKit loads the image again, and the part after "#" can choose a part of an SVG.
    return 'local-image:///?' + encodeURIComponent(path) + search + hash;
  }

  const imageElement = md.renderer.rules.image;
  md.renderer.rules.image = function (tokens, index) {
    tokens[index].attrSet('src', localImage(tokens[index].attrGet('src')));
    return imageElement.apply(this, arguments);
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

  // Two kinds of diagram send Mermaid into an endless loop, which freezes the page for good and which no timeout can
  // interrupt. So change Mermaid's own data objects, which all diagrams of a type share, to refuse these diagrams.
  async function refuseEndlessDiagrams() {
    refuseEndlessGantt((await window.mermaid.mermaidAPI.getDiagramFromText('gantt')).db);
    refuseEndlessChart((await window.mermaid.mermaidAPI.getDiagramFromText('xychart-beta')).db);
  }

  // A task gets a day longer for every excluded day in it, which never ends if no working day follows. Mermaid looks
  // up each day in the list of included days, and if it is not there, up to three times in the list of excluded days:
  // as a weekend, as a weekday and as a date. Both lists are new for each chart, so they can count the excluded days.
  const MOST_EXCLUDED_DAYS = 40000; // in a row, over 100 years
  function refuseEndlessGantt(gantt) {
    const { getTasks, getIncludes, getExcludes } = gantt;
    gantt.getTasks = () => {
      const includes = getIncludes(), excludes = getExcludes();
      let excludedDays = 0, lookups = 0;
      includes.includes = function (day) {
        const isIncluded = Array.prototype.includes.call(this, day);
        // The days before this one were all excluded. This one is counted too, until a lookup shows that it is not.
        if (excludedDays > MOST_EXCLUDED_DAYS) throw new Error('The days this chart excludes leave no working day for a task.');
        excludedDays = isIncluded ? 0 : excludedDays + 1;
        lookups = 0;
        return isIncluded;
      };
      excludes.includes = function (day) {
        const isExcluded = Array.prototype.includes.call(this, day);
        if (++lookups === 3 && !isExcluded) excludedDays = 0;
        return isExcluded;
      };
      try {
        return getTasks();
      } finally { // Mermaid uses the lists again to draw the excluded days, which always ends.
        delete includes.includes;
        delete excludes.includes;
      }
    };
  }

  // Mermaid spreads the values of a plot evenly over a numeric x-axis, which never ends if a step is too small to
  // change the position. So go through the same steps first. Without an x-axis, the first plot sets the range.
  function refuseEndlessChart(chart) {
    const { clear, setXAxisRangeData, setXAxisBand, setLineData, setBarData } = chart;
    let range = null; // empty for an x-axis with categories
    const checked = setData => (title, values) => {
      const [min, max] = range ??= [1, values.length];
      const step = (max - min) / (values.length - 1);
      for (let x = min; x <= max; x += step) {
        if (x + step === x) throw new Error('The values of this chart cannot be spread over the range of its x-axis.');
      }
      setData(title, values);
    };
    chart.clear = () => { range = null; clear(); };
    chart.setXAxisRangeData = (min, max) => { range = [min, max]; setXAxisRangeData(min, max); };
    chart.setXAxisBand = categories => { range = []; setXAxisBand(categories); };
    chart.setLineData = checked(setLineData);
    chart.setBarData = checked(setBarData);
  }

  let endlessDiagramsRefused = null;
  let diagramCount = 0; // over all renders, because one can start before the last one is done
  async function renderMermaid(root) {
    if (!window.mermaid) return;
    if (!mermaidInitialized) ensureMermaid();
    const blocks = root.querySelectorAll('pre.mermaid-src');
    for (const block of blocks) {
      const src = block.textContent;
      const id = 'mermaid-' + (++diagramCount) + '-' + Math.floor(performance.now());
      const container = document.createElement('div');
      container.className = 'mermaid';
      try {
        await (endlessDiagramsRefused ??= refuseEndlessDiagrams());
        const { svg } = await window.mermaid.render(id, src);
        container.innerHTML = svg;
      } catch (e) {
        // Mermaid leaves the element it was drawing in, and maybe a graphic for measuring text or its element "cy", at
        // the end of the page. It may already draw the next diagram there, but in another element, and it needs the
        // other two only within a single step. The page itself has nothing but the document in its body.
        document.querySelectorAll('body > #d' + id + ', body > svg, body > #cy').forEach(element => element.remove());
        container.innerHTML = '<pre class="mermaid-error">Mermaid error: ' + escapeHtml(String(e && e.message || e)) + '</pre>';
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

  // Rendering needs the element for the document, which comes after the scripts.
  document.addEventListener('DOMContentLoaded', () => window.webkit?.messageHandlers?.ready?.postMessage('ready'));
})();
