/* BitChord TV: Samsung remote key handling. ES5 for older Tizen web engines. */
(function (root) {
  'use strict';
  var BC = root.BC = root.BC || {};

  // Keys that Tizen only delivers after tizen.tvinputdevice.registerKey().
  var REGISTERED = [
    'MediaPlayPause', 'MediaPlay', 'MediaPause', 'MediaStop',
    'MediaFastForward', 'MediaRewind', 'MediaTrackPrevious', 'MediaTrackNext',
    'ColorF0Red', 'ColorF1Green', 'ColorF2Yellow', 'ColorF3Blue'
  ];

  // Default Samsung key codes, used when the input device API is unavailable.
  var CODES = {
    37: 'left', 38: 'up', 39: 'right', 40: 'down',
    13: 'enter', 10009: 'back', 8: 'back', 27: 'back', 10182: 'exit',
    10252: 'playpause', 415: 'play', 19: 'pause', 413: 'stop',
    417: 'forward', 412: 'rewind', 10233: 'next', 10232: 'previous',
    403: 'red', 404: 'green', 405: 'yellow', 406: 'blue',
    65376: 'imeDone', 65385: 'imeCancel'
  };

  var NAMES = {
    ArrowLeft: 'left', ArrowUp: 'up', ArrowRight: 'right', ArrowDown: 'down',
    Left: 'left', Up: 'up', Right: 'right', Down: 'down',
    Enter: 'enter', Backspace: 'back', Escape: 'back', XF86Back: 'back',
    MediaPlayPause: 'playpause', MediaPlay: 'play', MediaPause: 'pause', MediaStop: 'stop',
    MediaFastForward: 'forward', MediaRewind: 'rewind',
    MediaTrackNext: 'next', MediaTrackPrevious: 'previous',
    ColorF0Red: 'red', ColorF1Green: 'green', ColorF2Yellow: 'yellow', ColorF3Blue: 'blue',
    ' ': 'playpause'
  };

  function Keys() {
    this.codes = {};
    for (var c in CODES) { if (CODES.hasOwnProperty(c)) { this.codes[c] = CODES[c]; } }
  }

  /** Register media and colour keys with Tizen and learn the device's real codes. */
  Keys.prototype.register = function (tizen) {
    var registered = [];
    if (!tizen || !tizen.tvinputdevice) { return registered; }
    var input = tizen.tvinputdevice;
    for (var i = 0; i < REGISTERED.length; i++) {
      var name = REGISTERED[i];
      try {
        var key = input.getKey ? input.getKey(name) : null;
        if (key && typeof key.code === 'number' && NAMES[name]) { this.codes[key.code] = NAMES[name]; }
      } catch (e) { /* key not on this model */ }
    }
    try {
      if (input.registerKeyBatch) {
        input.registerKeyBatch(REGISTERED);
        registered = REGISTERED.slice();
      } else {
        throw new Error('no batch');
      }
    } catch (e) {
      for (var j = 0; j < REGISTERED.length; j++) {
        try { input.registerKey(REGISTERED[j]); registered.push(REGISTERED[j]); } catch (err) { /* unsupported */ }
      }
    }
    return registered;
  };

  /** Map a keydown event to an action name, or null. */
  Keys.prototype.action = function (event) {
    if (!event) { return null; }
    var code = event.keyCode || event.which;
    if (code && this.codes[code]) { return this.codes[code]; }
    if (event.key && NAMES[event.key]) { return NAMES[event.key]; }
    return null;
  };

  Keys.REGISTERED = REGISTERED;
  Keys.CODES = CODES;
  BC.Keys = Keys;
})(this);
