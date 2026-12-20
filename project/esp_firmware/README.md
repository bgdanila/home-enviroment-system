# NodeMCU v0.1 (ESP-12E) gateway firmware

The NodeMCU is the WiFi gateway between the STM32 and the apps. The STM32 has no WiFi.

- It receives sensor values and the current limits from the STM32 about every 0.5 s (UART on D5).
- It forwards limit changes (`TH …` commands) from the app to the STM32 (UART on D6).
- It creates a WiFi access point and serves:
  - `ws://192.168.4.1:81`: WebSocket for real-time state, the activity log and commands. Every connected client sees the same data.
  - `http://192.168.4.1/api/history`: the last hour, one sample every 10 s.
  - `http://192.168.4.1/api/data`: the latest snapshot.
  - `http://192.168.4.1/`: a simple web dashboard.

## Wiring

| NodeMCU pin | Connect to | Notes |
|---|---|---|
| `G` | STM32 GND | shared ground |
| `D5` (GPIO14) | STM32 PA9 | USART1_TX → NodeMCU RX (SoftwareSerial) |
| `D6` (GPIO12) | STM32 PC11 | NodeMCU TX → USART3_RX (Morpho CN7 pin 2) |

Power the NodeMCU from its USB jack (or 5 V on `VIN`).

## Flashing

1. Arduino IDE → Boards Manager: install **esp8266 by ESP8266 Community**.
2. Library Manager: install **WebSockets** by Markus Sattler.
3. Copy `HomeEnvWeb/secrets.example.h` to `HomeEnvWeb/secrets.h` and set your own `AP_PASS` (at least 8 characters). `secrets.h` is git-ignored.
4. Board: **NodeMCU 1.0 (ESP-12E Module)**, upload speed 115200. Then Upload.

## Debugging

Open the NodeMCU USB serial port at 115200 baud. It logs every event:
```
event> link STM32 Connected
event> join Danila joined
event> cmd Danila TH 0 120 180 220 320
```
If the app shows "No data", check the GND wire and that PA9 goes to D5.
If limit changes from the app have no effect, check that D6 goes to PC11.
