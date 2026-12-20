[![Review Assignment Due Date](https://classroom.github.com/assets/deadline-readme-button-22041afd0340ce965d47ae6ef1cefeee28c7c493a6346c4f15d667ab976d596c.svg)](https://classroom.github.com/a/sVB0pKHF)

# Home Environment Station

An IoT station that monitors a room and lets several users watch and control it from a Flutter app.

```
 Sensors ──► STM32 Nucleo-U545RE-Q ──UART──► NodeMCU ESP8266 ──WiFi──► Flutter app (many clients)
 (BME280,      touchscreen UI, status LED, ◄─UART──  WiFi access point,  ◄──────  Android / iOS / web
  TSL2561,     limits from the app                  WebSocket + HTTP,
  MQ-135, PIR)                                      1 h history, activity log
```

| Part | Folder | Language |
|---|---|---|
| STM32 firmware | `project/src/main.rs` | Rust (Embassy) |
| ESP8266 gateway | `project/esp_firmware/HomeEnvWeb/` | Arduino C++ |
| Mobile / web app | `project/app/` | Flutter (Dart) |
| Presentation | `project/presentation/` | PPT, schematic, screenshots |

## Features

- **Sensors:** temperature, humidity and pressure (BME280), light (TSL2561), air quality (MQ-135) and motion (PIR).
- **RGB status LED:** shows the worst reading. Green means all optimal, orange caution, red critical. The touchscreen uses the same colours.
- **Two-way control:** the app sets the optimal and caution limits for each sensor. The STM32 applies them to the LED and the touchscreen at once and reports them back to every client. Commands travel app → NodeMCU → UART → STM32.
- **Stored history:** the gateway keeps the last hour, one sample every 10 s. The app charts it with min, average and max.
- **Real-time updates:** a WebSocket push about every 0.5 s. No polling.
- **Multiple users and clients:** each client sends a name. All clients see the same live state and limits, who is online, and an activity log of who changed what.
- **Alerts:** when a reading leaves the optimal range (orange) or turns critical (red), the phone shows a notification and the app shows a banner and logs it. Notifications arrive while the app is open or recently in the background.
- Demo mode: the app runs without hardware (useful for the presentation video).

## Wiring (Nucleo-U545RE-Q)

| Module | Pin | Nucleo |
|---|---|---|
| TFT LCD (ST7789) | VCC / GND / LED | 5V / GND / 3V3 |
| | CS, RESET, DC | D10 (PC9), D8 (PC7), D9 (PC6) |
| | MOSI, SCK, MISO | D11 (PA7), D13 (PA5), D12 (PA6) |
| XPT2046 touch | T_CLK, T_DIN, T_DO | shared with SCK, MOSI, MISO |
| | T_CS, T_IRQ | D7 (PA8), D6 (PB10) |
| MQ-135 | VCC / GND | 5V / GND |
| | AOUT, DOUT | A0 (PA0), D2 (PA10) |
| TSL2561 | VCC / GND | 3V3 / GND |
| | SCL, SDA | D15 (PB6), D14 (PB7) |
| BME280 | VCC / GND | 3V3 / GND |
| | SCL, SDA | D15 (PB6), D14 (PB7), same I2C bus |
| HC-SR501 PIR | VCC / GND / OUT | 5V / GND / D4 (PB5) |
| RGB LED (common cathode, 220 Ω per colour) | cathode, R, G, B | GND, A1 (PA1), A3 (PB0), D5 (PB4) |
| NodeMCU ESP8266 | G | GND |
| | D5 (GPIO14) ← | PC10, USART3_TX (sensor data), CN7 pin 1 |
| | D6 (GPIO12) → | PC11, USART3_RX (commands), Morpho CN7 pin 2 |

The NodeMCU is powered from its own USB. Both boards use 3.3 V logic.

## Setup

### 1. STM32 firmware
Requirements: Rust, `rustup target add thumbv8m.main-none-eabihf`, and `cargo install probe-rs-tools`.
```bash
cd project
cargo run --release
```

### 2. ESP8266 gateway
1. Arduino IDE → Boards Manager: install **esp8266 by ESP8266 Community**.
2. Library Manager: install **WebSockets** by Markus Sattler.
3. Copy `project/esp_firmware/HomeEnvWeb/secrets.example.h` to `secrets.h` and set the Wi-Fi password. `secrets.h` is git-ignored.
4. Board **NodeMCU 1.0 (ESP-12E Module)**, then Upload.

### 3. Flutter app
Requirements: Flutter 3.38 or newer.
```bash
cd project/app
flutter pub get
flutter run            # phone connected by USB, or pick a device
flutter build apk      # Android installable APK
```
To use it, join the `HomeEnv` Wi-Fi from the phone and open the app. The default gateway address is `192.168.4.1`. To try it without hardware, turn on **Settings → Demo mode**.

## Protocol

**STM32 → ESP (UART, 9600 8N1, every ~0.5 s):** two JSON lines. The first has the sensor values (×10) and the LED level (`lv`: 0 green, 1 orange, 2 red). The second has the limits of one sensor; the five sensors take turns.
```json
{"t":225,"h":450,"l":2900,"a":540,"p":10073,"m":0,"lv":0}
{"cfg":0,"wl":120,"gl":180,"gh":260,"wh":320}
```

**ESP → STM32 (UART, one command per line):**
`TH <sensor> <warn_lo> <good_lo> <good_hi> <warn_hi>`. The sensor index is 0 temperature, 1 humidity, 2 light, 3 air quality, 4 pressure. Values are ×10, and the order must be warn_lo ≤ good_lo ≤ good_hi ≤ warn_hi.

**App ↔ ESP:**
- `ws://192.168.4.1:81`. Client to gateway: `HELLO <name>` and `CMD TH …`. Gateway to client: `{"type":"state",…,"th":[[wl,gl,gh,wh],…]}` and `{"type":"event",…}`.
- `http://192.168.4.1/api/history`: `{"interval_s":10,"samples":[[age_s,t,h,l,a,p,m],…]}`.
- `http://192.168.4.1/` is the simple built-in web dashboard.
