<script>
// POG Dragy Probe (Vue): Milestone 0 probe for the `ui` spike.
//
// Shows the player's speed pushed from GE Lua (pog_spike_ui) and answers every
// packet with pog_spike_ui.onAppPing(kind, n, seq) so the GE side can time the
// round trip. A button calls pog_spike_ui.onAppCommand(kind, n) to prove that
// clicks in a HUD app reach Lua. It also polls pog_spike_ui.pollState(...)
// through engineLua(code, callback) (the pull path), which proves Lua return
// values reach the app and keeps the display alive if pushed events never
// arrive. Later this app becomes the Dragy-style meter.
//
// Written as a render function (no <template>) so it does not depend on the
// game compiling templates at runtime; the published TaxiDriverHUD mod for
// v0.40.5 ships its app.vue the same way. `vue` and `@/bridge` resolve to the
// game's own runtime. Unverified: see docs/spikes/ui.md, "API assumptions".
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

// Keep in sync with pog_spike_ui (PACKET_HOOK, COMMAND_ACK_HOOK) and
// pog_spike_ui_logic.APP_KIND.
const PACKET_HOOK = "PogSpikeUiPacket"
const COMMAND_ACK_HOOK = "PogSpikeUiCommandAck"
const KIND_VUE_BRIDGE = 1
const KIND_VUE_WINDOW = 2
const STALE_AFTER_MS = 1500 // no packet for this long while "live" means the stream stopped
const STALE_CHECK_MS = 500
const POLL_IDLE_MS = 1000     // poll rate while no spike run is active
const POLL_LIVE_MS = 250      // poll rate during a run
const POLL_TIMEOUT_MS = 2000  // a poll with no reply for this long counts as lost

// The game passes hook arguments as decoded JSON; accept a JSON string too.
function decode(data) {
  if (typeof data === "string") {
    try { return JSON.parse(data) } catch (e) { return null }
  }
  return data && typeof data === "object" ? data : null
}

function wholeNumber(value) {
  const n = Number(value)
  return Number.isFinite(n) ? Math.trunc(n) : null
}

function fmt(value, digits) {
  const n = Number(value)
  return Number.isFinite(n) ? n.toFixed(digits) : "-"
}

// Find a way to talk to the game. Prefer the Vue bridge, fall back to the
// global bngApi. Returns { events, engineLua, kind, path, error }.
function connect() {
  const out = { events: null, engineLua: null, kind: KIND_VUE_BRIDGE, path: "none", error: "" }
  try {
    const bridge = useBridge()
    if (bridge && bridge.events && typeof bridge.events.on === "function") out.events = bridge.events
    if (bridge && bridge.api && typeof bridge.api.engineLua === "function") {
      out.engineLua = bridge.api.engineLua.bind(bridge.api)
      out.path = "useBridge"
    }
  } catch (e) {
    out.error = "useBridge failed: " + (e && e.message ? e.message : e)
  }
  if (!out.engineLua && window.bngApi && typeof window.bngApi.engineLua === "function") {
    out.engineLua = window.bngApi.engineLua.bind(window.bngApi)
    out.kind = KIND_VUE_WINDOW
    out.path = "window.bngApi"
  }
  if (!out.events) out.error = out.error || "no event bus from useBridge()"
  return out
}

const S = {
  root: "box-sizing:border-box;width:100%;height:100%;padding:0.6em 0.8em;background:rgba(10,14,22,0.88);" +
    "color:#f1f5f9;font-family:sans-serif;font-size:13px;border-radius:6px;overflow:hidden;" +
    "display:flex;flex-direction:column;gap:0.25em;pointer-events:auto;user-select:none;",
  title: "font-size:0.75em;font-weight:700;letter-spacing:0.08em;color:#94a3b8;" +
    "display:flex;justify-content:space-between;",
  speed: "font-size:2.6em;font-weight:800;line-height:1;font-variant-numeric:tabular-nums;",
  unit: "font-size:0.35em;font-weight:600;color:#94a3b8;margin-left:0.25em;",
  sub: "font-size:0.85em;color:#cbd5e1;font-variant-numeric:tabular-nums;",
  row: "display:flex;justify-content:space-between;font-size:0.85em;font-variant-numeric:tabular-nums;",
  label: "color:#94a3b8;",
  button: "margin-top:auto;padding:0.35em 0.5em;font-size:0.85em;font-weight:700;color:#f1f5f9;" +
    "background:#2563eb;border:none;border-radius:4px;cursor:pointer;",
  error: "font-size:0.75em;color:#f87171;",
}
const STATUS_COLORS = { live: "#22c55e", waiting: "#f59e0b", stale: "#f59e0b", finished: "#38bdf8" }
const STATUS_TEXT = {
  live: "LIVE",
  waiting: "waiting for spike",
  stale: "no data (spike stopped?)",
  finished: "spike finished",
}

export default defineComponent({
  name: "PogDragyProbe",
  setup() {
    const link = connect()
    const st = reactive({
      status: "waiting",
      packet: null,
      pingsSent: 0,
      pingErrors: 0,
      presses: 0,
      acks: 0,
      lastPacketAt: 0,
      polls: 0,
      pollReplies: 0,
      pollLost: 0,
      lastPollRtt: -1,
      pollPacket: null,
      lastPollAt: 0,
      now: Date.now(), // refreshed by the stale check so the render re-runs
      error: link.error,
    })

    // Run Lua in GE. With a callback, Lua's return value is passed to it.
    // Returns false if the call could not be made.
    function callLua(code, callback) {
      if (!link.engineLua) {
        st.pingErrors++
        st.error = "no engineLua function found"
        return false
      }
      try {
        if (callback) link.engineLua(code, callback)
        else link.engineLua(code)
        return true
      } catch (e) {
        st.pingErrors++
        st.error = "engineLua failed: " + (e && e.message ? e.message : e)
        return false
      }
    }

    // Pull path: ask Lua for the latest packet and time the reply (JS clock).
    // The previous poll's round trip goes with each call, numbers only.
    let pollTimer = null
    let pollSentAt = 0
    let pollInFlight = false
    let unmounted = false
    function poll() {
      pollTimer = null
      if (unmounted) return
      const now = performance.now()
      if (pollInFlight && now - pollSentAt < POLL_TIMEOUT_MS) {
        pollTimer = setTimeout(poll, POLL_LIVE_MS)
        return
      }
      if (pollInFlight) st.pollLost++
      st.polls++
      pollInFlight = true
      pollSentAt = now
      const sentAt = now
      const rtt = st.lastPollRtt >= 0 ? st.lastPollRtt.toFixed(1) : "-1"
      const ok = callLua(`pog_spike_ui and pog_spike_ui.pollState(${link.kind}, ${st.polls}, ${rtt})`, (raw) => {
        if (unmounted || sentAt !== pollSentAt) return // a late reply to a poll already counted as lost
        pollInFlight = false
        st.pollReplies++
        st.lastPollRtt = performance.now() - sentAt
        const data = decode(raw)
        st.pollPacket = data && data.state ? data : null
        st.lastPollAt = Date.now()
        st.now = st.lastPollAt
      })
      if (!ok) pollInFlight = false
      const running = st.pollPacket && st.pollPacket.state === "running"
      pollTimer = setTimeout(poll, running || st.status === "live" ? POLL_LIVE_MS : POLL_IDLE_MS)
    }

    function onPacket(raw) {
      const data = decode(raw)
      if (!data) return
      st.packet = data
      st.lastPacketAt = Date.now()
      st.status = data.state === "finished" ? "finished" : "live"
      const seq = wholeNumber(data.seq)
      if (seq === null || data.state === "finished") return
      st.pingsSent++
      // Numbers only: the Lua string contains no text from the packet.
      callLua(`if pog_spike_ui then pog_spike_ui.onAppPing(${link.kind}, ${st.pingsSent}, ${seq}) end`)
    }

    function onAck(raw) {
      const data = decode(raw)
      if (data && wholeNumber(data.kind) === link.kind) st.acks = wholeNumber(data.count) || st.acks + 1
    }

    function press() {
      st.presses++
      callLua(`if pog_spike_ui then pog_spike_ui.onAppCommand(${link.kind}, ${st.presses}) end`)
    }

    let timer = null
    onMounted(() => {
      if (link.events) {
        link.events.on(PACKET_HOOK, onPacket)
        link.events.on(COMMAND_ACK_HOOK, onAck)
      }
      timer = setInterval(() => {
        st.now = Date.now()
        if (st.status === "live" && Date.now() - st.lastPacketAt > STALE_AFTER_MS) st.status = "stale"
      }, STALE_CHECK_MS)
      poll()
    })
    onBeforeUnmount(() => {
      if (link.events && typeof link.events.off === "function") {
        link.events.off(PACKET_HOOK, onPacket)
        link.events.off(COMMAND_ACK_HOOK, onAck)
      }
      if (timer) clearInterval(timer)
      unmounted = true
      if (pollTimer) clearTimeout(pollTimer)
    })

    function row(label, value) {
      return h("div", { style: S.row }, [h("span", { style: S.label }, label), h("span", value)])
    }

    return () => {
      // Pushed packets drive the display; if none arrive but polls do, show
      // the polled packet instead and say so in the status label.
      const eventsLive = st.status === "live"
      const pollLive = !eventsLive && st.pollPacket && st.pollPacket.state === "running" &&
        st.now - st.lastPollAt < STALE_AFTER_MS
      const shown = pollLive ? st.pollPacket : st.packet
      const p = shown || {}
      const speedKnown = shown && p.speedOk
      const statusText = pollLive ? "LIVE (poll only)" : STATUS_TEXT[st.status]
      const statusColor = pollLive ? STATUS_COLORS.stale : STATUS_COLORS[st.status]
      return h("div", { style: S.root }, [
        h("div", { style: S.title }, [
          h("span", "POG DRAGY PROBE · VUE"),
          h("span", { style: "color:" + statusColor }, statusText),
        ]),
        h("div", { style: S.speed }, [
          speedKnown ? fmt(p.speedKmh, 1) : "--",
          h("span", { style: S.unit }, "km/h"),
        ]),
        h("div", { style: S.sub }, speedKnown ? fmt(p.speedMph, 1) + " mph" : "speed unknown"),
        row("Packet #", shown
          ? String(p.seq) + (eventsLive || pollLive ? "  (" + fmt(p.remaining, 0) + " s left)" : "")
          : "-"),
        row("Pings sent", String(st.pingsSent) + (st.pingErrors ? "  (" + st.pingErrors + " failed)" : "")),
        row("Lua got pings", shown && p.pingsReceived !== undefined ? String(p.pingsReceived) : "-"),
        row("Round trip", shown && p.lastRttMs >= 0 ? fmt(p.lastRttMs, 0) + " ms" : "-"),
        row("Poll replies", String(st.pollReplies) + " / " + st.polls +
          (st.lastPollRtt >= 0 ? "  (" + fmt(st.lastPollRtt, 0) + " ms)" : "") +
          (st.pollLost ? "  " + st.pollLost + " lost" : "")),
        row("Lua path", link.path),
        st.error ? h("div", { style: S.error }, st.error) : null,
        h("button", { style: S.button, onClick: press },
          "Send test command (" + st.presses + " sent, " + st.acks + " acked)"),
      ])
    }
  },
})
</script>
