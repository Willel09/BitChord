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
  var isYouTube = function () { return mode === 'youtube'; };

  var app = {
    view: null,        // {name, params, state}
    history: [],
    navToken: 0,
    layer: 'setup',    // setup | shell | player | sheet
    sheetReturn: null,
    exitArmed: 0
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
    var src = api.media(url);
    var letter = esc((label || '?').replace(/^(the|a|an)\s+/i, '').charAt(0).toUpperCase() || '?');
    return '<div class="art ' + (cls || '') + '" data-letter="' + letter + '">' +
      (src ? '<img src="' + esc(src) + '" alt="" onerror="this.parentNode.removeChild(this)">' : '') + '</div>';
  }

  function setArt(el, url, label) {
    var src = api.media(url);
    el.setAttribute('data-letter', (label || '?').charAt(0).toUpperCase());
    el.innerHTML = src ? '<img src="' + esc(src) + '" alt="" onerror="this.parentNode.removeChild(this)">' : '';
  }

  function message(title, body, action) {
    return '<div class="empty-state"><h2>' + esc(title) + '</h2><p>' + esc(body) + '</p>' +
      (action ? '<div class="btn focusable" data-action="' + action.action + '" data-key="empty-act">' + esc(action.label) + '</div>' : '') + '</div>';
  }

  function errorText(err) {
    if (!err) { return 'Something went wrong.'; }
    return err.message || String(err);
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
    return h < 12 ? 'Good morning' : h < 18 ? 'Good afternoon' : 'Good evening';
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
      '<div class="row-more focusable" data-action="more" data-list="' + list + '" data-index="' + i + '" data-key="' + list + '-m-' + i + '" title="More"><i class="ic ic-more"></i></div>' +
      '</div>';
  }

  function shelf(title, items, builder, zone, more) {
    if (!items.length) { return ''; }
    var html = '<section class="shelf"><div class="shelf-head"><h2>' + esc(title) + '</h2>' +
      (more ? '<div class="link focusable" data-action="nav" data-view="' + more + '" data-key="' + zone + '-all">See all</div>' : '') +
      '</div><div class="shelf-row scroll-x" data-zone="' + zone + '">';
    for (var i = 0; i < items.length; i++) { html += builder(items[i], i, zone); }
    return html + '</div></section>';
  }

  // ------------------------------------------------------------------
  // Views. Each returns a Promise of {html, state}.
  // ------------------------------------------------------------------
  var views = {};

  function itemCard(list) {
    return function (item, i, zone) {
      if (item.kind === 'playlist') { return playlistCard(item, i, zone); }
      return '<div class="card focusable" data-action="play" data-list="' + list + '" data-index="' + i + '" data-key="' + zone + '-s-' + i + '">' +
        artHtml(item.artUrl, item.title, 'square') +
        '<div class="card-title">' + esc(item.title) + '</div><div class="card-sub">' + esc(item.artist) + '</div></div>';
    };
  }

  function youtubeHome() {
    var mine = youtube.playlists().then(null, function (err) { return { items: [], error: errorText(err) }; });
    return Promise.all([youtube.home(), mine]).then(function (r) {
      var lists = {}, shelves = r[0].shelves;
      var html = '<div class="page home"><header class="page-head" data-zone="hero"><h1>' + greeting() + '</h1><span class="count"></span>' +
        (youtube.signedIn() ? '' : '<div class="btn primary focusable" data-action="yt-signin" data-key="hero-signin">Sign in with YouTube</div>') + '</header>';
      if (r[1].error) { html += '<p class="status">' + esc(r[1].error) + '</p>'; }
      if (r[1].items.length) {
        html += '<div class="quicks" data-zone="quick">';
        for (var q = 0; q < Math.min(6, r[1].items.length); q++) { html += quickTile(r[1].items[q], q); }
        html += '</div>';
      }
      for (var i = 0; i < shelves.length; i++) {
        var name = 'yt' + i;
        // A song card plays the songs of its own shelf; indexes follow the cards.
        var songs = shelves[i].items.filter(function (x) { return x.kind === 'song'; });
        var others = shelves[i].items.filter(function (x) { return x.kind !== 'song'; });
        lists[name] = songs;
        html += shelf(shelves[i].title, songs.concat(others), itemCard(name), name);
      }
      return { html: html + '</div>', state: { lists: lists } };
    });
  }

  views.home = function () {
    if (isYouTube()) { return youtubeHome(); }
    return Promise.all([
      api.library(),
      api.albums({ sort: 'recent', limit: 20 }),
      api.albums({ limit: 20 }),
      api.artists({ limit: 20 }),
      api.playlists().then(null, function () { return { items: [] }; }) // older companion
    ]).then(function (r) {
      var lib = r[0];
      if (!lib.tracks) {
        return { html: '<div class="page">' + message(lib.scanning ? 'Scanning your library' : 'No music found',
          lib.scanning ? 'The companion is still reading your music folders. This takes a moment the first time.'
            : 'The companion found no audio files. Check the --music folder it was started with.',
          { action: 'reload', label: 'Refresh' }) + '</div>' };
      }
      var cur = player.current();
      var html = '<div class="page home">' +
        '<header class="hero" data-zone="hero"><div class="hero-text"><div class="kicker">Your library</div>' +
        '<h1>' + esc(BC.plural(lib.tracks, 'song')) + '</h1><p>' + esc(BC.plural(lib.albums, 'album') + ' · ' + BC.plural(lib.artists, 'artist')) + '</p></div>' +
        '<div class="hero-actions"><div class="btn primary focusable" data-action="shuffle-library" data-key="hero-shuffle"><i class="ic ic-shuffle"></i>Shuffle all</div>' +
        (cur ? '<div class="btn focusable" data-action="now-playing" data-key="hero-np"><i class="ic ic-play"></i>Resume ' + esc(cur.title) + '</div>' : '') +
        '<div class="btn focusable" data-action="nav" data-view="search" data-key="hero-search"><i class="ic ic-search"></i>Search</div></div></header>' +
        shelf('Playlists', r[4].items, playlistCard, 'playlists', 'playlists') +
        shelf('Recently added', r[1].items, albumCard, 'recent', 'albums') +
        shelf('Albums', r[2].items, albumCard, 'albums', 'albums') +
        shelf('Artists', r[3].items, artistCard, 'artists', 'artists') +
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
          (kind === 'songs' && res.total ? '<div class="btn primary focusable" data-action="shuffle-library" data-key="songs-shuffle"><i class="ic ic-shuffle"></i>Shuffle all</div>' : '') +
          '</header>';
        if (!res.total) { return { html: head + message('Nothing here yet', 'Add music to the companion\'s folders, then choose Rescan in Settings.') + '</div>', state: state }; }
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

  views.albums = pagedGrid('albums', 'Albums');
  views.artists = pagedGrid('artists', 'Artists');
  views.songs = pagedGrid('songs', 'Songs');

  function youtubeLibrary() {
    return youtube.playlists().then(function (res) {
      var likes = res.signedOut ? Promise.resolve(null) : youtube.playlist('LM').then(null, function () { return null; });
      return likes.then(function (liked) {
        var html = '<div class="page"><header class="page-head" data-zone="head"><h1>Your Library</h1><span class="count"></span>' +
          (res.signedOut ? '<div class="btn primary focusable" data-action="yt-signin" data-key="lib-signin">Sign in with YouTube</div>' : '') + '</header>';
        if (res.items.length) {
          html += '<section class="shelf"><div class="shelf-head"><h2>Playlists</h2></div><div class="grid" data-zone="grid">';
          for (var i = 0; i < res.items.length; i++) { html += playlistCard(res.items[i], i, 'grid'); }
          html += '</div></section>';
        } else if (res.signedOut) {
          html += message('Not signed in', 'Sign in to see your playlists and liked songs.');
        }
        var songs = liked ? liked.tracks : [];
        if (songs.length) {
          html += '<section class="shelf"><div class="shelf-head"><h2>Songs</h2></div>' +
            '<div class="detail-actions" data-zone="song-actions"><div class="btn primary focusable" data-action="play-all" data-list="songs" data-key="lib-play"><i class="ic ic-play"></i>Play</div>' +
            '<div class="btn focusable" data-action="shuffle-all" data-list="songs" data-key="lib-shuffle"><i class="ic ic-shuffle"></i>Shuffle</div></div><br><div class="list" data-zone="list">';
          for (var j = 0; j < Math.min(100, songs.length); j++) { html += trackRow(songs[j], j, 'songs', { art: true }); }
          html += '</div></section>';
        }
        return { html: html + '</div>', state: { lists: { songs: songs } } };
      });
    });
  }

  views.playlists = function () {
    if (isYouTube()) { return youtubeLibrary(); }
    return api.playlists().then(function (res) {
      var html = '<div class="page"><header class="page-head" data-zone="head"><h1>Playlists</h1><span class="count">' + res.items.length + '</span></header>';
      if (!res.items.length) {
        return { html: html + message('No playlists yet', 'Put .m3u playlist files in your music folder, then choose Rescan in Settings.') + '</div>' };
      }
      html += '<div class="grid" data-zone="grid">';
      for (var i = 0; i < res.items.length; i++) { html += playlistCard(res.items[i], i, 'grid'); }
      return { html: html + '</div></div>' };
    });
  };

  views.playlist = function (p) {
    return api.playlist(p.id).then(function (pl) {
      var html = '<div class="page detail"><header class="detail-head" data-zone="head">' + (pl.liked ? '<div class="art square large liked"><i class="ic ic-thumb"></i></div>' : artHtml(pl.artUrl, pl.title, 'square large')) +
        '<div class="detail-text"><div class="kicker">Playlist</div><h1>' + esc(pl.title) + '</h1>' +
        '<div class="detail-sub">' + esc(BC.plural(pl.trackCount, 'song')) + '</div>' +
        '<div class="detail-actions"><div class="btn primary focusable" data-action="play-all" data-list="tracks" data-key="pl-play"><i class="ic ic-play"></i>Play</div>' +
        '<div class="btn focusable" data-action="shuffle-all" data-list="tracks" data-key="pl-shuffle"><i class="ic ic-shuffle"></i>Shuffle</div>' +
        '<div class="btn focusable" data-action="queue-all" data-list="tracks" data-key="pl-queue"><i class="ic ic-queue"></i>Add to queue</div></div></div></header>' +
        '<div class="list" data-zone="list">';
      for (var i = 0; i < pl.tracks.length; i++) { html += trackRow(pl.tracks[i], i, 'tracks', { art: true }); }
      return { html: html + '</div></div>', state: { lists: { tracks: pl.tracks }, title: pl.title }, focusKey: 'pl-play' };
    });
  };

  views.album = function (p) {
    return api.album(p.id).then(function (a) {
      var html = '<div class="page detail">' +
        '<header class="detail-head" data-zone="head">' + artHtml(a.artUrl, a.title, 'square large') +
        '<div class="detail-text"><div class="kicker">Album</div><h1>' + esc(a.title) + '</h1>' +
        '<div class="detail-sub"><span class="link focusable" data-action="artist" data-id="' + esc(a.artistId) + '" data-key="album-artist">' + esc(a.artist) + '</span>' +
        (a.year ? ' · ' + a.year : '') + ' · ' + esc(BC.plural(a.trackCount, 'song')) + ' · ' + esc(BC.formatTotal(a.duration)) + '</div>' +
        '<div class="detail-actions"><div class="btn primary focusable" data-action="play-all" data-list="tracks" data-key="album-play"><i class="ic ic-play"></i>Play</div>' +
        '<div class="btn focusable" data-action="shuffle-all" data-list="tracks" data-key="album-shuffle"><i class="ic ic-shuffle"></i>Shuffle</div>' +
        '<div class="btn focusable" data-action="queue-all" data-list="tracks" data-key="album-queue"><i class="ic ic-queue"></i>Add to queue</div></div></div></header>' +
        '<div class="list" data-zone="list">';
      for (var i = 0; i < a.tracks.length; i++) { html += trackRow(a.tracks[i], i, 'tracks', { number: true, hideArtist: a.tracks[i].artist === a.artist }); }
      html += '</div></div>';
      return { html: html, state: { lists: { tracks: a.tracks }, title: a.title }, focusKey: 'album-play' };
    });
  };

  views.artist = function (p) {
    return api.artist(p.id).then(function (r) {
      var html = '<div class="page detail">' +
        '<header class="detail-head" data-zone="head">' + artHtml(r.artUrl, r.name, 'round large') +
        '<div class="detail-text"><div class="kicker">Artist</div><h1>' + esc(r.name) + '</h1>' +
        '<div class="detail-sub">' + esc(BC.plural(r.albumCount, 'album') + ' · ' + BC.plural(r.trackCount, 'song')) + '</div>' +
        '<div class="detail-actions"><div class="btn primary focusable" data-action="play-all" data-list="tracks" data-key="artist-play"><i class="ic ic-play"></i>Play</div>' +
        '<div class="btn focusable" data-action="shuffle-all" data-list="tracks" data-key="artist-shuffle"><i class="ic ic-shuffle"></i>Shuffle</div></div></div></header>' +
        shelf('Albums', r.albums, albumCard, 'artist-albums') +
        '<section class="shelf"><div class="shelf-head"><h2>Songs</h2></div><div class="list" data-zone="list">';
      for (var i = 0; i < r.tracks.length; i++) { html += trackRow(r.tracks[i], i, 'tracks', { art: true }); }
      html += '</div></section></div>';
      return { html: html, state: { lists: { tracks: r.tracks }, title: r.name }, focusKey: 'artist-play' };
    });
  };

  views.search = function (p) {
    var q = p.q || '';
    var html = '<div class="page search"><header class="search-head" data-zone="head"><i class="ic ic-search"></i>' +
      '<input id="search-input" class="field search-field focusable" type="search" autocomplete="off" spellcheck="false" placeholder="' + (isYouTube() ? 'Songs on YouTube Music' : 'Songs, albums or artists') + '" value="' + esc(q) + '" data-key="search-input"></header>' +
      '<div id="search-results"></div></div>';
    return Promise.resolve({ html: html, state: { lists: {}, q: q }, after: function () {
      var input = $('search-input');
      var timer = null;
      input.addEventListener('input', function () {
        clearTimeout(timer);
        timer = setTimeout(function () { runSearch(input.value); }, 350);
      });
      if (q) { runSearch(q); } else { $('search-results').innerHTML = searchHint(); }
    }, focusKey: 'search-input' });
  };

  function searchHint() {
    return '<div class="search-hint">Press OK to type. Results appear as you type.</div>';
  }

  var searchSeq = 0;
  function runSearch(q) {
    var v = app.view;
    if (!v || v.name !== 'search') { return; }
    v.params.q = q;
    var box = $('search-results');
    if (!q.replace(/\s/g, '')) { box.innerHTML = searchHint(); v.state.lists.results = []; return; }
    var seq = ++searchSeq;
    api.search(q).then(function (res) {
      if (seq !== searchSeq || app.view !== v) { return; }
      v.state.lists.results = res.tracks;
      if (!res.tracks.length && !res.albums.length && !res.artists.length) {
        box.innerHTML = message('No matches', 'Nothing matches "' + q + '".');
        return;
      }
      var html = '';
      if (res.tracks.length) {
        html += '<section class="shelf"><div class="shelf-head"><h2>Songs</h2></div><div class="list" data-zone="results">';
        for (var i = 0; i < Math.min(res.tracks.length, isYouTube() ? 30 : 12); i++) { html += trackRow(res.tracks[i], i, 'results', { art: true }); }
        html += '</div></section>';
      }
      html += shelf('Albums', res.albums, albumCard, 's-albums') + shelf('Artists', res.artists, artistCard, 's-artists');
      box.innerHTML = html;
    }, function (err) {
      if (seq === searchSeq) { box.innerHTML = message('Search failed', errorText(err)); }
    });
  }

  views.queue = function () {
    var items = queue.items;
    var html = '<div class="page"><header class="page-head" data-zone="head"><h1>Queue</h1><span class="count">' + items.length + '</span>' +
      (items.length ? '<div class="btn focusable" data-action="clear-queue" data-key="q-clear">Clear</div>' : '') + '</header>';
    if (!items.length) {
      html += message('The queue is empty', 'Play an album, artist or song and it will show up here.', { action: 'shuffle-library', label: 'Shuffle all' });
      return Promise.resolve({ html: html + '</div>', state: { lists: {} } });
    }
    html += '<div class="list queue-list" data-zone="list">';
    for (var i = 0; i < items.length; i++) {
      var t = items[i];
      var now = i === queue.index;
      html += '<div class="row' + (now ? ' playing' : '') + (i < queue.index ? ' past' : '') + '">' +
        '<div class="row-main focusable" data-action="queue-jump" data-index="' + i + '" data-key="q-' + i + '">' +
        '<span class="row-num">' + (now ? '<i class="ic ic-eq"></i>' : i + 1) + '</span>' + artHtml(t.artUrl, t.album || t.title, 'tiny') +
        '<span class="row-text"><span class="row-title">' + esc(t.title) + '</span><span class="row-sub">' + esc(byline(t)) + '</span></span>' +
        '<span class="row-dur">' + (t.duration ? BC.formatTime(t.duration) : '') + '</span></div>' +
        '<div class="row-more focusable" data-action="queue-more" data-index="' + i + '" data-key="q-m-' + i + '"><i class="ic ic-more"></i></div></div>';
    }
    html += '</div><p class="legend"><b class="k red">A</b> Remove <b class="k yellow">C</b> Move up <b class="k blue">D</b> Move down</p></div>';
    return Promise.resolve({ html: html, state: { lists: {}, queue: true }, focusKey: 'q-' + Math.max(0, queue.index) });
  };

  var REMOTE_HELP = '<div class="settings-card"><h2>Remote</h2><p class="help">Arrows move, OK selects, Back returns. Play/Pause, ⏮ ⏭ and ⏪ ⏩ work everywhere. ' +
    'On song rows, <b class="k green">B</b> plays next and <b class="k yellow">C</b> adds to the queue, or open <i class="ic ic-more inline"></i> for more.</p></div>';

  views.settings = function () {
    if (isYouTube()) {
      var inn = youtube.signedIn();
      return Promise.resolve({ state: {}, html: '<div class="page settings"><header class="page-head"><h1>Settings</h1></header>' +
        '<div class="settings-card"><h2>YouTube Music</h2><p class="help">' + (inn ? 'Signed in. The sign-in is stored on this TV only.' : 'Not signed in.') + '</p><br>' +
        '<div class="settings-actions" data-zone="settings">' +
        (inn ? '<div class="btn danger focusable" data-action="yt-signout" data-key="set-signout">Sign out</div>'
          : '<div class="btn primary focusable" data-action="yt-signin" data-key="set-signin">Sign in</div>') +
        '<div class="btn focusable" data-action="change-server" data-key="set-server">Play from a computer</div></div></div>' +
        REMOTE_HELP + '</div>' });
    }
    return api.info().then(function (info) { return info; }, function () { return null; }).then(function (info) {
      return api.library().then(function (lib) { return [info, lib]; }, function () { return [info, null]; });
    }).then(function (r) {
      var info = r[0], lib = r[1];
      var html = '<div class="page settings"><header class="page-head"><h1>Settings</h1></header>' +
        '<div class="settings-card"><h2>Companion</h2>' +
        '<dl><dt>Address</dt><dd>' + esc(api.base || '') + '</dd>' +
        '<dt>Computer</dt><dd>' + esc(info ? info.host : 'Not reachable') + '</dd>' +
        '<dt>Version</dt><dd>' + esc(info ? info.version : '–') + '</dd>' +
        '<dt>Library</dt><dd>' + (lib ? esc(BC.plural(lib.tracks, 'song') + ', ' + BC.plural(lib.albums, 'album')) + (lib.scanning ? ' (scanning…)' : '') : '–') + '</dd></dl>' +
        '<div class="settings-actions" data-zone="settings">' +
        '<div class="btn focusable" data-action="rescan" data-key="set-rescan">Rescan library</div>' +
        '<div class="btn focusable" data-action="change-server" data-key="set-server">Change companion</div>' +
        '<div class="btn focusable" data-action="yt-signin" data-key="set-youtube">Use YouTube</div>' +
        '<div class="btn danger focusable" data-action="unpair" data-key="set-unpair">Forget this TV</div></div></div>' +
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
      var target = key ? main.querySelector('[data-key="' + key + '"]') : null;
      if (opts.focusRail) { target = null; }
      if (!target && !opts.focusRail) { target = main.querySelector('.focusable'); }
      // A page that finishes late must not pull focus from an open player
      // or menu: OK would then press a hidden button behind it.
      var covered = app.layer && app.layer !== 'shell';
      if (target && !opts.focusRail && !covered) { focus.focus(target, { noScroll: !!view.scroll }); }
      if (view.scroll) { main.scrollTop = view.scroll; }
      if (!target && !covered) { focus.ensure(); }
    }, function (err) {
      if (token !== app.navToken) { return; }
      if (err && err.status === 401) { return; }
      main.innerHTML = '<div class="page">' + message('Cannot load this page', errorText(err), { action: 'reload', label: 'Try again' }) + '</div>';
      focus.focusFirst('[data-key="empty-act"]');
    });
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
      if (isYouTube() ? youtube.signedIn() : companion.token) { stopLogin(); enterShell(); return; }
      return confirmExit();
    }
    if (focus.current && $('rail').contains(focus.current) === false && app.history.length === 0 && app.view && app.view.name === 'home') {
      focus.focusFirst('[data-view="home"]');
      return;
    }
    var prev = app.history.pop();
    if (prev) { show(prev.name, prev.params, { back: true, restore: prev }); return; }
    if (app.view && app.view.name !== 'home') { show('home', {}, { replace: true }); return; }
    confirmExit();
  }

  function confirmExit() {
    var now = Date.now();
    if (now - app.exitArmed < 2500) {
      try { root.tizen.application.getCurrentApplication().exit(); } catch (e) { toast('Use the Home button to leave BitChord.'); }
      return;
    }
    app.exitArmed = now;
    toast('Press Back again to exit');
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
  }

  function setMode(next) {
    if (next !== mode) { player.clear(); }
    mode = next;
    api = next === 'youtube' ? youtube : companion;
    player.api = api;
    settings.set('mode', next);
    lastTrackId = null;
    lyrics = null;
    lyricsOn = false;
    app.history = [];
    app.view = null;
    applyMode();
  }

  function applyMode() {
    var yt = isYouTube();
    ['albums', 'artists', 'songs'].forEach(function (v) { doc.querySelector('#rail [data-view="' + v + '"]').hidden = yt; });
    doc.querySelector('#rail [data-view="playlists"] span').textContent = yt ? 'Library' : 'Playlists';
    doc.querySelector('[data-action="lyrics"]').hidden = yt;
    $('np-lyrics').hidden = true;
    $('np-up').hidden = false;
  }

  // Sign-in: show a code, then ask YouTube until the phone has confirmed it.
  var loginRun = 0;
  var loginTimer = null;

  function stopLogin() {
    loginRun++;
    clearTimeout(loginTimer);
    $('yt-code-box').hidden = true;
    $('yt-status').textContent = '';
  }

  function startLogin() {
    stopLogin();
    var run = loginRun;
    var status = $('yt-status');
    status.textContent = 'Getting a code…';
    youtube.startLogin().then(function (login) {
      if (run !== loginRun) { return; }
      status.textContent = 'Waiting for your phone…';
      $('yt-url').textContent = login.url;
      $('yt-code').textContent = login.code;
      $('yt-code-box').hidden = false;
      var wait = login.interval, until = Date.now() + login.expires * 1000;
      var tick = function () {
        if (run !== loginRun) { return; }
        youtube.poll(login).then(function (state) {
          if (run !== loginRun) { return; }
          if (state === 'ok') { enterYouTube(); toast('Signed in to YouTube'); return; }
          if (state === 'slow') { wait += 5; }
          loginTimer = setTimeout(tick, wait * 1000);
        }, function (err) {
          if (run !== loginRun) { return; }
          // A dropped connection is retried until the code runs out.
          if (err.code === 'network' || err.code === 'timeout') { if (Date.now() < until) { loginTimer = setTimeout(tick, wait * 1000); return; } }
          $('yt-code-box').hidden = true;
          status.textContent = errorText(err);
        });
      };
      loginTimer = setTimeout(tick, wait * 1000);
    }, function (err) {
      if (run === loginRun) { status.textContent = errorText(err); }
    });
  }

  // BitChord's own playlists live on the Mac. Copy them whenever it is reachable,
  // so they play from YouTube with the Mac off.
  function syncBitChord() {
    if (!companion.base || !companion.token) { return; }
    companion.bitchord().then(function (res) {
      settings.set('bitchord', res.playlists);
    }, function () { /* Mac off or older companion: keep the last copy */ });
  }

  function enterYouTube() {
    stopLogin();
    setMode('youtube');
    setLayer('shell');
    show('home', {}, { replace: true });
  }

  function showSetup(status) {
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
    if (!base) { status.textContent = 'Enter the address the companion shows, like 192.168.1.20:8765. Only local network addresses work.'; return; }
    status.textContent = 'Connecting…';
    var probe = new BC.Api({ base: base });
    probe.info().then(function (info) {
      if (!info || info.name !== 'BitChord TV Companion') { throw new BC.Api.ApiError(0, 'not_companion', 'That address is not a BitChord TV Companion.'); }
      status.textContent = 'Pairing with ' + info.host + '…';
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

  function enterShell() {
    setLayer('shell');
    if (!app.view) { show('home', {}, { replace: true }); }
    else { focus.ensure(); }
  }

  function openPlayer() {
    if (!player.current()) { toast('Nothing is playing.'); return; }
    saveFocus();
    app.playerReturn = focus.current;
    setLayer('player');
    renderPlayer();
    focus.clear();
    focus.focusFirst('[data-key="np-toggle"]');
  }

  function closePlayer() {
    setLayer('shell');
    var prev = app.playerReturn;
    focus.clear();
    if (prev && doc.body.contains(prev)) { focus.focus(prev); } else { focus.ensure(); }
  }

  function openSheet(title, sub, actions) {
    app.sheetReturn = app.layer;
    app.sheetFocus = focus.current;
    app.sheetActions = actions;
    var html = '<div class="sheet-title">' + esc(title) + '</div>' + (sub ? '<div class="sheet-sub">' + esc(sub) + '</div>' : '');
    for (var i = 0; i < actions.length; i++) {
      html += '<div class="sheet-item focusable" data-action="sheet" data-index="' + i + '" data-key="sheet-' + i + '">' +
        (actions[i].icon ? '<i class="ic ic-' + actions[i].icon + '"></i>' : '') + esc(actions[i].label) + '</div>';
    }
    $('sheet-card').innerHTML = html;
    setLayer('sheet');
    focus.clear();
    focus.focusFirst();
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
      { label: 'Play', icon: 'play', run: function () { playFrom(list, index); } },
      { label: 'Play next', icon: 'next', run: function () { playNext(t); } },
      { label: 'Add to queue', icon: 'queue', run: function () { addToQueue([t]); } }
    ];
    if (t.albumId) { acts.push({ label: 'Go to album', icon: 'album', run: function () { show('album', { id: t.albumId }); } }); }
    if (t.artistId) { acts.push({ label: 'Go to artist', icon: 'artist', run: function () { show('artist', { id: t.artistId }); } }); }
    openSheet(t.title, byline(t), acts);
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
    player.playList(tracks, index, false);
  }

  function playNext(t) {
    if (!player.current()) { player.playList([t], 0, false); return; }
    queue.playNext(t);
    refreshQueueViews();
    toast('Playing next: ' + t.title);
  }

  function addToQueue(tracks) {
    var empty = !player.current();
    queue.append(tracks);
    if (empty) { player.playAt(0); }
    refreshQueueViews();
    toast(tracks.length === 1 ? 'Added ' + tracks[0].title : 'Added ' + BC.plural(tracks.length, 'song'));
  }

  function shuffleLibrary() {
    toast('Shuffling your library…', 1500);
    api.shuffle(300).then(function (res) {
      if (!res.items.length) { toast('No music to shuffle.'); return; }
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
    if (!t) {
      $('bar-title').textContent = 'Nothing playing';
      $('bar-sub').textContent = 'Pick something to play';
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
      $('np-backdrop').style.backgroundImage = src ? 'url("' + src.replace(/"/g, '%22') + '")' : 'none';
      $('np-title').textContent = t.title;
      $('np-sub').textContent = t.album ? t.artist + ' — ' + t.album + (t.year ? ' (' + t.year + ')' : '') : t.artist;
      markPlayingRows(t.id);
      renderUpNext();
      renderLyrics();
    }
    $('np-kicker').textContent = player.state === 'error' ? (player.error || 'Playback problem') :
      player.state === 'loading' ? 'Loading…' : (t.format ? 'Now playing · ' + t.format : 'Now playing');
    renderTime();
  }

  function renderTime() {
    var pos = player.position(), dur = player.duration();
    var pct = dur ? Math.min(100, pos / dur * 100) : 0;
    $('bar-fill').style.width = pct + '%';
    $('np-fill').style.width = pct + '%';
    $('np-knob').style.left = pct + '%';
    var p = BC.formatTime(pos), d = BC.formatTime(dur);
    $('bar-pos').textContent = p; $('bar-dur').textContent = d;
    $('np-pos').textContent = p; $('np-dur').textContent = d;
    if (lyricsOn && lyrics && app.layer === 'player') { paintLyrics(); }
  }

  function renderUpNext() {
    var up = queue.upcoming().slice(0, 5);
    var html = '';
    for (var i = 0; i < up.length; i++) {
      var t = up[i];
      html += '<div class="up-row focusable" data-action="queue-jump" data-index="' + (queue.index + 1 + i) + '" data-key="up-' + i + '">' +
        artHtml(t.artUrl, t.album || t.title, 'tiny') + '<span class="row-text"><span class="row-title">' + esc(t.title) + '</span><span class="row-sub">' + esc(t.artist) + '</span></span></div>';
    }
    if (!up.length) { html = '<div class="up-empty">' + (queue.repeat === 'all' ? 'The queue repeats from the start.' : 'Nothing queued after this song.') + '</div>'; }
    var box = $('np-upnext');
    var hadFocus = focus.current && box.contains(focus.current);
    box.innerHTML = html;
    if (hadFocus && app.layer === 'player') { focus.clear(); focus.focusFirst('[data-key="np-next"]'); }
  }

  // Lyrics take the place of "Up next" while switched on.
  var lyricsOn = false;
  var lyrics = null;   // {id, synced, lines}
  var lyricsAt = -2;

  function renderLyrics() {
    var t = player.current();
    var box = $('np-lyrics');
    box.hidden = !lyricsOn;
    $('np-up').hidden = lyricsOn;
    doc.querySelector('[data-action="lyrics"]').classList.toggle('on', lyricsOn);
    if (!lyricsOn || !t) { return; }
    if (lyrics && lyrics.id === t.id) { paintLyrics(); return; }
    var id = t.id;
    lyrics = null;
    box.innerHTML = '<div class="up-empty">Loading lyrics…</div>';
    api.lyrics(id).then(function (res) {
      if (!player.current() || player.current().id !== id) { return; }
      lyrics = { id: id, synced: res.synced, lines: res.lines || [] };
      lyricsAt = -2;
      paintLyrics();
    }, function () {
      if (player.current() && player.current().id === id) { box.innerHTML = '<div class="up-empty">Lyrics could not be loaded.</div>'; }
    });
  }

  function paintLyrics() {
    var box = $('np-lyrics');
    var lines = lyrics.lines;
    if (!lines.length) { box.innerHTML = '<div class="up-empty">No lyrics. Put a .lrc file with the same name next to the song.</div>'; return; }
    var at = -1;
    if (lyrics.synced) {
      var pos = player.position() + 0.2;
      while (at + 1 < lines.length && lines[at + 1].t <= pos) { at++; }
    }
    if (at === lyricsAt && box.querySelector('.lyric')) { return; }
    lyricsAt = at;
    var from = lyrics.synced ? Math.max(0, at - 1) : 0;
    var html = '';
    for (var i = from; i < Math.min(lines.length, from + 6); i++) {
      html += '<div class="lyric' + (i === at ? ' now' : '') + '">' + esc(lines[i].text || '♪') + '</div>';
    }
    box.innerHTML = html;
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
    switch (a) {
      case 'nav':
        if (el.closest('#rail')) { app.history = []; show(el.getAttribute('data-view'), {}, { replace: true }); }
        else { show(el.getAttribute('data-view'), {}); }
        break;
      case 'album': show('album', { id: id }); break;
      case 'artist': show('artist', { id: id }); break;
      case 'playlist': show('playlist', { id: id }); break;
      case 'lyrics': lyricsOn = !lyricsOn; renderLyrics(); break;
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
      case 'shuffle': player.setShuffle(!queue.shuffled); toast(queue.shuffled ? 'Shuffle on' : 'Shuffle off', 1200); break;
      case 'repeat': toast({ off: 'Repeat off', all: 'Repeat queue', one: 'Repeat this song' }[player.cycleRepeat()], 1200); break;
      case 'seekbar': player.toggle(); break;
      case 'queue-jump': player.playAt(index); break;
      case 'queue-more': (function () {
        var t = queue.items[index];
        if (!t) { return; }
        var qa = [
          { label: 'Play now', icon: 'play', run: function () { player.playAt(index); } },
          { label: 'Move up', icon: 'up', run: function () { queueEdit('up', index); } },
          { label: 'Move down', icon: 'down', run: function () { queueEdit('down', index); } },
          { label: 'Remove from queue', icon: 'close', run: function () { queueEdit('remove', index); } }
        ];
        if (t.albumId) { qa.push({ label: 'Go to album', icon: 'album', run: function () { show('album', { id: t.albumId }); } }); }
        openSheet(t.title, t.artist, qa);
      })(); break;
      case 'clear-queue': player.clear(); show('queue', {}, { replace: true }); break;
      case 'sheet': (function () {
        var act = app.sheetActions && app.sheetActions[index];
        closeSheet();
        if (act) { act.run(); }
      })(); break;
      case 'connect': connect(); break;
      case 'yt-signin':
        if (youtube.signedIn()) { enterYouTube(); } else { showSetup(); startLogin(); }
        break;
      case 'yt-browse': enterYouTube(); break;
      case 'yt-signout':
        openSheet('Sign out of YouTube?', 'This TV forgets your account.', [
          { label: 'Sign out', icon: 'close', run: function () {
            youtube.signOut();
            player.clear();
            app.view = null;
            app.history = [];
            showSetup();
            toast('Signed out');
          } },
          { label: 'Cancel', run: function () {} }
        ]);
        break;
      case 'reload': show(app.view ? app.view.name : 'home', app.view ? app.view.params : {}, { replace: true }); break;
      case 'rescan': api.rescan().then(function () { toast('Rescanning. New music appears in a moment.'); }, function (e) { toast(errorText(e)); }); break;
      case 'change-server': showSetup(); break;
      case 'unpair':
        openSheet('Forget this TV?', 'You will need a new PIN from the companion to connect again.', [
          { label: 'Forget this TV', icon: 'close', run: function () {
            api.unpair().then(null, function () { return null; }).then(function () {
              player.clear();
              settings.set('token', null); companion.token = null; app.view = null; app.history = [];
              showSetup('This TV was removed from the companion.');
            });
          } },
          { label: 'Cancel', run: function () {} }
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
        if (active.id === 'search-input') { runSearch(active.value); }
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
        focus.move(action);
        return;
      case 'enter':
        if (focus.current) { activate(focus.current); }
        return;
      case 'back': case 'exit':
        if (action === 'exit') { try { root.tizen.application.getCurrentApplication().exit(); } catch (err) { /* browser */ } return; }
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
    if (el.getAttribute('data-index') !== null && $('main').contains(el)) { maybeLoadMore(el); }
  };

  // ------------------------------------------------------------------
  // Start
  // ------------------------------------------------------------------
  function start() {
    keys.register(root.tizen);
    doc.addEventListener('keydown', onKey, true);
    doc.addEventListener('click', onClick);
    doc.addEventListener('mouseover', onPointer);
    // Samsung's app rules: media pauses when the app is hidden (another app,
    // the Home screen). It stays paused on return; Play resumes.
    doc.addEventListener('visibilitychange', function () {
      if (doc.hidden && player.state === 'playing') { player.pause(); }
    });
    youtube.onSignedOut = function () {
      player.clear();
      app.view = null;
      app.history = [];
      showSetup();
      toast('You were signed out of YouTube.', 5000);
    };
    companion.onUnauthorized = function () {
      settings.set('token', null);
      companion.token = null;
      if (isYouTube()) { return; } // the background playlist copy; nothing on screen depends on it
      player.clear();
      app.view = null;
      app.history = [];
      showSetup('The companion no longer knows this TV. Pair again with the PIN it shows.');
    };
    $('setup-pin').addEventListener('input', function () {
      var v = this.value.replace(/\D/g, '').slice(0, 6);
      if (v !== this.value) { this.value = v; }
    });
    var vol = settings.get('volume');
    if (typeof vol === 'number') { player.setVolume(vol); }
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
