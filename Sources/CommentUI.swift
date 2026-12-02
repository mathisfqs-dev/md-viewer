// In-page UI for commenting on a selection: popover, highlights and the bottom comment panel.
// The comment list itself lives in DocumentWindowController; the page only displays it
// (`mdv.setComments`) and reports user actions through `webkit.messageHandlers.mdv`.

let commentScript = #"""
(() => {
  if (window.mdv) return;
  const ensureStyles = () => {
    if (document.getElementById('mdv-comment-styles')) return;
    const style = document.createElement('style');
    style.id = 'mdv-comment-styles';
    style.textContent = window.__mdvCommentStyles || '';
    (document.head || document.documentElement).append(style);
  };
  ensureStyles();

  const content = document.getElementById('content') || document.body;
  const isHTML = content === document.body;
  const post = (message) => window.webkit.messageHandlers.mdv.postMessage(message);
  const BLOCKS = 'p,h1,h2,h3,h4,h5,h6,pre,hr,li,tr';
  let mouse = null, pending = null, pop = null, comments = [], toastTimer = null, curFile = '';
  const baseName = (f) => (f || '').split('/').pop();
  const mine = (c) => c.file === curFile;

  const el = (tag, cls, text) => {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  };
  const clip = (s, n) => {
    s = s.replace(/\s+/g, ' ').trim();
    return s.length > n ? s.slice(0, n - 1) + '…' : s;
  };
  const isMdvUI = (node) => {
    const e = node && (node.nodeType === 1 ? node : node.parentElement);
    return !!(e && e.closest('.mdv-pop, .mdv-panel, .mdv-toast, .mdv-find, .mdv-back'));
  };

  // Source line range of a block; a list item excludes its nested list unless `inner` is inside it.
  function rangeOf(block, inner) {
    let [a, b] = block.dataset.src.split('-').map(Number);
    if (block.tagName === 'LI') {
      const sub = block.querySelector(':scope > ul, :scope > ol');
      if (sub && !(inner && sub.contains(inner))) b = Math.max(a, Number(sub.dataset.src.split('-')[0]) - 1);
    }
    return [a, b];
  }

  function blockFor(node) {
    const start = node.nodeType === 1 ? node : node.parentElement;
    const block = start && start.closest('[data-src]');
    return block && content.contains(block) ? block : null;
  }

  // Concise CSS selector path for an element in a pure HTML document.
  function selectorFor(node) {
    let cur = node.nodeType === 1 ? node : node.parentElement;
    if (!cur || !content.contains(cur) || isMdvUI(cur)) return null;

    const esc = (s) => (window.CSS && CSS.escape) ? CSS.escape(s) : s.replace(/([^a-zA-Z0-9_-])/g, '\\$1');
    const step = (e) => {
      const tag = e.tagName.toLowerCase();
      if (e.id) return `${tag}#${esc(e.id)}`;
      const classes = [...e.classList].filter(c => !c.startsWith('mdv-'));
      let s = tag + (classes.length ? '.' + classes.slice(0, 3).map(esc).join('.') : '');
      const parent = e.parentElement;
      if (parent) {
        const same = [...parent.children].filter(ch => {
          if (ch.tagName !== e.tagName) return false;
          if (!classes.length) return true;
          return classes.every(c => ch.classList.contains(c));
        });
        if (same.length > 1) {
          const idx = [...parent.children].indexOf(e) + 1;
          s += `:nth-child(${idx})`;
        }
      }
      return s;
    };

    const parts = [];
    let el = cur;
    while (el && el !== document.body && el !== document.documentElement && parts.length < 4) {
      parts.unshift(step(el));
      if (el.id) break;
      const hasClass = [...el.classList].some(c => !c.startsWith('mdv-'));
      if (parts.length >= 2 && hasClass) {
        const candidate = parts.join(' > ');
        try {
          if (document.querySelectorAll(candidate).length === 1) break;
        } catch {}
      }
      el = el.parentElement;
    }
    return parts.join(' > ') || cur.tagName.toLowerCase();
  }

  function commonElement(firstNode, lastNode) {
    let a = firstNode.nodeType === 1 ? firstNode : firstNode.parentElement;
    const b = lastNode.nodeType === 1 ? lastNode : lastNode.parentElement;
    while (a && a !== document.body && !a.contains(b)) a = a.parentElement;
    return a || (firstNode.nodeType === 1 ? firstNode : firstNode.parentElement);
  }

  // Non-empty text nodes actually covered by the range (ignores a trailing "offset 0" end,
  // which is what triple-click selection produces).
  function textNodesIn(range) {
    const root = range.commonAncestorContainer;
    if (root.nodeType === 3) return isMdvUI(root) ? [] : [root];
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    const out = [];
    while (walker.nextNode()) {
      const t = walker.currentNode;
      if (!t.data.trim() || isMdvUI(t) || !range.intersectsNode(t)) continue;
      if (t === range.endContainer && range.endOffset === 0) continue;
      if (t === range.startContainer && range.startOffset >= t.data.length) continue;
      out.push(t);
    }
    return out;
  }

  function begin(atMouse) {
    const sel = getSelection();
    if (!sel.rangeCount || sel.isCollapsed) return;
    const range = sel.getRangeAt(0);
    if (!content.contains(range.commonAncestorContainer) || isMdvUI(range.commonAncestorContainer)) return;
    const nodes = textNodesIn(range);
    const text = sel.toString().trim();
    if (!nodes.length || !text) return;

    const first = blockFor(nodes[0]), last = blockFor(nodes[nodes.length - 1]);
    if (first && last) {
      const [start] = rangeOf(first, nodes[0]);
      const [, end] = rangeOf(last, nodes[nodes.length - 1]);
      close();
      pending = { start, end: Math.max(start, end), selector: '', text, file: curFile };
    } else if (isHTML) {
      const target = commonElement(nodes[0], nodes[nodes.length - 1]);
      const selector = target && selectorFor(target);
      if (!selector) return;
      close();
      pending = { start: 0, end: 0, selector, text, file: curFile };
    } else {
      return;
    }

    if (window.CSS && CSS.highlights) CSS.highlights.set('mdv-pending', new Highlight(range.cloneRange()));
    const rect = range.getBoundingClientRect();
    open(atMouse && mouse ? mouse : { x: rect.left, y: rect.bottom }, text);
  }

  function open(at, text) {
    pop = el('div', 'mdv-pop');
    const input = el('textarea');
    input.rows = 3;
    input.placeholder = 'What should change here?';
    pop.append(el('div', 'mdv-for', '📄 ' + baseName(curFile)), el('div', 'mdv-quote', clip(text, 160)), input,
               el('div', 'mdv-hint', '↵ add  ·  ⇧↵ new line  ·  esc cancel'));
    document.body.append(pop);

    const w = pop.offsetWidth, h = pop.offsetHeight;
    const x = Math.min(Math.max(8, at.x), innerWidth - w - 8);
    let y = at.y + 8;
    if (y + h > innerHeight - 8) y = Math.max(8, at.y - h - 8);
    pop.style.left = x + 'px';
    pop.style.top = y + 'px';

    input.addEventListener('keydown', e => {
      // The box steals focus from the selection, so ⌘C in an empty box copies the selected text.
      if (e.metaKey && e.key === 'c' && !input.value) {
        e.preventDefault();
        post({ type: 'copyText', text: pending.text });
        close();
      } else if (e.key === 'Escape') {
        e.preventDefault();
        close();
      } else if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) {
        e.preventDefault();
        const note = input.value.trim();
        if (note) post({ type: 'add', ...pending, note });
        close();
        getSelection().removeAllRanges();
      }
    });
    input.focus();
  }

  function close() {
    if (pop) pop.remove();
    pop = null;
    pending = null;
    if (window.CSS && CSS.highlights) CSS.highlights.delete('mdv-pending');
  }

  document.addEventListener('contextmenu', e => { mouse = { x: e.clientX, y: e.clientY }; }, true);
  document.addEventListener('mousedown', e => { if (pop && !pop.contains(e.target)) close(); }, true);
  // Finishing a mouse selection in the document opens the comment box at the pointer.
  content.addEventListener('mouseup', e => {
    if (e.button !== 0 || isMdvUI(e.target)) return;
    const at = { x: e.clientX, y: e.clientY };
    setTimeout(() => {
      if (pop || getSelection().isCollapsed) return;
      mouse = at;
      begin(true);
    }, 0);
  });

  // Bottom panel

  // The head and note box are built once so typing in the note survives re-renders of the list.
  const panel = el('div', 'mdv-panel');
  panel.hidden = true;
  const head = el('div', 'mdv-head');
  const title = el('span', 'mdv-title');
  const copy = el('button', 'mdv-primary', 'Copy prompt  ⌘⇧C');
  copy.onclick = () => post({ type: 'copy' });
  const clear = el('button', null, 'Clear');
  clear.onclick = () => post({ type: 'clear' });
  head.append(title, clear, copy);
  const list = el('ol', 'mdv-list');
  const noteBox = el('textarea', 'mdv-general');
  noteBox.rows = 2;
  noteBox.placeholder = 'General note for Claude, not tied to a selection…  (⌘⇧E)';
  panel.append(head, list, noteBox);
  const toastEl = el('div', 'mdv-toast');
  document.body.append(panel, toastEl);

  let note = '';
  const fitNote = () => {
    noteBox.style.height = 'auto';
    noteBox.style.height = Math.min(noteBox.scrollHeight + 2, 160) + 'px';
    document.body.style.paddingBottom = panel.hidden ? '' : (panel.offsetHeight + 32) + 'px';
  };
  noteBox.addEventListener('input', () => {
    note = noteBox.value;
    post({ type: 'note', text: note });
    copy.disabled = comments.length === 0 && !note.trim();
    fitNote();
  });
  noteBox.addEventListener('keydown', e => { if (e.key === 'Escape') noteBox.blur(); });
  noteBox.addEventListener('blur', () => renderPanel());

  function leafBlocks() {
    return [...content.querySelectorAll(BLOCKS)]
      .filter(b => b.dataset.src && !(b.tagName === 'LI' && b.querySelector(':scope > p')));
  }
  const overlaps = (block, c) => {
    const [a, b] = rangeOf(block);
    return a <= c.end && b >= c.start;
  };

  function findTarget(c) {
    if (!mine(c)) return null;
    if (c.selector) {
      try {
        const matches = [...content.querySelectorAll(c.selector)].filter(e => !isMdvUI(e));
        const norm = (s) => s.replace(/\s+/g, ' ').trim();
        const wanted = norm(c.text);
        return matches.find(e => norm(e.textContent).includes(wanted)) || matches[0] || null;
      } catch {
        return null;
      }
    }
    return leafBlocks().find(b => overlaps(b, c)) || null;
  }

  function reveal(c) {
    const target = findTarget(c);
    if (!target) return;
    target.scrollIntoView({ behavior: 'smooth', block: 'center' });
    target.classList.add('mdv-flash');
    setTimeout(() => target.classList.remove('mdv-flash'), 1000);
  }

  function badgeText(c) {
    if (c.selector) return c.selector;
    return c.start === c.end ? `L${c.start}` : `L${c.start}–${c.end}`;
  }

  function renderPanel() {
    const editingNote = document.activeElement === noteBox;
    panel.hidden = comments.length === 0 && !note.trim() && !editingNote;
    title.textContent = comments.length
      ? comments.length + (comments.length === 1 ? ' comment' : ' comments')
      : 'General note';
    copy.disabled = comments.length === 0 && !note.trim();
    list.replaceChildren();
    list.hidden = comments.length === 0;
    comments.forEach((c, i) => {
      const row = el('li');
      const del = el('button', 'mdv-del', '✕');
      del.title = 'Remove';
      del.onclick = e => { e.stopPropagation(); post({ type: 'delete', index: i }); };
      const badge = el('span', 'mdv-lines', badgeText(c));
      badge.title = badgeText(c);
      const file = el('span', 'mdv-file', baseName(c.file));
      file.title = c.file;
      if (!mine(c)) row.classList.add('mdv-other');
      row.append(file, badge,
                 el('span', 'mdv-note', c.note),
                 el('span', 'mdv-excerpt', '“' + clip(c.text, 60) + '”'),
                 del);
      row.onclick = () => mine(c) ? reveal(c) : post({ type: 'openFile', file: c.file });
      list.append(row);
    });
    fitNote();
  }

  function mark() {
    for (const b of content.querySelectorAll('.mdv-commented')) b.classList.remove('mdv-commented');
    for (const b of leafBlocks()) {
      if (comments.some(c => mine(c) && !c.selector && overlaps(b, c))) b.classList.add('mdv-commented');
    }
    for (const c of comments) {
      if (!c.selector) continue;
      const target = findTarget(c);
      if (target) target.classList.add('mdv-commented');
    }
  }

  const backBtn = el('button', 'mdv-back', '← Back');
  backBtn.hidden = true;
  backBtn.title = 'Back (⌘[)';
  backBtn.onclick = () => post({ type: 'back' });
  document.body.append(backBtn);

  // Find in page (⌘F, ⌘G, ⇧⌘G, ⌘E)

  const findBar = el('div', 'mdv-find');
  findBar.hidden = true;
  const findInput = el('input');
  findInput.type = 'search';
  findInput.placeholder = 'Find in page…';
  findInput.spellcheck = false;
  const findCount = el('span', 'mdv-find-count');
  const findPrev = el('button', null, '▲');
  findPrev.title = 'Previous (⇧⌘G)';
  const findNext = el('button', null, '▼');
  findNext.title = 'Next (⌘G)';
  const findClose = el('button', 'mdv-del', '✕');
  findClose.title = 'Close (Esc)';
  findBar.append(findInput, findCount, findPrev, findNext, findClose);
  document.body.append(findBar);

  let findMatches = [], findIndex = -1;

  function findClear() {
    findMatches = [];
    findIndex = -1;
    findCount.textContent = '';
    findBar.classList.remove('no-match');
    if (window.CSS && CSS.highlights) {
      CSS.highlights.delete('mdv-find');
      CSS.highlights.delete('mdv-find-active');
    }
  }

  function findUpdate(scroll = true) {
    const q = findInput.value;
    if (!q) { findClear(); return; }
    const needle = q.toLowerCase();
    const walker = document.createTreeWalker(content, NodeFilter.SHOW_TEXT);
    const matches = [];
    while (walker.nextNode()) {
      const node = walker.currentNode;
      if (isMdvUI(node)) continue;
      const p = node.parentElement;
      if (!p || p.closest('script, style, noscript') || !p.getClientRects().length) continue;
      const hay = node.data.toLowerCase();
      let pos = 0;
      while ((pos = hay.indexOf(needle, pos)) !== -1) {
        const r = document.createRange();
        r.setStart(node, pos);
        r.setEnd(node, pos + needle.length);
        if (r.getClientRects().length) matches.push(r);
        pos += needle.length;
      }
    }
    findMatches = matches;
    findBar.classList.toggle('no-match', matches.length === 0);
    if (!matches.length) {
      findIndex = -1;
      findCount.textContent = '0/0';
      if (window.CSS && CSS.highlights) {
        CSS.highlights.delete('mdv-find');
        CSS.highlights.delete('mdv-find-active');
      }
      return;
    }
    if (window.CSS && CSS.highlights) {
      CSS.highlights.set('mdv-find', new Highlight(...matches));
    }
    if (findIndex < 0 || findIndex >= matches.length) {
      // Pick the first match at or below the top of the viewport.
      const firstVisible = matches.findIndex(r => r.getBoundingClientRect().top >= 0);
      findIndex = firstVisible !== -1 ? firstVisible : 0;
    }
    findActivate(scroll);
  }

  function findActivate(scroll = true) {
    if (!findMatches.length) return;
    const active = findMatches[findIndex];
    findCount.textContent = `${findIndex + 1}/${findMatches.length}`;
    if (window.CSS && CSS.highlights) {
      CSS.highlights.set('mdv-find-active', new Highlight(active));
    }
    if (scroll) {
      const rect = active.getBoundingClientRect();
      const pad = 80;
      if (rect.top < pad || rect.bottom > innerHeight - pad) {
        window.scrollTo({ top: Math.max(0, window.scrollY + rect.top - innerHeight / 3), behavior: 'smooth' });
      }
    }
  }

  function findStep(delta) {
    if (findBar.hidden) { findOpen(); return; }
    if (!findMatches.length) { findUpdate(true); return; }
    findIndex = (findIndex + delta + findMatches.length) % findMatches.length;
    findActivate(true);
  }

  function findOpen(seed) {
    findBar.hidden = false;
    const sel = (typeof seed === 'string' && seed) ? seed : getSelection().toString().trim();
    if (sel && !sel.includes('\n')) {
      findInput.value = sel;
      findIndex = -1;
    }
    findUpdate(true);
    findInput.focus();
    findInput.select();
  }

  function findHide() {
    findBar.hidden = true;
    findClear();
    findInput.blur();
  }

  findInput.addEventListener('input', () => { findIndex = -1; findUpdate(true); });
  findInput.addEventListener('keydown', e => {
    if (e.key === 'Escape') {
      e.preventDefault();
      findHide();
    } else if (e.key === 'Enter' && !e.isComposing) {
      e.preventDefault();
      findStep(e.shiftKey ? -1 : 1);
    }
  });
  findPrev.onclick = () => { findStep(-1); findInput.focus(); };
  findNext.onclick = () => { findStep(1); findInput.focus(); };
  findClose.onclick = () => findHide();

  window.mdv = {
    begin,
    findOpen,
    findNext: () => findStep(1),
    findPrev: () => findStep(-1),
    findUseSelection() {
      const sel = getSelection().toString().trim();
      if (sel) findOpen(sel);
      else findOpen();
    },
    setBackVisible(visible) {
      backBtn.hidden = !visible;
    },
    setComments(list, generalNote, file) {
      comments = list;
      curFile = file;
      // Don't overwrite what's being typed, except when the note was cleared (copy / clear).
      if (document.activeElement !== noteBox || generalNote === '') {
        note = generalNote;
        noteBox.value = generalNote;
      }
      renderPanel();
      mark();
      if (!findBar.hidden) findUpdate(false);
    },
    focusNote() {
      panel.hidden = false;
      noteBox.focus();
      renderPanel();
    },
    toast(message, isError) {
      toastEl.classList.toggle('error', !!isError);
      toastEl.textContent = message;
      toastEl.classList.add('show');
      clearTimeout(toastTimer);
      toastTimer = setTimeout(() => toastEl.classList.remove('show'), 3000);
    },
  };
})();
"""#

let commentStyles = """
:root { --mdv-accent: #d97706; --mdv-tint: rgba(245, 158, 11, .14);
        --mdv-fg: #1f2328; --mdv-muted: #59636e; --mdv-bg: #ffffff;
        --mdv-border: #d1d9e0; --mdv-code-bg: #f6f8fa; }
@media (prefers-color-scheme: dark) {
  :root { --mdv-accent: #f59e0b; --mdv-tint: rgba(245, 158, 11, .16);
          --mdv-fg: #e6edf3; --mdv-muted: #9198a1; --mdv-bg: #0d1117;
          --mdv-border: #3d444d; --mdv-code-bg: #151b23; }
}
::highlight(mdv-pending) { background-color: rgba(245, 158, 11, .4); }
::highlight(mdv-find) { background-color: rgba(250, 204, 21, .35); }
::highlight(mdv-find-active) { background-color: rgba(249, 115, 22, .75); color: #ffffff; }
.mdv-commented { background-color: var(--mdv-tint) !important; box-shadow: 0 0 0 4px var(--mdv-tint);
                 border-radius: 4px; }
.mdv-flash { outline: 2px solid var(--mdv-accent) !important; outline-offset: 4px; border-radius: 4px; }

.mdv-pop { position: fixed; z-index: 2147483640; width: 340px; box-sizing: border-box; padding: 10px;
           background: var(--bg, var(--mdv-bg)); color: var(--fg, var(--mdv-fg));
           border: 1px solid var(--border, var(--mdv-border)); border-radius: 10px;
           box-shadow: 0 10px 30px rgba(0, 0, 0, .2);
           font: 13px/1.4 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
.mdv-for { font-size: 11px; font-weight: 600; color: var(--mdv-accent); margin-bottom: 6px;
           white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.mdv-file { font-size: 11px; font-weight: 600; white-space: nowrap; padding: 1px 6px; border-radius: 4px;
            background: var(--code-bg, var(--mdv-code-bg)); border: 1px solid var(--border, var(--mdv-border)); }
.mdv-list li.mdv-other { opacity: .6; }
.mdv-quote { color: var(--muted, var(--mdv-muted)); border-left: 3px solid var(--mdv-accent); padding-left: 8px;
             margin-bottom: 8px; max-height: 4.2em; overflow: hidden; }
.mdv-pop textarea { display: block; width: 100%; box-sizing: border-box; resize: vertical; padding: 6px 8px;
                    font: inherit; font-size: 14px; color: inherit; background: var(--code-bg, var(--mdv-code-bg));
                    border: 1px solid var(--border, var(--mdv-border)); border-radius: 6px; outline: none; }
.mdv-pop textarea:focus { border-color: var(--mdv-accent); }
.mdv-hint { color: var(--muted, var(--mdv-muted)); font-size: 11px; margin-top: 6px; }

.mdv-panel { position: fixed; left: 0; right: 0; bottom: 0; z-index: 2147483630; display: flex; flex-direction: column;
             max-height: 40vh; background: var(--bg, var(--mdv-bg)); color: var(--fg, var(--mdv-fg));
             border-top: 1px solid var(--border, var(--mdv-border));
             box-shadow: 0 -4px 16px rgba(0, 0, 0, .08);
             font: 13px/1.4 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
.mdv-panel[hidden] { display: none; }
.mdv-head { display: flex; align-items: center; gap: 8px; padding: 8px 16px;
            border-bottom: 1px solid var(--border, var(--mdv-border)); }
.mdv-title { flex: 1; font-weight: 600; }
.mdv-panel button { font: inherit; font-size: 12px; padding: 3px 10px; border-radius: 6px; cursor: pointer;
                    color: var(--fg, var(--mdv-fg)); background: var(--code-bg, var(--mdv-code-bg));
                    border: 1px solid var(--border, var(--mdv-border)); }
.mdv-panel button.mdv-primary { color: var(--bg, var(--mdv-bg)); background: var(--fg, var(--mdv-fg));
                                border-color: var(--fg, var(--mdv-fg)); }
.mdv-list { list-style: none; margin: 0; padding: 4px 0; overflow-y: auto; }
.mdv-list li { display: flex; align-items: baseline; gap: 10px; margin: 0; padding: 5px 16px; cursor: pointer; }
.mdv-list li:hover { background: var(--code-bg, var(--mdv-code-bg)); }
.mdv-lines { font: 12px ui-monospace, "SF Mono", Menlo, monospace; color: var(--mdv-accent); white-space: nowrap;
             max-width: 260px; overflow: hidden; text-overflow: ellipsis; }
.mdv-note { flex: 1; white-space: pre-wrap; }
.mdv-excerpt { max-width: 35%; color: var(--muted, var(--mdv-muted)); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.mdv-panel button.mdv-del { border: none; background: none; color: var(--muted, var(--mdv-muted)); padding: 0 4px; }
.mdv-panel button:disabled { opacity: .4; cursor: default; }
.mdv-list[hidden] { display: none; }
.mdv-general { flex: none; display: block; margin: 6px 16px 10px; padding: 6px 8px; resize: none;
               font: inherit; color: inherit; background: var(--code-bg, var(--mdv-code-bg));
               border: 1px solid var(--border, var(--mdv-border));
               border-radius: 6px; outline: none; }
.mdv-general:focus { border-color: var(--mdv-accent); }

.mdv-toast { position: fixed; left: 50%; bottom: 20px; z-index: 2147483645; padding: 8px 14px; border-radius: 8px;
             color: var(--bg, var(--mdv-bg)); background: var(--fg, var(--mdv-fg));
             font: 13px/1.4 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; pointer-events: none;
             opacity: 0; transform: translate(-50%, 20px); transition: opacity .2s, transform .2s; }
.mdv-toast.error { background: #dc2626; color: #fff; font-weight: 600; }
.mdv-toast.show { opacity: 1; transform: translate(-50%, 0); }

.mdv-find { position: fixed; top: 12px; right: 16px; z-index: 2147483642; display: flex; align-items: center; gap: 4px;
            padding: 5px 8px; background: var(--bg, var(--mdv-bg)); color: var(--fg, var(--mdv-fg));
            border: 1px solid var(--border, var(--mdv-border)); border-radius: 8px;
            box-shadow: 0 6px 20px rgba(0, 0, 0, .18);
            font: 13px/1.4 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
.mdv-find[hidden] { display: none; }
.mdv-find input { width: 190px; padding: 3px 7px; font: inherit; color: inherit;
                  background: var(--code-bg, var(--mdv-code-bg));
                  border: 1px solid var(--border, var(--mdv-border)); border-radius: 5px; outline: none; }
.mdv-find input:focus { border-color: var(--mdv-accent); }
.mdv-find.no-match input { border-color: #ef4444; }
.mdv-find-count { min-width: 38px; text-align: right; padding: 0 4px; font-size: 11px;
                  font-variant-numeric: tabular-nums; color: var(--muted, var(--mdv-muted)); }
.mdv-find.no-match .mdv-find-count { color: #ef4444; }
.mdv-find button { font: inherit; font-size: 11px; padding: 3px 7px; border-radius: 5px; cursor: pointer;
                   color: var(--fg, var(--mdv-fg)); background: var(--code-bg, var(--mdv-code-bg));
                   border: 1px solid var(--border, var(--mdv-border)); }
.mdv-find button:hover { border-color: var(--mdv-accent); }
.mdv-find button.mdv-del { border: none; background: none; color: var(--muted, var(--mdv-muted)); padding: 2px 5px; }

.mdv-back { position: fixed; top: 12px; left: 16px; z-index: 2147483641; padding: 5px 10px;
            background: var(--bg, var(--mdv-bg)); color: var(--fg, var(--mdv-fg));
            border: 1px solid var(--border, var(--mdv-border)); border-radius: 7px;
            box-shadow: 0 4px 14px rgba(0, 0, 0, .14); cursor: pointer;
            font: 500 12px/1.3 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
.mdv-back:hover { border-color: var(--mdv-accent); }
.mdv-back[hidden] { display: none; }
"""
