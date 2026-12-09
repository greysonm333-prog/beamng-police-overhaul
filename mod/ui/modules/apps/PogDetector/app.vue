<script>
// POG Radar Detector: the screen of the radar detector POG item. Shows the "PogDetector" event pushed
// 10 times a second by pog_parts_detector while a detector is fitted (Ctrl+W > POG > Radar detector).
// Layout like a modern colour-screen detector: speed on the left, arrow in the middle, band and
// frequency on the right, 8 bars underneath that go green -> yellow -> red. Beeps are made here
// with WebAudio [unverified in BeamNG's UI browser]; their rate comes from the game (beepMs).
// Render function, no <template>, same pattern as the other POG apps.
import { defineComponent, h, reactive, onMounted, onBeforeUnmount } from "vue"
import { useBridge } from "@/bridge"

const EVENT = "PogDetector"
const STALE_AFTER_MS = 1500
const TONE_HZ = 2900          // alert tone pitch
const TONE_S = 0.045          // one beep
const MAX_GAIN = 0.25         // WebAudio gain at volume 1
const BAR_COLORS = ["#22c55e", "#22c55e", "#84cc16", "#a3e635", "#facc15", "#f59e0b", "#f97316", "#ef4444"]
const ARROWS = { front: "▲", rear: "▼", side: "◆" }

function decode(data) {
  if (typeof data === "string") {
    try { return JSON.parse(data) } catch (e) { return null }
  }
  return data && typeof data === "object" ? data : null
}

function connect() {
  const out = { events: null, engineLua: null }
  try {
    const bridge = useBridge()
    if (bridge && bridge.events && typeof bridge.events.on === "function") out.events = bridge.events
    if (bridge && bridge.api && typeof bridge.api.engineLua === "function") {
      out.engineLua = bridge.api.engineLua.bind(bridge.api)
    }
  } catch (e) { /* fall through to window.bngApi */ }
  if (!out.engineLua && window.bngApi && typeof window.bngApi.engineLua === "function") {
    out.engineLua = window.bngApi.engineLua.bind(window.bngApi)
  }
  return out
}

// One short beep; the AudioContext is made on first use and reused.
function makeBeeper() {
  let ctx = null
  return {
    beep(volume) {
      try {
        const AC = window.AudioContext || window.webkitAudioContext
        if (!AC) return
        if (!ctx) ctx = new AC()
        if (ctx.state === "suspended" && typeof ctx.resume === "function") ctx.resume()
        const t = ctx.currentTime
        const osc = ctx.createOscillator()
        const gain = ctx.createGain()
        osc.type = "square"
        osc.frequency.value = TONE_HZ
        gain.gain.setValueAtTime(0, t)
        gain.gain.linearRampToValueAtTime(MAX_GAIN * volume, t + 0.004)
        gain.gain.setValueAtTime(MAX_GAIN * volume, t + TONE_S - 0.008)
        gain.gain.linearRampToValueAtTime(0, t + TONE_S)
        osc.connect(gain)
        gain.connect(ctx.destination)
        osc.start(t)
        osc.stop(t + TONE_S + 0.01)
      } catch (e) { /* no audio in this UI: the screen still works */ }
    },
    close() {
      try { if (ctx && typeof ctx.close === "function") ctx.close() } catch (e) { /* ignore */ }
      ctx = null
    },
  }
}

const S = {
  root: "box-sizing:border-box;width:100%;height:100%;padding:0.35em 0.6em;background:#05070a;" +
    "border:1px solid #1f2937;border-radius:8px;color:#e5e7eb;font-family:sans-serif;display:flex;" +
    "flex-direction:column;justify-content:space-between;overflow:hidden;",
  top: "display:flex;align-items:center;justify-content:space-between;gap:0.4em;",
  speed: "font-size:2.1em;font-weight:700;line-height:1;color:#f8fafc;font-variant-numeric:tabular-nums;",
  unit: "font-size:0.75em;color:#64748b;margin-left:0.2em;",
  arrow: "font-size:1.9em;line-height:1;",
  band: "text-align:right;line-height:1.1;",
  bandName: "font-size:1.2em;font-weight:700;",
  ghz: "font-size:0.8em;color:#cbd5e1;font-variant-numeric:tabular-nums;",
  bars: "display:flex;gap:3px;height:0.75em;margin-top:0.3em;",
  bar: "flex:1;border-radius:2px;",
  idle: "font-size:0.75em;color:#475569;letter-spacing:0.12em;",
  hint: "font-size:0.75em;color:#94a3b8;",
}

export default defineComponent({
  name: "PogDetector",
  setup() {
    const st = reactive({ d: null, at: 0, now: Date.now() })
    const link = connect()
    const beeper = makeBeeper()
    let nextBeep = 0
    let timer = null

    function onData(raw) {
      const d = decode(raw)
      if (!d) return
      st.d = d
      st.at = Date.now()
    }

    // Beeps run on their own clock so a 90 ms rate is not tied to the 10 Hz updates.
    function tick() {
      st.now = Date.now()
      const d = st.d
      if (!d || !d.fitted || !d.beepMs || st.now - st.at > STALE_AFTER_MS) { nextBeep = 0; return }
      const volume = Math.max(0, Math.min(1, Number(d.volume) || 0))
      if (volume <= 0) return
      if (st.now >= nextBeep) {
        beeper.beep(volume)
        nextBeep = st.now + Math.max(60, Number(d.beepMs))
      }
    }

    onMounted(() => {
      if (link.events) link.events.on(EVENT, onData)
      timer = setInterval(tick, 20)
      if (link.engineLua) {
        try { link.engineLua("if pog_parts_detector then pog_parts_detector.requestState() end") } catch (e) { /* */ }
      }
    })
    onBeforeUnmount(() => {
      if (link.events && typeof link.events.off === "function") link.events.off(EVENT, onData)
      if (timer) clearInterval(timer)
      beeper.close()
    })

    return () => {
      const d = st.d
      if (!d || !d.fitted) {
        return h("div", { style: S.root }, [
          h("div", { style: S.idle }, "POG RADAR DETECTOR"),
          h("div", { style: S.hint }, "Fit one: Ctrl+W > POG > Radar detector"),
        ])
      }
      const stale = st.now - st.at > STALE_AFTER_MS
      const alert = d.alert && !stale
      const n = alert ? Math.max(0, Math.min(Number(d.maxBars) || 8, Number(d.bars) || 0)) : 0
      const hot = n > 0 ? BAR_COLORS[Math.min(BAR_COLORS.length - 1, n - 1)] : "#475569"
      const bars = []
      for (let i = 0; i < (Number(d.maxBars) || 8); i++) {
        const on = i < n
        bars.push(h("div", { style: S.bar + "background:" + (on ? BAR_COLORS[i] || "#ef4444" : "#111827") + ";" }))
      }
      return h("div", { style: S.root }, [
        h("div", { style: S.top }, [
          h("div", [h("span", { style: S.speed }, d.speed || "0"), h("span", { style: S.unit }, d.speedUnit || "")]),
          alert
            ? h("div", { style: S.arrow + "color:" + hot + ";" }, ARROWS[d.arrow] || ARROWS.side)
            : h("div", { style: S.idle }, stale ? "NO SIGNAL" : "SCANNING"),
          alert
            ? h("div", { style: S.band }, [
              h("div", { style: S.bandName + "color:" + hot + ";" }, d.band || ""),
              h("div", { style: S.ghz }, d.ghz ? d.ghz + " GHz" : ""),
            ])
            : h("div", { style: S.band }, [h("div", { style: S.idle }, "Ka K X")]),
        ]),
        h("div", { style: S.bars }, bars),
      ])
    }
  },
})
</script>
