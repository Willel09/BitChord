/* BitChord TV: shows the last home page at once and refreshes it behind. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var KEY = 'bitchord.tv.home.v1';
  var FRESH_MS = 10 * 60000; // going back to Home within this asks nothing

  function hasCards(res) { return !!res && /class="(card|quick) /.test(res.html); }

  /**
   * Wraps the home view.
   * @param o.storage  localStorage
   * @param o.owner()  whose home this is; a copy made for another owner is ignored
   * @param o.swap(res)  show a newer page. Returns false when the listener is already
   *                     using the old one; it is then kept for the next visit.
   * @param o.now      clock, for tests
   */
  function home(view, o) {
    var now = o.now || Date.now;
    var kept = null; // {owner, at, res}

    function read(owner) {
      if (kept && kept.owner === owner) { return kept; }
      try {
        var saved = JSON.parse(o.storage.getItem(KEY) || 'null');
        if (saved && saved.owner === owner && saved.html) {
          return { owner: owner, at: 0, res: { html: saved.html, state: { lists: saved.lists || {} } } };
        }
      } catch (e) { /* unreadable: load it fresh */ }
      return null;
    }

    function keep(owner, page) {
      if (!hasCards(page)) { return; }
      // "Resume <song>" is only true now; the player bar has the same button.
      var res = { html: page.html.replace(/<div [^>]*data-key="hero-np">.*?<\/div>/, ''), state: page.state, after: page.after };
      kept = { owner: owner, at: now(), res: res };
      try {
        o.storage.setItem(KEY, JSON.stringify({ owner: owner, html: res.html, lists: (res.state && res.state.lists) || {} }));
      } catch (e) { /* storage full: this run still has it */ }
    }

    function show(params) {
      if (params && params.chip) { return view(params); }
      var owner = o.owner();
      var old = read(owner);
      if (old && now() - old.at < FRESH_MS) { return Promise.resolve(old.res); }
      var fresh = view(params).then(function (res) {
        if (o.owner() === owner) { keep(owner, res); }
        return res;
      });
      if (!old) { return fresh; }
      fresh.then(function (res) {
        if (o.owner() === owner) { o.swap(res, old.res); }
      }, function () { /* offline: the old page stays, and playing reports the error */ });
      return Promise.resolve(old.res);
    }

    /** Something on it has changed (a playlist renamed or deleted): load it anew. */
    show.expire = function () { kept = null; clear(o.storage); };
    return show;
  }

  /** Forget the copy, e.g. when the sign-in is removed. */
  function clear(storage) { try { storage.removeItem(KEY); } catch (e) { /* no storage */ } }

  BC.Warm = { home: home, clear: clear, KEY: KEY };
})(this);
