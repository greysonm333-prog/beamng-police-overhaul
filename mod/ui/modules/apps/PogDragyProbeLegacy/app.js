// POG Dragy Probe (Angular): legacy AngularJS fallback for the `ui` spike.
//
// Same job as the Vue app (PogDragyProbe/app.vue): show the speed pushed from
// GE Lua and answer every packet with pog_spike_ui.onAppPing(3, n, seq), so the
// spike learns whether legacy Angular HUD apps still work in v0.40. Like the
// Vue app it also polls pog_spike_ui.pollState(...) with
// bngApi.engineLua(code, callback), the pull path.
// Pattern from documentation.beamng.com/modding/ui/app_creation and the
// HeatSoak mod (v0.40.4): a directive on the 'beamng.apps' module, custom
// guihooks events received with scope.$on(name, fn(event, data)), Lua called
// with bngApi.engineLua(code). Unverified in v0.40: see docs/spikes/ui.md.
angular.module('beamng.apps')
.directive('pogDragyProbeLegacy', ['$interval', function ($interval) {
  // Keep in sync with pog_spike_ui and pog_spike_ui_logic.APP_KIND.angular.
  var PACKET_HOOK = 'PogSpikeUiPacket';
  var COMMAND_ACK_HOOK = 'PogSpikeUiCommandAck';
  var KIND_ANGULAR = 3;
  var STALE_AFTER_MS = 1500;
  var STALE_CHECK_MS = 500;
  var POLL_IDLE_MS = 1000;     // poll rate while no spike run is active
  var POLL_LIVE_MS = 250;      // poll rate during a run
  var POLL_TIMEOUT_MS = 2000;  // a poll with no reply for this long counts as lost
  var STATUS_TEXT = {
    live: 'LIVE',
    waiting: 'waiting for spike',
    stale: 'no data (spike stopped?)',
    finished: 'spike finished'
  };
  var STATUS_COLORS = { live: '#22c55e', waiting: '#f59e0b', stale: '#f59e0b', finished: '#38bdf8' };

  var ROW = 'display:flex; justify-content:space-between; font-size:0.85em; font-variant-numeric:tabular-nums;';
  var LABEL = 'color:#94a3b8;';

  return {
    restrict: 'EA',
    replace: true,
    template:
      '<div style="box-sizing:border-box; width:100%; height:100%; padding:0.6em 0.8em;' +
        ' background:rgba(10,14,22,0.88); color:#f1f5f9; font-family:sans-serif; font-size:13px;' +
        ' border-radius:6px; overflow:hidden; display:flex; flex-direction:column; gap:0.25em;' +
        ' pointer-events:auto; user-select:none;">' +
        '<div style="font-size:0.75em; font-weight:700; letter-spacing:0.08em; color:#94a3b8;' +
          ' display:flex; justify-content:space-between;">' +
          '<span>POG DRAGY PROBE &middot; ANGULAR</span>' +
          '<span ng-style="{color: statusColor()}">{{ statusText() }}</span>' +
        '</div>' +
        '<div style="font-size:2.6em; font-weight:800; line-height:1; font-variant-numeric:tabular-nums;">' +
          '{{ speedKnown() ? (shown().speedKmh | number:1) : "--" }}' +
          '<span style="font-size:0.35em; font-weight:600; color:#94a3b8; margin-left:0.25em;">km/h</span>' +
        '</div>' +
        '<div style="font-size:0.85em; color:#cbd5e1;">' +
          '{{ speedKnown() ? (shown().speedMph | number:1) + " mph" : "speed unknown" }}</div>' +
        '<div style="' + ROW + '"><span style="' + LABEL + '">Packet #</span>' +
          '<span>{{ shown() ? shown().seq : "-" }}<span ng-if="isLive()">' +
          '&nbsp;&nbsp;({{ shown().remaining | number:0 }} s left)</span></span></div>' +
        '<div style="' + ROW + '"><span style="' + LABEL + '">Pings sent</span>' +
          '<span>{{ pingsSent }}<span ng-if="pingErrors">&nbsp;&nbsp;({{ pingErrors }} failed)</span></span></div>' +
        '<div style="' + ROW + '"><span style="' + LABEL + '">Lua got pings</span>' +
          '<span>{{ shown() && shown().pingsReceived !== undefined ? shown().pingsReceived : "-" }}</span></div>' +
        '<div style="' + ROW + '"><span style="' + LABEL + '">Round trip</span>' +
          '<span>{{ shown() && shown().lastRttMs >= 0 ? (shown().lastRttMs | number:0) + " ms" : "-" }}</span></div>' +
        '<div style="' + ROW + '"><span style="' + LABEL + '">Poll replies</span>' +
          '<span>{{ pollReplies }} / {{ polls }}<span ng-if="lastPollRtt >= 0">' +
          '&nbsp;&nbsp;({{ lastPollRtt | number:0 }} ms)</span>' +
          '<span ng-if="pollLost">&nbsp;&nbsp;{{ pollLost }} lost</span></span></div>' +
        '<div style="' + ROW + '"><span style="' + LABEL + '">Lua path</span><span>{{ path }}</span></div>' +
        '<div ng-if="error" style="font-size:0.75em; color:#f87171;">{{ error }}</div>' +
        '<button ng-click="press()" style="margin-top:auto; padding:0.35em 0.5em; font-size:0.85em;' +
          ' font-weight:700; color:#f1f5f9; background:#2563eb; border:none; border-radius:4px; cursor:pointer;">' +
          'Send test command ({{ presses }} sent, {{ acks }} acked)</button>' +
      '</div>',
    link: function (scope) {
      scope.p = null;
      scope.status = 'waiting';
      scope.pingsSent = 0;
      scope.pingErrors = 0;
      scope.presses = 0;
      scope.acks = 0;
      scope.error = '';
      scope.polls = 0;
      scope.pollReplies = 0;
      scope.pollLost = 0;
      scope.lastPollRtt = -1;
      var lastPacketAt = 0;
      var pollPacket = null;
      var lastPollAt = 0;
      var destroyed = false;

      function api() {
        if (window.bngApi && typeof window.bngApi.engineLua === 'function') return window.bngApi;
        if (typeof bngApi !== 'undefined' && bngApi && typeof bngApi.engineLua === 'function') return bngApi;
        return null;
      }
      scope.path = api() ? 'bngApi' : 'none';

      // Run Lua in GE. With a callback, Lua's return value is passed to it.
      // Returns false if the call could not be made.
      function callLua(code, callback) {
        var target = api();
        if (!target) {
          scope.pingErrors++;
          scope.error = 'bngApi.engineLua not found';
          return false;
        }
        try {
          if (callback) target.engineLua(code, callback);
          else target.engineLua(code);
          return true;
        } catch (e) {
          scope.pingErrors++;
          scope.error = 'engineLua failed: ' + (e && e.message ? e.message : e);
          return false;
        }
      }

      function clock() {
        return window.performance && performance.now ? performance.now() : Date.now();
      }

      function decode(data) {
        if (typeof data === 'string') {
          try { return JSON.parse(data); } catch (e) { return null; }
        }
        return data && typeof data === 'object' ? data : null;
      }

      function wholeNumber(value) {
        var n = Number(value);
        return isFinite(n) ? Math.floor(n) : null;
      }

      // Pushed packets drive the display; if none arrive but polls do, the
      // polled packet is shown instead and the status label says so.
      function pollLive() {
        return scope.status !== 'live' && !!pollPacket && pollPacket.state === 'running' &&
          Date.now() - lastPollAt < STALE_AFTER_MS;
      }
      scope.shown = function () { return pollLive() ? pollPacket : scope.p; };
      scope.isLive = function () { return scope.status === 'live' || pollLive(); };
      scope.speedKnown = function () { var s = scope.shown(); return !!(s && s.speedOk); };
      scope.statusText = function () { return pollLive() ? 'LIVE (poll only)' : STATUS_TEXT[scope.status]; };
      scope.statusColor = function () { return pollLive() ? STATUS_COLORS.stale : STATUS_COLORS[scope.status]; };

      // Pull path: ask Lua for the latest packet and time the reply.
      var pollTimer = null;
      var pollSentAt = 0;
      var pollInFlight = false;
      function poll() {
        pollTimer = null;
        if (destroyed) return;
        var now = clock();
        if (pollInFlight && now - pollSentAt < POLL_TIMEOUT_MS) {
          pollTimer = setTimeout(poll, POLL_LIVE_MS);
          return;
        }
        if (pollInFlight) scope.pollLost++;
        scope.polls++;
        pollInFlight = true;
        pollSentAt = now;
        var sentAt = now;
        var rtt = scope.lastPollRtt >= 0 ? scope.lastPollRtt.toFixed(1) : '-1';
        var ok = callLua('pog_spike_ui and pog_spike_ui.pollState(' + KIND_ANGULAR + ', ' + scope.polls + ', ' +
          rtt + ')', function (raw) {
          if (destroyed || sentAt !== pollSentAt) return; // late reply to a poll already counted as lost
          pollInFlight = false;
          scope.pollReplies++;
          scope.lastPollRtt = clock() - sentAt;
          var data = decode(raw);
          pollPacket = data && data.state ? data : null;
          lastPollAt = Date.now();
          scope.$evalAsync();
        });
        if (!ok) pollInFlight = false;
        var running = pollPacket && pollPacket.state === 'running';
        pollTimer = setTimeout(poll, running || scope.status === 'live' ? POLL_LIVE_MS : POLL_IDLE_MS);
      }

      scope.press = function () {
        scope.presses++;
        callLua('if pog_spike_ui then pog_spike_ui.onAppCommand(' + KIND_ANGULAR + ', ' + scope.presses + ') end');
      };

      scope.$on(PACKET_HOOK, function (event, raw) {
        var data = decode(raw);
        if (!data) return;
        scope.p = data;
        lastPacketAt = Date.now();
        scope.status = data.state === 'finished' ? 'finished' : 'live';
        var seq = wholeNumber(data.seq);
        if (seq !== null && data.state !== 'finished') {
          scope.pingsSent++;
          // Numbers only: the Lua string contains no text from the packet.
          callLua('if pog_spike_ui then pog_spike_ui.onAppPing(' + KIND_ANGULAR + ', ' + scope.pingsSent +
            ', ' + seq + ') end');
        }
        scope.$evalAsync();
      });

      scope.$on(COMMAND_ACK_HOOK, function (event, raw) {
        var data = decode(raw);
        if (data && wholeNumber(data.kind) === KIND_ANGULAR) {
          scope.acks = wholeNumber(data.count) || scope.acks + 1;
          scope.$evalAsync();
        }
      });

      var timer = $interval(function () {
        if (scope.status === 'live' && Date.now() - lastPacketAt > STALE_AFTER_MS) scope.status = 'stale';
      }, STALE_CHECK_MS);

      poll();

      scope.$on('$destroy', function () {
        destroyed = true;
        $interval.cancel(timer);
        if (pollTimer) clearTimeout(pollTimer);
      });
    }
  };
}]);
