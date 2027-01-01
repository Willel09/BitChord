/* BitChord TV: screens, remote control and wiring. ES5 for older Tizen web engines. */
(function (root) {
  'use strict';
  var BC = root.BC;
  var doc = root.document;
  if (!doc || !BC) { return; } // loaded outside a browser (syntax checks in tests)

  // Element.closest for older Tizen engines.
  if (!Element.prototype.matches) {
    Element.prototype.matches = Element.prototype.webkitMatchesSelector || Element.prototype.msMatchesSelector;
  }
  if (!Element.prototype.closest) {
    Element.prototype.closest = function (sel) {
      for (var el = this; el && el.nodeType === 1; el = el.parentElement) { if (el.matches(sel)) { return el; } }
      return null;
    };
  }

  var esc = BC.escape;
  var $ = function (id) { return doc.getElementById(id); };
  var PAGE = 60;

  var settings = new BC.Settings(root.localStorage);
  var keys = new BC.Keys();
  var api = new BC.Api({ base: settings.get('host'), token: settings.get('token') });
  // The TV's background service that relays YouTube calls (service/service.js).
  function startRelay() {
    try {
      var id = root.tizen.application.getCurrentApplication().appInfo.packageId + '.Service';
      root.tizen.application.launchAppControl(
        new root.tizen.ApplicationControl('http://tizen.org/appcontrol/operation/service'), id,
        function () {}, function () {});
    } catch (e) { /* not on a TV */ }
  }

  var youtube = new BC.YouTube({ store: settings, startRelay: startRelay });
  var companion = api;
  var queue = new BC.Queue();
  // 'youtube' plays straight from YouTube Music, 'computer' from the companion.
  var mode = settings.get('mode') === 'youtube' ? 'youtube' : 'computer';
  if (mode === 'youtube') { api = youtube; }
  var player = new BC.Player($('audio'), api, queue);
  // The queue survives a restart; the sleep timer pauses the music once.
  var saved = BC.Resume.install({ player: player, queue: queue, storage: root.localStorage,
    owner: function () { return mode + ':' + (mode === 'youtube' ? youtube.signedInWith() || '' : companion.base); } });
  var sleep = new BC.Sleep(player, { onChange: function (slept) {
    renderSleep();
    if (slept) { toast(BC.t('Sleep timer: the music is paused.'), 6000); }
  } });
  var lyricsSource = new BC.Lyrics(youtube);
  var covers = new BC.Canvas.View({
    canvas: new BC.Canvas({ youtube: youtube, store: settings }),
    player: player, box: $('np-art'), doc: doc, store: settings,
    onBlocked: function () { toast(BC.t('This TV cannot play animated covers with music, so they are now off.'), 6000); }
  });
  var coversLabel = function () { return covers.enabled() ? BC.t('Animated covers: On') : BC.t('Animated covers: Off'); };
  var coversButton = function () {
    return '<div class="btn focusable" data-action="canvas-toggle" data-key="set-canvas">' + coversLabel() + '</div>';
  };
  var isYouTube = function () { return mode === 'youtube'; };

  var app = {
    view: null,        // {name, params, state}
    history: [],
    navToken: 0,
    layer: 'setup',    // setup | shell | player | sheet
    sheetReturn: null
  };

  var focus = new BC.FocusManager(doc, function () {
    if (app.layer === 'sheet') { return $('sheet'); }
    if (app.layer === 'player') { return $('player'); }
    if (app.layer === 'setup') { return $('setup'); }
    return $('shell');
  });

  // ------------------------------------------------------------------
  // Small helpers
  // ------------------------------------------------------------------
  var toastTimer = null;
  function toast(text, ms) {
    var t = $('toast');
    t.textContent = text;
    t.className = 'show';
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { t.className = ''; }, ms || 2600);
  }

  function artHtml(url, label, cls) {
    var src = BC.Art.sized(api.media(url), cls);
    var letter = esc((label || '?').replace(/^(the|a|an)\s+/i, '').charAt(0).toUpperCase() || '?');
    return '<div class="art ' + (cls || '') + '" data-letter="' + letter + '">' +
      (src ? '<img loading="lazy" decoding="async" src="' + esc(src) + '" alt="" onerror="this.parentNode.removeChild(this)">' : '') + '</div>';
  }

  function setArt(el, url, label) {
    var src = BC.Art.sized(api.media(url), el.className);
    el.setAttribute('data-letter', (label || '?').charAt(0).toUpperCase());
    el.innerHTML = src ? '<img src="' + esc(src) + '" alt="" onerror="this.parentNode.removeChild(this)">' : '';
  }

  function message(title, body, action) {
    return '<div class="empty-state"><h2>' + esc(title) + '</h2><p>' + esc(body) + '</p>' +
      (action ? '<div class="btn focusable" data-action="' + action.action + '" data-key="empty-act">' + esc(action.label) + '</div>' : '') + '</div>';
  }

  function errorText(err) {
    if (!err) { return BC.t('Something went wrong.'); }
    return BC.t(err.message || String(err));
  }

  // ------------------------------------------------------------------
  // Markup builders
  // ------------------------------------------------------------------
  function albumCard(a, i, zone) {
    return '<div class="card focusable" data-action="album" data-id="' + esc(a.id) + '" data-index="' + i + '" data-key="' + zone + '-a-' + esc(a.id) + '">' +
      artHtml(a.artUrl, a.title, 'square') +
      '<div class="card-title">' + esc(a.title) + '</div><div class="card-sub">' + esc(a.artist) + (a.year ? ' · ' + a.year : '') + '</div></div>';
  }

  var LIKED_ART = '<div class="art square liked"><i class="ic ic-thumb"></i></div>';

  function quickTile(p, i) {
    return '<div class="quick focusable" data-action="playlist" data-id="' + esc(p.id) + '" data-key="quick-' + i + '">' +
      (p.liked ? LIKED_ART : artHtml(p.artUrl, p.title, 'square')) + '<span>' + esc(p.title) + '</span></div>';
  }

  function greeting() {
    var h = new Date().getHours();
    return h < 12 ? BC.t('Good morning') : h < 18 ? BC.t('Good afternoon') : BC.t('Good evening');
  }

  function playlistCard(p, i, zone) {
    return '<div class="card focusable" data-action="playlist" data-id="' + esc(p.id) + '" data-index="' + i + '" data-key="' + zone + '-p-' + esc(p.id) + '">' +
      (p.liked ? LIKED_ART : artHtml(p.artUrl, p.title, 'square')) +
      '<div class="card-title">' + esc(p.title) + '</div><div class="card-sub">' + esc(p.trackCount === undefined ? p.subtitle : BC.plural(p.trackCount, 'song')) + '</div></div>';
  }

  function artistCard(r, i, zone) {
    return '<div class="card artist focusable" data-action="artist" data-id="' + esc(r.id) + '" data-index="' + i + '" data-key="' + zone + '-r-' + esc(r.id) + '">' +
      artHtml(r.artUrl, r.name, 'round') +
      '<div class="card-title">' + esc(r.name) + '</div><div class="card-sub">' + BC.plural(r.albumCount, 'album') + '</div></div>';
  }

  function byline(t) { return t.album ? t.artist + ' · ' + t.album : t.artist; }

  function trackRow(t, i, list, opts) {
    opts = opts || {};
    var cur = player.current();
    var playing = cur && cur.id === t.id;
    return '<div class="row' + (playing ? ' playing' : '') + '" data-track="' + esc(t.id) + '">' +
      '<div class="row-main focusable" data-action="play" data-list="' + list + '" data-index="' + i + '" data-key="' + list + '-t-' + i + '">' +
      (opts.number ? '<span class="row-num">' + (t.trackNumber || i + 1) + '</span>' : '') +
      (opts.art ? artHtml(t.artUrl, t.album || t.title, 'tiny') : '') +
      '<span class="row-text"><span class="row-title">' + esc(t.title) + '</span>' +
      '<span class="row-sub">' + esc(opts.hideArtist ? t.format : byline(t)) + '</span></span>' +
      '<span class="row-dur">' + (t.duration ? BC.formatTime(t.duration) : '') + '</span></div>' +
      '<div class="row-more focusable" data-action="more" data-list="' + list + '" data-index="' + i + '" data-key="' + list + '-m-' + i + '" title="' + BC.t('More') + '"><i class="ic ic-more"></i></div>' +
      '</div>';
  }

  var ROWS = 100; // rows drawn at a time; the rest follow as focus nears the end

  /** The first rows of a long list; `more` draws the rest into the same list. */
  function firstRows(tracks, opts) {
    var more = { tracks: tracks, opts: opts, drawn: Math.min(ROWS, tracks.length) };
    var html = '';
    for (var i = 0; i < more.drawn; i++) { html += trackRow(tracks[i], i, 'tracks', opts(tracks[i])); }
    return { html: html, more: more };
  }

  function drawRows(upTo) {
    var more = app.view && app.view.state && app.view.state.more;
    var box = more && $('main').querySelector('.list');
    if (!box) { return; }
    var html = '';
    for (; more.drawn < Math.min(upTo, more.tracks.length); more.drawn++) { html += trackRow(more.tracks[more.drawn], more.drawn, 'tracks', more.opts(more.tracks[more.drawn])); }
    if (html) { box.insertAdjacentHTML('beforeend', html); }
  }

  function shelf(title, items, builder, zone, more) {
    if (!items.length) { return ''; }
    var html = '<section class="shelf"><div class="shelf-head"><h2>' + esc(title) + '</h2>' +
      (more ? '<div class="link focusable" data-action="nav" data-view="' + more + '" data-key="' + zone + '-all">' + BC.t('See all') + '</div>' : '') +
      '</div><div class="shelf-row scroll-x" data-zone="' + zone + '">';
    for (var i = 0; i < items.length; i++) { html += builder(items[i], i, zone); }
    return html + '</div></section>';
  }

  // ------------------------------------------------------------------
  // Views. Each returns a Promise of {html, state}.
  // ------------------------------------------------------------------
  var views = {};

  views.home = function () {
    return Promise.all([
      api.library(),
      api.albums({ sort: 'recent', limit: 20 }),
      api.albums({ limit: 20 }),
      api.artists({ limit: 20 }),
      api.playlists().then(null, function () { return { items: [] }; }) // older companion
    ]).then(function (r) {
      var lib = r[0];
      if (!lib.tracks) {
        return { html: '<div class="page">' + message(lib.scanning ? BC.t('Scanning your library') : BC.t('No music found'),
          lib.scanning ? BC.t('The companion is still reading your music folders. This takes a moment the first time.')
            : BC.t('The companion found no audio files. Check the --music folder it was started with.'),
          { action: 'reload', label: BC.t('Refresh') }) + '</div>' };
      }
      var cur = player.current();
      var html = '<div class="page home">' +
        '<header class="hero" data-zone="hero"><div class="hero-text"><div class="kicker">' + BC.t('Your library') + '</div>' +
        '<h1>' + esc(BC.plural(lib.tracks, 'song')) + '</h1><p>' + esc(BC.plural(lib.albums, 'album') + ' · ' + BC.plural(lib.artists, 'artist')) + '</p></div>' +
        '<div class="hero-actions"><div class="btn primary focusable" data-action="shuffle-library" data-key="hero-shuffle"><i class="ic ic-shuffle"></i>' + BC.t('Shuffle all') + '</div>' +
        (cur ? '<div class="btn focusable" data-action="now-playing" data-key="hero-np"><i class="ic ic-play"></i>' + esc(BC.t('Resume {0}', cur.title)) + '</div>' : '') +
        '<div class="btn focusable" data-action="nav" data-view="search" data-key="hero-search"><i class="ic ic-search"></i>' + BC.t('Search') + '</div></div></header>' +
        shelf(BC.t('Playlists'), r[4].items, playlistCard, 'playlists', 'playlists') +
        shelf(BC.t('Recently added'), r[1].items, albumCard, 'recent', 'albums') +
        shelf(BC.t('Albums'), r[2].items, albumCard, 'albums', 'albums') +
        shelf(BC.t('Artists'), r[3].items, artistCard, 'artists', 'artists') +
        '</div>';
      return { html: html };
    });
  };

  function pagedGrid(kind, title) {
    return function () {
      var load = kind === 'albums' ? api.albums({ limit: PAGE }) : kind === 'artists' ? api.artists({ limit: PAGE }) : api.tracks({ limit: PAGE });
      return load.then(function (res) {
        var state = { kind: kind, items: res.items, total: res.total, lists: {} };
        if (kind === 'songs') { state.lists.songs = state.items; }
        var head = '<div class="page"><header class="page-head" data-zone="head"><h1>' + esc(title) + '</h1><span class="count">' + esc(String(res.total)) + '</span>' +
          (kind === 'songs' && res.total ? '<div class="btn primary focusable" data-action="shuffle-library" data-key="songs-shuffle"><i class="ic ic-shuffle"></i>' + BC.t('Shuffle all') + '</div>' : '') +
          '</header>';
        if (!res.total) { return { html: head + message(BC.t('Nothing here yet'), BC.t('Add music to the companion\'s folders, then choose Rescan in Settings.')) + '</div>', state: state }; }
        var body = kind === 'songs' ? '<div class="list" id="paged" data-zone="list">' : '<div class="grid' + (kind === 'artists' ? ' artists' : '') + '" id="paged" data-zone="grid">';
        body += pageItems(state, res.items, 0);
        return { html: head + body + '</div></div>', state: state };
      });
    };
  }

  function pageItems(state, items, start) {
    var html = '';
    for (var i = 0; i < items.length; i++) {
      var n = start + i;
      if (state.kind === 'albums') { html += albumCard(items[i], n, 'grid'); }
      else if (state.kind === 'artists') { html += artistCard(items[i], n, 'grid'); }
      else { html += trackRow(items[i], n, 'songs', { art: true }); }
    }
    return html;
  }

  function maybeLoadMore(el) {
    var v = app.view;
    if (!v || !v.state || !v.state.kind || v.state.loading) { return; }
    var idx = parseInt(el.getAttribute('data-index'), 10);
    var st = v.state;
    if (isNaN(idx) || st.items.length >= st.total || idx < st.items.length - 18) { return; }
    st.loading = true;
    var token = app.navToken;
    var call = st.kind === 'albums' ? api.albums({ offset: st.items.length, limit: PAGE })
      : st.kind === 'artists' ? api.artists({ offset: st.items.length, limit: PAGE })
        : api.tracks({ offset: st.items.length, limit: PAGE });
    call.then(function (res) {
      st.loading = false;
      if (token !== app.navToken) { return; }
      var start = st.items.length;
      st.items = st.items.concat(res.items);
      if (st.kind === 'songs') { st.lists.songs = st.items; }
      var box = $('paged');
      if (box) { box.insertAdjacentHTML('beforeend', pageItems(st, res.items, start)); }
    }, function () { st.loading = false; });
  }

  views.albums = pagedGrid('albums', BC.t('Albums'));
  views.artists = pagedGrid('artists', BC.t('Artists'));
  views.songs = pagedGrid('songs', BC.t('Songs'));

  views.playlists = function () {
    return api.playlists().then(function (res) {
      var html = '<div class="page"><header class="page-head" data-zone="head"><h1>' + BC.t('Playlists') + '</h1><span class="count">' + res.items.length + '</span></header>';
      if (!res.items.length) {
        return { html: html + message(BC.t('No playlists yet'), BC.t('Put .m3u playlist files in your music folder, then choose Rescan in Settings.')) + '</div>' };
      }
      html += '<div class="grid" data-zone="grid">';
      for (var i = 0; i < res.items.length; i++) { html += playlistCard(res.items[i], i, 'grid'); }
      return { html: html + '</div></div>' };
    });
  };

  views.playlist = function (p) {
    return api.playlist(p.id).then(function (pl) {
      var html = '<div class="page detail"><header class="detail-head" data-zone="head">' + (pl.liked ? '<div class="art square large liked"><i class="ic ic-thumb"></i></div>' : artHtml(pl.artUrl, pl.title, 'square large')) +
        '<div class="detail-text"><div class="kicker">' + BC.t('Playlist') + '</div><h1>' + esc(pl.title) + '</h1>' +
        '<div class="detail-sub">' + esc(BC.plural(pl.trackCount, 'song')) + '</div>' +
        '<div class="detail-actions"><div class="btn primary focusable" data-action="play-all" data-list="tracks" data-key="pl-play"><i class="ic ic-play"></i>' + BC.t('Play') + '</div>' +
        '<div class="btn focusable" data-action="shuffle-all" data-list="tracks" data-key="pl-shuffle"><i class="ic ic-shuffle"></i>' + BC.t('Shuffle') + '</div>' +
        '<div class="btn focusable" data-action="queue-all" data-list="tracks" data-key="pl-queue"><i class="ic ic-queue"></i>' + BC.t('Add to queue') + '</div></div></div></header>' +
        '<div class="list" data-zone="list">';
      var rows = firstRows(pl.tracks, function () { return { art: true }; });
      html += rows.html;
      return { html: html + '</div></div>', state: { lists: { tracks: pl.tracks }, title: pl.title, more: rows.more }, focusKey: 'pl-play' };
    });
  };

  views.album = function (p) {
    return api.album(p.id).then(function (a) {
      var html = '<div class="page detail">' +
        '<header class="detail-head" data-zone="head">' + artHtml(a.artUrl, a.title, 'square large') +
        '<div class="detail-text"><div class="kicker">' + BC.t('Album') + '</div><h1>' + esc(a.title) + '</h1>' +
        '<div class="detail-sub"><span class="link focusable" data-action="artist" data-id="' + esc(a.artistId) + '" data-key="album-artist">' + esc(a.artist) + '</span>' +
        (a.year ? ' · ' + a.year : '') + ' · ' + esc(BC.plural(a.trackCount, 'song')) + ' · ' + esc(BC.formatTotal(a.duration)) + '</div>' +
        '<div class="detail-actions"><div class="btn primary focusable" data-action="play-all" data-list="tracks" data-key="album-play"><i class="ic ic-play"></i>' + BC.t('Play') + '</div>' +
        '<div class="btn focusable" data-action="shuffle-all" data-list="tracks" data-key="album-shuffle"><i class="ic ic-shuffle"></i>' + BC.t('Shuffle') + '</div>' +
        '<div class="btn focusable" data-action="queue-all" data-list="tracks" data-key="album-queue"><i class="ic ic-queue"></i>' + BC.t('Add to queue') + '</div></div></div></header>' +
        '<div class="list" data-zone="list">';
      var rows = firstRows(a.tracks, function (t) { return { number: true, hideArtist: t.artist === a.artist }; });
      html += rows.html;
      html += '</div></div>';
      return { html: html, state: { lists: { tracks: a.tracks }, title: a.title, more: rows.more }, focusKey: 'album-play' };
    });
  };

  views.artist = function (p) {
    return api.artist(p.id).then(function (r) {
      var html = '<div class="page detail">' +
        '<header class="detail-head" data-zone="head">' + artHtml(r.artUrl, r.name, 'round large') +
        '<div class="detail-text"><div class="kicker">' + BC.t('Artist') + '</div><h1>' + esc(r.name) + '</h1>' +
        '<div class="detail-sub">' + esc(BC.plural(r.albumCount, 'album') + ' · ' + BC.plural(r.trackCount, 'song')) + '</div>' +
        '<div class="detail-actions"><div class="btn primary focusable" data-action="play-all" data-list="tracks" data-key="artist-play"><i class="ic ic-play"></i>' + BC.t('Play') + '</div>' +
        '<div class="btn focusable" data-action="shuffle-all" data-list="tracks" data-key="artist-shuffle"><i class="ic ic-shuffle"></i>' + BC.t('Shuffle') + '</div></div></div></header>' +
        shelf(BC.t('Albums'), r.albums, albumCard, 'artist-albums') +
        '<section class="shelf"><div class="shelf-head"><h2>' + BC.t('Songs') + '</h2></div><div class="list" data-zone="list">';
      var rows = firstRows(r.tracks, function () { return { art: true }; });
      html += rows.html;
      html += '</div></section></div>';
      return { html: html, state: { lists: { tracks: r.tracks }, title: r.name, more: rows.more }, focusKey: 'artist-play' };
    });
  };

  var REMOTE_HELP = '<div class="settings-card"><h2>' + BC.t('Remote') + '</h2><p class="help">' + BC.t('Arrows move, OK selects, Back returns. Play/Pause, ⏮ ⏭ and ⏪ ⏩ work everywhere.') + ' ' +
    BC.t('On a song, press Right to {0} and OK for play next, add to queue and more.', '<i class="ic ic-more inline"></i>') + '</p></div>';

  views.settings = function () {
    if (isYouTube()) {
      var inn = youtube.signedIn();
      return Promise.resolve({ state: {}, html: '<div class="page settings"><header class="page-head"><h1>' + BC.t('Settings') + '</h1></header>' +
        '<div class="settings-card"><h2>YouTube Music</h2><p class="help">' + ({ google: BC.t('Signed in with Google. The sign-in is stored on this TV only. Home shows general YouTube Music picks, not yours.'), mac: BC.t('Linked with your Mac. The sign-in is stored on this TV only.') }[youtube.signedInWith()] || BC.t('Not signed in: search and public music only.')) + '</p><br>' +
        '<div class="settings-actions" data-zone="settings">' +
        (inn ? '<div class="btn danger focusable" data-action="yt-signout" data-key="set-signout">' + BC.t('Remove sign-in') + '</div>'
          : '<div class="btn primary focusable" data-action="yt-signin" data-key="set-signin">' + BC.t('Sign in with Google') + '</div>') +
        (youtube.signedInWith() === 'mac' ? '' : '<div class="btn focusable" data-action="yt-link" data-key="set-link">' + BC.t('Link with your Mac') + '</div>') +
        '<div class="btn focusable" data-action="change-server" data-key="set-server">' + BC.t('Play from a computer') + '</div>' + coversButton() + '</div></div>' +
        (player.report() ? '<div class="settings-card"><h2>' + BC.t('Playback check') + '</h2><p class="help">' + esc(player.report()) + '</p></div>' : '') +
        REMOTE_HELP + '</div>' });
    }
    return api.info().then(function (info) { return info; }, function () { return null; }).then(function (info) {
      return api.library().then(function (lib) { return [info, lib]; }, function () { return [info, null]; });
    }).then(function (r) {
      var info = r[0], lib = r[1];
      var html = '<div class="page settings"><header class="page-head"><h1>' + BC.t('Settings') + '</h1></header>' +
        '<div class="settings-card"><h2>' + BC.t('Companion') + '</h2>' +
        '<dl><dt>' + BC.t('Address') + '</dt><dd>' + esc(api.base || '') + '</dd>' +
        '<dt>' + BC.t('Computer') + '</dt><dd>' + esc(info ? info.host : BC.t('Not reachable')) + '</dd>' +
        '<dt>' + BC.t('Version') + '</dt><dd>' + esc(info ? info.version : '–') + '</dd>' +
        '<dt>' + BC.t('Library') + '</dt><dd>' + (lib ? esc(BC.plural(lib.tracks, 'song') + ', ' + BC.plural(lib.albums, 'album')) + (lib.scanning ? ' ' + BC.t('(scanning…)') : '') : '–') + '</dd></dl>' +
        '<div class="settings-actions" data-zone="settings">' +
        '<div class="btn focusable" data-action="rescan" data-key="set-rescan">' + BC.t('Rescan library') + '</div>' +
        '<div class="btn focusable" data-action="change-server" data-key="set-server">' + BC.t('Change companion') + '</div>' +
        '<div class="btn focusable" data-action="yt-browse" data-key="set-youtube">' + BC.t('Use YouTube Music') + '</div>' +
        '<div class="btn danger focusable" data-action="unpair" data-key="set-unpair">' + BC.t('Forget this TV') + '</div>' + coversButton() + '</div></div>' +
        REMOTE_HELP + '</div>';
      return { html: html, state: {} };
    });
  };

  // ------------------------------------------------------------------
  // Navigation
  // ------------------------------------------------------------------
  function saveFocus() {
    if (app.view && focus.current && $('main').contains(focus.current)) {
      app.view.focusKey = focus.current.getAttribute('data-key');
      app.view.scroll = $('main').scrollTop;
    }
  }

  function show(name, params, opts) {
    opts = opts || {};
    saveFocus();
    if (app.view && !opts.replace && !opts.back) { app.history.push(app.view); }
    if (app.history.length > 30) { app.history.shift(); }
    var view = opts.restore || { name: name, params: params || {}, state: null };
    app.view = view;
    focus.page = view.memory || (view.memory = {}); // focus memory belongs to the page
    var token = ++app.navToken;
    var main = $('main');
    markNav(name);
    main.innerHTML = '<div class="page"><div class="loading"><span></span><span></span><span></span></div></div>';
    main.scrollTop = 0;
    if (!opts.keepFocus && (!focus.current || $('main').contains(focus.current))) { focus.focusFirst('[data-view="' + name + '"]'); }
    return views[name](view.params).then(function (res) {
      if (token !== app.navToken) { return; }
      view.state = res.state || {};
      main.innerHTML = res.html;
      if (res.after) { res.after(); }
      var key = view.focusKey || res.focusKey;
      var deep = /^tracks-[tm]-(\d+)$/.exec(key || '');
      if (deep) { drawRows(+deep[1] + 20); }
      var target = key ? main.querySelector('[data-key="' + key + '"]') : null;
      if (opts.focusRail) { target = null; }
      if (!target && !opts.focusRail) { target = main.querySelector('.focusable'); }
      // A page that finishes late must not pull focus from an open player
      // or menu: OK would then press a hidden button behind it.
      var covered = app.layer && app.layer !== 'shell';
      if (view.scroll) { main.scrollTop = view.scroll; }
      if (target && !opts.focusRail && !covered) { focus.focus(target); }
      if (!target && !covered) { focus.ensure(); }
      // Search results and the like arrive later: go back to where the
      // listener was once it exists, unless they have moved on meanwhile.
      if (view.focusKey && !opts.focusRail && !main.querySelector('[data-key="' + view.focusKey + '"]')) {
        refocusLater(view.focusKey, view.scroll, token);
      }
    }, function (err) {
      if (token !== app.navToken) { return; }
      if (err && err.status === 401) { return; }
      main.innerHTML = '<div class="page">' + message(BC.t('Cannot load this page'), errorText(err), err && err.code === 'yt_music_refused' ? { action: 'yt-link', label: BC.t('Link with your Mac') } : { action: 'reload', label: BC.t('Try again') }) + '</div>';
      focus.focusFirst('[data-key="empty-act"]');
    });
  }

  function refocusLater(key, scroll, token) {
    if (!root.MutationObserver) { return; }
    var main = $('main');
    var from = focus.current;
    var watch = new root.MutationObserver(function () {
      var el = main.querySelector('[data-key="' + key + '"]');
      if (token !== app.navToken || focus.current !== from) { watch.disconnect(); return; }
      if (!el || (app.layer && app.layer !== 'shell')) { return; }
      watch.disconnect();
      main.scrollTop = scroll || 0;
      focus.focus(el);
    });
    watch.observe(main, { childList: true, subtree: true });
    setTimeout(function () { watch.disconnect(); }, 8000);
  }

  function markNav(name) {
    var navs = doc.querySelectorAll('#rail .nav');
    var group = name === 'playlist' ? 'playlists' : name === 'album' ? 'albums' : name === 'artist' ? 'artists' : name;
    for (var i = 0; i < navs.length; i++) {
      navs[i].classList.toggle('active', navs[i].getAttribute('data-view') === group);
    }
  }

  function back() {
    if (app.layer === 'sheet') { closeSheet(); return; }
    if (app.layer === 'player') { closePlayer(); return; }
    if (app.layer === 'setup') {
      if (isYouTube() || companion.token) { stopLogin(); enterShell(); return; }
      confirmExit();
      return;
    }
    // One level per press: page history, then the menu, then Home, then ask.
    var prev = app.history.pop();
    if (prev) { show(prev.name, prev.params, { back: true, restore: prev }); return; }
    if (focus.current && !$('rail').contains(focus.current)) { focus.focusFirst('#rail [data-view="' + (app.view ? app.view.name : 'home') + '"]'); return; }
    if (app.view && app.view.name !== 'home') { show('home', {}, { replace: true, focusRail: true }); focus.focusFirst('#rail [data-view="home"]'); return; }
    confirmExit();
  }

  function confirmExit() {
    openSheet(BC.t('Leave BitChord?'), BC.t('The music stops.'), [
      { label: BC.t('Stay'), run: function () {} },
      { label: BC.t('Leave'), icon: 'close', run: function () {
        saved.save();
        try { root.tizen.application.getCurrentApplication().exit(); } catch (e) { toast(BC.t('Use the Home button to leave BitChord.')); }
      } }
    ]);
  }

  // ------------------------------------------------------------------
  // Layers: setup, shell, now playing, action sheet
  // ------------------------------------------------------------------
  function setLayer(name) {
    app.layer = name;
    $('setup').hidden = name !== 'setup';
    $('shell').hidden = name === 'setup';
    $('player').hidden = name !== 'player' && !(name === 'sheet' && app.sheetReturn === 'player');
    $('sheet').hidden = name !== 'sheet';
    covers.setVisible(!$('player').hidden);
  }

  function setMode(next) {
    if (next !== mode) { player.clear(); }
    mode = next;
    api = next === 'youtube' ? youtube : companion;
    player.api = api;
    settings.set('mode', next);
    lastTrackId = null;
    lyrics = null;
    app.history = [];
    app.view = null;
    applyMode();
  }

  function applyMode() {
    var yt = isYouTube();
    ['albums', 'artists', 'songs'].forEach(function (v) { doc.querySelector('#rail [data-view="' + v + '"]').hidden = yt; });
    doc.querySelector('#rail [data-view="playlists"] span').textContent = yt ? BC.t('Library') : BC.t('Playlists');
      }

  // Linking with the Mac is provided by BC.Link (session handoff module).
  function stopLogin() {
    if (BC.Link && BC.Link.stop) { BC.Link.stop(); }
    if (BC.SignIn) { BC.SignIn.stop(); }
    $('yt-code-box').hidden = true;
    $('yt-status').textContent = '';
  }

  // BitChord's own playlists, pins and covers live on the Mac. Copy them whenever
  // it is reachable; the TV keeps the copy.
  function syncBitChord() {
    if (!companion.base || !companion.token) { return; }
    companion.bitchord().then(function (res) {
      // Imported playlists, pins, sorting and covers; absent parts keep the old copy.
      if (youtube.signedIn()) { youtube.setExtras(res); }
    }, function () { /* Mac off or older companion: keep the last copy */ });
  }

  function enterYouTube() {
    stopLogin();
    if (library) { library.forget(true); }
    setMode('youtube');
    setLayer('shell');
    show('home', {}, { replace: true });
  }

  function showSetup(status) {
    BC.Warm.clear(root.localStorage);
    stopLogin();
    setLayer('setup');
    var host = settings.get('host');
    $('setup-host').value = host ? host.replace(/^http:\/\//, '') : '';
    $('setup-pin').value = '';
    $('setup-status').textContent = status || '';
    focus.clear();
    focus.focusFirst(status || host ? (host ? '#setup-pin' : '#setup-host') : '[data-key="setup-youtube"]');
  }

  function connect() {
    var base = BC.Api.normalizeHost($('setup-host').value);
    var status = $('setup-status');
    if (!base) { status.textContent = BC.t('Enter the address the companion shows, like 192.168.1.20:8765. Only local network addresses work.'); return; }
    status.textContent = BC.t('Connecting…');
    var probe = new BC.Api({ base: base });
    probe.info().then(function (info) {
      if (!info || info.name !== 'BitChord TV Companion') { throw new BC.Api.ApiError(0, 'not_companion', 'That address is not a BitChord TV Companion.'); }
      status.textContent = BC.t('Pairing with {0}…', info.host);
      return probe.pair($('setup-pin').value, deviceName());
    }).then(function () {
      // Another companion: the old queue's track ids mean nothing there.
      if (settings.get('host') && settings.get('host') !== base) { player.clear(); }
      settings.set('host', base);
      settings.set('token', probe.token);
      companion.base = base;
      companion.token = probe.token;
      stopLogin();
      setMode('computer');
      syncBitChord();
      status.textContent = '';
      enterShell();
    }, function (err) {
      status.textContent = errorText(err);
    });
  }

  function deviceName() {
    try {
      var info = root.webapis && root.webapis.productinfo;
      if (info && info.getModel) { return 'Samsung TV ' + info.getModel(); }
    } catch (e) { /* not available */ }
    return 'Samsung TV';
  }

  /** Signed out, or no longer paired: nothing of the listener stays on screen or on the TV. */
  function forgetListener() {
    player.clear();
    if (library) { library.forget(); }
    app.view = null;
    app.history = [];
  }

  function enterShell() {
    setLayer('shell');
    if (!app.view) { show('home', {}, { replace: true }); }
    else { focus.ensure(); }
  }

  function openPlayer() {
    if (!player.current()) { toast(BC.t('Nothing is playing.')); return; }
    saveFocus();
    app.playerReturn = focus.current;
    setLayer('player');
    renderPlayer();
    renderUpNext();
    $('np-up').scrollTop = 0;
    focus.clear();
    focus.focusFirst('[data-key="np-toggle"]');
  }

  function closePlayer() {
    setLayer('shell');
    var prev = app.playerReturn;
    renderTime();
    focus.clear();
    if (prev && doc.body.contains(prev)) { focus.focus(prev); } else { focus.ensure(); }
  }

  /** `text` ({value, max}) adds a field, read back with $('sheet-input').value. */
  function openSheet(title, sub, actions, text) {
    app.sheetReturn = app.layer;
    app.sheetFocus = focus.current;
    app.sheetActions = actions;
    var html = '<div class="sheet-title">' + esc(title) + '</div>' + (sub ? '<div class="sheet-sub">' + esc(sub) + '</div>' : '') +
      (text ? '<input id="sheet-input" class="field focusable" type="text" autocomplete="off" spellcheck="false" placeholder="' + BC.t('Name') + '" maxlength="' + text.max +
        '" value="' + esc(text.value) + '" data-key="sheet-input">' : '');
    for (var i = 0; i < actions.length; i++) {
      html += '<div class="sheet-item focusable" data-action="sheet" data-index="' + i + '" data-key="sheet-' + i + '">' +
        (actions[i].icon ? '<i class="ic ic-' + actions[i].icon + '"></i>' : '') + esc(actions[i].label) + '</div>';
    }
    $('sheet-card').innerHTML = html;
    setLayer('sheet');
    focus.clear();
    focus.focusFirst();
  }

  function askText(title, value, label, max, done) {
    openSheet(title, '', [
      { label: label, run: function () { done($('sheet-input').value); } },
      { label: BC.t('Cancel'), run: function () {} }
    ], { value: value, max: max });
  }

  function closeSheet() {
    var ret = app.sheetReturn || 'shell';
    app.sheetReturn = null;
    setLayer(ret);
    var f = app.sheetFocus;
    focus.clear();
    if (f && doc.body.contains(f) && focus.items().indexOf(f) >= 0) { focus.focus(f); } else { focus.ensure(); }
  }

  function trackActions(t, list, index) {
    var acts = [
      { label: BC.t('Play'), icon: 'play', run: function () { playFrom(list, index); } },
      { label: BC.t('Play next'), icon: 'next', run: function () { playNext(t); } },
      { label: BC.t('Add to queue'), icon: 'queue', run: function () { addToQueue([t]); } }
    ];
    if (t.albumId) { acts.push({ label: BC.t('Go to album'), icon: 'album', run: function () { show('album', { id: t.albumId }); } }); }
    if (t.artistId) { acts.push({ label: BC.t('Go to artist'), icon: 'artist', run: function () { show('artist', { id: t.artistId }); } }); }
    openSheet(t.title, byline(t), library ? library.trackActions(t, acts) : acts);
  }

  // ------------------------------------------------------------------
  // Playback actions
  // ------------------------------------------------------------------
  function listFor(name) {
    var st = app.view && app.view.state;
    return (st && st.lists && st.lists[name]) || [];
  }

  function playFrom(list, index) {
    var tracks = typeof list === 'string' ? listFor(list) : list;
    if (!tracks.length) { return; }
    player.playList(tracks, index, undefined); // shuffle stays as the listener set it
    if (library) { library.played(list); }
  }

  function playNext(t) {
    if (!player.current()) { player.playList([t], 0, false); return; }
    queue.playNext(t);
    saved.soon();
    refreshQueueViews();
    toast(BC.t('Playing next: {0}', t.title));
  }

  function addToQueue(tracks) {
    var empty = !player.current();
    queue.append(tracks);
    if (empty) { player.playAt(0); }
    saved.soon();
    refreshQueueViews();
    toast(BC.t('Added {0}', tracks.length === 1 ? tracks[0].title : BC.plural(tracks.length, 'song')));
  }

  function shuffleLibrary() {
    toast(BC.t('Shuffling your library…'), 1500);
    api.shuffle(300).then(function (res) {
      if (!res.items.length) { toast(BC.t('No music to shuffle.')); return; }
      player.playList(res.items, 0, false); // already in random order
      openPlayer();
    }, function (err) { toast(errorText(err)); });
  }

  function refreshQueueViews() {
    if (app.view && app.view.name === 'queue' && app.layer !== 'sheet') {
      var key = focus.current && focus.current.getAttribute('data-key');
      app.view.focusKey = key;
      app.view.scroll = $('main').scrollTop;
      show('queue', {}, { replace: true, restore: app.view, keepFocus: true });
    }
    if (app.layer === 'player') { renderUpNext(); }
  }

  function queueEdit(action, index) {
    if (action === 'remove') {
      var removingCurrent = index === queue.index;
      // Removing the playing last song stops on the one before it instead of
      // replaying that one.
      var wasLast = index === queue.items.length - 1;
      queue.remove(index);
      if (removingCurrent) { if (queue.current()) { player._load(!wasLast && player.state === 'playing'); } else { player.clear(); } }
    } else if (action === 'up') {
      queue.move(index, index - 1);
    } else if (action === 'down') {
      queue.move(index, index + 1);
    }
    player._emit('queue');
    if (app.view && app.view.name === 'queue') {
      var to = action === 'up' ? index - 1 : action === 'down' ? index + 1 : Math.min(index, queue.items.length - 1);
      app.view.focusKey = 'q-' + Math.max(0, to);
      app.view.scroll = $('main').scrollTop;
      show('queue', {}, { replace: true, restore: app.view, keepFocus: true });
    }
  }

  // ------------------------------------------------------------------
  // Player UI
  // ------------------------------------------------------------------
  var lastTrackId = null;

  function renderPlayer() {
    var t = player.current();
    var bar = $('bar');
    bar.className = t ? '' : 'empty';
    var playing = player.state === 'playing' || player.state === 'loading';
    $('bar-toggle-icon').className = 'ic ' + (playing ? 'ic-pause' : 'ic-play');
    $('np-toggle-icon').className = 'ic ' + (playing ? 'ic-pause' : 'ic-play');
    var sh = doc.querySelectorAll('[data-action="shuffle"]');
    for (var i = 0; i < sh.length; i++) { sh[i].classList.toggle('on', queue.shuffled); }
    var rp = doc.querySelectorAll('[data-action="repeat"]');
    for (var j = 0; j < rp.length; j++) {
      rp[j].classList.toggle('on', queue.repeat !== 'off');
      rp[j].querySelector('.ic').className = 'ic ' + (queue.repeat === 'one' ? 'ic-repeat-one' : 'ic-repeat');
    }
    renderSleep();
    if (!t) {
      $('bar-title').textContent = BC.t('Nothing playing');
      $('bar-sub').textContent = BC.t('Pick something to play');
      $('bar-art').innerHTML = '';
      lastTrackId = null;
      return;
    }
    if (t.id !== lastTrackId) {
      lastTrackId = t.id;
      $('bar-title').textContent = t.title;
      $('bar-sub').textContent = t.artist;
      setArt($('bar-art'), t.artUrl, t.album);
      setArt($('np-art'), t.artUrl, t.album);
      var src = api.media(t.artUrl);
      BC.Art.backdrop($('np-backdrop'), src);
      $('np-title').textContent = t.title;
      $('np-sub').textContent = t.album ? t.artist + ' — ' + t.album + (t.year ? ' (' + t.year + ')' : '') : t.artist;
      markPlayingRows(t.id);
      if (app.layer === 'player') { renderUpNext(); }
      renderLyrics();
    }
    $('np-kicker').textContent = player.state === 'error' ? (player.error || BC.t('Playback problem')) :
      player.state === 'loading' ? (player.error || BC.t('Loading…')) : (t.format ? BC.t('Now playing · {0}', t.format) : BC.t('Now playing'));
    renderTime();
  }

  function renderSleep() {
    var left = sleep.left(), el = $('np-sleep');
    var label = left === 'song' ? BC.t('Sleep after this song') : left ? BC.t('Sleep in {0} min', left) : BC.t('Sleep timer');
    if (el.textContent !== label) { el.textContent = label; }
    el.classList.toggle('set', !!left);
    return label;
  }

  function chooseSleep() {
    var on = sleep.left();
    var acts = BC.Sleep.MINUTES.map(function (m) {
      return { label: m + ' min', run: function () { sleep.set(m); toast(BC.t('The music pauses in {0} min', m)); } };
    });
    acts.push({ label: BC.t('End of this song'), run: function () { sleep.set('song'); toast(BC.t('The music pauses after this song')); } });
    if (on) { acts.unshift({ label: BC.t('Turn off'), icon: 'close', run: function () { sleep.set(0); toast(BC.t('Sleep timer off')); } }); }
    openSheet(BC.t('Sleep timer'), on ? renderSleep() : BC.t('The music pauses by itself.'), acts);
  }

  function renderTime() {
    var pos = player.position(), dur = player.duration();
    var pct = dur ? Math.min(100, pos / dur * 100) : 0;
    $('bar-fill').style.transform = $('np-fill').style.transform = 'scaleX(' + pct / 100 + ')';
    $('np-knob').style.left = pct + '%';
    var p = BC.formatTime(pos), d = BC.formatTime(dur);
    // Only the clock on screen, and only when it says something new.
    var at = app.layer === 'player' ? 'np' : 'bar';
    if ($(at + '-pos').textContent !== p) { $(at + '-pos').textContent = p; }
    if ($(at + '-dur').textContent !== d) { $(at + '-dur').textContent = d; }
    if (lyricsOn && lyrics && app.layer === 'player') { paintLyrics(); }
  }

  function renderUpNext() {
    var up = queue.upcoming().slice(0, 100);
    var html = '';
    for (var i = 0; i < up.length; i++) {
      var t = up[i];
      html += '<div class="up-row focusable" data-action="queue-jump" data-index="' + (queue.index + 1 + i) + '" data-key="up-' + i + '">' +
        artHtml(t.artUrl, t.album || t.title, 'tiny') + '<span class="row-text"><span class="row-title">' + esc(t.title) + '</span><span class="row-sub">' + esc(t.artist) + '</span></span></div>';
    }
    if (!up.length) { html = '<div class="up-empty">' + (queue.repeat === 'all' ? BC.t('The queue repeats from the start.') : BC.t('Nothing queued after this song.')) + '</div>'; }
    var box = $('np-upnext');
    var hadFocus = focus.current && box.contains(focus.current);
    var key = hadFocus ? focus.current.getAttribute('data-key') : null;
    box.innerHTML = html;
    if (hadFocus && app.layer === 'player') {
      focus.clear();
      focus.focusFirst(box.querySelector('[data-key="' + key + '"]') ? '[data-key="' + key + '"]' : box.querySelector('.up-row') ? '#np-upnext .up-row' : '[data-key="np-tab-queue"]');
    }
  }

  // The right-hand side of Now Playing shows the queue or the lyrics.
  var lyricsOn = settings.get('npLyrics') === true;
  var lyrics = null;   // {id, synced, lines}
  var lyricsAt = -2;
  var lyricsManual = 0; // when the listener last scrolled them by hand

  function renderLyrics() {
    var t = player.current();
    var box = $('np-lyrics');
    box.hidden = !lyricsOn;
    $('np-up').hidden = lyricsOn;
    doc.querySelector('[data-action="lyrics"]').classList.toggle('on', lyricsOn);
    doc.querySelector('[data-action="np-queue"]').classList.toggle('on', !lyricsOn);
    if (!lyricsOn || !t) { return; }
    if (lyrics && lyrics.id === t.id) { paintLyrics(); return; }
    var id = t.id;
    lyrics = null;
    box.innerHTML = '<div class="up-empty">' + BC.t('Loading lyrics…') + '</div>';
    // YouTube songs: lyrics.js. Files on the computer: the companion's .lrc.
    (isYouTube() ? lyricsSource.get(t) : api.lyrics(id, t)).then(function (res) {
      if (!player.current() || player.current().id !== id) { return; }
      lyrics = { id: id, synced: res.synced, lines: res.lines || [] };
      lyricsAt = -2;
      lyricsManual = 0;
      paintLyrics();
    }, function () {
      if (player.current() && player.current().id === id) { box.innerHTML = '<div class="up-empty">' + BC.t('Lyrics could not be loaded.') + '</div>'; }
    });
  }

  function paintLyrics() {
    var box = $('np-lyrics');
    var lines = lyrics.lines;
    if (!lines.length) { box.innerHTML = '<div class="up-empty">' + BC.t('No lyrics for this song.') + '</div>'; return; }
    var at = -1;
    if (lyrics.synced) {
      var pos = player.position() + 0.2;
      while (at + 1 < lines.length && lines[at + 1].t <= pos) { at++; }
    }
    var fresh = lyricsAt === -2 || !box.querySelector('.lyric');
    if (!fresh && at === lyricsAt) { return; }
    lyricsAt = at;
    if (fresh) {
      var html = '<div class="' + (lyrics.synced ? 'lyrics-synced' : 'lyrics-plain') + '">';
      for (var i = 0; i < lines.length; i++) { html += '<div class="lyric">' + esc(lines[i].text || '♪') + '</div>'; }
      box.innerHTML = html + '</div>';
      box.scrollTop = 0;
    }
    var rows = box.querySelectorAll('.lyric');
    for (var j = 0; j < rows.length; j++) { rows[j].classList.toggle('now', j === at); }
    if (at >= 0 && Date.now() - lyricsManual > 5000) { box.scrollTop = rows[at].offsetTop - box.clientHeight * 0.3; }
  }

  /** Up/down on the lyrics scrolls them; at an end focus moves on. */
  function scrollLyrics(dir) {
    var box = $('np-lyrics');
    var before = box.scrollTop;
    box.scrollTop += dir === 'down' ? 220 : -220;
    if (box.scrollTop === before) { return false; }
    lyricsManual = Date.now();
    return true;
  }

  function markPlayingRows(id) {
    var rows = doc.querySelectorAll('#main .row[data-track]');
    for (var i = 0; i < rows.length; i++) { rows[i].classList.toggle('playing', rows[i].getAttribute('data-track') === id); }
  }

  // Keep the TV's screen saver away while music plays (it would dim the
  // Now Playing screen); give it back when paused.
  var screenSaverOff = null;
  function syncScreenSaver() {
    var off = player.state === 'playing';
    if (off === screenSaverOff) { return; }
    screenSaverOff = off;
    try {
      var common = root.webapis && root.webapis.appcommon;
      if (common && common.setScreenSaver) {
        common.setScreenSaver(off ? common.AppCommonScreenSaverState.SCREEN_SAVER_OFF
                                  : common.AppCommonScreenSaverState.SCREEN_SAVER_ON);
      }
    } catch (e) { /* not on a TV */ }
  }

  player.on(function (kind) {
    if (kind === 'time') { renderTime(); return; }
    if (kind === 'state') { syncScreenSaver(); }
    renderPlayer();
    if (kind === 'state' && player.state === 'error' && player.error) { toast(player.error); }
    if (kind === 'state' && player.waiting && player.tries === 1) { toast(BC.t('No connection. The song continues when it is back.'), 5000); }
    if (kind === 'queue' && app.view && app.view.name === 'queue' && app.layer === 'shell') { refreshQueueViews(); }
  });

  // ------------------------------------------------------------------
  // Actions (OK button or pointer click)
  // ------------------------------------------------------------------
  function activate(el) {
    if (!el) { return; }
    var a = el.getAttribute('data-action');
    var id = el.getAttribute('data-id');
    var list = el.getAttribute('data-list');
    var index = parseInt(el.getAttribute('data-index'), 10);
    if (el.tagName === 'INPUT') { el.focus(); return; }
    if (library && library.activate(el)) { return; }
    if (remote && remote.activate(el)) { return; }
    switch (a) {
      case 'nav':
        if (el.closest('#rail')) { app.history = []; show(el.getAttribute('data-view'), {}, { replace: true }); }
        else { show(el.getAttribute('data-view'), {}); }
        break;
      case 'album': show('album', { id: id }); break;
      case 'artist': show('artist', { id: id }); break;
      case 'playlist': show('playlist', { id: id }); break;
      case 'lyrics': case 'np-queue':
        lyricsOn = a === 'lyrics';
        settings.set('npLyrics', lyricsOn);
        renderLyrics();
        break;
      case 'play': playFrom(list, index); break;
      case 'play-all': playFrom(list, 0); break;
      case 'shuffle-all': (function () { var l = listFor(list); if (l.length) { player.playList(l, undefined, true); } })(); break;
      case 'queue-all': addToQueue(listFor(list)); break;
      case 'more': (function () { var l = listFor(list); if (l[index]) { trackActions(l[index], list, index); } })(); break;
      case 'shuffle-library': shuffleLibrary(); break;
      case 'now-playing': openPlayer(); break;
      case 'toggle': player.toggle(); break;
      case 'next': player.next(); break;
      case 'previous': player.previous(); break;
      case 'shuffle': player.setShuffle(!queue.shuffled); toast(queue.shuffled ? BC.t('Shuffle on') : BC.t('Shuffle off'), 1200); break;
      case 'repeat': toast({ off: BC.t('Repeat off'), all: BC.t('Repeat queue'), one: BC.t('Repeat this song') }[player.cycleRepeat()], 1200); break;
      case 'sleep': chooseSleep(); break;
      case 'seekbar': player.toggle(); break;
      case 'queue-jump': player.playAt(index); break;
      case 'queue-more': (function () {
        var t = queue.items[index];
        if (!t) { return; }
        var qa = [
          { label: BC.t('Play now'), icon: 'play', run: function () { player.playAt(index); } },
          { label: BC.t('Move up'), icon: 'up', run: function () { queueEdit('up', index); } },
          { label: BC.t('Move down'), icon: 'down', run: function () { queueEdit('down', index); } },
          { label: BC.t('Remove from queue'), icon: 'close', run: function () { queueEdit('remove', index); } }
        ];
        if (t.albumId) { qa.push({ label: BC.t('Go to album'), icon: 'album', run: function () { show('album', { id: t.albumId }); } }); }
        openSheet(t.title, t.artist, library ? library.queueActions(index, qa) : qa);
      })(); break;
      case 'clear-queue': player.clear(); show('queue', {}, { replace: true }); break;
      case 'sheet': (function () {
        var act = app.sheetActions && app.sheetActions[index];
        closeSheet();
        if (act) { act.run(); }
      })(); break;
      case 'connect': connect(); break;
      case 'yt-signin':
        if (app.layer !== 'setup') { showSetup(); }
        stopLogin();
        BC.SignIn.start({ youtube: youtube, done: enterYouTube,
          status: $('yt-status'), box: $('yt-code-box'), lede: $('yt-code-lede'), code: $('yt-code') });
        break;
      case 'yt-link':
        if (app.layer !== 'setup') { showSetup(); }
        stopLogin();
        $('yt-code-lede').textContent = BC.t('In BitChord on the Mac: Settings, Samsung TV, then type this code');
        if (BC.Link) {
          BC.Link.start({ youtube: youtube, settings: settings, done: enterYouTube,
            status: $('yt-status'), box: $('yt-code-box'), code: $('yt-code') });
        } else { $('yt-status').textContent = BC.t('Linking is not available in this build.'); }
        break;
      case 'yt-browse': enterYouTube(); break;
      case 'yt-signout':
        openSheet(BC.t('Remove the sign-in?'), BC.t('This TV forgets your YouTube Music account.'), [
          { label: BC.t('Cancel'), run: function () {} },
          { label: BC.t('Remove'), icon: 'close', run: function () {
            youtube.setSession(null);
            forgetListener();
            showSetup();
            toast(BC.t('Sign-in removed'));
          } }
        ]);
        break;
      case 'reload': show(app.view ? app.view.name : 'home', app.view ? app.view.params : {}, { replace: true }); break;
      case 'rescan': api.rescan().then(function () { toast(BC.t('Rescanning. New music appears in a moment.')); }, function (e) { toast(errorText(e)); }); break;
      case 'canvas-toggle':
        covers.setEnabled(!covers.enabled());
        el.textContent = coversLabel();
        break;
      case 'change-server': showSetup(); break;
      case 'unpair':
        openSheet(BC.t('Forget this TV?'), BC.t('You will need a new PIN from the companion to connect again.'), [
          { label: BC.t('Forget this TV'), icon: 'close', run: function () {
            api.unpair().then(null, function () { return null; }).then(function () {
              forgetListener();
              settings.set('token', null); companion.token = null;
              showSetup(BC.t('This TV was removed from the companion.'));
            });
          } },
          { label: BC.t('Cancel'), run: function () {} }
        ]);
        break;
      default: break;
    }
  }

  // ------------------------------------------------------------------
  // Remote control
  // ------------------------------------------------------------------
  function colorKey(action) {
    var el = focus.current;
    if (!el) { return false; }
    var list = el.getAttribute('data-list');
    var index = parseInt(el.getAttribute('data-index'), 10);
    if (app.view && app.view.name === 'queue' && el.getAttribute('data-action') && el.getAttribute('data-action').indexOf('queue') === 0) {
      if (action === 'red') { queueEdit('remove', index); return true; }
      if (action === 'yellow') { queueEdit('up', index); return true; }
      if (action === 'blue') { queueEdit('down', index); return true; }
      return false;
    }
    var t = list ? listFor(list)[index] : null;
    if (!t) { return false; }
    if (action === 'green') { playNext(t); return true; }
    if (action === 'yellow') { addToQueue([t]); return true; }
    return false;
  }

  function onKey(e) {
    var action = keys.action(e);
    if (!action) { return; }
    var active = doc.activeElement;
    var editing = active && active.tagName === 'INPUT';

    if (editing) {
      // Tizen IME "Done" (65376), "Cancel" (65385) or OK on a hardware keyboard ends editing.
      if (action === 'imeDone' || action === 'imeCancel' || action === 'enter') {
        active.blur();
        if (active.id === 'search-input') { if (library) { library.searchFor(active.value); } }
        if (active.id === 'sheet-input' && action !== 'imeCancel') { focus.focusFirst('[data-key="sheet-0"]'); }
        if (active.id === 'setup-host' && action !== 'imeCancel') { focus.focus($('setup-pin')); }
        else if (active.id === 'setup-pin' && action !== 'imeCancel') { focus.focus(doc.querySelector('[data-key="setup-connect"]')); }
        e.preventDefault();
        return;
      }
      if (action === 'back' && (e.keyCode === 8 || e.key === 'Backspace')) { return; } // delete a character
      if (action === 'up' || action === 'down' || action === 'back') {
        active.blur();
        if (action === 'back') { e.preventDefault(); return; }
      } else if (action === 'left' || action === 'right') {
        return; // move the text cursor
      } else if (['playpause', 'play', 'pause', 'stop', 'next', 'previous', 'forward', 'rewind'].indexOf(action) < 0) {
        return;
      }
    }

    e.preventDefault();
    switch (action) {
      case 'up': case 'down': case 'left': case 'right':
        if (app.layer === 'player' && focus.current && focus.current.id === 'np-seek' && (action === 'left' || action === 'right')) {
          player.skipBy(action === 'left' ? -10 : 10);
          return;
        }
        if (focus.current && focus.current.id === 'np-lyrics' && (action === 'up' || action === 'down') && scrollLyrics(action)) { return; }
        focus.move(action);
        return;
      case 'enter':
        if (focus.current) { activate(focus.current); }
        return;
      case 'back': case 'exit':
        if (action === 'exit') { saved.save(); try { root.tizen.application.getCurrentApplication().exit(); } catch (err) { /* browser */ } return; }
        back();
        return;
      case 'playpause': player.toggle(); return;
      case 'play': player.resume(); return;
      case 'pause': player.pause(); return;
      case 'stop': player.stop(); return;
      case 'next': player.next(); return;
      case 'previous': player.previous(); return;
      case 'forward': player.skipBy(10); return;
      case 'rewind': player.skipBy(-10); return;
      case 'red': case 'green': case 'yellow': case 'blue':
        if (!colorKey(action) && action === 'blue' && app.layer === 'shell') { openPlayer(); }
        return;
      default: return;
    }
  }

  function onClick(e) {
    var el = e.target.closest ? e.target.closest('.focusable') : null;
    if (!el) { return; }
    focus.focus(el, { noScroll: true });
    activate(el);
  }

  function onPointer(e) {
    var el = e.target.closest ? e.target.closest('.focusable') : null;
    if (el && el !== focus.current && focus.items().indexOf(el) >= 0) { focus.focus(el, { noScroll: true }); }
  }

  focus.onChange = function (el) {
    if (el.getAttribute('data-index') !== null && $('main').contains(el)) { maybeLoadMore(el); if (library) { library.onFocus(el); }
      var more = app.view && app.view.state && app.view.state.more;
      if (more && el.getAttribute('data-list') === 'tracks' && +el.getAttribute('data-index') > more.drawn - 20) { drawRows(more.drawn + ROWS); } }
  };

  // YouTube Music pages, song actions, shuffle modes and autoplay (library.js).
  var library = BC.Library ? BC.Library.install({
    views: views, youtube: youtube, queue: queue, player: player, settings: settings, isYouTube: isYouTube,
    api: function () { return api; }, view: function () { return app.view; },
    ui: {
      esc: esc, artHtml: artHtml, trackRow: trackRow, albumCard: albumCard, artistCard: artistCard, quickTile: quickTile, greeting: greeting,
      message: message, errorText: errorText, toast: toast, openSheet: openSheet, askText: askText, addToQueue: addToQueue, back: back,
      changed: function () { if (views.home.expire) { views.home.expire(); } },
      /** Focus a data-key or selector on the page; with `from`, only if focus is still there. */
      focus: function (what, from) {
        var el = $('main').querySelector(/^#/.test(what) ? what : '[data-key="' + what + '"]');
        if (el && app.layer === 'shell' && (!from || (focus.current && focus.current.getAttribute('data-key') === from))) { focus.focus(el); }
      },
      show: function (name, params) { show(name, params); },
      reload: function () { if (app.view) { show(app.view.name, app.view.params, { replace: true, restore: app.view, keepFocus: true }); } },
      play: function (tracks, index, shuffle) { player.playList(tracks, index, shuffle); },
      byId: $, one: function (sel) { return doc.querySelector(sel); },
      all: function (sel) { return Array.prototype.slice.call(doc.querySelectorAll(sel)); }
    }
  }) : null;

  // Phones and computers with BitChord can control this TV (remote.js).
  var remote = BC.Remote ? BC.Remote.install({
    views: views, queue: queue, player: player, settings: settings, isYouTube: isYouTube, enterYouTube: enterYouTube,
    startRelay: startRelay, deviceName: deviceName, addToQueue: addToQueue, esc: esc, toast: toast,
    openSheet: openSheet, closeSheet: closeSheet,
    sheetIs: function (actions) { return app.layer === 'sheet' && app.sheetActions === actions; },
    removeFromQueue: function (index) { queueEdit('remove', index); },
    reload: function () { if (app.view) { show(app.view.name, app.view.params, { replace: true }); } }
  }) : null;

  // ------------------------------------------------------------------
  // Start
  // ------------------------------------------------------------------
  // Home shows its last page at once; the new one replaces it unless it is in use.
  views.home = BC.Warm.home(views.home, {
    storage: root.localStorage,
    owner: function () { return mode + (isYouTube() ? youtube.signedIn() : companion.base); },
    swap: function (res, old) {
      var main = $('main'), first = main.querySelector('.focusable');
      if (!app.view || app.view.name !== 'home' || app.layer !== 'shell') { return; }
      if (main.contains(focus.current) && focus.current !== first) { return; }
      var refocus = main.contains(focus.current);
      app.view.state = res.state || {};
      if (res.html !== old.html) {
        main.innerHTML = res.html;
        if (refocus) { focus.focus(main.querySelector('.focusable')); }
      }
      if (res.after) { res.after(); }
    }
  });

  function start() {
    BC.translatePage(doc);
    BC.VList.install($('main'), focus);
    BC.Art.install($('main'), focus);
    keys.register(root.tizen);
    doc.addEventListener('keydown', onKey, true);
    doc.addEventListener('click', onClick);
    doc.addEventListener('mouseover', onPointer);
    // Samsung's app rules: media pauses when the app is hidden (another app,
    // the Home screen). It stays paused on return; Play resumes.
    doc.addEventListener('visibilitychange', function () {
      if (doc.hidden && (player.state === 'playing' || player.state === 'loading')) { player.pause(); }
      if (doc.hidden) { saved.save(); } // the TV may close the app without another word
    });
    root.addEventListener('online', function () { player.retryNow(); });
    youtube.onSignedOut = function () {
      forgetListener();
      showSetup();
      toast(BC.t('The YouTube Music sign-in has expired. Sign in again.'), 6000);
    };
    companion.onUnauthorized = function () {
      settings.set('token', null);
      companion.token = null;
      if (isYouTube()) { return; } // the background playlist copy; nothing on screen depends on it
      forgetListener();
      showSetup(BC.t('The companion no longer knows this TV. Pair again with the PIN it shows.'));
    };
    $('setup-pin').addEventListener('input', function () {
      var v = this.value.replace(/\D/g, '').slice(0, 6);
      if (v !== this.value) { this.value = v; }
    });
    var vol = settings.get('volume');
    if (typeof vol === 'number') { player.setVolume(vol); }
    settings.set('youtube', null);
    if (isYouTube() || (companion.base && companion.token)) { saved.restore(); }
    renderPlayer();
    applyMode();
    syncBitChord();
    if (isYouTube() || (companion.base && companion.token)) {
      setLayer('shell');
      show('home', {}, { replace: true });
    } else {
      showSetup();
    }
  }

  if (doc.readyState === 'loading') { doc.addEventListener('DOMContentLoaded', start); } else { start(); }
})(this);
