/* BitChord TV: spatial navigation for the remote's arrow keys. Geometry is pure. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};

  function center(r) { return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; }

  /**
   * Pick the best rectangle in direction `dir` ('up'|'down'|'left'|'right') from `from`.
   * Candidates must lie beyond the source edge. Overlap on the cross axis wins,
   * then distance along the axis, then cross-axis offset.
   */
  function findNext(from, candidates, dir) {
    var best = null, bestScore = Infinity;
    var fc = center(from);
    for (var i = 0; i < candidates.length; i++) {
      var c = candidates[i];
      var r = c.rect;
      if (!r || (r.width === 0 && r.height === 0)) { continue; }
      var main, cross, overlap;
      if (dir === 'left' || dir === 'right') {
        main = dir === 'right' ? r.left - (from.left + from.width) : from.left - (r.left + r.width);
        if (main < -Math.min(from.width, r.width) / 2) { continue; }
        if (dir === 'right' ? center(r).x <= fc.x : center(r).x >= fc.x) { continue; }
        overlap = Math.min(from.top + from.height, r.top + r.height) - Math.max(from.top, r.top);
        cross = Math.abs(center(r).y - fc.y);
      } else {
        main = dir === 'down' ? r.top - (from.top + from.height) : from.top - (r.top + r.height);
        if (main < -Math.min(from.height, r.height) / 2) { continue; }
        if (dir === 'down' ? center(r).y <= fc.y : center(r).y >= fc.y) { continue; }
        overlap = Math.min(from.left + from.width, r.left + r.width) - Math.max(from.left, r.left);
        cross = Math.abs(center(r).x - fc.x);
      }
      var score = Math.max(0, main) + cross * (overlap > 0 ? 0.25 : 2) + (overlap > 0 ? 0 : 10000);
      if (score < bestScore) { bestScore = score; best = c; }
    }
    return best;
  }

  /** DOM-facing focus manager. `scope` returns the element whose `.focusable` children are live. */
  function FocusManager(doc, scope) {
    this.doc = doc;
    this.scope = scope;
    this.current = null;
    this.memory = {}; // focus memory per [data-zone]
  }

  FocusManager.prototype.items = function () {
    var root = this.scope();
    if (!root) { return []; }
    var nodes = root.querySelectorAll('.focusable');
    var out = [];
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i];
      if (n.offsetParent === null && n.getClientRects().length === 0) { continue; }
      if (n.getAttribute('aria-disabled') === 'true') { continue; }
      out.push(n);
    }
    return out;
  };

  FocusManager.prototype.focus = function (el, opts) {
    if (!el) { return; }
    if (this.current && this.current !== el) {
      this.current.classList.remove('focused');
    }
    this.current = el;
    el.classList.add('focused');
    var zone = el.closest ? el.closest('[data-zone]') : null;
    if (zone) { this.memory[zone.getAttribute('data-zone')] = el.getAttribute('data-key') || null; }
    if (!(opts && opts.noScroll)) { this.reveal(el); }
    if (this.onChange) { this.onChange(el); }
  };

  /** Keep the focused element visible inside its scrolling container. */
  FocusManager.prototype.reveal = function (el) {
    var pad = 60;
    for (var box = el.parentElement; box; box = box.parentElement) {
      var cl = box.classList;
      if (!cl) { break; }
      var r = el.getBoundingClientRect(), b = box.getBoundingClientRect();
      if (cl.contains('scroll-x')) {
        if (r.left < b.left + pad) { box.scrollLeft -= (b.left + pad - r.left); }
        else if (r.right > b.right - pad) { box.scrollLeft += (r.right - b.right + pad); }
      }
      if (cl.contains('scroll-y')) {
        if (r.top < b.top + pad) { box.scrollTop -= (b.top + pad - r.top); }
        else if (r.bottom > b.bottom - pad) { box.scrollTop += (r.bottom - b.bottom + pad); }
      }
    }
  };

  /** Drop the focus ring, e.g. before switching layers. */
  FocusManager.prototype.clear = function () {
    if (this.current && this.current.classList) { this.current.classList.remove('focused'); }
    this.current = null;
  };

  FocusManager.prototype.focusFirst = function (selector) {
    var root = this.scope();
    var el = root && selector ? root.querySelector(selector) : null;
    if (!el) { var list = this.items(); el = list[0]; }
    if (el) { this.focus(el); }
    return el;
  };

  FocusManager.prototype.ensure = function () {
    if (this.current && this.doc.body.contains(this.current) && this.items().indexOf(this.current) >= 0) { return; }
    this.clear();
    this.focusFirst();
  };

  FocusManager.prototype.move = function (dir) {
    var list = this.items();
    if (!list.length) { return false; }
    if (!this.current || list.indexOf(this.current) < 0) { this.focus(list[0]); return true; }
    var from = this.current.getBoundingClientRect();
    var cands = [];
    for (var i = 0; i < list.length; i++) {
      if (list[i] !== this.current) { cands.push({ el: list[i], rect: list[i].getBoundingClientRect() }); }
    }
    var next = findNext(from, cands, dir);
    if (!next) { return false; }
    // Entering a zone restores the item last focused there.
    var zoneEl = next.el.closest ? next.el.closest('[data-zone]') : null;
    var fromZone = this.current.closest ? this.current.closest('[data-zone]') : null;
    if (zoneEl && zoneEl !== fromZone) {
      var key = this.memory[zoneEl.getAttribute('data-zone')];
      if (key) {
        var remembered = zoneEl.querySelector('[data-key="' + key.replace(/"/g, '') + '"]');
        if (remembered && list.indexOf(remembered) >= 0) { this.focus(remembered); return true; }
      }
    }
    this.focus(next.el);
    return true;
  };

  BC.findNext = findNext;
  BC.FocusManager = FocusManager;
})(this);
