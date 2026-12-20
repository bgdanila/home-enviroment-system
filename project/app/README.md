# Home Environment – Flutter app

Mobile and web client for the Home Environment Station. See the [main README](../README.md) for the whole system.

```bash
flutter pub get
flutter run
```

Tabs:
- **Overview:** live sensor cards with status and trend, plus the device LED colour. Tap a card for its detail page.
- **History:** a chart per sensor (5 min, 15 min or 1 h) with min, average and max.
- **Control:** the optimal and caution limits for each sensor. They decide the green / orange / red status on the device LED, the touchscreen and the app.
- **Activity:** who is connected and who changed what.

The default gateway address is `192.168.4.1` (the NodeMCU access point). You can change it under Settings, where you can also turn on demo mode.

The web build (`flutter build web --no-web-resources-cdn`) loads its font from the internet, so for use on the gateway's offline Wi-Fi, prefer the Android or iOS app.
