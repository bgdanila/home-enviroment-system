import 'package:flutter/material.dart';

import '../device_service.dart';
import '../models.dart';
import '../widgets.dart';

/// Who is connected and what everyone did (shared by all clients).
class ActivityPage extends StatelessWidget {
  final DeviceService svc;
  const ActivityPage({super.key, required this.svc});

  Color _kindColor(String kind) => switch (kind) {
        'cmd' => kAccent,
        'rule' => kWarn,
        'alert' => kBad,
        'link' => const Color(0xFF60A5FA),
        _ => kMuted,
      };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: svc,
      builder: (context, _) {
        final users = svc.state.users;
        return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
          SectionCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.group_rounded, color: kAccent),
                const SizedBox(width: 10),
                Text('${svc.state.clients} connected', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ]),
              const SizedBox(height: 12),
              if (users.isEmpty) const Text('Nobody yet', style: TextStyle(color: kMuted)),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final u in users)
                  Chip(
                    avatar: CircleAvatar(
                      backgroundColor: kAccent.withValues(alpha: .25),
                      child: Text(u.isEmpty ? '?' : u[0].toUpperCase(), style: const TextStyle(fontSize: 12)),
                    ),
                    label: Text(u == svc.userName ? '$u (you)' : u),
                  ),
              ]),
            ]),
          ),
          const SizedBox(height: 16),
          const Padding(
            padding: EdgeInsets.only(left: 4, bottom: 10),
            child: Text('ACTIVITY', style: TextStyle(color: kMuted, fontSize: 12, letterSpacing: 1.2, fontWeight: FontWeight.w600)),
          ),
          if (svc.events.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('No activity yet', style: TextStyle(color: kMuted))),
            ),
          for (final e in svc.events)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SectionCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: _kindColor(e.kind).withValues(alpha: .14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(e.icon, size: 18, color: _kindColor(e.kind)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text(e.description)),
                  const SizedBox(width: 8),
                  Text(timeAgo(e.time), style: const TextStyle(color: kMuted, fontSize: 12)),
                ]),
              ),
            ),
        ]);
      },
    );
  }
}
