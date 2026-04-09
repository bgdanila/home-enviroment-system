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
// (Sensors & actuators to be wired later)

#![no_main]
#![no_std]
#![allow(unused)]

use core::cell::RefCell;
use core::fmt::Write as FmtWrite;

use defmt::info;
use defmt_rtt as _;
use embassy_embedded_hal::shared_bus::blocking::spi::SpiDeviceWithConfig;
use embassy_executor::Spawner;
use embassy_stm32::gpio::{Input, Level, Output, Pull, Speed};
use embassy_stm32::rcc::{mux, Pll, PllDiv, PllMul, PllPreDiv, PllSource, Sysclk, VoltageScale};
use embassy_stm32::spi::{self, Spi};
use embassy_stm32::time::Hertz;
use embassy_stm32::Config;
use embassy_sync::blocking_mutex::raw::NoopRawMutex;
use embassy_sync::blocking_mutex::Mutex;
use embassy_time::{Delay, Timer};
use embedded_graphics::mono_font::ascii::FONT_10X20;
use embedded_graphics::mono_font::MonoTextStyle;
use embedded_graphics::pixelcolor::Rgb565;
use embedded_graphics::prelude::*;
use embedded_graphics::primitives::{Circle, Line, PrimitiveStyle, Rectangle};
use embedded_graphics::text::{Alignment, Text, TextStyleBuilder};
use embedded_hal::spi::SpiDevice as _;
use mipidsi::interface::SpiInterface;
use mipidsi::models::ST7789;
use mipidsi::options::{ColorInversion, Orientation, Rotation};
use mipidsi::Builder;
use panic_probe as _;

// ── Touch calibration ──
const CAL_X_MIN: u16 = 200;
const CAL_X_MAX: u16 = 3900;
const CAL_Y_MIN: u16 = 200;
const CAL_Y_MAX: u16 = 3900;

// Portrait upside-down (pins up): 240 wide x 320 tall
const SCREEN_W: u32 = 240;
const SCREEN_H: u32 = 320;
const CENTER_X: i32 = 120;
const SWIPE_THRESHOLD: i32 = 40;

// ── Colors ──
const COLOR_GOOD: Rgb565 = Rgb565::new(0, 63, 0);
const COLOR_WARN: Rgb565 = Rgb565::new(31, 40, 0);
const COLOR_BAD: Rgb565 = Rgb565::new(31, 0, 0);
const COLOR_DIM: Rgb565 = Rgb565::new(10, 20, 10);

// ── Sensor data model ──
struct Thresholds {
    warn_lo: i32,
    good_lo: i32,
    good_hi: i32,
    warn_hi: i32,
}

struct SensorPage {
    name: &'static str,
    unit: &'static str,
    thresholds: Thresholds,
    value_tenths: i32,
    decimals: bool,
}

impl SensorPage {
    fn classify(&self) -> (Rgb565, &'static str) {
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

    fn format_value(&self, buf: &mut StrBuf<32>) {
        if self.decimals {
            let whole = self.value_tenths / 10;
            let frac = (self.value_tenths % 10).unsigned_abs();
            let _ = write!(buf, "{}.{} {}", whole, frac, self.unit);
        } else {
            let _ = write!(buf, "{} {}", self.value_tenths / 10, self.unit);
        }
    }
}

const NUM_PAGES: usize = 4;

fn sensor_pages() -> [SensorPage; NUM_PAGES] {
    [
        SensorPage {
            name: "Temperature",
            unit: "\u{00b0}C",
            thresholds: Thresholds { warn_lo: 150, good_lo: 180, good_hi: 250, warn_hi: 300 },
            value_tenths: 225,
            decimals: true,
        },
        SensorPage {
            name: "Relative Humidity",
            unit: "%",
            thresholds: Thresholds { warn_lo: 200, good_lo: 300, good_hi: 600, warn_hi: 700 },
            value_tenths: 450,
            decimals: true,
        },
        SensorPage {
            name: "Ambient Light",
            unit: "lux",
            thresholds: Thresholds { warn_lo: 1000, good_lo: 3000, good_hi: 7500, warn_hi: 10000 },
            value_tenths: 5200,
            decimals: false,
        },
        SensorPage {
            name: "Air Quality",
            unit: "ppm",
            thresholds: Thresholds { warn_lo: 0, good_lo: 0, good_hi: 4000, warn_hi: 6000 },
            value_tenths: 3500,
            decimals: false,
        },
    ]
}

// ── Formatting helper ──
struct StrBuf<const N: usize> {
    buf: [u8; N],
    len: usize,
}

impl<const N: usize> StrBuf<N> {
    fn new() -> Self {
        Self { buf: [0; N], len: 0 }
    }
    fn as_str(&self) -> &str {
        core::str::from_utf8(&self.buf[..self.len]).unwrap_or("")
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

// ── Touch helpers ──
fn map_touch(raw: u16, min: u16, max: u16, screen: u32) -> i32 {
    let clamped = raw.clamp(min, max);
    ((clamped - min) as u32 * (screen - 1) / (max - min) as u32) as i32
}

fn read_touch_y(touch_spi: &mut impl embedded_hal::spi::SpiDevice<Error: core::fmt::Debug>) -> Option<i32> {
    let mut xb = [0xD0u8, 0x00, 0x00];
    let mut yb = [0x90u8, 0x00, 0x00];
    touch_spi.transfer_in_place(&mut xb).ok()?;
    touch_spi.transfer_in_place(&mut yb).ok()?;
    let x_raw = ((xb[1] as u16) << 5) | ((xb[2] as u16) >> 3);
    let y_raw = ((yb[1] as u16) << 5) | ((yb[2] as u16) >> 3);
    if x_raw > CAL_X_MIN && y_raw > CAL_Y_MIN {
        Some(map_touch(y_raw, CAL_Y_MIN, CAL_Y_MAX, SCREEN_H))
    } else {
        None
    }
}

// ── Drawing ──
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

    // Sensor name
    let name_style = MonoTextStyle::new(&FONT_10X20, Rgb565::WHITE);
    let _ = Text::with_text_style(page.name, Point::new(CENTER_X, 60), name_style, centered)
        .draw(display);

    // Separator line
    let line_style = PrimitiveStyle::with_stroke(COLOR_DIM, 1);
    let _ = Line::new(Point::new(20, 78), Point::new(220, 78))
        .into_styled(line_style)
        .draw(display);

    // Value (color-coded, centered)
    let value_style = MonoTextStyle::new(&FONT_10X20, color);
    let mut vbuf = StrBuf::<32>::new();
    page.format_value(&mut vbuf);
    let _ = Text::with_text_style(vbuf.as_str(), Point::new(CENTER_X, 155), value_style, centered)
        .draw(display);

    // Status label
    let status_style = MonoTextStyle::new(&FONT_10X20, color);
    let _ = Text::with_text_style(status, Point::new(CENTER_X, 195), status_style, centered)
        .draw(display);

    // Page indicator dots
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

    let p = embassy_stm32::init(config);
    info!("Device started @ 160 MHz");

    let mut display_config = spi::Config::default();
    display_config.frequency = Hertz(16_000_000);

    let mut touch_config = spi::Config::default();
    touch_config.frequency = Hertz(1_000_000);

    let spi = Spi::new_blocking(p.SPI1, p.PA5, p.PA7, p.PA6, display_config.clone());
    let spi_bus: Mutex<NoopRawMutex, RefCell<_>> = Mutex::new(RefCell::new(spi));

    let display_cs = Output::new(p.PC9, Level::High, Speed::VeryHigh);
    let dc = Output::new(p.PC6, Level::Low, Speed::VeryHigh);
    let rst = Output::new(p.PC7, Level::Low, Speed::VeryHigh);
    let display_spi = SpiDeviceWithConfig::new(&spi_bus, display_cs, display_config);

    let touch_cs = Output::new(p.PA8, Level::High, Speed::VeryHigh);
    let touch_irq = Input::new(p.PB10, Pull::Up);
    let mut touch_spi = SpiDeviceWithConfig::new(&spi_bus, touch_cs, touch_config);

    // Portrait upside-down (pins up, 240x320)
    info!("Initializing display...");
    let mut buf = [0u8; 512];
    let di = SpiInterface::new(display_spi, dc, &mut buf);
    let mut display = Builder::new(ST7789, di)
        .display_size(240, 320)
        .reset_pin(rst)
        .invert_colors(ColorInversion::Inverted)
        .orientation(Orientation::new().rotate(Rotation::Deg180))
        .init(&mut Delay)
        .unwrap();

    info!("Display OK");

    // ── Splash screen ──
    draw_splash(&mut display);
    Timer::after_secs(2).await;

    // ── Sensor pages ──
    let pages = sensor_pages();
    let mut current_page: usize = 0;
    draw_sensor_page(&mut display, &pages, current_page);
    info!("Sensor UI ready");

    // ── Swipe navigation loop (vertical) ──
    let mut swipe_start_y: Option<i32> = None;
    let mut last_y: i32 = 0;
    let mut was_touching = false;

    loop {
        let touching = touch_irq.is_low();

        if touching {
            if let Some(y) = read_touch_y(&mut touch_spi) {
                if !was_touching {
                    swipe_start_y = Some(y);
                }
                last_y = y;
            }
        } else if was_touching {
            if let Some(start_y) = swipe_start_y.take() {
                let delta = last_y - start_y;

                if delta > SWIPE_THRESHOLD && current_page < NUM_PAGES - 1 {
                    // Swipe up → next page: wipe left-to-right
                    let _ = display.set_orientation(Orientation::new().rotate(Rotation::Deg270));
                    let _ = display.clear(Rgb565::BLACK);
                    let _ = display.set_orientation(Orientation::new().rotate(Rotation::Deg180));
                    current_page += 1;
                    draw_sensor_content(&mut display, &pages, current_page);
                    info!("Swiped up -> page {}", current_page);
                } else if delta < -SWIPE_THRESHOLD && current_page > 0 {
                    // Swipe down → prev page: wipe right-to-left
                    let _ = display.set_orientation(Orientation::new().rotate(Rotation::Deg270).flip_vertical());
                    let _ = display.clear(Rgb565::BLACK);
                    let _ = display.set_orientation(Orientation::new().rotate(Rotation::Deg180));
                    current_page -= 1;
                    draw_sensor_content(&mut display, &pages, current_page);
                    info!("Swiped down -> page {}", current_page);
                }
            }
        }

        was_touching = touching;
        Timer::after_millis(20).await;
    }
}
