// Mermaid diagrams: ```mermaid blocks are emitted as <pre class="mermaid"> by MarkdownRenderer
// and drawn here with the bundled mermaid.min.js (Contents/Resources, so it works offline).

import Foundation

/// `<script>` tags loading Mermaid and the renderer below, or nothing if the library isn't bundled.
let mermaidScripts: String = {
    guard let lib = Bundle.main.url(forResource: "mermaid.min", withExtension: "js") else { return "" }
    return "<script src=\"\(lib.absoluteString)\"></script>\n<script>\(mermaidScript)</script>"
}()

private let mermaidScript = #"""
(() => {
  if (!window.mermaid) return;
  const dark = matchMedia('(prefers-color-scheme: dark)');
  let generation = 0, seq = 0;
  // theme + source → svg, so a live reload redraws unchanged diagrams instantly (no flicker / jump).
  let cache = new Map();

  // Zoom: pinch (forwarded by CommentableWebView), two-finger double tap, or the hover buttons.
  // Two-finger scroll pans a zoomed diagram and hands back to the page at its edges.
  const MIN = 1, MAX = 12;
  const zoomBySource = new Map();  // kept across live reloads and theme changes
  let pinchView = null;

  // A side that fits is centred; a side that overflows is clamped so no blank space shows.
  const fit = (t, size, box) => size <= box ? (box - size) / 2 : Math.min(0, Math.max(box - size, t));

  function apply(view, animate) {
    const z = view.zoom, content = view.firstChild;
    const natural = content.offsetHeight;  // transforms don't change layout size
    if (z.h != null && z.h <= natural + 1) z.h = null;
    view.style.height = z.h != null ? z.h + 'px' : '';
    const W = view.clientWidth, H = view.clientHeight;
    z.s = Math.min(MAX, Math.max(MIN, z.s));
    z.tx = fit(z.tx, content.offsetWidth * z.s, W);
    z.ty = fit(z.ty, natural * z.s, H);
    content.classList.toggle('animate', !!animate);
    content.style.transform = `translate(${z.tx}px, ${z.ty}px) scale(${z.s})`;
    view.classList.toggle('zoomed', z.s > 1.001);
    view.classList.toggle('framed', z.s > 1.001 || z.h != null);
    view.querySelector('.mdv-zoom-reset').textContent = Math.round(z.s * 100) + '%';
    zoomBySource.set(view.key, { ...z });
  }

  // Zoom to `s`, keeping the content point under (x, y) (viewport coordinates) in place.
  function zoomAt(view, s, x, y, animate) {
    const z = view.zoom, r = view.getBoundingClientRect();
    const px = x - r.left, py = y - r.top;
    s = Math.min(MAX, Math.max(MIN, s));
    z.tx = px - (px - z.tx) / z.s * s;
    z.ty = py - (py - z.ty) / z.s * s;
    z.s = s;
    apply(view, animate);
  }

  const viewAt = (x, y) => document.elementFromPoint(x, y)?.closest('#content .mdv-zoom-view') || null;
  const center = view => {
    const r = view.getBoundingClientRect();
    return [r.left + r.width / 2, r.top + r.height / 2];
  };

  function show(pre, svg) {
    const view = document.createElement('div');
    view.className = 'mdv-zoom-view';
    view.key = pre.mdvSource;
    view.zoom = { s: 1, tx: 0, ty: 0, h: null, ...zoomBySource.get(view.key) };
    const content = document.createElement('div');
    content.className = 'mdv-zoom-content';
    content.innerHTML = svg;
    const bar = document.createElement('div');
    bar.className = 'mdv-zoom-bar';
    for (const [cls, label, title, act] of [
      ['', '−', 'Zoom out', () => zoomAt(view, view.zoom.s / 1.5, ...center(view), true)],
      ['mdv-zoom-reset', '100%', 'Reset zoom', () => { Object.assign(view.zoom, { s: 1, tx: 0, ty: 0 }); apply(view, true); }],
      ['', '+', 'Zoom in', () => zoomAt(view, view.zoom.s * 1.5, ...center(view), true)],
    ]) {
      const b = document.createElement('button');
      b.className = cls;
      b.textContent = label;
      b.title = title;
      b.addEventListener('mousedown', e => e.preventDefault());  // keep any text selection
      b.addEventListener('click', act);
      bar.append(b);
    }
    // Bottom edge handle: drag down to make the area taller (never below the diagram's own
    // height), double-click to give it back its natural height.
    const grip = document.createElement('div');
    grip.className = 'mdv-resize';
    grip.title = 'Drag to make taller · double-click to reset';
    grip.addEventListener('mousedown', e => {
      if (e.button !== 0) return;
      e.preventDefault();
      e.stopPropagation();
      const startY = e.clientY, startH = view.clientHeight;
      document.body.classList.add('mdv-resizing');
      const move = ev => { view.zoom.h = startH + ev.clientY - startY; apply(view); };
      const up = () => {
        document.removeEventListener('mousemove', move);
        document.removeEventListener('mouseup', up, true);
        document.body.classList.remove('mdv-resizing');
      };
      document.addEventListener('mousemove', move);
      document.addEventListener('mouseup', up, true);
    });
    grip.addEventListener('dblclick', () => { view.zoom.h = null; apply(view, true); });
    view.append(content, bar, grip);
    view.addEventListener('wheel', e => {
      const z = view.zoom;
      if (e.ctrlKey) {  // pinch reported as ctrl+wheel, should WebKit ever send it that way
        e.preventDefault();
        zoomAt(view, z.s * Math.exp(-e.deltaY / 100), e.clientX, e.clientY);
      } else if (z.s > 1.001) {
        const before = [z.tx, z.ty];
        z.tx -= e.deltaX;
        z.ty -= e.deltaY;
        apply(view);
        if (z.tx !== before[0] || z.ty !== before[1]) e.preventDefault();
      }
    }, { passive: false });
    pre.replaceChildren(view);
    pre.classList.add('rendered');
    pre.classList.remove('failed');
    if (view.zoom.s !== 1 || view.zoom.h != null) apply(view);  // `pre` is in the document, so sizes are known
  }

  window.mdvZoom = {
    pinch(x, y, magnification, phase) {
      if (phase === 'begin' || !pinchView) pinchView = viewAt(x, y);
      const view = pinchView;
      if (phase === 'end') pinchView = null;
      if (view && magnification) zoomAt(view, view.zoom.s * (1 + magnification), x, y);
    },
    toggle(x, y) {
      const view = viewAt(x, y);
      if (view) zoomAt(view, view.zoom.s > 1.001 ? 1 : 2.5, x, y, true);
    },
  };

  function fail(pre, source, error) {
    const code = document.createElement('code');
    code.textContent = source;
    const message = document.createElement('div');
    message.className = 'mermaid-error';
    const text = String(error && error.message || error).trim().split('\n').slice(0, 4).join('\n');
    message.textContent = 'Mermaid: ' + text;
    pre.replaceChildren(code, message);
    pre.classList.add('failed');
    pre.classList.remove('rendered');
  }

  async function render() {
    const gen = ++generation;
    const explicit = document.documentElement.dataset.theme;
    const isDark = explicit ? explicit !== 'light' : dark.matches;
    const theme = isDark ? 'dark' : 'default';
    mermaid.initialize({
      startOnLoad: false, theme, securityLevel: 'strict', suppressErrorRendering: true,
      fontFamily: '-apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif',
    });
    const blocks = [...document.querySelectorAll('#content pre.mermaid')];
    const used = new Map(), todo = [];
    for (const pre of blocks) {
      if (pre.mdvSource == null) pre.mdvSource = pre.textContent;
      const key = theme + '\n' + pre.mdvSource;
      if (cache.has(key)) { show(pre, cache.get(key)); used.set(key, cache.get(key)); }
      else todo.push([pre, key]);
    }
    cache = used;
    for (const [pre, key] of todo) {
      try {
        const { svg } = await mermaid.render('mdv-mermaid-' + (++seq), pre.mdvSource);
        if (gen !== generation) return;
        cache.set(key, svg);
        show(pre, svg);
      } catch (e) {
        if (gen !== generation) return;
        fail(pre, pre.mdvSource, e);
      }
    }
  }

  dark.addEventListener('change', render);
  window.mdvMermaid = { render };
  render();
})();
"""#

let mermaidStyles = """
pre.mermaid { white-space: pre; }
pre.mermaid.rendered { background: none; border: 0; padding: 0; text-align: center; white-space: normal;
                       font: 16px/1.6 -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
pre.mermaid.rendered { overflow: visible; }
pre.mermaid.rendered svg { max-width: 100%; height: auto; }
.mdv-zoom-view { position: relative; overflow: hidden; border-radius: 6px; }
.mdv-zoom-view.framed { outline: 1px solid var(--border); }
.mdv-resize { position: absolute; left: 0; right: 0; bottom: 0; height: 12px; cursor: ns-resize; }
.mdv-resize::after { content: ''; position: absolute; left: 50%; bottom: 3px; width: 40px; height: 4px;
                     margin-left: -20px; border-radius: 2px; background: var(--muted);
                     opacity: 0; transition: opacity .15s; }
.mdv-zoom-view:hover .mdv-resize::after { opacity: .45; }
.mdv-resize:hover::after, .mdv-resizing .mdv-resize::after { opacity: .9; }
body.mdv-resizing, body.mdv-resizing * { cursor: ns-resize !important; user-select: none; -webkit-user-select: none; }
.mdv-zoom-content { transform-origin: 0 0; }
.mdv-zoom-content.animate { transition: transform .18s ease-out; }
.mdv-zoom-bar { position: absolute; top: 6px; right: 6px; display: flex; gap: 2px; padding: 2px;
                background: var(--bg); border: 1px solid var(--border); border-radius: 7px;
                opacity: 0; transition: opacity .15s; user-select: none; -webkit-user-select: none; }
.mdv-zoom-view:hover .mdv-zoom-bar, .mdv-zoom-view.zoomed .mdv-zoom-bar { opacity: 1; }
.mdv-zoom-bar button { min-width: 26px; height: 24px; padding: 0 6px; border: 0; border-radius: 5px;
                       background: none; color: var(--fg); font: 13px -apple-system, sans-serif; cursor: pointer; }
.mdv-zoom-bar button:hover { background: var(--code-bg); }
.mdv-zoom-bar .mdv-zoom-reset { min-width: 46px; font-variant-numeric: tabular-nums; color: var(--muted); }
pre.mermaid.failed code { display: block; }
.mermaid-error { margin-top: 12px; padding-top: 10px; border-top: 1px solid var(--border);
                 color: #d1242f; white-space: pre-wrap; font-size: .95em; }
@media (prefers-color-scheme: dark) { .mermaid-error { color: #f85149; } }
"""
