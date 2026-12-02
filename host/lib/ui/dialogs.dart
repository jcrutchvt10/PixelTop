import 'package:flutter/material.dart';

import '../src/adb_client.dart';

Future<String?> showTextInputDialog(
  BuildContext context, {
  required String title,
  required String label,
  String? hint,
  String okLabel = 'Connect',
}) async {
  final controller = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(labelText: label, hintText: hint),
        onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(controller.text.trim()),
          child: Text(okLabel),
        ),
      ],
    ),
  );
}

Future<({String hostPort, String code})?> showPairDialog(
  BuildContext context, {
  List<MdnsService> services = const [],
}) async {
  final hostController = TextEditingController();
  final codeController = TextEditingController();
  final pairing = services.where((s) => s.isPairing).toList();
  final result = await showDialog<({String hostPort, String code})>(
    context: context,
    builder: (context) => AlertDialog(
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
                      onPressed: () => hostController.text = service.hostPort,
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: hostController,
              decoration: const InputDecoration(
                labelText: 'Pairing address',
                hintText: '192.168.1.23:37115',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: codeController,
              decoration: const InputDecoration(labelText: 'Pairing code', hintText: '123456'),
              keyboardType: TextInputType.number,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.of(context).pop((hostPort: hostController.text.trim(), code: codeController.text.trim())),
          child: const Text('Pair'),
        ),
      ],
    ),
  );
  return result;
}

/// Connect dialog. Discovered `_adb-tls-connect` services are one tap away;
/// otherwise the address is typed.
Future<String?> showConnectDialog(
  BuildContext context, {
  List<MdnsService> services = const [],
}) async {
  final controller = TextEditingController();
  final connectable = services.where((s) => s.isConnect).toList();
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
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
                      onPressed: () => controller.text = service.hostPort,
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
              controller: controller,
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
          onPressed: () => Navigator.of(context).pop(controller.text.trim()),
          child: const Text('Connect'),
        ),
      ],
    ),
  );
}
