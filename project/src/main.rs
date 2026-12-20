// ── Wiring: Nucleo-U545RE-Q (UM3062) ──
//
// 2.4" TFT LCD + XPT2046 Touch (directly from module header)
//   VCC       -> 5V
//   GND       -> GND
//   CS        -> D10  (PC9)
//   RESET     -> D8   (PC7)
//   DC        -> D9   (PC6)
//   SDI/MOSI  -> D11  (PA7)  SPI1_MOSI
//   SCK       -> D13  (PA5)  SPI1_SCK
//   LED       -> 3V3
//   SDO/MISO  -> D12  (PA6)  SPI1_MISO
//   T_CLK     -> D13  (PA5)  shared SPI1_SCK
//   T_CS      -> D7   (PA8)
//   T_DIN     -> D11  (PA7)  shared SPI1_MOSI
//   T_DO      -> D12  (PA6)  shared SPI1_MISO
//   T_IRQ     -> D6   (PB10)
//
// MQ-135 Air Quality Sensor (4-pin module)
//   VCC       -> 5V
//   GND       -> GND
//   AOUT      -> A0   (PA0)  ADC1 analog input
//   DOUT      -> D2   (PA10) digital threshold output
//
// TSL2561 Ambient Light Sensor (GY-2561, 5-pin module — I2C)
//   VCC       -> 3V3
//   GND       -> GND
//   SCL       -> D15  (PB6)  I2C1_SCL
//   SDA       -> D14  (PB7)  I2C1_SDA
//   INT       -> (not connected)
//
// BME280 Temperature / Humidity / Pressure (GY-BME280, 4-pin module — I2C)
//   VCC       -> 3V3
//   GND       -> GND
//   SCL       -> D15  (PB6)  I2C1_SCL   (shared I2C bus)
//   SDA       -> D14  (PB7)  I2C1_SDA
//
// HC-SR501 PIR Motion Sensor (3-pin module)
//   VCC       -> 5V
//   GND       -> GND
//   OUT       -> D4   (PB5)  digital input, latched high during motion
//
// NodeMCU v0.1 (ESP-12E) WiFi dev-board (hosts softAP + web dashboard)
//   Power the board from its USB-C jack (or VIN=5V). Only a 2-wire
//   UART link + shared ground is needed between STM32 and NodeMCU.
//   G         -> GND  (common reference with Nucleo GND)
//   D5        <- PC10 USART3_TX from STM32 (sensor JSON) @ 9600 8N1, CN7 pin 1
//                (D5 = GPIO14 on NodeMCU, used as SoftwareSerial RX)
//   D6        -> PC11 USART3_RX on STM32 (threshold commands from the app) @ 9600 8N1
//                (D6 = GPIO12 on NodeMCU, used as SoftwareSerial TX;
//                 PC11 is on Morpho CN7 pin 2. PC10 is claimed as the
//                 unused USART3_TX and stays unconnected.)
//
// RGB LED (common cathode, low-brightness PWM status indicator)
//   Cathode   -> GND
//   Blue      -> STM D5 (PB4)  TIM3_CH1 PWM, through 220 ohm resistor
//   Red       -> A1     (PA1)  TIM2_CH2 PWM, through 220 ohm resistor
//   Green     -> A3     (PB0)  TIM3_CH3 PWM, through 220 ohm resistor

#![no_main]
#![no_std]
#![allow(unused)]

use core::cell::RefCell;
use core::fmt::Write as FmtWrite;

use bme280::i2c::BME280;
use defmt::info;
use defmt_rtt as _;
use embassy_embedded_hal::shared_bus::blocking::i2c::I2cDevice;
use embassy_embedded_hal::shared_bus::blocking::spi::SpiDeviceWithConfig;
use embassy_executor::Spawner;
use embassy_stm32::adc::{Adc, Resolution, SampleTime};
use embassy_stm32::gpio::{Input, Level, Output, OutputType, Pull, Speed};
use embassy_stm32::i2c::{self, I2c};
use embassy_stm32::rcc::{mux, Pll, PllDiv, PllMul, PllPreDiv, PllSource, Sysclk, VoltageScale};
use embassy_stm32::spi::{self, Spi};
use embassy_stm32::time::Hertz;
use embassy_stm32::timer::low_level::CountingMode;
use embassy_stm32::timer::simple_pwm::{PwmPin, SimplePwm};
use embassy_stm32::usart::{self, BufferedUart, UartTx};
use embassy_stm32::{bind_interrupts, peripherals, Config};
use embassy_sync::blocking_mutex::raw::NoopRawMutex;
use embassy_sync::blocking_mutex::Mutex;
use embassy_time::{Delay, Instant, Timer};
use embedded_hal_nb::serial::Read as _;
use embedded_graphics::mono_font::iso_8859_1::{FONT_10X20, FONT_6X13};
use embedded_graphics::mono_font::{MonoTextStyle, MonoTextStyleBuilder};
use embedded_graphics::pixelcolor::Rgb565;
use embedded_graphics::prelude::*;
use embedded_graphics::primitives::{Circle, Line, PrimitiveStyle, Rectangle};
use embedded_graphics::text::{Alignment, Text, TextStyleBuilder};
use embedded_hal::i2c::I2c as _;
use embedded_hal::spi::SpiDevice as _;
use mipidsi::interface::SpiInterface;
use mipidsi::models::ST7789;
use mipidsi::options::{ColorInversion, ColorOrder, Orientation, Rotation};
use mipidsi::Builder;
use panic_probe as _;
//global constants: touch calibration, screen size, colors, dashboard sizes
const CAL_X_MIN: u16 = 200;
const CAL_X_MAX: u16 = 3900;
const CAL_Y_MIN: u16 = 200;
const CAL_Y_MAX: u16 = 3900;

const SCREEN_W: u32 = 240;
const SCREEN_H: u32 = 320;
const CENTER_X: i32 = 120;
const SWIPE_THRESHOLD: i32 = 40;
const TAP_SLOP: i32 = 25;

const DISPLAY_SPI_HZ: u32 = 20_000_000;

const COLOR_GOOD: Rgb565 = Rgb565::new(0, 63, 0);
const COLOR_WARN: Rgb565 = Rgb565::new(31, 30, 0);
const COLOR_BAD: Rgb565 = Rgb565::new(31, 0, 0);
const COLOR_DIM: Rgb565 = Rgb565::new(10, 20, 10);

const CELL_W: i32 = 120;
const CELL_H: i32 = 106;

const BACK_HIT_W: i32 = 50;
const BACK_HIT_H: i32 = 50;
//sensor data types: thresholds, page type, sensor page struct
struct Thresholds {
    warn_lo: i32,
    good_lo: i32,
    good_hi: i32,
    warn_hi: i32,
}

#[derive(Clone, Copy)]
enum PageKind {
    Numeric,
    Motion,
}

struct SensorPage {
    name: &'static str,
    unit: &'static str,
    thresholds: Thresholds,
    value_tenths: i32,
    decimals: bool,
    kind: PageKind,
}
//sensor page logic: status color/text, value formatting, refresh key, RGB alert level.
impl SensorPage {
    fn classify(&self) -> (Rgb565, &'static str) {
        match self.kind {
            PageKind::Motion => {
                if self.value_tenths == 0 {
                    (COLOR_GOOD, "Clear")
                } else {
                    (COLOR_GOOD, "Detected")
                }
            }
            PageKind::Numeric => {
                let v = self.value_tenths;
                let t = &self.thresholds;
                if v >= t.good_lo && v <= t.good_hi {
                    (COLOR_GOOD, "Optimal")
                } else if v >= t.warn_lo && v <= t.warn_hi {
                    (COLOR_WARN, "Caution")
                } else {
                    (COLOR_BAD, "Critical")
                }
            }
        }
    }

    fn format_value(&self, buf: &mut StrBuf<32>) {
        match self.kind {
            PageKind::Motion => {
                if self.value_tenths == 0 {
                    let _ = write!(buf, "No motion");
                } else {
                    let _ = write!(buf, "Motion!");
                }
            }
            PageKind::Numeric => {
                if self.decimals {
                    let whole = self.value_tenths / 10;
                    let frac = (self.value_tenths % 10).unsigned_abs();
                    let _ = write!(buf, "{}.{} {}", whole, frac, self.unit);
                } else {
                    let _ = write!(buf, "{} {}", self.value_tenths / 10, self.unit);
                }
            }
        }
    }

    fn display_key(&self) -> i32 {
        match self.kind {
            PageKind::Motion => {
                if self.value_tenths == 0 {
                    0
                } else {
                    1
                }
            }
            PageKind::Numeric => {
                if self.decimals {
                    self.value_tenths
                } else {
                    self.value_tenths / 10
                }
            }
        }
    }

    fn alert_level(&self) -> u8 {
        match self.kind {
            PageKind::Motion => {
                0
            }
            PageKind::Numeric => {
                let v = self.value_tenths;
                let t = &self.thresholds;
                if v >= t.good_lo && v <= t.good_hi {
                    0
                } else if v >= t.warn_lo && v <= t.warn_hi {
                    1
                } else {
                    2
                }
            }
        }
    }
}
//defines the 6 pages: temperature, humidity, light, air quality, pressure, motion.
const NUM_PAGES: usize = 6;

fn sensor_pages() -> [SensorPage; NUM_PAGES] {
    [
        SensorPage {
            name: "Temperature",
            unit: "°C",
            thresholds: Thresholds {
                warn_lo: 120,
                good_lo: 180,
                good_hi: 260,
                warn_hi: 320,
            },
            value_tenths: 225,
            decimals: true,
            kind: PageKind::Numeric,
        },
        SensorPage {
            name: "Humidity",
            unit: "%",
            thresholds: Thresholds {
                warn_lo: 200,
                good_lo: 300,
                good_hi: 600,
                warn_hi: 700,
            },
            value_tenths: 450,
            decimals: true,
            kind: PageKind::Numeric,
        },
        SensorPage {
            name: "Ambient Light",
            unit: "lux",
            thresholds: Thresholds {
                warn_lo: 0,
                good_lo: 0,
                good_hi: 5000,
                warn_hi: 10000,
            },
            value_tenths: 70,
            decimals: false,
            kind: PageKind::Numeric,
        },
        SensorPage {
            name: "Air Quality",
            unit: "ppm",
            thresholds: Thresholds {
                warn_lo: 0,
                good_lo: 0,
                good_hi: 4000,
                warn_hi: 6000,
            },
            value_tenths: 3500,
            decimals: false,
            kind: PageKind::Numeric,
        },
        SensorPage {
            name: "Pressure",
            unit: "hPa",
            thresholds: Thresholds {
                warn_lo: 9500,
                good_lo: 9800,
                good_hi: 10400,
                warn_hi: 10700,
            },
            value_tenths: 10130,
            decimals: false,
            kind: PageKind::Numeric,
        },
        SensorPage {
            name: "Motion",
            unit: "",
            thresholds: Thresholds {
                warn_lo: 0,
                good_lo: 0,
                good_hi: 0,
                warn_hi: 0,
            },
            value_tenths: 0,
            decimals: false,
            kind: PageKind::Motion,
        },
    ]
}
//Small fixed-size string buffer used because there is no heap allocation.

struct StrBuf<const N: usize> {
    buf: [u8; N],
    len: usize,
}

impl<const N: usize> StrBuf<N> {
    fn new() -> Self {
        Self {
            buf: [0; N],
            len: 0,
        }
    }
    fn as_str(&self) -> &str {
        core::str::from_utf8(&self.buf[..self.len]).unwrap_or("")
    }
    fn center_pad(&mut self, target: usize) {
        let target = target.min(N);
        if self.len >= target {
            return;
        }
        let left = (target - self.len) / 2;
        let right = target - self.len - left;
        let content = self.len;
        for i in (0..content).rev() {
            self.buf[i + left] = self.buf[i];
        }
        for i in 0..left {
            self.buf[i] = b' ';
        }
        for i in 0..right {
            self.buf[content + left + i] = b' ';
        }
        self.len = target;
    }
}

impl<const N: usize> FmtWrite for StrBuf<N> {
    fn write_str(&mut self, s: &str) -> core::fmt::Result {
        let bytes = s.as_bytes();
        let avail = N - self.len;
        let n = bytes.len().min(avail);
        self.buf[self.len..self.len + n].copy_from_slice(&bytes[..n]);
        self.len += n;
        Ok(())
    }
}
//Touch coordinate reading and calibration.
fn map_touch(raw: u16, min: u16, max: u16, screen: u32) -> i32 {
    let clamped = raw.clamp(min, max);
    ((clamped - min) as u32 * (screen - 1) / (max - min) as u32) as i32
}

fn read_touch_xy(
    touch_spi: &mut impl embedded_hal::spi::SpiDevice<Error: core::fmt::Debug>,
) -> Option<(i32, i32)> {
    let mut xb = [0xD0u8, 0x00, 0x00];
    let mut yb = [0x90u8, 0x00, 0x00];
    touch_spi.transfer_in_place(&mut xb).ok()?;
    touch_spi.transfer_in_place(&mut yb).ok()?;
    let x_raw = ((xb[1] as u16) << 5) | ((xb[2] as u16) >> 3);
    let y_raw = ((yb[1] as u16) << 5) | ((yb[2] as u16) >> 3);
    if x_raw > CAL_X_MIN && y_raw > CAL_Y_MIN {
        let sx = (SCREEN_W as i32 - 1) - map_touch(y_raw, CAL_Y_MIN, CAL_Y_MAX, SCREEN_W);
        let sy = (SCREEN_H as i32 - 1) - map_touch(x_raw, CAL_X_MIN, CAL_X_MAX, SCREEN_H);
        Some((sx, sy))
    } else {
        None
    }
}
//Splash screen drawing.
fn draw_splash(display: &mut impl DrawTarget<Color = Rgb565>) {
    let _ = display.clear(Rgb565::BLACK);
    let centered = TextStyleBuilder::new().alignment(Alignment::Center).build();
    let title = MonoTextStyle::new(&FONT_10X20, Rgb565::WHITE);
    let _ = Text::with_text_style(
        "Home Environment\nSystem",
        Point::new(CENTER_X, 145),
        title,
        centered,
    )
    .draw(display);
}
//Dashboard grid drawing and tap-to-cell detection.
fn cell_origin(idx: usize) -> (i32, i32) {
    let col = (idx % 2) as i32;
    let row = (idx / 2) as i32;
    (col * CELL_W, row * CELL_H)
}

fn draw_dashboard(display: &mut impl DrawTarget<Color = Rgb565>, pages: &[SensorPage; NUM_PAGES]) {
    let _ = display.clear(Rgb565::BLACK);

    let grid_style = PrimitiveStyle::with_stroke(COLOR_DIM, 1);
    let _ = Line::new(
        Point::new(CELL_W, 0),
        Point::new(CELL_W, SCREEN_H as i32 - 1),
    )
    .into_styled(grid_style)
    .draw(display);
    let _ = Line::new(
        Point::new(0, CELL_H),
        Point::new(SCREEN_W as i32 - 1, CELL_H),
    )
    .into_styled(grid_style)
    .draw(display);
    let _ = Line::new(
        Point::new(0, CELL_H * 2),
        Point::new(SCREEN_W as i32 - 1, CELL_H * 2),
    )
    .into_styled(grid_style)
    .draw(display);

    for i in 0..NUM_PAGES {
        draw_dashboard_cell(display, &pages[i], i);
    }
}

fn draw_dashboard_cell(
    display: &mut impl DrawTarget<Color = Rgb565>,
    page: &SensorPage,
    idx: usize,
) {
    let (ox, oy) = cell_origin(idx);
    let cx = ox + CELL_W / 2;
    let centered = TextStyleBuilder::new().alignment(Alignment::Center).build();

    let name_style = MonoTextStyle::new(&FONT_6X13, Rgb565::WHITE);
    let _ = Text::with_text_style(page.name, Point::new(cx, oy + 38), name_style, centered)
        .draw(display);

    let (color, _status) = page.classify();
    let value_style = MonoTextStyle::new(&FONT_10X20, color);
    let mut vbuf = StrBuf::<32>::new();
    page.format_value(&mut vbuf);
    let _ = Text::with_text_style(
        vbuf.as_str(),
        Point::new(cx, oy + 75),
        value_style,
        centered,
    )
    .draw(display);
}

fn refresh_dashboard_cell_value(
    display: &mut impl DrawTarget<Color = Rgb565>,
    page: &SensorPage,
    idx: usize,
) {
    let (ox, oy) = cell_origin(idx);
    let cx = ox + CELL_W / 2;
    let centered = TextStyleBuilder::new().alignment(Alignment::Center).build();
    let (color, _status) = page.classify();
    let style = MonoTextStyleBuilder::new()
        .font(&FONT_10X20)
        .text_color(color)
        .background_color(Rgb565::BLACK)
        .build();
    let mut vbuf = StrBuf::<32>::new();
    page.format_value(&mut vbuf);
    vbuf.center_pad(11);
    let _ = Text::with_text_style(vbuf.as_str(), Point::new(cx, oy + 75), style, centered)
        .draw(display);
}

fn dashboard_cell_from_touch(tx: i32, ty: i32) -> Option<usize> {
    if tx < 0 || tx >= SCREEN_W as i32 || ty < 0 || ty >= SCREEN_H as i32 {
        return None;
    }
    let col = (tx / CELL_W).clamp(0, 1) as usize;
    let row = (ty / CELL_H).clamp(0, 2) as usize;
    let idx = row * 2 + col;
    if idx < NUM_PAGES {
        Some(idx)
    } else {
        None
    }
}
//Individual sensor page drawing: back arrow, title, value, status, dots.
fn draw_back_arrow(display: &mut impl DrawTarget<Color = Rgb565>) {
    let stroke = PrimitiveStyle::with_stroke(Rgb565::WHITE, 2);
    let tip = Point::new(12, 25);
    let _ = Line::new(Point::new(tip.x + 14, tip.y - 10), tip)
        .into_styled(stroke)
        .draw(display);
    let _ = Line::new(tip, Point::new(tip.x + 14, tip.y + 10))
        .into_styled(stroke)
        .draw(display);
}

fn draw_sensor_page(
    display: &mut impl DrawTarget<Color = Rgb565>,
    pages: &[SensorPage; NUM_PAGES],
    idx: usize,
) {
    let _ = display.clear(Rgb565::BLACK);
    draw_sensor_content(display, pages, idx);
}

fn draw_sensor_content(
    display: &mut impl DrawTarget<Color = Rgb565>,
    pages: &[SensorPage; NUM_PAGES],
    idx: usize,
) {
    let page = &pages[idx];
    let (color, status) = page.classify();
    let centered = TextStyleBuilder::new().alignment(Alignment::Center).build();

    draw_back_arrow(display);

    let name_style = MonoTextStyle::new(&FONT_10X20, Rgb565::WHITE);
    let _ = Text::with_text_style(page.name, Point::new(CENTER_X, 60), name_style, centered)
        .draw(display);

    let line_style = PrimitiveStyle::with_stroke(COLOR_DIM, 1);
    let _ = Line::new(Point::new(20, 78), Point::new(220, 78))
        .into_styled(line_style)
        .draw(display);

    let value_style = MonoTextStyle::new(&FONT_10X20, color);
    let mut vbuf = StrBuf::<32>::new();
    page.format_value(&mut vbuf);
    let _ = Text::with_text_style(
        vbuf.as_str(),
        Point::new(CENTER_X, 155),
        value_style,
        centered,
    )
    .draw(display);

    let status_style = MonoTextStyle::new(&FONT_10X20, color);
    let _ = Text::with_text_style(status, Point::new(CENTER_X, 195), status_style, centered)
        .draw(display);

    let active_dot = PrimitiveStyle::with_fill(Rgb565::WHITE);
    let inactive_dot = PrimitiveStyle::with_fill(COLOR_DIM);
    let total_w = (NUM_PAGES as i32 - 1) * 12;
    let start_x = CENTER_X - total_w / 2;
    for i in 0..NUM_PAGES {
        let cx = start_x + i as i32 * 12;
        let style = if i == idx { active_dot } else { inactive_dot };
        let _ = Circle::new(Point::new(cx - 3, 295), 6)
            .into_styled(style)
            .draw(display);
    }
}
//Swipe wipe animation.
async fn swipe_wipe_to_black(display: &mut impl DrawTarget<Color = Rgb565>, left_to_right: bool) {
    const BAND_W: i32 = 10;
    let fill = PrimitiveStyle::with_fill(Rgb565::BLACK);

    let mut covered = 0;
    while covered < SCREEN_W as i32 {
        let x = if left_to_right {
            covered
        } else {
            SCREEN_W as i32 - covered - BAND_W
        }
        .max(0);
        let width = (SCREEN_W as i32 - x).min(BAND_W);

        let _ = Rectangle::new(Point::new(x, 0), Size::new(width as u32, SCREEN_H))
            .into_styled(fill)
            .draw(display);
        Timer::after_millis(16).await;
        covered += BAND_W;
    }
}
//Refreshes only the value/status area instead of redrawing whole screen.
fn refresh_value_area(display: &mut impl DrawTarget<Color = Rgb565>, page: &SensorPage) {
    let (color, status) = page.classify();
    let centered = TextStyleBuilder::new().alignment(Alignment::Center).build();
    let style = MonoTextStyleBuilder::new()
        .font(&FONT_10X20)
        .text_color(color)
        .background_color(Rgb565::BLACK)
        .build();

    let mut vbuf = StrBuf::<32>::new();
    page.format_value(&mut vbuf);
    vbuf.center_pad(12);
    let _ = Text::with_text_style(vbuf.as_str(), Point::new(CENTER_X, 155), style, centered)
        .draw(display);

    let mut sbuf = StrBuf::<32>::new();
    let _ = FmtWrite::write_str(&mut sbuf, status);
    sbuf.center_pad(12);
    let _ = Text::with_text_style(sbuf.as_str(), Point::new(CENTER_X, 195), style, centered)
        .draw(display);
}
//TSL2561 light sensor helper functions.
const TSL2561_ADDR_FLOAT: u8 = 0x39;
const TSL2561_ADDR_LOW: u8 = 0x29;
const TSL2561_ADDR_HIGH: u8 = 0x49;
const TSL2561_CMD: u8 = 0x80;
const TSL2561_CMD_WORD: u8 = 0xA0;

fn tsl2561_init<I: embedded_hal::i2c::I2c>(i2c: &mut I, addr: u8) -> Result<u8, ()> {
    let mut id = [0u8; 1];
    i2c.write_read(addr, &[TSL2561_CMD | 0x0A], &mut id)
        .map_err(|_| ())?;
    if id[0] & 0xF0 != 0x50 {
        return Err(());
    }
    i2c.write(addr, &[TSL2561_CMD | 0x00, 0x03])
        .map_err(|_| ())?;
    i2c.write(addr, &[TSL2561_CMD | 0x01, 0x02])
        .map_err(|_| ())?;
    Ok(id[0])
}

fn tsl2561_read_channels<I: embedded_hal::i2c::I2c>(
    i2c: &mut I,
    addr: u8,
) -> Result<(u16, u16), ()> {
    let mut b = [0u8; 2];
    i2c.write_read(addr, &[TSL2561_CMD_WORD | 0x0C], &mut b)
        .map_err(|_| ())?;
    let ch0 = u16::from_le_bytes(b);
    i2c.write_read(addr, &[TSL2561_CMD_WORD | 0x0E], &mut b)
        .map_err(|_| ())?;
    let ch1 = u16::from_le_bytes(b);
    Ok((ch0, ch1))
}

fn tsl2561_lux(ch0: u16, ch1: u16) -> u32 {
    if ch0 == 0 {
        return 0;
    }
    // Integration 402 ms (no time scaling) and gain 1x: the TSL2561 datasheet
    // formula scales both channels by 16 to match the 16x gain calibration.
    let ch0u = (ch0 as u32) << 4;
    let ch1u = (ch1 as u32) << 4;
    let ratio = ((ch1u * 1024) / ch0u + 1) / 2;

    let (b, m): (u32, u32) = if ratio <= 0x0040 {
        (0x01F2, 0x01BE)
    } else if ratio <= 0x0080 {
        (0x0214, 0x02D1)
    } else if ratio <= 0x00C0 {
        (0x023F, 0x037B)
    } else if ratio <= 0x0100 {
        (0x0270, 0x03FE)
    } else if ratio <= 0x0138 {
        (0x016F, 0x01FC)
    } else if ratio <= 0x019A {
        (0x00D2, 0x00FB)
    } else if ratio <= 0x029A {
        (0x0018, 0x0012)
    } else {
        (0, 0)
    };

    let ch0b = ch0u.saturating_mul(b);
    let ch1m = ch1u.saturating_mul(m);
    if ch1m >= ch0b {
        0
    } else {
        (ch0b - ch1m + (1 << 13)) >> 14
    }
}
//Remote control from the app (via ESP8266): LED mode and automation rules.

bind_interrupts!(struct Irqs {
    USART3 => usart::BufferedInterruptHandler<peripherals::USART3>;
});

/// Command from the app (via ESP8266), one per line:
///   TH <sensor 0..4> <warn_lo> <good_lo> <good_hi> <warn_hi>
/// Values use the same unit as `value_tenths`. Sensor order:
/// 0 temperature, 1 humidity, 2 light, 3 air quality, 4 pressure.
fn parse_threshold_cmd(line: &str) -> Option<(usize, Thresholds)> {
    let mut w = line.split_whitespace();
    if w.next()? != "TH" {
        return None;
    }
    let idx: usize = w.next()?.parse().ok()?;
    if idx >= NUM_PAGES - 1 {
        return None; // motion has no thresholds
    }
    let mut n = || -> Option<i32> { w.next()?.parse().ok() };
    let (wl, gl, gh, wh) = (n()?, n()?, n()?, n()?);
    if !(wl <= gl && gl <= gh && gh <= wh) {
        return None;
    }
    Some((idx, Thresholds { warn_lo: wl, good_lo: gl, good_hi: gh, warn_hi: wh }))
}
//App state: dashboard or individual slide page.

#[derive(Clone, Copy)]
enum AppState {
    Dashboard,
    Slide(usize),
}
//STM32 clock configuration and startup.

#[embassy_executor::main]
async fn main(_spawner: Spawner) {
    let mut config = Config::default();
    config.rcc.hsi = true;
    config.rcc.pll1 = Some(Pll {
        source: PllSource::HSI,
        prediv: PllPreDiv::DIV1,
        mul: PllMul::MUL10,
        divp: None,
        divq: None,
        divr: Some(PllDiv::DIV1),
    });
    config.rcc.sys = Sysclk::PLL1_R;
    config.rcc.voltage_range = VoltageScale::RANGE1;
    config.rcc.mux.iclksel = mux::Iclksel::HSI48;
    config.rcc.mux.adcdacsel = mux::Adcdacsel::HSI;
//SPI setup for shared LCD + touch bus.
    let p = embassy_stm32::init(config);
    info!("Device started @ 160 MHz");

    let mut display_config = spi::Config::default();
    display_config.frequency = Hertz(DISPLAY_SPI_HZ);

    let mut touch_config = spi::Config::default();
    touch_config.frequency = Hertz(1_000_000);

    let spi = Spi::new_blocking(p.SPI1, p.PA5, p.PA7, p.PA6, display_config.clone());
    let spi_bus: Mutex<NoopRawMutex, RefCell<_>> = Mutex::new(RefCell::new(spi));

    let display_cs = Output::new(p.PC9, Level::High, Speed::VeryHigh);
    let dc = Output::new(p.PC6, Level::Low, Speed::VeryHigh);
    let rst = Output::new(p.PC7, Level::Low, Speed::VeryHigh);
    let display_spi = SpiDeviceWithConfig::new(&spi_bus, display_cs, display_config);
//ADC for MQ-135, PIR input, UART to ESP8266.
    let touch_cs = Output::new(p.PA8, Level::High, Speed::VeryHigh);
    let touch_irq = Input::new(p.PB10, Pull::Up);
    let mut touch_spi = SpiDeviceWithConfig::new(&spi_bus, touch_cs, touch_config);

    let mut adc = Adc::new(p.ADC1);
    adc.set_sample_time(SampleTime::CYCLES79_5);
    adc.set_resolution(Resolution::BITS12);
    let mut mq135_aout = p.PA0;
    let _mq135_dout = Input::new(p.PA10, Pull::Down);

    let pir = Input::new(p.PB5, Pull::Down);

    // ESP link on USART3: TX on PC10 (sensor JSON), RX on PC11 (commands).
    // BufferedUart fills rx_buf from the interrupt, so no byte is lost
    // while the display redraws.
    let mut cmd_tx_buf = [0u8; 256];
    let mut cmd_rx_buf = [0u8; 256];
    let mut cmd_uart_config = usart::Config::default();
    cmd_uart_config.baudrate = 9600;
    let cmd_uart = BufferedUart::new(
        p.USART3,
        p.PC11,
        p.PC10,
        &mut cmd_tx_buf,
        &mut cmd_rx_buf,
        Irqs,
        cmd_uart_config,
    )
    .unwrap();
    let (mut esp_tx, mut esp_rx) = cmd_uart.split();
    let mut cmd_line: StrBuf<64> = StrBuf::new();

    let mut i2c_config = i2c::Config::default();
    //I2C setup, bus scan, TSL/BME detection and
    i2c_config.frequency = Hertz(100_000);
    i2c_config.sda_pullup = true;
    i2c_config.scl_pullup = true;
    i2c_config.timeout = embassy_time::Duration::from_millis(50);
    let mut i2c = I2c::new_blocking(p.I2C1, p.PB6, p.PB7, i2c_config);

    info!("Scanning I2C1 bus (PB6=SCL, PB7=SDA)...");
    let mut any_device = false;
    let mut tsl_addr: Option<u8> = None;
    let mut bme_addr: Option<u8> = None;
    for addr in 0x03u8..=0x77 {
        let mut byte = [0u8; 1];
        if i2c.blocking_read(addr, &mut byte).is_ok()
            || i2c
                .blocking_write_read(addr, &[TSL2561_CMD | 0x0A], &mut byte)
                .is_ok()
        {
            any_device = true;
            let mut tsl_id = [0u8; 1];
            let _ = i2c.blocking_write_read(addr, &[TSL2561_CMD | 0x0A], &mut tsl_id);
            let mut bme_id = [0u8; 1];
            let _ = i2c.blocking_write_read(addr, &[0xD0], &mut bme_id);
            info!(
                "  device @ 0x{=u8:02x}  tsl_id=0x{=u8:02x}  bme_id=0x{=u8:02x}",
                addr, tsl_id[0], bme_id[0]
            );
            if tsl_id[0] & 0xF0 == 0x50 && tsl_addr.is_none() {
                tsl_addr = Some(addr);
            }
            if bme_id[0] == 0x60 && bme_addr.is_none() {
                bme_addr = Some(addr);
            }
        }
    }
    if !any_device {
        info!("No I2C devices responded. Check VCC/GND/SCL/SDA wiring.");
    }

    let i2c_bus: Mutex<NoopRawMutex, RefCell<_>> = Mutex::new(RefCell::new(i2c));
    let mut tsl_dev = I2cDevice::new(&i2c_bus);
    let bme_dev = I2cDevice::new(&i2c_bus);

    let tsl_ok = if let Some(addr) = tsl_addr {
        match tsl2561_init(&mut tsl_dev, addr) {
            Ok(id) => {
                info!("TSL2561 init OK @ 0x{=u8:02x}  id=0x{=u8:02x}", addr, id);
                true
            }
            Err(_) => {
                info!("TSL2561 init FAILED @ 0x{=u8:02x}", addr);
                false
            }
        }
    } else {
        false
    };

    let mut bme_opt = match bme_addr {
        Some(0x76) => Some(BME280::new_primary(bme_dev)),
        Some(0x77) => Some(BME280::new_secondary(bme_dev)),
        _ => None,
    };
    let mut bme_ok = if let Some(ref mut bme) = bme_opt {
        match bme.init(&mut Delay) {
            Ok(()) => {
                info!("BME280 init OK");
                true
            }
            Err(_) => {
                info!("BME280 init FAILED");
                false
            }
        }
    } else {
        false
    };
//ST7789 display init and RGB PWM init.
    info!("Initializing display...");
    let mut buf = [0u8; 512];
    let di = SpiInterface::new(display_spi, dc, &mut buf);
    let mut display = Builder::new(ST7789, di)
        .display_size(240, 320)
        .reset_pin(rst)
        .color_order(ColorOrder::Rgb)
        .invert_colors(ColorInversion::Normal)
        .orientation(Orientation::new().rotate(Rotation::Deg180))
        .init(&mut Delay)
        .unwrap();

    info!("Display OK");

    let rgb_red = PwmPin::new(p.PB4, OutputType::PushPull);
    let rgb_green = PwmPin::new(p.PA1, OutputType::PushPull);
    let rgb_blue = PwmPin::new(p.PB0, OutputType::PushPull);

    let rgb_green_pwm = SimplePwm::new(
        p.TIM2,
        None,
        Some(rgb_green),
        None,
        None,
        Hertz(1_000),
        CountingMode::EdgeAlignedUp,
    );
    let rgb_red_blue_pwm = SimplePwm::new(
        p.TIM3,
        Some(rgb_red),
        None,
        Some(rgb_blue),
        None,
        Hertz(1_000),
        CountingMode::EdgeAlignedUp,
    );
    let mut rgb_green_channels = rgb_green_pwm.split();
    let mut rgb_red_blue_channels = rgb_red_blue_pwm.split();
    rgb_green_channels.ch2.enable();
    rgb_red_blue_channels.ch1.enable();
    rgb_red_blue_channels.ch3.enable();
    rgb_green_channels.ch2.set_duty_cycle_percent(0);
    rgb_red_blue_channels.ch1.set_duty_cycle_percent(0);
    rgb_red_blue_channels.ch3.set_duty_cycle_percent(0);
//Splash screen, dashboard startup, counters, initial PIR state.

    draw_splash(&mut display);
    Timer::after_secs(2).await;

    let mut pages = sensor_pages();
    let mut state = AppState::Dashboard;
    draw_dashboard(&mut display, &pages);
    info!("Dashboard ready");

    let mut swipe_start: Option<(i32, i32)> = None;
    let mut last_pos: (i32, i32) = (0, 0);
    let mut was_touching = false;
    let mut last_keys: [i32; NUM_PAGES] = [0; NUM_PAGES];
    for i in 0..NUM_PAGES {
        last_keys[i] = pages[i].display_key();
    }
    let mut tsl_ticks: u32 = 0;
    let mut bme_ticks: u32 = 0;
    let mut uart_ticks: u32 = 0;
    let mut log_ticks: u32 = 0;
    let mut tsl_raw: (u16, u16) = (0, 0);
    let mut last_rgb: (u8, u8, u8) = (255, 255, 255);
    let mut cfg_index: usize = 0; // which sensor's thresholds go out next
    let mut last_pir_high: bool = pir.is_high();
    info!(
        "PIR initial level: {}",
        if last_pir_high { "HIGH" } else { "LOW" }
    );
//Touch handling: taps, back button, swipe left/right.
    loop {
        let touching = touch_irq.is_low();

        if touching {
            if let Some((x, y)) = read_touch_xy(&mut touch_spi) {
                if !was_touching {
                    swipe_start = Some((x, y));
                }
                last_pos = (x, y);
            }
        } else if was_touching {
            if let Some((sx, sy)) = swipe_start.take() {
                let dx = last_pos.0 - sx;
                let dy = last_pos.1 - sy;
                let is_tap = dx.abs() < TAP_SLOP && dy.abs() < TAP_SLOP;

                let mut next_state: Option<AppState> = None;
                match state {
                    AppState::Dashboard => {
                        if is_tap {
                            if let Some(idx) = dashboard_cell_from_touch(sx, sy) {
                                draw_sensor_page(&mut display, &pages, idx);
                                next_state = Some(AppState::Slide(idx));
                                info!("Dashboard tap -> page {}", idx);
                            }
                        }
                    }
                    AppState::Slide(current) => {
                        if is_tap && sx < BACK_HIT_W && sy < BACK_HIT_H {
                            draw_dashboard(&mut display, &pages);
                            next_state = Some(AppState::Dashboard);
                            info!("Back -> dashboard");
                        } else if dx < -SWIPE_THRESHOLD && current < NUM_PAGES - 1 {
                            swipe_wipe_to_black(&mut display, false).await;
                            let new_page = current + 1;
                            draw_sensor_content(&mut display, &pages, new_page);
                            next_state = Some(AppState::Slide(new_page));
                            info!("Swiped left -> page {}", new_page);
                        } else if dx > SWIPE_THRESHOLD && current > 0 {
                            swipe_wipe_to_black(&mut display, true).await;
                            let new_page = current - 1;
                            draw_sensor_content(&mut display, &pages, new_page);
                            next_state = Some(AppState::Slide(new_page));
                            info!("Swiped right -> page {}", new_page);
                        }
                    }
                }
                if let Some(s) = next_state {
                    state = s;
                    for i in 0..NUM_PAGES {
                        last_keys[i] = pages[i].display_key();
                    }
                }
            }
        }

        was_touching = touching;
//MQ-135 and PIR sensor reads.
        let adc_raw: u16 = adc.blocking_read(&mut mq135_aout);
        let ppm_tenths = (adc_raw as i32) * 10000 / 4095;
        pages[3].value_tenths = ppm_tenths;

        let pir_high = pir.is_high();
        pages[5].value_tenths = if pir_high { 1 } else { 0 };
        if pir_high != last_pir_high {
            last_pir_high = pir_high;
            info!("PIR -> {}", if pir_high { "HIGH" } else { "LOW" });
        }
//TSL2561 periodic light read.
        tsl_ticks += 1;
        if tsl_ok && tsl_ticks >= 40 {
            tsl_ticks = 0;
            if let Some(addr) = tsl_addr {
                match tsl2561_read_channels(&mut tsl_dev, addr) {
                    Ok((ch0, ch1)) if ch0 != 0 || ch1 != 0 => {
                        tsl_raw = (ch0, ch1);
                        let lux = tsl2561_lux(ch0, ch1);
                        pages[2].value_tenths = (lux as i32).saturating_mul(10);
                    }
                    // All-zero or an error: check the power register. If the
                    // sensor reset (powered down) switch it back on, otherwise
                    // zero simply means it is dark.
                    _ => {
                        let mut ctrl = [0u8; 1];
                        let ok = tsl_dev.write_read(addr, &[TSL2561_CMD | 0x00], &mut ctrl).is_ok();
                        if !ok || ctrl[0] & 0x03 != 0x03 {
                            info!("TSL2561 powered down (ctrl=0x{=u8:02x}), re-initialising", ctrl[0]);
                            let _ = tsl2561_init(&mut tsl_dev, addr);
                        } else {
                            tsl_raw = (0, 0);
                            pages[2].value_tenths = 0;
                        }
                    }
                }
            }
        }
//BME280 periodic temperature/humidity/pressure read.
        bme_ticks += 1;
        if bme_ok && bme_ticks >= 40 {
            bme_ticks = 0;
            if let Some(ref mut bme) = bme_opt {
                match bme.measure(&mut Delay) {
                    Ok(m) => {
                        pages[0].value_tenths = (m.temperature * 10.0) as i32;
                        pages[1].value_tenths = (m.humidity * 10.0) as i32;
                        pages[4].value_tenths = (m.pressure / 10.0) as i32;
                    }
                    Err(_) => {
                        info!("BME280 measure error");
                        bme_ok = false;
                    }
                }
            }
        }
//Commands from the app (ESP8266 -> USART3).
        while let Ok(byte) = esp_rx.read() {
            if byte == b'\n' || byte == b'\r' {
                if !cmd_line.as_str().is_empty() {
                    if let Some((idx, th)) = parse_threshold_cmd(cmd_line.as_str()) {
                        info!("CMD ok: {}", cmd_line.as_str());
                        pages[idx].thresholds = th;
                        // Report the new thresholds right away.
                        cfg_index = idx;
                        uart_ticks = 100;
                        // Redraw so the screen colours use the new thresholds.
                        match state {
                            AppState::Dashboard => draw_dashboard(&mut display, &pages),
                            AppState::Slide(i) => draw_sensor_page(&mut display, &pages, i),
                        }
                        for i in 0..NUM_PAGES {
                            last_keys[i] = pages[i].display_key();
                        }
                    } else {
                        info!("CMD rejected: {}", cmd_line.as_str());
                    }
                    cmd_line = StrBuf::new();
                }
            } else if byte.is_ascii() {
                let _ = cmd_line.write_char(byte as char);
            }
        }
//RGB LED shows the worst sensor status: green optimal, orange caution, red critical.
        let mut level = 0;
        for page in &pages {
            level = level.max(page.alert_level());
        }
        let rgb: (u8, u8, u8) = match level {
            0 => (0, 10, 0),
            1 => (14, 5, 0),
            _ => (18, 0, 0),
        };
        if rgb != last_rgb {
            last_rgb = rgb;
            info!("LED -> R{} G{} B{} (level {})", rgb.0, rgb.1, rgb.2, level);
            // Checked with a per-pin test: red leg on PA1 (TIM2_CH2),
            // green leg on PB0 (TIM3_CH3), blue leg on PB4 (TIM3_CH1).
            rgb_green_channels.ch2.set_duty_cycle_percent(rgb.0);
            rgb_red_blue_channels.ch3.set_duty_cycle_percent(rgb.1);
            rgb_red_blue_channels.ch1.set_duty_cycle_percent(rgb.2);
        }
//Refreshes dashboard/page values when they change.
        match state {
            AppState::Dashboard => {
                for i in 0..NUM_PAGES {
                    let key = pages[i].display_key();
                    if key != last_keys[i] {
                        last_keys[i] = key;
                        refresh_dashboard_cell_value(&mut display, &pages[i], i);
                    }
                }
            }
            AppState::Slide(current) => {
                let key = pages[current].display_key();
                if key != last_keys[current] {
                    last_keys[current] = key;
                    refresh_value_area(&mut display, &pages[current]);
                }
            }
        }
//ends JSON sensor data to ESP8266 over UART.
        uart_ticks += 1;
        if uart_ticks >= 100 {
            uart_ticks = 0;
            let mut line: StrBuf<128> = StrBuf::new();
            let _ = write!(
                &mut line,
                "{{\"t\":{},\"h\":{},\"l\":{},\"a\":{},\"p\":{},\"m\":{},\"lv\":{}}}\n",
                pages[0].value_tenths,
                pages[1].value_tenths,
                pages[2].value_tenths,
                pages[3].value_tenths,
                pages[4].value_tenths,
                pages[5].value_tenths,
                level,
            );
            // Plus one sensor's thresholds per line, so lines stay short.
            let th = &pages[cfg_index].thresholds;
            let _ = write!(
                &mut line,
                "{{\"cfg\":{},\"wl\":{},\"gl\":{},\"gh\":{},\"wh\":{}}}\n",
                cfg_index, th.warn_lo, th.good_lo, th.good_hi, th.warn_hi,
            );
            cfg_index = (cfg_index + 1) % (NUM_PAGES - 1);
            let _ = embedded_io::Write::write_all(&mut esp_tx, line.as_str().as_bytes());
            log_ticks += 1;
            if log_ticks >= 10 {
                log_ticks = 0;
                info!(
                    "values t={} h={} lux={} (raw {} {}) air={} p={} m={} | levels {} {} {} {} {}",
                    pages[0].value_tenths, pages[1].value_tenths, pages[2].value_tenths, tsl_raw.0, tsl_raw.1,
                    pages[3].value_tenths, pages[4].value_tenths, pages[5].value_tenths,
                    pages[0].alert_level(), pages[1].alert_level(), pages[2].alert_level(),
                    pages[3].alert_level(), pages[4].alert_level()
                );
            }
        }
//Waits 5ms, then repeats the loop.
        Timer::after_millis(5).await;
    }
}
