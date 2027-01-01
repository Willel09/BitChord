/* Entry point for jsc: load the app modules exactly as index.html does, then the tests. */
load('tests/js/harness.js');
load('app/js/i18n.js');
load('app/js/util.js');
load('app/js/keys.js');
load('app/js/queue.js');
load('app/js/focus.js');
load('app/js/api.js');
load('app/js/ytm.js');
load('app/js/google.js');
load('app/js/stream.js');
load('app/js/player.js');
load('app/js/app.js'); // no DOM here: checks it parses and stays inert
load('tests/js/ytm_tests.js');
load('tests/js/tests.js');
