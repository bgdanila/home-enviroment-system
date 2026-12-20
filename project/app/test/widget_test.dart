import 'package:flutter_test/flutter_test.dart';
import 'package:home_env_app/models.dart';

void main() {
  test('default thresholds match the STM32 firmware', () {
    final temp = kSensors.firstWhere((s) => s.key == 't');
    expect(temp.classify(225), Level.good);
    expect(temp.classify(300), Level.warn);
    expect(temp.classify(350), Level.bad);
    expect(temp.format(225), '22.5');
  });

  test('live thresholds from the device are applied', () {
    final s = DeviceState.fromJson({
      'type': 'state', 'valid': true, 'stale': false, 't': 225, 'h': 450, 'l': 300, 'a': 500, 'p': 10130,
      'clients': 2, 'users': ['Ana', 'Bob'], 'th_ok': true,
      'th': [
        [100, 150, 200, 240], // 22.5 C is now caution
        [200, 300, 600, 700],
        [0, 0, 5000, 10000],
        [0, 0, 4000, 6000],
        [9500, 9800, 10400, 10700],
      ],
    });
    expect(s.sensor('t').classify(225), Level.warn);
    expect(s.overall, Level.warn);
    expect(s.users, ['Ana', 'Bob']);
  });

  test('without thresholds the defaults are used', () {
    final s = DeviceState.fromJson({'type': 'state', 'valid': true, 't': 225});
    expect(s.thresholds, isNull);
    expect(s.sensor('t').classify(225), Level.good);
  });

  test('threshold command description', () {
    final e = ActivityEvent('cmd', 'Ana', 'TH 0 120 180 260 320', DateTime.now());
    expect(e.description, 'Ana set Temperature optimal 18.0–26.0 °C, caution 12.0–32.0 °C');
  });
}
