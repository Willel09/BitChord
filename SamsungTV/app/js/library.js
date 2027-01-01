/* BitChord TV: the YouTube Music pages (home, library, album, artist, playlist,
 * search), song actions, the queue page, and what keeps the queue filled.
 * Hooks into app.js through install(); markup only, so it runs without a DOM. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};
  var ROWS = 100;          // rows drawn at a time; the rest follow as focus nears the end
  var HOME_PAGES = 3;      // extra pages of home sections
  var HISTORY = 500;
  var SEARCHES = 8;        // latest searches kept
  var NAME = 150;          // YouTube's limit for a playlist name
  var TABS = [
    { id: 'playlists', label: BC.t('Playlists') }, { id: 'songs', label: BC.t('Songs') }, { id: 'albums', label: BC.t('Albums') },
    { id: 'artists', label: BC.t('Artists') }, { id: 'subscriptions', label: BC.t('Subscriptions') }, { id: 'history', label: BC.t('History') }
  ];
  var LOCAL_FILTERS = [{ id: 'all', label: BC.t('All') }, { id: 'songs', label: BC.t('Songs') }, { id: 'albums', label: BC.t('Albums') }, { id: 'artists', label: BC.t('Artists') }];
  var SHUFFLE_LABEL = { off: BC.t('Shuffle off'), shuffle: BC.t('Shuffle on'), smart: BC.t('Smart Shuffle on') };
  var REPEAT_LABEL = { off: BC.t('Repeat off'), all: BC.t('Repeat queue'), one: BC.t('Repeat this song') };

  function songsOf(items) { return items.filter(function (x) { return x.kind === 'song'; }); }

  /**
   * ctx: {views, youtube, queue, player, settings, isYouTube(), api(), view(), ui}
   * ui: {esc, artHtml, trackRow, albumCard, artistCard, message, toast, openSheet, show, reload, addToQueue, play}
   */
  function install(ctx) {
    var yt = ctx.youtube, queue = ctx.queue, player = ctx.player, ui = ctx.ui, store = ctx.settings;
    var esc = ui.esc;
    var liked = {};      // id -> bool, changes made on this TV
    var filling = false;
    var dry = {};        // seeds that gave nothing, so they are not asked again
    // Playlists changed on this TV. YouTube's own lists follow a little later.
    var made = {}, renamed = {}, gone = {};

    queue.history = store.get('history') || {};

    // ---- markup ------------------------------------------------------------

    function btn(action, label, key, icon, extra, cls) {
      return '<div class="btn focusable' + (cls ? ' ' + cls : '') + '" data-action="' + action + '" data-key="' + key + '"' + (extra || '') + '>' +
        (icon ? '<i class="ic ic-' + icon + '"></i>' : '') + esc(label) + '</div>';
    }

    function chips(list, active, action, zone) {
      var html = '<div class="chips scroll-x" data-zone="' + zone + '">';
      list.forEach(function (c, i) {
        html += '<div class="chip focusable' + (c.id === active ? ' on' : '') + '" data-action="' + action + '" data-id="' + esc(c.id) + '" data-key="' + zone + '-' + i + '">' + esc(c.label) + '</div>';
      });
      return html + '</div>';
    }

    function card(item, zone, i, list) {
      var song = item.kind === 'song';
      var action = song ? 'play' : 'lib-open';
      return '<div class="card focusable' + (item.kind === 'artist' ? ' artist' : '') + '" data-action="' + action + '"' +
        (song ? ' data-list="' + list + '" data-index="' + i + '"' : ' data-id="' + esc(item.id) + '" data-kind="' + item.kind + '"') +
        ' data-key="' + zone + '-' + item.kind + '-' + (song ? i : esc(item.id)) + '">' +
        ui.artHtml(item.artUrl, item.title, item.kind === 'artist' ? 'round' : 'square') +
        '<div class="card-title">' + esc(item.title) + '</div><div class="card-sub">' + esc(song ? item.artist : item.subtitle || '') + '</div></div>';
    }

    /** A titled row of cards; its songs go into lists[zone]. */
    function cards(title, items, zone, lists, more) {
      if (!items.length) { return ''; }
      var songs = songsOf(items), n = 0;
      lists[zone] = songs;
      var html = '<section class="shelf"><div class="shelf-head"><h2>' + esc(title) + '</h2>' +
        (more ? '<div class="link focusable" data-action="lib-more" data-id="' + esc(more.id) + '" data-params="' + esc(more.params || '') + '" data-title="' + esc(title) + '" data-key="' + zone + '-more">' + BC.t('See all') + '</div>' : '') +
        '</div><div class="shelf-row scroll-x" data-zone="' + zone + '">';
      items.forEach(function (x, i) { html += card(x, zone, x.kind === 'song' ? n++ : i, zone); });
      return html + '</div></section>';
    }

    function grid(items, zone, lists) {
      var html = '<div class="grid" data-zone="' + zone + '">';
      var n = 0;
      lists[zone] = songsOf(items);
      items.forEach(function (x, i) { html += card(x, zone, x.kind === 'song' ? n++ : i, zone); });
      return html + '</div>';
    }

    function rows(tracks, from, to, list, opts) {
      var html = '';
      for (var i = from; i < Math.min(to, tracks.length); i++) { html += ui.trackRow(tracks[i], i, list, opts); }
      return html;
    }

    function signIn() {
      return ui.message(BC.t('Not signed in'), BC.t('Sign in to YouTube Music to see your library.'), { action: 'yt-signin', label: BC.t('Sign in') });
    }

    // ---- the latest searches ---------------------------------------------------

    function searches() { return store.get('searches') || []; }

    function remember(q) {
      q = String(q || '').replace(/\s+/g, ' ').replace(/^ | $/g, '');
      if (!q) { return; }
      var others = searches().filter(function (s) { return s.toLowerCase() !== q.toLowerCase(); });
      store.set('searches', [q].concat(others).slice(0, SEARCHES));
    }

    function searchStart() {
      var list = searches();
      return '<div class="search-hint">' + BC.t('Press OK to type. Results appear as you type.') + '</div>' + (list.length
        ? '<section class="shelf recents"><div class="shelf-head"><h2>' + BC.t('Recent searches') + '</h2></div>' +
          chips(list.map(function (q) { return { id: q, label: q }; }), null, 'lib-recent', 'recents') +
          btn('lib-recents-clear', BC.t('Clear'), 'recents-clear') + '</section>' : '');
    }

    /** `account`: another account is signed in now; the searches were made on this TV and stay. */
    function forget(account) {
      made = {}; renamed = {}; gone = {}; liked = {}; dry = {};
      if (!account) { store.set('searches', null); }
    }

    // ---- own playlists -----------------------------------------------------------

    function canManage() { return ctx.isYouTube() && !!yt.canManage && yt.canManage(); }

    /** Playlists as they are after the changes made here. */
    function settled(items) {
      var out = items.filter(function (x) { return x.kind !== 'playlist' || !gone[x.id]; });
      var known = {}, at = 0;
      out.forEach(function (x, i) {
        known[x.id] = true;
        if (x.id === 'LM') { at = i + 1; }
        if (renamed[x.id]) { x.title = renamed[x.id]; }
      });
      Object.keys(made).forEach(function (id) {
        if (!known[id] && !gone[id]) { out.splice(at, 0, { kind: 'playlist', id: id, title: renamed[id] || made[id], subtitle: BC.t('Playlist'), artUrl: null }); }
      });
      return out;
    }

    function myPlaylists() {
      return yt.library('playlists').then(function (res) { return { items: settled(res.items), continuation: res.continuation }; });
    }

    function askName(heading, value, label, done) {
      ui.askText(heading, value, label, NAME, function (text) {
        var name = String(text || '').replace(/\s+/g, ' ').replace(/^ | $/g, '');
        if (name) { done(name); return; }
        ui.toast(BC.t('Type a name first.'));
        askName(heading, value, label, done);
      });
    }

    /** A new, private playlist, with song `t` in it if there is one. */
    function createPlaylist(t) {
      askName(BC.t('New playlist'), '', BC.t('Create'), function (name) {
        yt.createPlaylist(name, t && t.id).then(function (id) {
          made[id] = name;
          ui.changed();
          ui.toast(t ? BC.t('Added to {0}', name) : BC.t('Created {0}', name));
          if (ctx.view() && ctx.view().name === 'playlists') { ui.reload(); }
        }, fail);
      });
    }

    function renamePlaylist(v) {
      var pg = v.state.page;
      askName(BC.t('Rename playlist'), pg.title, BC.t('Save'), function (name) {
        if (name === pg.title) { return; }
        yt.renamePlaylist(pg.playlistId, name).then(function () {
          renamed[pg.playlistId] = name;
          ui.changed();
          ui.toast(BC.t('Renamed to {0}', name));
          if (ctx.view() === v) { ui.reload(); }
        }, fail);
      });
    }

    function deletePlaylist(v) {
      var pg = v.state.page;
      ui.openSheet(BC.t('Delete {0}?', pg.title), BC.t('The playlist is deleted from your YouTube Music account, on all your devices. This cannot be undone.'), [
        { label: BC.t('Cancel'), run: function () {} },
        { label: BC.t('Delete playlist'), icon: 'close', run: function () {
          yt.deletePlaylist(pg.playlistId).then(function () {
            gone[pg.playlistId] = true;
            ui.changed();
            ui.toast(BC.t('Deleted {0}', pg.title));
            if (ctx.view() === v) { ui.back(); }
          }, fail);
        } }
      ]);
    }

    // ---- long lists ----------------------------------------------------------

    /** Fetches every remaining page; a queue started from this list grows with it. */
    function loadAll(state, token) {
      if (!token) { return Promise.resolve(); }
      state.loading = true;
      return yt.rest(token, function (songs) {
        if (ctx.view() && ctx.view().state !== state && queue.source !== state) { return false; }
        var before = state.lists.tracks.length;
        state.decorate(songs, before);
        Array.prototype.push.apply(state.lists.tracks, songs);
        if (queue.source === state && !queue.isEmpty()) { queue.extend(songs); player._emit('queue'); }
        else if (state.queuedAll && !queue.isEmpty()) { queue.append(songs); player._emit('queue'); }
        if (state.drawn === before && before < ROWS) { draw(state, ROWS); }
        return true;
      }).then(function () { state.loading = false; }, function (err) {
        state.loading = false;
        ui.toast(BC.t('Not the whole list was loaded: {0}', ui.errorText(err)));
      });
    }

    function draw(state, upTo) {
      if (ctx.view() && ctx.view().state !== state) { return; }
      var box = ui.byId('lib-rows');
      if (!box) { return; }
      var to = Math.min(upTo, state.lists.tracks.length);
      if (to <= state.drawn) { return; }
      box.insertAdjacentHTML('beforeend', rows(state.lists.tracks, state.drawn, to, 'tracks', state.rowOpts));
      state.drawn = to;
    }

    /** Called when focus moves: draw more rows before the end is reached. */
    function onFocus(el) {
      var st = ctx.view() && ctx.view().state;
      if (!st || !st.drawn || el.getAttribute('data-list') !== 'tracks') { return; }
      if (parseInt(el.getAttribute('data-index'), 10) > st.drawn - 20) { draw(st, st.drawn + ROWS); }
    }

    // ---- views ---------------------------------------------------------------

    function home(p) {
      var mine = yt.signedIn() ? myPlaylists().then(null, function (err) { return { items: [], error: ui.errorText(err) }; }) : Promise.resolve({ items: [] });
      return Promise.all([yt.home(p.chip || undefined), mine]).then(function (r) {
        var res = r[0], quick = r[1].items.slice(0, 8);
        var lists = {};
        var moods = [{ id: '', label: BC.t('For you') }].concat(res.chips.map(function (c) { return { id: c.params, label: c.title }; }));
        var html = '<div class="page home"><header class="page-head" data-zone="head"><h1>' + ui.greeting() + '</h1><span class="count"></span>' +
          (yt.signedIn() ? '' : btn('yt-signin', BC.t('Sign in'), 'home-signin', null, '', 'primary')) + '</header>' +
          (res.chips.length ? chips(moods, p.chip || '', 'lib-chip', 'moods') : '') +
          (r[1].error ? '<p class="status">' + esc(r[1].error) + '</p>' : '');
        if (quick.length) {
          html += '<div class="quicks" data-zone="quick">';
          quick.forEach(function (q, i) { html += ui.quickTile({ id: q.id, title: q.title, artUrl: q.artUrl, liked: q.id === 'LM' }, i); });
          html += '</div>';
        }
        var n = 0;
        var add = function (shelves) {
          var out = '';
          shelves.forEach(function (s) { out += cards(s.title, s.items, 'h' + (n++), lists, s.more); });
          return out;
        };
        html += add(res.shelves);
        var state = { lists: lists };
        var next = function (token, page) {
          if (!token || page > HOME_PAGES) { return; }
          yt.more(token).then(function (r) {
            var box = ui.byId('lib-home');
            if (!box || !ctx.view() || ctx.view().state !== state) { return; }
            box.insertAdjacentHTML('beforeend', add(r.shelves));
            next(r.continuation, page + 1);
          }, function () { /* the first sections are enough */ });
        };
        return { html: html + '<div id="lib-home"></div></div>', state: state, after: function () { next(res.continuation, 1); } };
      });
    }

    function library(p) {
      var tab = p.tab || 'playlists';
      var head = '<div class="page"><header class="page-head" data-zone="head"><h1>' + BC.t('Your Library') + '</h1><span class="count"></span></header>';
      if (!yt.signedIn()) { return Promise.resolve({ html: head + signIn() + '</div>', state: { lists: {} } }); }
      head += chips(TABS, tab, 'lib-tab', 'tabs');
      if (tab === 'playlists') {
        head += canManage() ? '<div class="detail-actions" data-zone="lib-actions">' + btn('lib-create', BC.t('New playlist'), 'lib-create', 'add') + '</div>'
          : '<p class="help lib-note">' + BC.t('With the Google sign-in, playlists are created, renamed and deleted on your phone. To do it here, choose Link with your Mac in Settings.') + '</p>';
      }
      return (tab === 'playlists' ? myPlaylists() : yt.library(tab)).then(function (res) {
        var songs = tab === 'songs' || tab === 'history';
        var state = { lists: {} };
        if (!res.items.length) {
          return { html: head + ui.message(BC.t('Nothing here yet'), BC.t('Save music in YouTube Music and it shows up here.')) + '</div>', state: state };
        }
        if (songs) { return trackPage(head, state, songsOf(res.items), res.continuation, 'library-' + tab, { art: true }, null, 'tabs-0'); }
        var all = res.items.slice();
        var html = head + grid(all, 'lib', state.lists) + '</div>';
        var next = function (token) {
          if (!token) { return; }
          yt.more(token).then(function (r) {
            var box = ui.one('[data-zone="lib"]');
            if (!box || !ctx.view() || ctx.view().state !== state) { return; }
            var more = '';
            r.items.forEach(function (x, i) { more += card(x, 'lib', all.length + i, 'lib'); });
            Array.prototype.push.apply(all, r.items);
            box.insertAdjacentHTML('beforeend', more);
            next(r.continuation);
          }, function (err) { ui.toast(ui.errorText(err)); });
        };
        return { html: html, state: state, after: function () { next(res.continuation); } };
      });
    }

    /** Play/Shuffle buttons and a list that keeps loading until it is complete. */
    function trackPage(head, state, tracks, continuation, feed, rowOpts, extra, focusKey) {
      state.lists.tracks = tracks;
      state.feed = feed;
      state.rowOpts = rowOpts;
      state.drawn = Math.min(ROWS, tracks.length);
      state.decorate = state.decorate || function () {};
      var html = head +
        (tracks.length ? '<div class="detail-actions" data-zone="song-actions">' + btn('play-all', BC.t('Play'), 'list-play', 'play', ' data-list="tracks"', 'primary') +
          btn('shuffle-all', BC.t('Shuffle'), 'list-shuffle', 'shuffle', ' data-list="tracks"') +
          btn('queue-all', BC.t('Add to queue'), 'list-queue', 'queue', ' data-list="tracks"') + (extra || '') + '</div>'
          : extra ? '<div class="detail-actions" data-zone="song-actions">' + extra + '</div>' : '') +
        '<div class="list" id="lib-rows" data-zone="list">' + rows(tracks, 0, state.drawn, 'tracks', rowOpts) + '</div>';
      return { html: html + '</div>', state: state, focusKey: focusKey || 'list-play', after: function () { loadAll(state, continuation); } };
    }

    function detail(kind) {
      return function (p) {
        var browse = kind === 'playlist' && !/^VL/.test(p.id) ? 'VL' + p.id : p.id;
        return yt.page(browse, p.params).then(function (pg) {
          pg.title = renamed[pg.playlistId] || pg.title;
          var state = { lists: {}, page: pg, title: pg.title };
          var artist = kind === 'artist';
          var sub = kind === 'album' && pg.artistId
            ? '<span class="link focusable" data-action="lib-open" data-kind="artist" data-id="' + esc(pg.artistId) + '" data-key="page-artist">' + esc(pg.subtitle) + '</span>'
            : esc(pg.subtitle);
          if (browse === 'VLLM') { state.title = pg.title = BC.t('Liked Music'); }
          var head = '<div class="page detail"><header class="detail-head" data-zone="head">' +
            (browse === 'VLLM' ? '<div class="art square large liked"><i class="ic ic-thumb"></i></div>'
              : ui.artHtml(pg.artUrl, pg.title, (artist ? 'round' : 'square') + ' large')) +
            '<div class="detail-text"><div class="kicker">' + (kind === 'album' ? BC.t('Album') : artist ? BC.t('Artist') : BC.t('Playlist')) + '</div><h1>' + esc(pg.title) + '</h1>' +
            '<div class="detail-sub">' + sub + '</div></div></header>';
          var extra = '';
          if (yt.signedIn() && artist && pg.channelId) { extra = btn('lib-subscribe', pg.subscribed ? BC.t('Unsubscribe') : BC.t('Subscribe'), 'page-subscribe'); }
          else if (yt.signedIn() && !pg.editable && pg.saved !== null && pg.playlistId) { extra = btn('lib-save', pg.saved ? BC.t('Remove from library') : BC.t('Save to library'), 'page-save'); }
          if (kind === 'playlist' && pg.editable && pg.playlistId && canManage()) {
            extra += btn('lib-rename', BC.t('Rename'), 'page-rename') + btn('lib-delete', BC.t('Delete playlist'), 'page-delete', null, '', 'danger');
          }
          if (kind === 'album') {
            state.decorate = function (songs, at) {
              songs.forEach(function (t, i) { t.album = pg.title; t.albumId = pg.id; t.trackNumber = at + i + 1; t.artUrl = t.artUrl || pg.artUrl; });
            };
          }
          var out = trackPage(head, state, pg.tracks, pg.continuation, p.id,
            kind === 'album' ? { number: true } : { art: true }, extra, pg.tracks.length ? 'list-play' : null);
          var more = '';
          pg.shelves.forEach(function (s, i) {
            // The top-songs shelf is already the list above; it keeps its "See all".
            var items = artist && s.items[0] && s.items[0].kind === 'song' && !s.items[0].video ? [] : s.items;
            if (!items.length && artist && s.more) { items = []; more += '<p>' + btn('lib-more', BC.t('All songs'), 'page-songs', null, ' data-id="' + esc(s.more.id) + '" data-params="' + esc(s.more.params || '') + '"') + '</p>'; }
            more += cards(s.title, items, 'p' + i, state.lists, s.more);
          });
          out.html = out.html.slice(0, -6) + more + '</div>';
          return out;
        });
      };
    }

    /** "See all": a grid of albums, or the full song list of an artist. */
    function browse(p) {
      return yt.page(p.id, p.params).then(function (pg) {
        var state = { lists: {}, page: pg };
        var items = pg.tracks.slice();
        pg.shelves.forEach(function (s) { Array.prototype.push.apply(items, s.items); });
        var head = '<div class="page"><header class="page-head" data-zone="head"><h1>' + esc(pg.title || p.title || BC.t('All')) + '</h1><span class="count"></span></header>';
        if (items.length && items.every(function (x) { return x.kind === 'song'; })) {
          return trackPage(head, state, items, pg.continuation, p.id, { art: true });
        }
        return { html: head + grid(items, 'all', state.lists) + '</div>', state: state };
      });
    }

    var seq = 0;
    function search(p) {
      var yours = ctx.isYouTube();
      var filters = yours ? BC.YouTube.FILTERS : LOCAL_FILTERS;
      var q = p.q || '', filter = p.filter || 'all';
      var html = '<div class="page search"><header class="search-head" data-zone="head"><i class="ic ic-search"></i>' +
        '<input id="search-input" class="field search-field focusable" type="search" autocomplete="off" spellcheck="false" placeholder="' +
        (yours ? BC.t('Search YouTube Music') : BC.t('Songs, albums or artists')) + '" value="' + esc(q) + '" data-key="search-input"></header>' +
        chips(filters, filter, 'lib-filter', 'filters') + '<div id="search-results"></div></div>';
      var state = { lists: {}, q: q };
      return Promise.resolve({ html: html, state: state, focusKey: 'search-input', after: function () {
        var input = ui.byId('search-input'), timer = null;
        input.addEventListener('input', function () {
          clearTimeout(timer);
          timer = setTimeout(function () { p.q = input.value; runSearch(state, p); }, 350);
        });
        runSearch(state, p);
      } });
    }

    function results(state, res, filter) {
      var want = function (k) { return filter === 'all' || filter === k; };
      var limit = filter === 'all' ? 8 : 1000;
      var html = '';
      var section = function (title, list, tracks) {
        if (!tracks.length) { return ''; }
        state.lists[list] = tracks.slice(0, limit);
        return '<section class="shelf"><div class="shelf-head"><h2>' + title + '</h2></div><div class="list" data-zone="' + list + '">' +
          rows(state.lists[list], 0, limit, list, { art: true }) + '</div></section>';
      };
      if (want('songs')) { html += section(BC.t('Songs'), 'results', res.tracks); }
      if (ctx.isYouTube()) {
        if (want('videos')) { html += section(BC.t('Videos'), 'videos', res.videos); }
        ['albums', 'artists', 'playlists'].forEach(function (k) {
          if (!want(k)) { return; }
          var title = k.charAt(0).toUpperCase() + k.slice(1);
          if (filter === 'all') { html += cards(title, res[k], 's-' + k, state.lists); }
          else if (res[k].length) { html += grid(res[k], 's-' + k, state.lists); }
        });
      } else {
        ['albums', 'artists'].forEach(function (k) {
          if (!want(k) || !res[k].length) { return; }
          var build = k === 'albums' ? ui.albumCard : ui.artistCard;
          html += '<section class="shelf"><div class="shelf-head"><h2>' + (k === 'albums' ? BC.t('Albums') : BC.t('Artists')) + '</h2></div><div class="' +
            (filter === 'all' ? 'shelf-row scroll-x' : 'grid') + '" data-zone="s-' + k + '">';
          res[k].forEach(function (x, i) { html += build(x, i, 's-' + k); });
          html += '</div></section>';
        });
      }
      return html;
    }

    function runSearch(state, p) {
      var box = ui.byId('search-results');
      var q = p.q || '', filter = p.filter || 'all';
      if (!box) { return Promise.resolve(); }
      if (!q.replace(/\s/g, '')) { seq++; box.innerHTML = searchStart(); return Promise.resolve(); }
      var mine = ++seq;
      var ask = ctx.isYouTube() ? yt.search(q, filter) : ctx.api().search(q);
      return ask.then(function (res) {
        if (mine !== seq || (ctx.view() && ctx.view().state !== state)) { return; }
        var html = results(state, res, filter);
        box.innerHTML = html || ui.message(BC.t('No matches'), BC.t('Nothing matches "{0}".', q));
        // A single category pages on until YouTube has no more, up to a few screens.
        var page = function (token, n) {
          if (!token || filter === 'all' || n > 4) { return; }
          yt.more(token, 'search').then(function (r) {
            if (mine !== seq) { return; }
            var songs = songsOf(r.items);
            var list = state.lists[filter === 'videos' ? 'videos' : 'results'];
            if ((filter === 'songs' || filter === 'videos') && list && songs.length) {
              var zone = ui.one('#search-results .list');
              var from = list.length;
              Array.prototype.push.apply(list, songs);
              if (zone) { zone.insertAdjacentHTML('beforeend', rows(list, from, list.length, filter === 'videos' ? 'videos' : 'results', { art: true })); }
              page(r.continuation, n + 1);
            }
          }, function () { /* keep what is shown */ });
        };
        if (ctx.isYouTube()) { page(res.continuation, 1); }
      }, function (err) {
        if (mine === seq) { box.innerHTML = ui.message(BC.t('Search failed'), ui.errorText(err)); }
      });
    }

    function section(t) { return t.autoplay ? BC.t('Autoplay') : t.queued ? BC.t('From your queue') : BC.t('Next up'); }

    function queuePage(p) {
      var items = queue.items, state = queue.shuffleState();
      var html = '<div class="page"><header class="page-head" data-zone="head"><h1>' + BC.t('Queue') + '</h1><span class="count">' + items.length + '</span></header>' +
        '<div class="detail-actions" data-zone="queue-modes">' +
        btn('shuffle', SHUFFLE_LABEL[state], 'q-shuffle', 'shuffle', '', state === 'off' ? '' : 'on') +
        btn('repeat', REPEAT_LABEL[queue.repeat], 'q-repeat', queue.repeat === 'one' ? 'repeat-one' : 'repeat', '', queue.repeat === 'off' ? '' : 'on') +
        (ctx.isYouTube() ? btn('lib-autoplay', autoplayOn() ? BC.t('Autoplay on') : BC.t('Autoplay off'), 'q-autoplay', null, '', autoplayOn() ? 'on' : '') : '') +
        (items.length ? btn('clear-queue', BC.t('Clear'), 'q-clear') : '') + '</div>';
      if (!items.length) {
        return Promise.resolve({ html: html + ui.message(BC.t('The queue is empty'), BC.t('Play an album, artist or song and it will show up here.')) + '</div>', state: { lists: {} }, focusKey: 'q-shuffle' });
      }
      var from = Math.max(0, queue.index - (p.back || 10)), to = Math.min(items.length, queue.index + 1 + (p.ahead || ROWS));
      html += '<div class="list queue-list" data-zone="list">';
      if (from > 0) { html += btn('lib-queue-back', BC.t('Show earlier'), 'q-back'); }
      var last = '';
      for (var i = from; i < to; i++) {
        var t = items[i], now = i === queue.index;
        var head = i < queue.index ? BC.t('Played') : now ? BC.t('Now playing') : section(t);
        if (head !== last) { html += '<h3 class="queue-head">' + head + '</h3>'; last = head; }
        html += '<div class="row' + (now ? ' playing' : '') + (i < queue.index ? ' past' : '') + '">' +
          '<div class="row-main focusable" data-action="queue-jump" data-index="' + i + '" data-key="q-' + i + '">' +
          '<span class="row-num">' + (now ? '<i class="ic ic-eq"></i>' : i + 1) + '</span>' + ui.artHtml(t.artUrl, t.album || t.title, 'tiny') +
          '<span class="row-text"><span class="row-title">' + (t.suggestion ? '<span class="spark">✦</span> ' : '') + esc(t.title) + '</span>' +
          '<span class="row-sub">' + (t.suggestion ? BC.t('Smart Shuffle') + ' · ' : '') + esc(t.artist) + '</span></span>' +
          '<span class="row-dur">' + (t.duration ? BC.formatTime(t.duration) : '') + '</span></div>' +
          '<div class="row-more focusable" data-action="queue-more" data-index="' + i + '" data-key="q-m-' + i + '"><i class="ic ic-more"></i></div></div>';
      }
      if (to < items.length) { html += btn('lib-queue-ahead', BC.t('Show more'), 'q-ahead'); }
      html += '</div><p class="legend"><b class="k red">A</b> ' + BC.t('Remove') + ' <b class="k yellow">C</b> ' + BC.t('Move up') + ' <b class="k blue">D</b> ' + BC.t('Move down') + '</p></div>';
      return Promise.resolve({ html: html, state: { lists: {}, queue: true }, focusKey: 'q-' + Math.max(0, queue.index) });
    }

    var local = { home: ctx.views.home, playlists: ctx.views.playlists, playlist: ctx.views.playlist, album: ctx.views.album, artist: ctx.views.artist };
    var mine = { home: home, playlists: library, playlist: detail('playlist'), album: detail('album'), artist: detail('artist') };
    Object.keys(mine).forEach(function (name) {
      ctx.views[name] = function (p) { return ctx.isYouTube() ? mine[name](p) : local[name](p); };
    });
    ctx.views.browse = browse;
    ctx.views.search = search;
    ctx.views.queue = queuePage;

    // ---- keeping the queue filled ------------------------------------------

    function autoplayOn() { return store.get('autoplay') !== false; }

    /** Smart Shuffle suggestions first, then autoplay when the queue runs out. */
    function fill() {
      if (filling || !ctx.isYouTube()) { return Promise.resolve(); }
      var seed = queue.suggestionSeed(), smart = !!seed && !dry['s' + seed.id];
      if (!smart) { seed = autoplayOn() ? queue.autoplaySeed() : null; }
      if (!seed || dry[(smart ? 's' : 'a') + seed.id]) { return Promise.resolve(); }
      filling = true;
      return yt.radio(seed.id).then(function (songs) {
        filling = false;
        if (queue.items.indexOf(seed) < 0) { return fill(); } // another list by now
        var added = smart ? queue.addSuggestions(songs) : (autoplayOn() ? queue.appendAutoplay(songs) : 0);
        if (!added) { dry[(smart ? 's' : 'a') + seed.id] = true; return null; }
        player._emit('queue');
        return fill();
      }, function () { filling = false; });
    }

    player.on(function (kind) {
      if (kind === 'track' && player.current()) {
        queue.history[player.current().id] = Math.floor(Date.now() / 1000);
        var ids = Object.keys(queue.history);
        if (ids.length > HISTORY) {
          ids.sort(function (a, b) { return queue.history[a] - queue.history[b]; });
          ids.slice(0, ids.length - HISTORY).forEach(function (id) { delete queue.history[id]; });
        }
        store.set('history', queue.history);
      }
      if (kind === 'queue' || kind === 'track') { fill(); }
      if (kind !== 'time') { paint(); }
    });

    // ---- song actions ------------------------------------------------------

    function isLiked(t) { return liked.hasOwnProperty(t.id) ? liked[t.id] : t.like === 'LIKE'; }

    function fail(err) { ui.toast(ui.errorText(err)); }

    function setLike(t, on) {
      return yt.like(t.id, on).then(function () {
        liked[t.id] = on;
        t.like = on ? 'LIKE' : 'INDIFFERENT';
        ui.toast(on ? BC.t('Added to Liked songs') : BC.t('Removed from Liked songs'));
        paint();
      }, fail);
    }

    function pickPlaylist(t) {
      return myPlaylists().then(function (res) {
        var lists = res.items.filter(function (x) { return x.kind === 'playlist' && x.id !== 'LM'; });
        var next = function (token) {
          if (!token) { return Promise.resolve(); }
          return yt.more(token).then(function (r) {
            Array.prototype.push.apply(lists, r.items.filter(function (x) { return x.kind === 'playlist'; }));
            return next(r.continuation);
          });
        };
        return next(res.continuation).then(function () {
          var add = canManage() ? [{ label: BC.t('New playlist'), icon: 'add', run: function () { createPlaylist(t); } }] : [];
          if (!lists.length && !add.length) { ui.toast(BC.t('You have no playlists yet. Create one on your phone.')); return; }
          ui.openSheet(BC.t('Add to playlist'), t.title, add.concat(lists.map(function (l) {
            return { label: l.title, icon: 'queue', run: function () {
              yt.addToPlaylist(l.id, t.id).then(function () { ui.toast(BC.t('Added to {0}', l.title)); }, fail);
            } };
          })));
        });
      }).then(null, fail);
    }

    function removeFromPlaylist(t, pg) {
      return yt.removeFromPlaylist(pg.playlistId, t.setVideoId, t.id).then(function () {
        ui.toast(BC.t('Removed from {0}', pg.title));
        ui.reload();
      }, fail);
    }

    function songActions(t) {
      var out = [];
      if (!ctx.isYouTube()) { return out; }
      if (yt.signedIn()) {
        var on = isLiked(t);
        out.push({ label: on ? BC.t('Remove like') : BC.t('Like'), icon: 'thumb', run: function () { setLike(t, !on); } });
        if (!on && !t.like && !liked.hasOwnProperty(t.id)) { out.push({ label: BC.t('Remove like'), icon: 'close', run: function () { setLike(t, false); } }); }
        out.push({ label: BC.t('Add to playlist'), icon: 'queue', run: function () { pickPlaylist(t); } });
        var pg = ctx.view() && ctx.view().state && ctx.view().state.page;
        if (pg && pg.editable && t.setVideoId) { out.push({ label: BC.t('Remove from this playlist'), icon: 'close', run: function () { removeFromPlaylist(t, pg); } }); }
      }
      out.push({ label: BC.t('Start radio'), icon: 'play', run: function () { radio(t); } });
      return out;
    }

    function radio(t) {
      return yt.radio(t.id).then(function (songs) {
        ui.play([t].concat(songs), 0, false);
        ui.toast(BC.t('Radio from {0}', t.title));
      }, fail);
    }

    /** Menu for app.js's song rows and queue rows: its own entries plus these. */
    function trackActions(t, acts) {
      var goes = acts.filter(function (a) { return /^(album|artist)$/.test(a.icon); });
      var rest = acts.filter(function (a) { return goes.indexOf(a) < 0; });
      return rest.concat(songActions(t), goes);
    }

    function queueActions(index, acts) {
      var t = queue.items[index];
      if (!t) { return acts; }
      var extra = t.suggestion ? [{ label: BC.t('Keep in queue'), icon: 'queue', run: function () {
        queue.keep(index); player._emit('queue'); ui.reload();
      } }] : [];
      return extra.concat(trackActions(t, acts));
    }

    // ---- Now Playing and buttons -------------------------------------------

    var controls = ui.one('.np-controls');
    if (controls) {
      controls.insertAdjacentHTML('beforeend', '<div class="ctl focusable" data-action="lib-like" data-key="np-like" title="' + BC.t('Like') + '" hidden><i class="ic ic-thumb"></i></div>' +
        '<div class="ctl focusable" data-action="lib-add" data-key="np-add" title="' + BC.t('Add to playlist') + '" hidden><i class="ic ic-queue"></i></div>');
    }

    function paint() {
      var t = player.current();
      var like = ui.one('[data-action="lib-like"]');
      if (like) { like.hidden = !(ctx.isYouTube() && yt.signedIn()); like.classList.toggle('on', !!t && isLiked(t)); }
      var add = ui.one('[data-action="lib-add"]');
      if (add) { add.hidden = !(ctx.isYouTube() && yt.signedIn()); }
      ui.all('[data-action="shuffle"]').forEach(function (el) {
        el.classList.toggle('on', queue.shuffled);
        el.classList.toggle('smart', queue.smart);
      });
    }

    function playFeed(name, index, shuffle) {
      var st = ctx.view() && ctx.view().state;
      if (!st || !st.feed || name !== 'tracks') { return false; }
      if (!st.lists.tracks.length) { return true; }
      ui.play(st.lists.tracks, index, shuffle);
      queue.source = st; // this load only: a page opened again must not add its songs twice
      return true;
    }

    /** OK on an element. Returns true when handled here. */
    function activate(el) {
      var a = el.getAttribute('data-action'), id = el.getAttribute('data-id');
      var v = ctx.view(), index = parseInt(el.getAttribute('data-index'), 10);
      var list = el.getAttribute('data-list');
      // Opening or playing a result is what makes it a search worth keeping.
      if (v && v.name === 'search' && /^(play|more|lib-open|album|artist)$/.test(a)) { remember(v.params.q); }
      switch (a) {
        case 'lib-recent':
          ui.byId('search-input').value = v.params.q = id;
          remember(id);
          ui.focus('search-input');
          runSearch(v.state, v.params).then(function () { ui.focus('#search-results .focusable', 'search-input'); });
          return true;
        case 'lib-recents-clear':
          store.set('searches', null);
          ui.focus('search-input');
          runSearch(v.state, v.params);
          return true;
        case 'lib-create': createPlaylist(null); return true;
        case 'lib-rename': renamePlaylist(v); return true;
        case 'lib-delete': deletePlaylist(v); return true;
        case 'queue-all':
          if (v && v.state && v.state.loading) { v.state.queuedAll = true; }
          return false;
        case 'play': return playFeed(list, index, undefined);
        case 'play-all': return playFeed(list, undefined, queue.shuffled ? false : undefined);
        case 'shuffle-all': return playFeed(list, undefined, true);
        case 'shuffle':
          var state = queue.cycleShuffle(ctx.isYouTube());
          player._emit('queue');
          ui.toast(SHUFFLE_LABEL[state], 1200);
          paint();
          if (v && v.name === 'queue') { ui.reload(); }
          return true;
        case 'repeat':
          if (!v || v.name !== 'queue' || el.getAttribute('data-key') !== 'q-repeat') { return false; }
          ui.toast(REPEAT_LABEL[player.cycleRepeat()], 1200);
          ui.reload();
          return true;
        case 'shuffle-library':
          if (!ctx.isYouTube()) { return false; }
          if (!yt.signedIn()) { ui.toast(BC.t('Sign in to shuffle your library.')); return true; }
          ui.toast(BC.t('Shuffling your liked songs…'), 1500);
          yt.page('VLLM').then(function (pg) {
            var all = pg.tracks.slice();
            return yt.rest(pg.continuation, function (songs) { Array.prototype.push.apply(all, songs); }).then(function () {
              if (all.length) { ui.play(all, undefined, true); } else { ui.toast(BC.t('No liked songs yet.')); }
            });
          }).then(null, fail);
          return true;
        case 'lib-open':
          var kind = el.getAttribute('data-kind');
          // Mixes and radios have no page of their own: play them.
          if (kind === 'playlist' && /^RD/.test(id)) {
            yt.mix(id).then(function (songs) { if (songs.length) { ui.play(songs, 0, false); } }, fail);
          } else { ui.show(kind, { id: id }); }
          return true;
        case 'lib-more': ui.show('browse', { id: id, params: el.getAttribute('data-params') || undefined, title: el.getAttribute('data-title') }); return true;
        case 'lib-chip': v.params.chip = id; v.focusKey = el.getAttribute('data-key'); ui.reload(); return true;
        case 'lib-tab': v.params.tab = id; v.focusKey = el.getAttribute('data-key'); ui.reload(); return true;
        case 'lib-filter': v.params.filter = id; v.focusKey = el.getAttribute('data-key'); ui.reload(); return true;
        case 'lib-save': case 'lib-subscribe':
          var pg = v.state.page;
          var on = a === 'lib-save' ? !pg.saved : !pg.subscribed;
          (a === 'lib-save' ? yt.save(pg.playlistId, on) : yt.subscribe(pg.channelId, on)).then(function () {
            ui.toast(a === 'lib-save' ? (on ? BC.t('Saved to library') : BC.t('Removed from library')) : (on ? BC.t('Subscribed') : BC.t('Unsubscribed')));
            v.focusKey = el.getAttribute('data-key');
            ui.reload();
          }, fail);
          return true;
        case 'lib-autoplay':
          store.set('autoplay', !autoplayOn());
          if (!autoplayOn()) { queue.removeAutoplay(); }
          player._emit('queue');
          v.focusKey = 'q-autoplay';
          ui.reload();
          return true;
        case 'lib-queue-ahead': v.params.ahead = (v.params.ahead || ROWS) + ROWS; ui.reload(); return true;
        case 'lib-queue-back': v.params.back = (v.params.back || 10) + ROWS; ui.reload(); return true;
        case 'lib-like': if (player.current()) { setLike(player.current(), !isLiked(player.current())); } return true;
        case 'lib-add': if (player.current()) { pickPlaylist(player.current()); } return true;
        default: return false;
      }
    }

    /** app.js started playing `list`: remember a paged one so later pages join. */
    function played(list) {
      var st = ctx.view() && ctx.view().state;
      if (list === 'tracks' && st && st.feed) { queue.source = st; }
    }

    /** The search field was confirmed. False when another page is showing. */
    function searchFor(q) {
      var v = ctx.view();
      if (!v || v.name !== 'search') { return false; }
      v.params.q = q;
      remember(q);
      runSearch(v.state, v.params);
      return true;
    }

    return {
      forget: forget, played: played, searchFor: searchFor,
      activate: activate, onFocus: onFocus, paint: paint, fill: fill, trackActions: trackActions, queueActions: queueActions,
      runSearch: runSearch, isLiked: isLiked, setLike: setLike, pickPlaylist: pickPlaylist
    };
  }

  BC.Library = { install: install, TABS: TABS, ROWS: ROWS };
})(this);
