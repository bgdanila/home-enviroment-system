import 'package:flutter/material.dart';

import '../device_service.dart';
import '../widgets.dart';

class SettingsPage extends StatefulWidget {
  final DeviceService svc;
  const SettingsPage({super.key, required this.svc});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final host = TextEditingController(text: widget.svc.host);
  late final user = TextEditingController(text: widget.svc.userName);
  late bool demo = widget.svc.demo;

  @override
  void dispose() {
    host.dispose();
    user.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await widget.svc.saveSettings(host: host.text, user: user.text, demo: demo);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SectionCard(
          child: Column(children: [
            TextField(
              controller: user,
              maxLength: 16,
              decoration: const InputDecoration(
                labelText: 'Your name',
                helperText: 'Shown to other users in the activity log',
                prefixIcon: Icon(Icons.person_rounded),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: host,
              enabled: !demo,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Gateway address',
                helperText: 'NodeMCU access point, default 192.168.4.1',
                prefixIcon: Icon(Icons.router_rounded),
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: demo,
              onChanged: (v) => setState(() => demo = v),
              title: const Text('Demo mode'),
              subtitle: const Text('Simulated sensors, no hardware needed', style: TextStyle(color: kMuted)),
            ),
          ]),
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _save,
          icon: const Icon(Icons.link_rounded),
          label: const Text('Save and connect'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
        ),
        const SizedBox(height: 24),
        const SectionCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('How it works', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            SizedBox(height: 8),
            Text(
              '1. Join the "HomeEnv" Wi-Fi created by the NodeMCU.\n'
              '2. The app opens a WebSocket to ws://<gateway>:81 and receives live readings.\n'
              '3. Commands travel app > NodeMCU > UART > STM32, which applies them.\n'
              '4. History (last hour) is read from http://<gateway>/api/history.',
              style: TextStyle(color: kMuted, height: 1.5),
            ),
          ]),
        ),
      ]),
    );
  }
}
