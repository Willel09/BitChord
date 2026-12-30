/* BitChord TV: keeps long song lists light. Rows far from the focused one are taken
 * out of layout (display: none) and replaced by padding, so a 600-song playlist costs
 * the TV about as much as a 40-song one. The rows stay in the document: queries by
 * data-key, highlighting and appending keep working, whoever renders the list.
 *
 * Needs equal row heights inside one list; theme.css sets them. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};

  var MIN = 50;      // shorter lists are left alone
  var AROUND = 24;   // rows kept on each side of the focused one
  var SPARE = 12;    // move the window when fewer than this are left; a screen shows 10

  /** The rows [first, last) to keep for focus on `at`; the old window while it is good. */
  function windowFor(at, count, old) {
    if (old && at >= old.first && at < old.last &&
        (old.first === 0 || at - old.first >= SPARE) && (old.last >= count || old.last - at > SPARE)) {
      return { first: old.first, last: Math.min(old.last, count) };
    }
    return { first: Math.max(0, at - AROUND), last: Math.min(count, at + AROUND + 1) };
  }

  /**
   * @param main   the scrolling page container
   * @param focus  BC.FocusManager; its focus() first brings the target back into layout
   */
  function install(main, focus) {
    function indexIn(list, row) {
      var main = row.querySelector('[data-index]');
      var guess = main ? parseInt(main.getAttribute('data-index'), 10) : -1;
      return list.children[guess] === row ? guess : Array.prototype.indexOf.call(list.children, row);
    }

    function reset(list) {
      var off = list.querySelectorAll('.row.off');
      for (var i = 0; i < off.length; i++) { off[i].classList.remove('off'); }
      list.style.paddingTop = list.style.paddingBottom = '';
      list.bcWindow = null;
    }

    /** Row distance and the gap in it, from two neighbours that are in layout. */
    function pitchOf(list, i) {
      var a = list.children[i].getBoundingClientRect(), b = list.children[i + 1].getBoundingClientRect();
      return { row: b.top - a.top, gap: b.top - a.bottom };
    }

    function update(list, at) {
      var rows = list.children, count = rows.length, old = list.bcWindow, i;
      if (count < MIN) { if (old) { reset(list); } return; }
      if (!old) {
        for (i = 0; i < count; i++) { if (!rows[i].classList.contains('row')) { return; } } // headings in between
      }
      var next = windowFor(at, count, old);
      if (old && next.first === old.first && next.last === old.last && old.count === count) { return; }
      var from = old || { first: 0, last: count, count: count };
      for (i = from.first; i < from.last; i++) { if (i < next.first || i >= next.last) { rows[i].classList.add('off'); } }
      for (i = Math.max(from.last, from.count); i < count; i++) { if (i >= next.last) { rows[i].classList.add('off'); } }
      for (i = next.first; i < next.last; i++) { if (i < from.first || i >= from.last) { rows[i].classList.remove('off'); } }
      // Measured after hiding, so a new list is never laid out whole.
      next.pitch = old ? old.pitch : pitchOf(list, next.first);
      next.count = count;
      if (!(next.pitch.row > 0)) { reset(list); return; } // not on screen yet
      // A hidden first row still gives the first visible one its gap.
      list.style.paddingTop = next.first ? (next.first * next.pitch.row - next.pitch.gap) + 'px' : '';
      list.style.paddingBottom = next.last < count ? (count - next.last) * next.pitch.row + 'px' : '';
      list.bcWindow = next;
    }

    /** Every list on the page, for focus on `el` (or nothing). */
    function around(el) {
      var lists = main.getElementsByClassName('list');
      for (var i = 0; i < lists.length; i++) {
        var list = lists[i];
        if (list.children.length < MIN && !list.bcWindow) { continue; }
        var row = el && list.contains(el) ? el : null;
        while (row && row.parentNode !== list) { row = row.parentNode; }
        if (row) { update(list, Math.max(0, indexIn(list, row))); continue; }
        // Focus above the list enters at its start, focus below it at its end.
        var below = el && main.contains(el) && (list.compareDocumentPosition(el) & 4);
        if (below) { update(list, list.children.length - 1); }
        else if (el && main.contains(el)) { update(list, 0); }
        else { update(list, list.bcWindow ? Math.min(list.children.length - 1, Math.floor((list.bcWindow.first + list.bcWindow.last) / 2)) : 0); }
      }
    }

    var plain = focus.focus;
    focus.focus = function (el, opts) {
      if (el && main.contains(el)) { around(el); }
      return plain.call(this, el, opts);
    };

    // New pages and appended rows, before they are ever laid out.
    if (root.MutationObserver) {
      new root.MutationObserver(function () {
        around(focus.current && main.contains(focus.current) ? focus.current : null);
      }).observe(main, { childList: true, subtree: true });
    }
    return { update: around };
  }

  BC.VList = { install: install, windowFor: windowFor };
})(this);
