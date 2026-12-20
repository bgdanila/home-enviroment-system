// Home Environment Station - NodeMCU v0.1 (ESP-12E) companion firmware
//
// Role in the system:
//   STM32 (sensors, touchscreen, RGB status LED, thresholds)
//     <-- UART 9600 8N1 -->  NodeMCU (WiFi access point, gateway)
//     <-- WiFi -->           Flutter app / web page (any number of clients)
//
//   * STM32 -> ESP : every ~0.5 s two JSON lines: sensor values + LED
//                    status level, and the thresholds of one sensor
//                    (rotating, so all 5 arrive every few seconds).
//   * ESP -> STM32 : one text command per line (from the app):
//                      TH <sensor 0..4> <warn_lo> <good_lo> <good_hi> <warn_hi>
//   * ESP -> apps  : WebSocket (port 81) pushes every update in real time
//                    to all connected clients, plus an activity log.
//   * apps -> ESP  : WebSocket text "HELLO <name>" and "CMD <command>".
//   * HTTP (port 80): /            web dashboard
//                     /api/data    latest snapshot (JSON)
//                     /api/history last hour, one sample every 10 s (JSON)
//
// Wiring (NodeMCU labels):
//   G   <-> STM32 GND    (shared signal ground)
//   D5  <-  STM32 PA9    (USART1_TX -> SoftwareSerial RX, GPIO14)
//   D6  ->  STM32 PC11   (SoftwareSerial TX, GPIO12 -> USART3_RX)
//   Power the board from its USB-C jack (or feed 5 V into VIN).
//
// Arduino IDE setup:
//   - Boards Manager: "esp8266 by ESP8266 Community".
//   - Library Manager: "WebSockets" by Markus Sattler.
//   - Board: "NodeMCU 1.0 (ESP-12E Module)".
//   - Copy secrets.example.h to secrets.h and set the WiFi password.

#include <ESP8266WiFi.h>
#include <ESP8266WebServer.h>
#include <WebSocketsServer.h>
#include <SoftwareSerial.h>

#include "secrets.h"
#include "event.h"

static const uint8_t PIN_STM_RX = 14;  // D5
static const uint8_t PIN_STM_TX = 12;  // D6

static ESP8266WebServer server(80);
static WebSocketsServer ws(81);
static SoftwareSerial stmSerial(PIN_STM_RX, PIN_STM_TX);

// ---- Latest state received from the STM32 ----------------------------------

// Keys in the STM32 sensor line, in the same order as State::v[].
static const char* const KEYS[] = {
  "t", "h", "l", "a", "p", "m",   // sensors (value * 10, m = 0/1)
  "lv",                           // LED / overall status: 0 optimal, 1 caution, 2 critical
};
static const size_t NKEYS = sizeof(KEYS) / sizeof(KEYS[0]);
enum { K_T, K_H, K_L, K_A, K_P, K_M, K_LV };

// Thresholds per sensor (t, h, l, a, p): warn_lo, good_lo, good_hi, warn_hi.
static const size_t NTH = 5;
static const char* const TH_KEYS[] = {"wl", "gl", "gh", "wh"};

struct State {
  long v[NKEYS] = {0};
  long th[NTH][4] = {{0}};
  bool th_known[NTH] = {false};
  bool valid = false;
  unsigned long last_update_ms = 0;
};
static State state;
static bool link_stale = true;

// ---- History: 1 hour, one sample every 10 s ---------------------------------

struct Sample {
  uint32_t ms;
  int32_t t, h, l, a, p;
  uint8_t m;
};
static const size_t HIST_CAP = 360;
static const unsigned long HIST_INTERVAL_MS = 10000;
static Sample history[HIST_CAP];
static size_t hist_head = 0;   // next write position
static size_t hist_count = 0;
static unsigned long last_hist_ms = 0;
static bool motion_since_last_sample = false;

static void history_push() {
  Sample& s = history[hist_head];
  s.ms = millis();
  s.t = state.v[K_T]; s.h = state.v[K_H]; s.l = state.v[K_L];
  s.a = state.v[K_A]; s.p = state.v[K_P];
  s.m = (state.v[K_M] || motion_since_last_sample) ? 1 : 0;
  motion_since_last_sample = false;
  hist_head = (hist_head + 1) % HIST_CAP;
  if (hist_count < HIST_CAP) hist_count++;
}

// ---- Activity log (kept so new clients see recent events) -------------------

static const size_t EVT_CAP = 20;
static Event events[EVT_CAP];
static size_t evt_head = 0, evt_count = 0;

// Client names, indexed by WebSocket client number.
static char client_names[WEBSOCKETS_SERVER_CLIENT_MAX][17];

static size_t event_json(const Event& e, char* out, size_t cap) {
  return snprintf(out, cap,
    "{\"type\":\"event\",\"kind\":\"%s\",\"user\":\"%s\",\"text\":\"%s\",\"age_s\":%lu}",
    e.kind, e.user, e.text, (unsigned long)((millis() - e.ms) / 1000));
}

static void add_event(const char* kind, const char* user, const char* text) {
  Event& e = events[evt_head];
  e.ms = millis();
  strncpy(e.kind, kind, sizeof(e.kind) - 1); e.kind[sizeof(e.kind) - 1] = 0;
  strncpy(e.user, user, sizeof(e.user) - 1); e.user[sizeof(e.user) - 1] = 0;
  strncpy(e.text, text, sizeof(e.text) - 1); e.text[sizeof(e.text) - 1] = 0;
  evt_head = (evt_head + 1) % EVT_CAP;
  if (evt_count < EVT_CAP) evt_count++;

  char buf[160];
  size_t n = event_json(e, buf, sizeof(buf));
  ws.broadcastTXT(buf, n);
  Serial.printf("event> %s %s %s\n", kind, user, text);
}

// ---- State JSON (shared by WebSocket and /api/data) -------------------------

static size_t state_json(char* out, size_t cap) {
  unsigned long now = millis();
  unsigned long age = state.valid ? (now - state.last_update_ms) : 0;
  size_t n = snprintf(out, cap, "{\"type\":\"state\",\"valid\":%s,\"stale\":%s,\"age_ms\":%lu,\"uptime_s\":%lu",
                      state.valid ? "true" : "false", link_stale ? "true" : "false",
                      age, now / 1000);
  for (size_t i = 0; i < NKEYS && n < cap; i++) {
    n += snprintf(out + n, cap - n, ",\"%s\":%ld", KEYS[i], state.v[i]);
  }
  if (n < cap) n += snprintf(out + n, cap - n, ",\"th\":[");
  for (size_t i = 0; i < NTH && n < cap; i++) {
    n += snprintf(out + n, cap - n, "%s[%ld,%ld,%ld,%ld]", i ? "," : "",
                  state.th[i][0], state.th[i][1], state.th[i][2], state.th[i][3]);
  }
  if (n < cap) n += snprintf(out + n, cap - n, "],\"th_ok\":%s",
                             (state.th_known[0] && state.th_known[1] && state.th_known[2] &&
                              state.th_known[3] && state.th_known[4]) ? "true" : "false");
  if (n < cap) n += snprintf(out + n, cap - n, ",\"clients\":%u,\"users\":[", ws.connectedClients());
  bool first = true;
  for (uint8_t i = 0; i < WEBSOCKETS_SERVER_CLIENT_MAX && n < cap; i++) {
    if (client_names[i][0] == 0) continue;
    n += snprintf(out + n, cap - n, "%s\"%s\"", first ? "" : ",", client_names[i]);
    first = false;
  }
  if (n < cap) n += snprintf(out + n, cap - n, "]}");
  return n < cap ? n : cap - 1;
}

static void broadcast_state() {
  char buf[768];
  size_t n = state_json(buf, sizeof(buf));
  ws.broadcastTXT(buf, n);
}

// ---- STM32 UART link --------------------------------------------------------

static const size_t LINE_CAP = 320;
static char line_buf[LINE_CAP];
static size_t line_len = 0;

// Extract a long integer associated with "key" from a flat JSON line.
static bool json_get_long(const char* line, const char* key, long* out) {
  char needle[8];
  size_t k = strlen(key);
  if (k + 4 >= sizeof(needle)) return false;
  needle[0] = '"';
  memcpy(needle + 1, key, k);
  needle[1 + k] = '"';
  needle[2 + k] = ':';
  needle[3 + k] = '\0';
  const char* p = strstr(line, needle);
  if (!p) return false;
  p += strlen(needle);
  while (*p == ' ') p++;
  char* end = nullptr;
  long v = strtol(p, &end, 10);
  if (end == p) return false;
  *out = v;
  return true;
}

// Threshold line: {"cfg":i,"wl":..,"gl":..,"gh":..,"wh":..}
static void parse_cfg_line(const char* line) {
  long idx, v[4];
  if (!json_get_long(line, "cfg", &idx) || idx < 0 || idx >= (long)NTH) return;
  for (size_t k = 0; k < 4; k++) {
    if (!json_get_long(line, TH_KEYS[k], &v[k])) return;
  }
  bool changed = !state.th_known[idx];
  for (size_t k = 0; k < 4; k++) {
    if (state.th[idx][k] != v[k]) changed = true;
    state.th[idx][k] = v[k];
  }
  state.th_known[idx] = true;
  if (changed) broadcast_state();
}

static void parse_line(const char* line) {
  size_t len = strlen(line);
  if (len < 2 || line[0] != '{' || line[len - 1] != '}') {
    Serial.print("ignored malformed STM32 line: ");
    Serial.println(line);
    return;
  }
  if (strncmp(line, "{\"cfg\":", 7) == 0) {
    parse_cfg_line(line);
    return;
  }
  State s = state;
  for (size_t i = 0; i < NKEYS; i++) {
    if (!json_get_long(line, KEYS[i], &s.v[i])) {
      Serial.print("ignored partial STM32 line: ");
      Serial.println(line);
      return;
    }
  }
  if (s.v[K_M]) motion_since_last_sample = true;
  s.valid = true;
  s.last_update_ms = millis();
  bool first = !state.valid;
  state = s;
  if (link_stale) {
    link_stale = false;
    add_event("link", "STM32", first ? "Connected" : "Link restored");
  }
  if (first) {
    history_push();
    last_hist_ms = millis();
  }
  broadcast_state();
}

static void pump_serial() {
  while (stmSerial.available() > 0) {
    int c = stmSerial.read();
    if (c < 0) break;
    if (c == '\r') continue;
    if (c == '\n') {
      if (line_len > 0) {
        line_buf[line_len] = '\0';
        parse_line(line_buf);
        line_len = 0;
      }
      continue;
    }
    if (line_len < LINE_CAP - 1) {
      line_buf[line_len++] = (char)c;
    } else {
      line_len = 0;
    }
  }
}

// Only well-formed commands are forwarded to the STM32.
static bool command_allowed(const char* cmd) {
  size_t n = strlen(cmd);
  if (n == 0 || n > 36) return false;
  for (size_t i = 0; i < n; i++) {
    char c = cmd[i];
    if (!((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == ' ')) return false;
  }
  return strncmp(cmd, "TH ", 3) == 0;
}

static bool send_command(const char* user, const char* cmd) {
  if (!command_allowed(cmd)) return false;
  stmSerial.print(cmd);
  stmSerial.print('\n');
  add_event("cmd", user, cmd);
  return true;
}

// ---- WebSocket --------------------------------------------------------------

static void set_name(uint8_t num, const char* raw) {
  char* dst = client_names[num];
  size_t j = 0;
  for (size_t i = 0; raw[i] && j < 16; i++) {
    char c = raw[i];
    if (isalnum((unsigned char)c) || c == ' ' || c == '-' || c == '_') dst[j++] = c;
  }
  dst[j] = 0;
  if (j == 0) snprintf(dst, 17, "Client %u", num + 1);
}

static void on_ws_event(uint8_t num, WStype_t type, uint8_t* payload, size_t length) {
  switch (type) {
    case WStype_CONNECTED: {
      snprintf(client_names[num], 17, "Client %u", num + 1);
      // Bring the new client up to date: recent events, then the state.
      char buf[768];
      size_t start = (evt_head + EVT_CAP - evt_count) % EVT_CAP;
      for (size_t i = 0; i < evt_count; i++) {
        size_t n = event_json(events[(start + i) % EVT_CAP], buf, sizeof(buf));
        ws.sendTXT(num, buf, n);
      }
      size_t n = state_json(buf, sizeof(buf));
      ws.sendTXT(num, buf, n);
      break;
    }
    case WStype_DISCONNECTED: {
      if (client_names[num][0]) {
        char name[17];
        strcpy(name, client_names[num]);
        client_names[num][0] = 0;
        add_event("leave", name, "left");
        broadcast_state();
      }
      break;
    }
    case WStype_TEXT: {
      char msg[64];
      size_t n = length < sizeof(msg) - 1 ? length : sizeof(msg) - 1;
      memcpy(msg, payload, n);
      msg[n] = 0;
      if (strncmp(msg, "HELLO ", 6) == 0) {
        set_name(num, msg + 6);
        add_event("join", client_names[num], "joined");
        broadcast_state();
      } else if (strncmp(msg, "CMD ", 4) == 0) {
        if (!send_command(client_names[num], msg + 4)) {
          const char* err = "{\"type\":\"error\",\"text\":\"command rejected\"}";
          ws.sendTXT(num, err, strlen(err));
        }
      }
      break;
    }
    default:
      break;
  }
}

// ---- HTTP handlers ----------------------------------------------------------

static void cors() {
  server.sendHeader("Access-Control-Allow-Origin", "*");
  server.sendHeader("Cache-Control", "no-store");
}

static void handleData() {
  char buf[768];
  state_json(buf, sizeof(buf));
  cors();
  server.send(200, "application/json", buf);
}

// Streams {"interval_s":10,"samples":[[age_s,t,h,l,a,p,m],...]} oldest first.
static void handleHistory() {
  cors();
  server.setContentLength(CONTENT_LENGTH_UNKNOWN);
  server.send(200, "application/json", "");
  server.sendContent("{\"interval_s\":10,\"samples\":[");
  unsigned long now = millis();
  size_t start = (hist_head + HIST_CAP - hist_count) % HIST_CAP;
  char chunk[1024];
  size_t used = 0;
  for (size_t i = 0; i < hist_count; i++) {
    const Sample& s = history[(start + i) % HIST_CAP];
    used += snprintf(chunk + used, sizeof(chunk) - used, "%s[%lu,%ld,%ld,%ld,%ld,%ld,%u]",
                     i ? "," : "", (unsigned long)((now - s.ms) / 1000),
                     (long)s.t, (long)s.h, (long)s.l, (long)s.a, (long)s.p, s.m);
    if (used > sizeof(chunk) - 80) {
      server.sendContent(chunk, used);
      used = 0;
    }
  }
  if (used) server.sendContent(chunk, used);
  server.sendContent("]}");
  server.sendContent("");
}

static void handleNotFound() {
  server.send(404, "text/plain", "not found");
}

static const char INDEX_HTML[] PROGMEM = R"HTML(<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1"/>
<title>Home Environment</title>
<style>
  :root{
    --bg:#0b0f14; --fg:#e8eef5; --dim:#3a4553; --card:#121821;
    --good:#22c55e; --warn:#f59e0b; --bad:#ef4444;
  }
  *{box-sizing:border-box}
  html,body{margin:0;padding:0;background:var(--bg);color:var(--fg);
    font-family:ui-sans-serif,system-ui,-apple-system,Segoe UI,Roboto,sans-serif}
  header{padding:14px 18px;border-bottom:1px solid var(--dim);
    display:flex;justify-content:space-between;align-items:center}
  header h1{margin:0;font-size:16px;font-weight:600;letter-spacing:.3px}
  header .meta{font-size:12px;color:#9aa6b2}
  main{max-width:720px;margin:0 auto;padding:14px}
  .grid{display:grid;grid-template-columns:1fr 1fr;gap:10px}
  .card{background:var(--card);border:1px solid var(--dim);border-radius:12px;
    padding:12px 14px;min-height:110px;position:relative;overflow:hidden}
  .name{font-size:12px;color:#9aa6b2;text-transform:uppercase;letter-spacing:.8px}
  .value{font-size:28px;font-weight:700;margin-top:6px;line-height:1.1}
  .unit{font-size:14px;font-weight:500;color:#9aa6b2;margin-left:4px}
  .status{position:absolute;top:10px;right:12px;font-size:11px;font-weight:600;
    padding:3px 8px;border-radius:999px;border:1px solid var(--dim);color:var(--fg)}
  .bar{position:absolute;left:0;right:0;bottom:0;height:4px;background:var(--dim)}
  .good{--c:var(--good)}
  .warn{--c:var(--warn)}
  .bad{--c:var(--bad)}
  .good .status,.warn .status,.bad .status{color:var(--c);border-color:var(--c)}
  .good .bar,.warn .bar,.bad .bar{background:var(--c)}
  footer{text-align:center;font-size:11px;color:#6b7785;padding:12px}
  @media (max-width:380px){.value{font-size:24px}}
</style>
</head>
<body>
<header>
  <h1>Home Environment Station</h1>
  <div class="meta"><span id="age">--</span> ago</div>
</header>
<main>
  <div class="grid" id="grid"></div>
  <footer>NodeMCU softAP &middot; polls /api/data every 1s &middot; use the Flutter app for control</footer>
</main>
<script>
const SENSORS = [
  {key:"t", name:"Temperature",  unit:"\u00B0C", decimals:true,
    good_lo:180, good_hi:260, warn_lo:120, warn_hi:320},
  {key:"h", name:"Humidity",     unit:"%",       decimals:true,
    good_lo:300, good_hi:600, warn_lo:200, warn_hi:700},
  {key:"l", name:"Ambient Light",unit:"lux",     decimals:false,
    good_lo:0,   good_hi:5000, warn_lo:0,   warn_hi:10000},
  {key:"a", name:"Air Quality",  unit:"ppm",     decimals:false,
    good_lo:0,   good_hi:4000, warn_lo:0,   warn_hi:6000},
  {key:"p", name:"Pressure",     unit:"hPa",     decimals:false,
    good_lo:9800,good_hi:10400,warn_lo:9500,warn_hi:10700},
  {key:"m", name:"Motion",       unit:"",        motion:true},
];

function classify(s, v, th){
  if(s.motion) return v ? {cls:"good", label:"Detected"} : {cls:"good", label:"Clear"};
  if(th){ s = {warn_lo:th[0], good_lo:th[1], good_hi:th[2], warn_hi:th[3]}; }
  if(v >= s.good_lo && v <= s.good_hi) return {cls:"good", label:"Optimal"};
  if(v >= s.warn_lo && v <= s.warn_hi) return {cls:"warn", label:"Caution"};
  return {cls:"bad", label:"Critical"};
}

function fmt(s, v){
  if(s.motion) return v ? "Motion!" : "No motion";
  if(s.decimals){
    const whole = Math.trunc(v/10);
    const frac  = Math.abs(v%10);
    return `${whole}.${frac}`;
  }
  return `${Math.trunc(v/10)}`;
}

function build(){
  const grid = document.getElementById("grid");
  grid.innerHTML = "";
  SENSORS.forEach(s => {
    const card = document.createElement("div");
    card.className = "card good";
    card.dataset.key = s.key;
    card.innerHTML = `
      <div class="name">${s.name}</div>
      <div class="value"><span class="v">--</span><span class="unit">${s.unit}</span></div>
      <div class="status">--</div>
      <div class="bar"></div>`;
    grid.appendChild(card);
  });
}

async function tick(){
  try{
    const r = await fetch("/api/data", {cache:"no-store"});
    if(!r.ok) throw new Error("http "+r.status);
    const j = await r.json();
    if(!j.valid){
      document.getElementById("age").textContent = "waiting for STM32 data";
      return;
    }
    SENSORS.forEach((s, i) => {
      const card = document.querySelector(`.card[data-key="${s.key}"]`);
      if(!card) return;
      const raw = j[s.key];
      const c = classify(s, raw, j.th_ok && i < 5 ? j.th[i] : null);
      card.classList.remove("good","warn","bad");
      card.classList.add(c.cls);
      card.querySelector(".v").textContent = fmt(s, raw);
      card.querySelector(".status").textContent = c.label;
    });
    if(typeof j.age_ms === "number"){
      const ageText = (j.age_ms/1000).toFixed(1)+"s";
      document.getElementById("age").textContent = j.stale ? "stale: "+ageText : ageText;
    }
  }catch(e){
    document.getElementById("age").textContent = "offline";
  }
}

build();
tick();
setInterval(tick, 1000);
</script>
</body>
</html>
)HTML";


static void handleIndex() {
  server.send_P(200, "text/html", INDEX_HTML);
}

// ---- Arduino entry points ---------------------------------------------------

void setup() {
  Serial.begin(115200);   // USB debug
  delay(50);
  Serial.println();
  Serial.println("[HomeEnv] booting...");

  stmSerial.begin(9600);  // STM32 link: RX on D5, TX on D6

  WiFi.persistent(false);
  WiFi.mode(WIFI_AP);
  WiFi.softAP(AP_SSID, AP_PASS);
  Serial.print("[HomeEnv] AP IP: ");
  Serial.println(WiFi.softAPIP());

  server.on("/", handleIndex);
  server.on("/api/data", handleData);
  server.on("/api/history", handleHistory);
  server.onNotFound(handleNotFound);
  server.begin();

  ws.begin();
  ws.onEvent(on_ws_event);
  Serial.println("[HomeEnv] HTTP :80, WebSocket :81");
}

void loop() {
  pump_serial();
  server.handleClient();
  ws.loop();

  unsigned long now = millis();
  if (state.valid && now - last_hist_ms >= HIST_INTERVAL_MS) {
    last_hist_ms = now;
    history_push();
  }
  if (state.valid && !link_stale && now - state.last_update_ms > 5000) {
    link_stale = true;
    add_event("link", "STM32", "No data from STM32");
    broadcast_state();
  }
  yield();
}
