/* BitChord TV: spatial navigation for the remote's arrow keys. Geometry is pure. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};

  var AREAS_SELECTOR = '#rail, #main, #bar';

  function center(r) { return { x: r.left + r.width / 2, y: r.top + r.height / 2 }; }

  /** Gap between two spans; 0 when they overlap. */
  function gap(a, aLen, b, bLen) { return Math.max(0, Math.max(a, b) - Math.min(a + aLen, b + bLen)); }

  /**
   * The rectangle to move to from `from` in direction `dir`.
   * Up/down take the nearest row, so no row is ever skipped, then the closest
   * item in it. Left/right stay on the row; `loose` also allows leaving it.
   */
  function findNext(from, candidates, dir, loose) {
    var fc = center(from), vertical = dir === 'up' || dir === 'down';
    var beyond = [], i;
    for (i = 0; i < candidates.length; i++) {
      var r = candidates[i].rect;
      if (!r || (r.width === 0 && r.height === 0)) { continue; }
      var main, cross, rc = center(r);
      if (vertical) {
        main = dir === 'down' ? r.top - (from.top + from.height) : from.top - (r.top + r.height);
        if (main < -Math.min(from.height, r.height) / 2) { continue; }
        if (dir === 'down' ? rc.y <= fc.y : rc.y >= fc.y) { continue; }
        cross = gap(from.left, from.width, r.left, r.width) * 10 + Math.abs(rc.x - fc.x);
      } else {
        main = dir === 'right' ? r.left - (from.left + from.width) : from.left - (r.left + r.width);
        if (main < -Math.min(from.width, r.width) / 2) { continue; }
        if (dir === 'right' ? rc.x <= fc.x : rc.x >= fc.x) { continue; }
        var apart = gap(from.top, from.height, r.top, r.height);
        if (apart > 0 && !loose) { continue; }
        cross = apart * 10 + Math.abs(rc.y - fc.y) * 0.25;
      }
      beyond.push({ c: candidates[i], main: Math.max(0, main), cross: cross });
    }
    var nearest = Infinity;
    for (i = 0; i < beyond.length; i++) { nearest = Math.min(nearest, beyond[i].main); }
    var best = null, score = Infinity;
    for (i = 0; i < beyond.length; i++) {
      if (vertical && beyond[i].main > nearest + 40) { continue; }
      var s = vertical ? beyond[i].cross : beyond[i].main + beyond[i].cross;
      if (s < score) { score = s; best = beyond[i].c; }
    }
    return best;
  }

  /** DOM-facing focus manager. `scope` returns the element whose `.focusable` children are live. */
  function FocusManager(doc, scope) {
    this.doc = doc;
    this.scope = scope;
    this.current = null;
    this.memory = {}; // focus memory per [data-zone], outside the page
    this.page = {};   // the same for the open page; app.js swaps it per page
  }

  FocusManager.prototype.items = function () {
    var root = this.scope();
    if (!root) { return []; }
    var nodes = root.querySelectorAll('.focusable');
    var out = [];
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i];
      if (n.parentNode && n.parentNode.classList && n.parentNode.classList.contains('off')) { continue; } // vlist.js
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
    this.stepped = null; // move() notes its own step again
    el.classList.add('focused');
    var zone = el.closest ? el.closest('[data-zone]') : null;
    var area = el.closest ? el.closest(AREAS_SELECTOR) : null;
    var into = area && area.id === 'main' ? this.page : this.memory;
    if (zone) { into[zone.getAttribute('data-zone')] = el.getAttribute('data-key') || null; }
    if (area) { into['area:' + area.id] = el.getAttribute('data-key') || null; }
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

  // The shell's three areas. Moving stays inside one until its edge.
  var AREAS = AREAS_SELECTOR;
  var EXITS = {
    main: { left: ['rail'], down: ['bar'] },
    rail: { right: ['main', 'bar'], down: ['bar'] },
    bar: { left: ['rail'], up: ['main', 'rail'] }
  };

  FocusManager.prototype._nearest = function (list, dir, loose) {
    var from = this.current.getBoundingClientRect();
    var cands = [];
    for (var i = 0; i < list.length; i++) {
      if (list[i] !== this.current) { cands.push({ el: list[i], rect: list[i].getBoundingClientRect() }); }
    }
    var hit = findNext(from, cands, dir, loose);
    return hit ? hit.el : null;
  };

  function hasClass(el, name) { return !!(el.classList && el.classList.contains(name)); }

  function areaOf(el) {
    var a = el.closest ? el.closest(AREAS) : null;
    return a ? a.id : null;
  }

  /** Where focus lands when it enters an area: where it was, or a sensible start. */
  FocusManager.prototype._enter = function (area, list) {
    var inside = list.filter(function (el) { return areaOf(el) === area; });
    if (!inside.length) { return null; }
    var key = (area === 'main' ? this.page : this.memory)['area:' + area];
    var find = function (test) { return inside.filter(test)[0]; };
    if (area === 'rail') { return find(function (el) { return el.classList.contains('active'); }) || inside[0]; }
    return find(function (el) { return key && el.getAttribute('data-key') === key; }) ||
      find(function (el) { if (area === 'bar') { return el.getAttribute('data-key') === 'bar-toggle'; }
        var r = el.getBoundingClientRect(); return r.top >= 0 && r.left >= 0; }) || inside[0];
  };

  FocusManager.prototype.move = function (dir) {
    var list = this.items();
    if (!list.length) { return false; }
    if (!this.current || list.indexOf(this.current) < 0) { this.focus(list[0]); return true; }
    var area = areaOf(this.current);
    var pool = area ? list.filter(function (el) { return areaOf(el) === area; }) : list;
    var vertical = dir === 'up' || dir === 'down';
    var next = null;
    var from = this.current;
    // Straight back the way you came: Up after Down returns to the same card.
    var last = this.stepped;
    if (vertical && last && last.to === from && last.dir === (dir === 'up' ? 'down' : 'up') && list.indexOf(last.from) >= 0 && areaOf(last.from) === area) {
      this.focus(last.from);
      this.stepped = { from: from, to: last.from, dir: dir };
      return true;
    }
    if (vertical) {
      // Down and up go to the row itself, not its "…" button, and Down passes a
      // shelf's "See all" for the covers (Up from them reaches it).
      var inMore = hasClass(this.current, 'row-more');
      var main = pool.filter(function (el) {
        return (inMore || !hasClass(el, 'row-more')) && !(dir === 'down' && el.closest && el.closest('.shelf-head'));
      });
      // Side-by-side forms: stay in the column.
      var column = this.current.closest ? this.current.closest('[data-column]') : null;
      if (column) { next = this._nearest(main.filter(function (el) { return column.contains(el); }), dir, false); }
      if (!next) { next = this._nearest(main, dir, false); }
    }
    if (!next) { next = this._nearest(pool, dir, false); }
    // Left out of a side panel lands on the named button, not on the seek bar
    // where the next Left would rewind the song.
    var panel = !next && dir === 'left' && this.current.closest ? this.current.closest('[data-left]') : null;
    if (panel) { next = list.filter(function (el) { return el.getAttribute('data-key') === panel.getAttribute('data-left'); })[0] || null; }
    if (!next && !area) { next = this._nearest(pool, dir, true); }
    if (!next && area) {
      // At the top of a page, show the heading above the first control.
      if (area === 'main' && dir === 'up') { this.doc.getElementById('main').scrollTop = 0; }
      var exits = (EXITS[area] || {})[dir] || [];
      for (var i = 0; i < exits.length && !next; i++) { next = this._enter(exits[i], list); }
    }
    if (!next) { return false; }
    // Entering another row restores the item last focused there.
    var zoneEl = next.closest ? next.closest('[data-zone]') : null;
    var fromZone = this.current.closest ? this.current.closest('[data-zone]') : null;
    if (zoneEl && zoneEl !== fromZone && areaOf(next) !== 'rail') {
      if (zoneEl.getAttribute('data-enter') === 'first') {
        // A list beside the controls (Up next) is always entered at its top.
        next = list.filter(function (el) { return zoneEl.contains(el); })[0] || next;
      } else {
        var key = (areaOf(next) === 'main' ? this.page : this.memory)[zoneEl.getAttribute('data-zone')];
        if (key) {
          var remembered = zoneEl.querySelector('[data-key="' + key.replace(/"/g, '') + '"]');
          if (remembered && hasClass(remembered, 'row-more') && !hasClass(this.current, 'row-more')) { remembered = remembered.previousElementSibling; }
          if (remembered && list.indexOf(remembered) >= 0) { next = remembered; }
        }
      }
    }
    this.focus(next);
    this.stepped = { from: from, to: next, dir: dir };
    return true;
  };

  BC.findNext = findNext;
  BC.FocusManager = FocusManager;
})(this);
