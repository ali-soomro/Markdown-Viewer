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
    const end = address.search(/[?#]|$/), file = address.slice(0, end);
    // It cannot climb higher than it has parts, and no real path has as many parts as 1024.
    let depth = 1;
    for (let i = 0; i < file.length && depth < 1024; i++) if (file[i] === '/' || file[i] === '\\') depth++;
    let madeUp, url;
    do madeUp = 'made-up' + Math.random(); while (file.includes(madeUp));
    madeUp += '/';
    try {
      url = new URL(file, 'file:///' + madeUp.repeat(depth));
    } catch { return address; }
    if (url.protocol !== 'file:') return address;
    const parts = url.pathname.split(madeUp); // not the name of a server, which can be the made-up one in capitals
    const path = parts.length > 1 ? './' + '../'.repeat(depth - parts.length + 1) + parts.at(-1) : url.href;
    // With another "?v=2" WebKit loads the image again, and the part after "#" can choose a part of an SVG.
    return 'local-image:///?' + encodeURIComponent(path) + address.slice(end);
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
  // Mermaid draws one diagram after the other. They wait here and not there, so that outdated ones can be left out.
  let lastDrawing = Promise.resolve();
  function inTurn(draw) {
    const drawing = lastDrawing.then(draw);
    lastDrawing = drawing.catch(() => {});
    return drawing;
  }

  // Over all renders, because one can start before the last one is done. The ids have a capital letter, unlike those of
  // headings, because Mermaid looks for them in the whole page.
  let diagramCount = 0;
  async function renderMermaid(root) {
    if (!window.mermaid) return keepInPlace(null);
    if (!mermaidInitialized) ensureMermaid();
    const blocks = root.querySelectorAll('pre.mermaid-src');
    for (const block of blocks) {
      const src = block.textContent;
      const id = 'Mermaid-' + (++diagramCount) + '-' + Math.floor(performance.now());
      const container = document.createElement('div');
      container.className = 'mermaid';
      // Mermaid draws here and waits for all pictures in the diagram. Nobody sees it, so no key should lead to its links,
      // and pictures that only load when they are visible have to load at once.
      const drawing = document.createElement('div');
      drawing.className = 'diagram-drawing';
      drawing.inert = true;
      new MutationObserver(() => drawing.querySelectorAll('img[loading]').forEach(picture => { picture.loading = 'eager'; }))
        .observe(drawing, { childList: true, subtree: true });
      document.body.append(drawing);
      try {
        await (endlessDiagramsRefused ??= refuseEndlessDiagrams());
        const diagram = await inTurn(() => block.isConnected && window.mermaid.render(id, src, drawing));
        if (!diagram || !block.isConnected) return; // The document was rendered again, or there is a new page.
        container.innerHTML = diagram.svg;
      } catch (e) {
        // Mermaid can leave a graphic for measuring text or its element "cy" at the end of the page. It needs them only
        // within a single step, so another diagram does not miss them. The page itself has nothing but the document there.
        document.querySelectorAll('body > svg, body > #cy').forEach(element => element.remove());
        container.innerHTML = '<pre class="mermaid-error">Mermaid error: ' + escapeHtml(String(e && e.message || e)) + '</pre>';
      } finally {
        drawing.remove();
      }
      if (!block.isConnected) return; // the document was rendered again, and "reading" belongs to the new one
      if (reading?.y !== window.scrollY) keepInPlace(null); // the reader has scrolled
      if (reading?.block === block) reading.block = container;
      block.replaceWith(container);
      if (reading) scrollToReading();
    }
    keepInPlace(null);
  }

  let blockTexts = []; // what each block is compared by, before diagrams are drawn
  let itemTexts = new Map(); // the part of that for each list item
  // Until all diagrams are drawn: the block that stays and its distance from the top of the window, or else the share of the
  // page above the window, and the scroll position.
  let reading = null;
  function keepInPlace(newReading) {
    reading = newReading;
    // Newer versions of WebKit scroll by themselves to keep a text in place, which would look as if the reader had.
    document.documentElement.style.overflowAnchor = reading ? 'none' : '';
  }

  // Lists and tables can be long, so each item and each row is a block. Labels in diagrams can have them too.
  function currentBlocks() {
    const el = document.getElementById('content');
    return Array.from(el.querySelectorAll(':scope > :not(ul, ol, table), :is(li, tr):not(.mermaid *)'));
  }

  // The top and the end of the page stay the top and the end. Elsewhere, the first visible block that is also in the new
  // document stays where it is. Without one, the share of the page above the window stays the same.
  function preserveScroll(fn) {
    const y = window.scrollY;
    const max = endOfPage();
    const isAtTop = y <= 0, isAtEnd = !isAtTop && y >= max - 1;
    // While diagrams are drawn, their short source can leave the block above the window, and the window at an end of the
    // page, only for now.
    const isWaiting = reading?.block && reading.y === y && (reading.top < 0 || isAtEnd || max <= 0);
    const share = isAtTop ? 0 : isAtEnd ? 1 : y / max;
    const oldBlocks = currentBlocks(), oldTexts = blockTexts;
    const visible = oldBlocks.map((block, index) => ({ index, rect: placeOf(block) }))
      .filter(({ rect }) => !isAtTop && !isAtEnd && rect.bottom >= 1 && rect.top <= document.documentElement.clientHeight - 1);
    if (isWaiting) {
      visible.unshift({ index: oldBlocks.indexOf(reading.block), rect: { top: reading.top } });
    }
    fn();
    const newBlocks = currentBlocks();
    blockTexts = newBlocks.map(textToCompare);
    const newIndex = blockFinder(oldTexts, blockTexts);
    const kept = visible.find(({ index }) => newIndex(index) >= 0);
    keepInPlace(kept ? { block: newBlocks[newIndex(kept.index)], top: kept.rect.top } : { share });
    scrollToReading();
  }

  // An item ends where the first list in it begins, because the items of that are blocks too.
  function placeOf(block) {
    const { top, bottom } = block.getBoundingClientRect();
    const list = block.matches('li') && block.querySelector(':is(ul, ol):not(.mermaid *)');
    return { top, bottom: list ? list.getBoundingClientRect().top : bottom };
  }

  // Unlike the height of the window, this leaves out a scroll bar that is always shown.
  function endOfPage() {
    return document.documentElement.scrollHeight - document.documentElement.clientHeight;
  }

  // The HTML of a block, but without the number in the id of a repeated heading, which changes with the headings above it.
  // Only headings have ids. Lists and tables are no blocks, so each item tells the kind of its list, and the first one that
  // a list begins there.
  function textToCompare(block) {
    if (block.matches('li')) return [block.parentElement.tagName, !block.previousElementSibling, itemTexts.get(block)].join();
    const copy = block.cloneNode(true);
    for (const heading of [copy, ...copy.querySelectorAll('[id]')]) heading.removeAttribute('id');
    return copy.outerHTML;
  }

  // The parts of a list item without the lists directly in it, whose items are blocks too. This takes them from the parsed
  // Markdown, because the line breaks in the HTML depend on these lists.
  function itemText(tokens, start) {
    const level = tokens[start].level + 1;
    let text = '', isInList = false;
    for (let i = start + 1; tokens[i].level >= level; i++) {
      const token = tokens[i];
      if (token.level === level && /^(bullet|ordered)_list_/.test(token.type)) isInList = token.nesting > 0;
      else if (isInList) continue;
      else if (token.hidden) text += token.nesting < 0 ? '\0' : ''; // a paragraph without <p>, which a list can split
      else if (token.type === 'inline') {
        for (const part of token.children) text += part.type === 'softbreak' ? '\0' : md.renderer.renderInline([part], md.options, {});
      }
      else if (token.type === 'fence') { // without the colors, which would take time
        const language = md.utils.unescapeAll(token.info).trim().split(/\s/)[0];
        // HTML leaves out a line break at the start of the source of a diagram.
        if (language === 'mermaid') text += JSON.stringify([language, token.content.replace(/^\n/, '')]);
        else text += JSON.stringify([hljs.getLanguage(language) ? language : '', token.content]);
      }
      else if (token.type === 'html_block') continue; // only a line break after a footnote, see above
      else if (token.type === 'heading_open') text += '<' + token.tag + '>';
      else text += md.renderer.render([token], md.options, {});
    }
    return text;
  }

  // Finds the new index of an old block. The end of the document comes first, because all text after a block that is
  // unchanged from there on is the same too. Between two changes, only text that occurs once can be recognized.
  function blockFinder(old, now) {
    let start = 0, end = 0;
    while (start < old.length && old[start] === now[start]) start++;
    while (end < old.length && old[old.length - 1 - end] === now[now.length - 1 - end]) end++;
    const oldPlaces = placesOfUnique(old), newPlaces = placesOfUnique(now);
    return index => {
      if (index >= old.length - end) return index + now.length - old.length;
      if (index < start) return index;
      return oldPlaces.get(old[index]) >= 0 ? newPlaces.get(old[index]) : -1;
    };
  }

  function placesOfUnique(list) {
    const places = new Map();
    list.forEach((block, index) => places.set(block, places.has(block) ? -1 : index));
    return places;
  }

  function scrollToReading() {
    const { block, top, share } = reading;
    const y = block ? window.scrollY + block.getBoundingClientRect().top - top : share * endOfPage();
    window.scrollTo(window.scrollX, Math.round(y));
    reading.y = window.scrollY;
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
    keepInPlace(null);
    if (heading) heading.scrollIntoView(); else window.scrollTo(0, 0);
  }

  window.render = function (markdown) {
    const el = document.getElementById('content');
    preserveScroll(() => {
      const env = {}, tokens = md.parse(markdown || '', env);
      el.innerHTML = md.renderer.render(tokens, md.options, env);
      const items = el.querySelectorAll('li');
      itemTexts = new Map();
      tokens.forEach((token, i) => {
        if (token.type === 'list_item_open') itemTexts.set(items[itemTexts.size], itemText(tokens, i));
      });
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
