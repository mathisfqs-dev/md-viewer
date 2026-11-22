// In-page UI for commenting on a selection: popover, highlights and the bottom comment panel.
// The comment list itself lives in DocumentWindowController; the page only displays it
// (`mdv.setComments`) and reports user actions through `webkit.messageHandlers.mdv`.

let commentScript = #"""
(() => {
  const content = document.getElementById('content');
  const post = (message) => window.webkit.messageHandlers.mdv.postMessage(message);
  const BLOCKS = 'p,h1,h2,h3,h4,h5,h6,pre,hr,li,tr';
  let mouse = null, pending = null, pop = null, comments = [], toastTimer = null;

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

  // Non-empty text nodes actually covered by the range (ignores a trailing "offset 0" end,
  // which is what triple-click selection produces).
  function textNodesIn(range) {
    const root = range.commonAncestorContainer;
    if (root.nodeType === 3) return [root];
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    const out = [];
    while (walker.nextNode()) {
      const t = walker.currentNode;
      if (!t.data.trim() || !range.intersectsNode(t)) continue;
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
    if (!content.contains(range.commonAncestorContainer)) return;
    const nodes = textNodesIn(range);
    const text = sel.toString().trim();
    if (!nodes.length || !text) return;
    const first = blockFor(nodes[0]), last = blockFor(nodes[nodes.length - 1]);
    if (!first || !last) return;
    const [start] = rangeOf(first, nodes[0]);
    const [, end] = rangeOf(last, nodes[nodes.length - 1]);

    close();
    pending = { start, end: Math.max(start, end), text };
    if (window.CSS && CSS.highlights) CSS.highlights.set('mdv-pending', new Highlight(range.cloneRange()));
    const rect = range.getBoundingClientRect();
    open(atMouse && mouse ? mouse : { x: rect.left, y: rect.bottom }, text);
  }

  function open(at, text) {
    pop = el('div', 'mdv-pop');
    const input = el('textarea');
    input.rows = 3;
    input.placeholder = 'What should change here?';
    pop.append(el('div', 'mdv-quote', clip(text, 160)), input,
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
    if (e.button !== 0) return;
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

  function reveal(c) {
    const target = leafBlocks().find(b => overlaps(b, c));
    if (!target) return;
    target.scrollIntoView({ behavior: 'smooth', block: 'center' });
    target.classList.add('mdv-flash');
    setTimeout(() => target.classList.remove('mdv-flash'), 1000);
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
      row.append(el('span', 'mdv-lines', c.start === c.end ? `L${c.start}` : `L${c.start}–${c.end}`),
                 el('span', 'mdv-note', c.note),
                 el('span', 'mdv-excerpt', '“' + clip(c.text, 60) + '”'),
                 del);
      row.onclick = () => reveal(c);
      list.append(row);
    });
    fitNote();
  }

  function mark() {
    for (const b of content.querySelectorAll('.mdv-commented')) b.classList.remove('mdv-commented');
    for (const b of leafBlocks()) {
      if (comments.some(c => overlaps(b, c))) b.classList.add('mdv-commented');
    }
  }

  window.mdv = {
    begin,
    setComments(list, generalNote) {
      comments = list;
      // Don't overwrite what's being typed, except when the note was cleared (copy / clear).
      if (document.activeElement !== noteBox || generalNote === '') {
        note = generalNote;
        noteBox.value = generalNote;
      }
      renderPanel();
      mark();
    },
    focusNote() {
      panel.hidden = false;
      noteBox.focus();
      renderPanel();
    },
    toast(message) {
      toastEl.textContent = message;
      toastEl.classList.add('show');
      clearTimeout(toastTimer);
      toastTimer = setTimeout(() => toastEl.classList.remove('show'), 3000);
    },
  };
})();
"""#

let commentStyles = """
:root { --mdv-accent: #d97706; --mdv-tint: rgba(245, 158, 11, .14); }
@media (prefers-color-scheme: dark) {
  :root { --mdv-accent: #f59e0b; --mdv-tint: rgba(245, 158, 11, .16); }
}
::highlight(mdv-pending) { background-color: rgba(245, 158, 11, .4); }
.mdv-commented { background-color: var(--mdv-tint) !important; box-shadow: 0 0 0 4px var(--mdv-tint);
                 border-radius: 4px; }
.mdv-flash { outline: 2px solid var(--mdv-accent); outline-offset: 4px; border-radius: 4px; }

.mdv-pop { position: fixed; z-index: 20; width: 340px; box-sizing: border-box; padding: 10px;
           background: var(--bg); color: var(--fg); border: 1px solid var(--border); border-radius: 10px;
           box-shadow: 0 10px 30px rgba(0, 0, 0, .2); font-size: 13px; line-height: 1.4; }
.mdv-quote { color: var(--muted); border-left: 3px solid var(--mdv-accent); padding-left: 8px;
             margin-bottom: 8px; max-height: 4.2em; overflow: hidden; }
.mdv-pop textarea { display: block; width: 100%; box-sizing: border-box; resize: vertical; padding: 6px 8px;
                    font: inherit; font-size: 14px; color: inherit; background: var(--code-bg);
                    border: 1px solid var(--border); border-radius: 6px; outline: none; }
.mdv-pop textarea:focus { border-color: var(--mdv-accent); }
.mdv-hint { color: var(--muted); font-size: 11px; margin-top: 6px; }

.mdv-panel { position: fixed; left: 0; right: 0; bottom: 0; z-index: 10; display: flex; flex-direction: column;
             max-height: 40vh; background: var(--bg); border-top: 1px solid var(--border);
             box-shadow: 0 -4px 16px rgba(0, 0, 0, .08); font-size: 13px; line-height: 1.4; }
.mdv-panel[hidden] { display: none; }
.mdv-head { display: flex; align-items: center; gap: 8px; padding: 8px 16px; border-bottom: 1px solid var(--border); }
.mdv-title { flex: 1; font-weight: 600; }
.mdv-panel button { font: inherit; font-size: 12px; padding: 3px 10px; border-radius: 6px; cursor: pointer;
                    color: var(--fg); background: var(--code-bg); border: 1px solid var(--border); }
.mdv-panel button.mdv-primary { color: var(--bg); background: var(--fg); border-color: var(--fg); }
.mdv-list { list-style: none; margin: 0; padding: 4px 0; overflow-y: auto; }
.mdv-list li { display: flex; align-items: baseline; gap: 10px; margin: 0; padding: 5px 16px; cursor: pointer; }
.mdv-list li:hover { background: var(--code-bg); }
.mdv-lines { font: 12px ui-monospace, "SF Mono", Menlo, monospace; color: var(--mdv-accent); white-space: nowrap; }
.mdv-note { flex: 1; white-space: pre-wrap; }
.mdv-excerpt { max-width: 35%; color: var(--muted); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.mdv-panel button.mdv-del { border: none; background: none; color: var(--muted); padding: 0 4px; }
.mdv-panel button:disabled { opacity: .4; cursor: default; }
.mdv-list[hidden] { display: none; }
.mdv-general { flex: none; display: block; margin: 6px 16px 10px; padding: 6px 8px; resize: none;
               font: inherit; color: inherit; background: var(--code-bg); border: 1px solid var(--border);
               border-radius: 6px; outline: none; }
.mdv-general:focus { border-color: var(--mdv-accent); }

.mdv-toast { position: fixed; left: 50%; bottom: 20px; z-index: 30; padding: 8px 14px; border-radius: 8px;
             color: var(--bg); background: var(--fg); font-size: 13px; pointer-events: none;
             opacity: 0; transform: translate(-50%, 20px); transition: opacity .2s, transform .2s; }
.mdv-toast.show { opacity: 1; transform: translate(-50%, 0); }
"""
