/* BitChord TV: covers at the size they are drawn, and colours taken from them.
 * Colours come from drawing the cover onto a tiny canvas that CSS stretches: soft
 * like a blur, but painted once instead of filtered on every frame. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};

  // Twice the drawn size at most; TVs lay the page out at 1920x1080.
  var SIZES = { tiny: 120, small: 120, square: 320, round: 320, large: 544, huge: 720 };

  /** The same cover, no larger than class list `cls` needs. Other hosts are left alone. */
  function sized(src, cls) {
    if (!src) { return src; }
    var want = 320, words = String(cls || '').split(' ');
    // "square large" is drawn large: the last known word wins.
    for (var i = 0; i < words.length; i++) { if (SIZES.hasOwnProperty(words[i])) { want = SIZES[words[i]]; } }
    if (words.indexOf('large') >= 0) { want = SIZES.large; }
    return String(src).replace(/=w\d+-h\d+/, '=w' + want + '-h' + want);
  }

  /** Loads a small copy a moment later, so the page or song change goes first. */
  function loadLater(src, done) {
    setTimeout(function () {
      var img = new root.Image();
      img.onload = function () { done(img); };
      img.src = sized(src, 'tiny');
    }, 200);
  }

  function canvasIn(box, cls, w, h) {
    var c = box.querySelector('canvas');
    if (!c) {
      c = root.document.createElement('canvas');
      c.className = cls;
      c.width = w;
      c.height = h;
      box.insertBefore(c, box.firstChild);
    }
    return c;
  }

  /** The blurred cover behind Now Playing. */
  function backdrop(box, src) {
    var c = canvasIn(box, 'np-wash', 96, 54);
    box.bcSrc = src;
    if (!src) { c.width = 96; return; } // clears it
    loadLater(src, function (img) {
      if (box.bcSrc !== src) { return; }
      var g = c.getContext('2d');
      g.filter = 'blur(9px) saturate(1.4)';
      g.drawImage(img, -20, -41, 136, 136); // past the edges, so the blur has no dark rim
      g.filter = 'none';
    });
  }

  /** A page header's tint: the cover's average colour, more saturated. */
  function tint(page) {
    var img = page.querySelector('.detail-head .art img');
    if (!img || page.querySelector('.page-wash')) { return; }
    var c = canvasIn(page, 'page-wash', 1, 1);
    loadLater(img.src, function (cover) {
      var g = c.getContext('2d');
      g.imageSmoothingQuality = 'high';
      g.drawImage(cover, 0, 0, 1, 1);
      g.globalCompositeOperation = 'saturation'; // greys stay grey
      g.fillStyle = 'hsl(0, 55%, 50%)';
      g.fillRect(0, 0, 1, 1);
      c.className = 'page-wash on';
    });
  }

  function eager(list, from, count) {
    for (var i = from, n = 0; i < list.length && n < count; i++, n++) { if (list[i].loading === 'lazy') { list[i].loading = 'eager'; } }
  }

  /** Covers load lazily; fetch the ones the next presses will reach. */
  function ahead(el) {
    var box = el.closest('.shelf-row, .grid, .list, .quicks');
    if (!box) { return; }
    var covers = box.querySelectorAll(box.classList.contains('list') ? '.row:not(.off) img' : 'img');
    var at = 0;
    while (at < covers.length && (el.compareDocumentPosition(covers[at]) & 2)) { at++; } // before el
    eager(covers, at, 16);
    var next = box.closest('.shelf') || box;
    for (var i = 0; i < 2 && next; i++) {
      next = next.nextElementSibling;
      if (next) { eager(next.getElementsByTagName('img'), 0, 7); }
    }
  }

  function install(main, focus) {
    if (!root.MutationObserver) { return; }
    var plain = focus.focus, timer = null;
    focus.focus = function (el, opts) {
      plain.call(this, el, opts);
      clearTimeout(timer);
      if (el && main.contains(el)) { timer = setTimeout(function () { ahead(el); }, 60); }
    };
    new root.MutationObserver(function () {
      var page = main.firstElementChild;
      if (page && page.classList.contains('detail')) { tint(page); }
    }).observe(main, { childList: true });
  }

  BC.Art = { sized: sized, backdrop: backdrop, install: install };
})(this);
