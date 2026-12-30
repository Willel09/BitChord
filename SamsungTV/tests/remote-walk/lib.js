// Injected before the app: silence, error capture and probes used by walk.py.
(function () {
  var play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function () { this.muted = true; this.volume = 0; return play.apply(this, arguments); };
  window.__errors = [];
  window.addEventListener('error', function (e) { window.__errors.push(String(e.message) + ' @' + String(e.filename).split('/').pop() + ':' + e.lineno); });
  window.addEventListener('unhandledrejection', function (e) { window.__errors.push('rejection: ' + String(e.reason && (e.reason.message || e.reason))); });

  var LAYERS = ['sheet', 'player', 'setup', 'shell'];
  function scope() {
    // Topmost visible full-screen layer; any new overlay with class "layer" counts.
    var all = [].slice.call(document.querySelectorAll('.layer')).filter(function (l) { return !l.hidden && l.getClientRects().length; });
    var order = all.sort(function (a, b) {
      var za = +getComputedStyle(a).zIndex || 0, zb = +getComputedStyle(b).zIndex || 0;
      if (za !== zb) { return zb - za; }
      return a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? 1 : -1;
    });
    return order[0] || document.body;
  }
  function visible(e) { return e.getClientRects().length && getComputedStyle(e).visibility !== 'hidden'; }
  function items() { return [].slice.call(scope().querySelectorAll('.focusable')).filter(function (e) { return visible(e) && e.getAttribute('aria-disabled') !== 'true'; }); }
  function wid(e) {
    if (!e) { return null; }
    var k = e.getAttribute('data-key') || e.id || e.className.replace(/ /g, '.');
    var same = [].slice.call(document.querySelectorAll('[data-key="' + k + '"]'));
    return same.length > 1 ? k + '#' + same.indexOf(e) : k;
  }
  function byId(id) {
    var m = /^(.*)#(\d+)$/.exec(id);
    var k = m ? m[1] : id;
    var list = document.querySelectorAll('[data-key="' + k + '"]');
    return list[m ? +m[2] : 0] || document.getElementById(k);
  }
  function cur() { var f = scope().querySelectorAll('.focused'); return f.length ? f[0] : null; }
  function label(e) { return (e.innerText || e.getAttribute('title') || '').replace(/\s+/g, ' ').trim().slice(0, 50); }
  function reveal(el) {
    var pad = 60;
    for (var box = el.parentElement; box; box = box.parentElement) {
      var s = getComputedStyle(box), r = el.getBoundingClientRect(), b = box.getBoundingClientRect();
      if (box.scrollWidth > box.clientWidth && s.overflowX !== 'visible') {
        if (r.left < b.left + pad) { box.scrollLeft -= b.left + pad - r.left; } else if (r.right > b.right - pad) { box.scrollLeft += r.right - b.right + pad; }
      }
      if (box.scrollHeight > box.clientHeight && s.overflowY !== 'visible') {
        r = el.getBoundingClientRect();
        if (r.top < b.top + pad) { box.scrollTop -= b.top + pad - r.top; } else if (r.bottom > b.bottom - pad) { box.scrollTop += r.bottom - b.bottom + pad; }
      }
    }
  }
  function covered(e) {
    var r = e.getBoundingClientRect();
    var t = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
    if (!t || t === e || e.contains(t) || t.contains(e)) { return null; }
    return t.id || t.className || t.tagName;
  }
  window.__w = {
    key: function (code) {
      var e = document.createEvent('Event'); e.initEvent('keydown', true, true);
      Object.defineProperty(e, 'keyCode', { value: code }); Object.defineProperty(e, 'which', { value: code });
      (document.activeElement || document.body).dispatchEvent(e);
    },
    cur: cur, wid: wid, byId: byId,
    focus: function (id) {
      var e = byId(id); if (!e) { return false; }
      if (document.activeElement && document.activeElement.blur) { document.activeElement.blur(); }
      reveal(e);
      e.dispatchEvent(new MouseEvent('mouseover', { bubbles: true }));
      return true;
    },
    all: function () { return items().map(function (e) { return { wid: wid(e), text: label(e) }; }); },
    state: function () {
      var f = cur(), r = f && f.getBoundingClientRect();
      var toast = document.querySelector('#toast.show');
      var a = document.querySelector('audio,video');
      return {
        layer: scope().id, wid: wid(f), key: f && f.getAttribute('data-key'), text: f ? label(f) : null,
        focusCount: scope().querySelectorAll('.focused').length,
        rect: r && [Math.round(r.left), Math.round(r.top), Math.round(r.width), Math.round(r.height)],
        offscreen: !!r && (r.left < -2 || r.top < -2 || r.right > 1922 || r.bottom > 1082),
        covered: f ? covered(f) : null,
        toast: toast && toast.textContent,
        input: document.activeElement && document.activeElement.tagName === 'INPUT',
        h1: (function () { var h = scope().querySelector('h1,.np-title'); return h && h.textContent; })(),
        audio: a && { paused: a.paused, t: +a.currentTime.toFixed(1), dur: isFinite(a.duration) ? +a.duration.toFixed(1) : String(a.duration), muted: a.muted, src: a.src.slice(0, 40) }
      };
    },
    // Text too small for a sofa (< 22px at 1080p), clipped text and text running off screen.
    text: function () {
      var small = {}, clipped = [], off = [];
      [].slice.call(scope().querySelectorAll('*')).forEach(function (e) {
        if (!visible(e)) { return; }
        var own = [].slice.call(e.childNodes).filter(function (n) { return n.nodeType === 3 && n.textContent.trim(); });
        if (!own.length) { return; }
        var s = getComputedStyle(e), r = e.getBoundingClientRect(), t = e.textContent.trim().slice(0, 40);
        if (parseFloat(s.fontSize) < 22) { small[(e.className || e.tagName) + ' ' + s.fontSize] = t; }
        if (s.overflow === 'hidden' && (e.scrollWidth > e.clientWidth + 1 || e.scrollHeight > e.clientHeight + 6)) { clipped.push(t); }
        if ((r.right > 1922 || r.left < -2) && r.top < 1080 && r.bottom > 0 && !e.closest('.scroll-x,.shelf-row')) { off.push(t); }
      });
      return { small: small, clipped: clipped.slice(0, 8), off: off.slice(0, 8) };
    }
  };
})();
