import 'package:material_ui/material_ui.dart';

import '../src/adb_client.dart';

Future<String?> showTextInputDialog(
  BuildContext context, {
  required String title,
  required String label,
  String? hint,
  String okLabel = 'Connect',
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _TextInputDialog(
      title: title,
      label: label,
      hint: hint,
      okLabel: okLabel,
    ),
  );
}

class _TextInputDialog extends StatefulWidget {
  const _TextInputDialog({
    required this.title,
    required this.label,
    this.hint,
    required this.okLabel,
  });

  final String title;
  final String label;
  final String? hint;
  final String okLabel;

  @override
  State<_TextInputDialog> createState() => _TextInputDialogState();
}

class _TextInputDialogState extends State<_TextInputDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(labelText: widget.label, hintText: widget.hint),
        onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: Text(widget.okLabel),
        ),
      ],
    );
  }
}

Future<({String hostPort, String code})?> showPairDialog(
  BuildContext context, {
  List<MdnsService> services = const [],
}) {
  return showDialog<({String hostPort, String code})>(
    context: context,
    builder: (_) => _PairDialog(services: services),
  );
}

class _PairDialog extends StatefulWidget {
  const _PairDialog({required this.services});

  final List<MdnsService> services;

  @override
  State<_PairDialog> createState() => _PairDialogState();
}

class _PairDialogState extends State<_PairDialog> {
  final _hostController = TextEditingController();
  final _codeController = TextEditingController();

  @override
  void dispose() {
    _hostController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pairing = widget.services.where((s) => s.isPairing).toList();
    return AlertDialog(
      title: const Text('Pair wireless debugging'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'On the phone: Developer options → Wireless debugging → '
              'Pair device with pairing code. The pairing port is not the port '
              'you connect to afterwards — Android Desktop connects for you.',
              style: TextStyle(fontSize: 12),
            ),
            if (pairing.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('Discovered pairing services', style: Theme.of(context).textTheme.labelSmall),
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final service in pairing)
                    ActionChip(
                      label: Text(service.hostPort),
                      onPressed: () => _hostController.text = service.hostPort,
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _hostController,
              decoration: const InputDecoration(
                labelText: 'Pairing address',
                hintText: '192.168.1.23:37115',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _codeController,
              decoration: const InputDecoration(labelText: 'Pairing code', hintText: '123456'),
              keyboardType: TextInputType.number,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop((hostPort: _hostController.text.trim(), code: _codeController.text.trim())),
          child: const Text('Pair'),
        ),
      ],
    );
  }
}

/// Connect dialog. Discovered `_adb-tls-connect` services are one tap away;
/// otherwise the address is typed.
Future<String?> showConnectDialog(
  BuildContext context, {
  List<MdnsService> services = const [],
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _ConnectDialog(services: services),
  );
}

class _ConnectDialog extends StatefulWidget {
  const _ConnectDialog({required this.services});

  final List<MdnsService> services;

  @override
  State<_ConnectDialog> createState() => _ConnectDialogState();
}

class _ConnectDialogState extends State<_ConnectDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final connectable = widget.services.where((s) => s.isConnect).toList();
    return AlertDialog(
      title: const Text('Connect wireless debugging'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (connectable.isNotEmpty) ...[
              Text('Discovered devices', style: Theme.of(context).textTheme.labelSmall),
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final service in connectable)
                    ActionChip(
                      label: Text(service.hostPort),
                      onPressed: () => _controller.text = service.hostPort,
                    ),
                ],
              ),
              const SizedBox(height: 12),
            ] else
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  'Nothing discovered. Enable Wireless debugging on the phone, or '
                  'type the address shown under "IP address & Port".',
                  style: TextStyle(fontSize: 12),
                ),
              ),
            TextField(
              controller: _controller,
              autofocus: connectable.isEmpty,
              decoration: const InputDecoration(
                labelText: 'Device address',
                hintText: '192.168.1.23:5555',
              ),
              onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: const Text('Connect'),
        ),
      ],
    );
  }
}

/// Reference for keyboard shortcuts that are otherwise undiscoverable
/// (scrcpy MOD is Ctrl here, because the host passes --shortcut-mod=lctrl,lsuper).
Future<void> showShortcutsDialog(BuildContext context) {
  const rows = <(String, String)>[
    ('Click inside app window', 'Keyboard focus goes to that Android app'),
    ('Click title bar', 'Drag to move window; double-click to maximize/restore'),
    ('Drag frame edges/corners', 'Resize window (Android display follows)'),
    ('Dock Paste button / Ctrl+Shift+V', 'Paste PC clipboard into focused app (emoji/CJK safe)'),
    ('Ctrl+C / Ctrl+X / Ctrl+V', 'Copy / cut / paste inside the focused Android app'),
    ('Shift+click title-bar X', 'Quit the Android app completely (default X only closes the window; app returns to phone)'),
    ('Ctrl+Q', 'Close the focused app window (returns app to phone)'),
    ('Ctrl+Backspace', 'Back (scrcpy shortcut) — or use dock Back/Home/Recents'),
  ];
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Keyboard shortcuts'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (keys, action) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 170,
                      child: Text(keys, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
                    ),
                    Expanded(child: Text(action, style: const TextStyle(fontSize: 12))),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            const Text('Scrcpy shortcuts use Ctrl as the modifier (see Settings → Engine).',
                style: TextStyle(fontSize: 11, color: Colors.white54)),
          ],
        ),
      ),
      actions: [
        FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
      ],
    ),
  );
}
