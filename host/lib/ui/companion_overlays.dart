import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../src/companion_state.dart';
import '../src/dex_controller.dart';
import 'desktop_widgets.dart';

enum CompanionOverlayKind { media, notifications }

class CompanionOverlay extends StatelessWidget {
  const CompanionOverlay({
    super.key,
    required this.kind,
    required this.controller,
    required this.onClose,
    required this.onLaunchPackage,
    required this.onOpenCompanion,
  });

  final CompanionOverlayKind kind;
  final DexController controller;
  final VoidCallback onClose;
  final Future<void> Function(String package) onLaunchPackage;
  final Future<void> Function() onOpenCompanion;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black54,
      child: SafeArea(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onClose,
          child: Align(
            alignment: Alignment.centerRight,
            child: GestureDetector(
              onTap: () {},
              child: SizedBox(
                width: kind == CompanionOverlayKind.media ? 620 : 470,
                child: FrostedPanel(
                  radius: 28,
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                  child: kind == CompanionOverlayKind.media
                      ? _MediaCenter(
                          controller: controller,
                          onClose: onClose,
                          onLaunchPackage: onLaunchPackage,
                        )
                      : _NotificationsPanel(
                          controller: controller,
                          onClose: onClose,
                          onLaunchPackage: onLaunchPackage,
                          onOpenCompanion: onOpenCompanion,
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NotificationsPanel extends StatelessWidget {
  const _NotificationsPanel({
    required this.controller,
    required this.onClose,
    required this.onLaunchPackage,
    required this.onOpenCompanion,
  });

  final DexController controller;
  final VoidCallback onClose;
  final Future<void> Function(String package) onLaunchPackage;
  final Future<void> Function() onOpenCompanion;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller.companion,
      builder: (context, _) {
        final notifications = controller.companion.notifications;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.notifications_rounded, color: Color(0xFF7CC4FF)),
                const SizedBox(width: 10),
                const Text(
                  'Notifications',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Open companion app',
                  onPressed: onOpenCompanion,
                  icon: const Icon(Icons.tune_rounded),
                ),
                IconButton(
                  tooltip: 'Close notifications',
                  onPressed: onClose,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  '${notifications.length} notification(s)',
                  style: const TextStyle(color: Colors.white54),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: notifications.isEmpty
                      ? null
                      : controller.clearNotifications,
                  icon: const Icon(Icons.clear_all_rounded),
                  label: const Text('Clear'),
                ),
              ],
            ),
            const Divider(color: Colors.white12, height: 22),
            Expanded(
              child: notifications.isEmpty
                  ? const Center(
                      child: Text(
                        'No notifications from the device.',
                        style: TextStyle(color: Colors.white38),
                      ),
                    )
                  : ListView.separated(
                      itemCount: notifications.length,
                      separatorBuilder: (_, _) =>
                          const Divider(color: Colors.white12, height: 1),
                      itemBuilder: (context, index) {
                        final notification = notifications[index];
                        final bodyText = notification.bigText.isNotEmpty
                            ? notification.bigText
                            : notification.text;
                        return Material(
                          type: MaterialType.transparency,
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: CircleAvatar(
                              backgroundColor: iconFor(notification.packageName).color,
                              child: Icon(
                                notification.isOngoing
                                    ? Icons.sync_rounded
                                    : iconFor(notification.packageName).icon,
                                color: iconFor(notification.packageName).foreground,
                                size: 19,
                              ),
                            ),
                            title: Row(
                              children: [
                                if (notification.isOngoing) ...[
                                  Tooltip(
                                    message: 'Ongoing (music, navigation, downloads…)',
                                    child: const Icon(Icons.sync_rounded, size: 13, color: Color(0xFF7CC4FF)),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Expanded(
                                  child: Text(
                                    notification.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                Text(
                                  _formatTime(notification.postedAt),
                                  style: const TextStyle(
                                    color: Colors.white38,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                            subtitle: Text(
                              bodyText.isEmpty
                                  ? (notification.appLabel.isNotEmpty
                                      ? notification.appLabel
                                      : friendlyLabel(notification.packageName))
                                  : bodyText,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white70),
                            ),
                            trailing: Wrap(
                              spacing: 2,
                              children: [
                                if (notification.replyable)
                                  IconButton(
                                    tooltip: 'Reply',
                                    icon: const Icon(Icons.reply_rounded, size: 18, color: Color(0xFF7CC4FF)),
                                    onPressed: () => _ReplySheet.show(context, notification, controller),
                                  ),
                                IconButton(
                                  tooltip:
                                      'Open ${friendlyLabel(notification.packageName)}',
                                  icon: const Icon(
                                    Icons.open_in_new_rounded,
                                    size: 18,
                                  ),
                                  onPressed: () =>
                                      onLaunchPackage(notification.packageName),
                                ),
                                IconButton(
                                  tooltip: 'Dismiss',
                                  icon: const Icon(Icons.close_rounded, size: 18),
                                  onPressed: () => controller.dismissNotification(
                                    notification.dedupeKey,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }

  static String _formatTime(int epochMs) {
    final time = DateTime.fromMillisecondsSinceEpoch(epochMs);
    return '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
  }
}

class _ReplySheet extends StatefulWidget {
  const _ReplySheet({required this.notification, required this.controller});

  final DeviceNotification notification;
  final DexController controller;

  static void show(BuildContext context, DeviceNotification notification, DexController controller) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => _ReplySheet(notification: notification, controller: controller),
    );
  }

  @override
  State<_ReplySheet> createState() => _ReplySheetState();
}

class _ReplySheetState extends State<_ReplySheet> {
  final _text = TextEditingController();
  bool _sending = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_text.text.trim().isEmpty) return;
    setState(() => _sending = true);
    await widget.controller.replyToNotification(widget.notification.key.isEmpty ? widget.notification.dedupeKey : widget.notification.key, _text.text);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.notification.appLabel.isNotEmpty
        ? widget.notification.appLabel
        : friendlyLabel(widget.notification.packageName);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: FrostedPanel(
        radius: 20,
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Reply to $app', style: const TextStyle(color: Colors.white70, fontSize: 12)),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _text,
                      autofocus: true,
                      minLines: 1,
                      maxLines: 4,
                      onSubmitted: (_) => _send(),
                      style: const TextStyle(color: Colors.white),
                      decoration: const InputDecoration(
                        hintText: 'Message',
                        hintStyle: TextStyle(color: Colors.white38),
                        border: InputBorder.none,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Send',
                    onPressed: _sending ? null : _send,
                    icon: const Icon(Icons.send_rounded, color: Color(0xFF7CC4FF)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MediaCenter extends StatefulWidget {
  const _MediaCenter({
    required this.controller,
    required this.onClose,
    required this.onLaunchPackage,
  });

  final DexController controller;
  final VoidCallback onClose;
  final Future<void> Function(String package) onLaunchPackage;

  @override
  State<_MediaCenter> createState() => _MediaCenterState();
}

class _MediaCenterState extends State<_MediaCenter> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // 1 Hz repaint so interpolated positions animate between the
    // companion's 5 s reports.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller.companion,
      builder: (context, _) {
        final sessions = widget.controller.companion.mediaSessions;
        final primary = widget.controller.companion.primaryMediaSession;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.graphic_eq_rounded, color: Color(0xFF7CC4FF)),
                const SizedBox(width: 10),
                const Text(
                  'Media',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Close media center',
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (primary == null)
              Expanded(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: const [
                      Icon(
                        Icons.music_off_rounded,
                        color: Colors.white24,
                        size: 52,
                      ),
                      SizedBox(height: 12),
                      Text(
                        'No active media session.',
                        style: TextStyle(color: Colors.white54, fontSize: 16),
                      ),
                    ],
                  ),
                ),
              )
            else ...[
              Expanded(
                child: ListView(
                  children: [
                    for (final session in sessions)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: _MediaSessionCard(
                          session: session,
                          onPlayPause: () => widget.controller.mediaCommand(
                            'media.playpause',
                            packageName: session.packageName,
                          ),
                          onPrevious: () => widget.controller.mediaCommand(
                            'media.prev',
                            packageName: session.packageName,
                          ),
                          onNext: () => widget.controller.mediaCommand(
                            'media.next',
                            packageName: session.packageName,
                          ),
                          onOpen: () => widget.onLaunchPackage(session.packageName),
                        ),
                      ),
                    const Divider(color: Colors.white12, height: 26),
                    _VolumePanel(controller: widget.controller),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _MediaSessionCard extends StatelessWidget {
  const _MediaSessionCard({
    required this.session,
    required this.onPlayPause,
    required this.onPrevious,
    required this.onNext,
    required this.onOpen,
  });

  final MediaSessionState session;
  final VoidCallback onPlayPause;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final artworkBytes = session.artworkBytes;
    final position = session.estimatedPositionMs;
    final progress = session.durationMs <= 0
        ? 0.0
        : (position / session.durationMs).clamp(0.0, 1.0);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.075),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _Artwork(bytes: artworkBytes, label: session.label),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  session.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    height: 1.15,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  session.artist.isEmpty
                      ? friendlyLabel(session.packageName)
                      : session.artist,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white60),
                ),
                if (session.album.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    session.album,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white38),
                  ),
                ],
                const SizedBox(height: 10),
                LinearProgressIndicator(
                  value: progress.toDouble(),
                  minHeight: 3,
                  backgroundColor: Colors.white12,
                  color: const Color(0xFF7CC4FF),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Text(
                      _formatDuration(position),
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 10,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      _formatDuration(session.durationMs),
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    IconButton(
                      tooltip: 'Open ${friendlyLabel(session.packageName)}',
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      onPressed: onOpen,
                    ),
                    IconButton(
                      tooltip: 'Previous',
                      icon: const Icon(Icons.skip_previous_rounded),
                      onPressed: onPrevious,
                    ),
                    IconButton(
                      tooltip: session.playing ? 'Pause' : 'Play',
                      iconSize: 32,
                      icon: Icon(
                        session.playing
                            ? Icons.pause_circle_filled_rounded
                            : Icons.play_circle_filled_rounded,
                      ),
                      onPressed: onPlayPause,
                    ),
                    IconButton(
                      tooltip: 'Next',
                      icon: const Icon(Icons.skip_next_rounded),
                      onPressed: onNext,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _formatDuration(int milliseconds) {
    if (milliseconds <= 0) return '0:00';
    final totalSeconds = Duration(milliseconds: milliseconds).inSeconds;
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}

class _Artwork extends StatelessWidget {
  const _Artwork({required this.bytes, required this.label});

  final Uint8List? bytes;
  final String label;

  @override
  Widget build(BuildContext context) {
    if (bytes != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image.memory(
          bytes!,
          width: 132,
          height: 132,
          fit: BoxFit.cover,
          gaplessPlayback: true,
        ),
      );
    }
    return Container(
      width: 132,
      height: 132,
      decoration: BoxDecoration(
        color: const Color(0xFF172433),
        borderRadius: BorderRadius.circular(12),
      ),
      alignment: Alignment.center,
      child: const Icon(
        Icons.album_rounded,
        size: 58,
        color: Color(0xFF7CC4FF),
      ),
    );
  }
}

class _VolumePanel extends StatelessWidget {
  const _VolumePanel({required this.controller});

  final DexController controller;

  @override
  Widget build(BuildContext context) {
    final volume = controller.companion.volumes['music'];
    final current = volume?.current ?? -1;
    final max = volume?.max ?? 0;
    final ready = current >= 0 && max > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(
              Icons.volume_up_rounded,
              color: Colors.white54,
              size: 20,
            ),
            const SizedBox(width: 8),
            const Text(
              'Media volume',
              style: TextStyle(
                color: Colors.white70,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            Text(
              ready ? '$current / $max' : 'Unavailable',
              style: const TextStyle(color: Colors.white38),
            ),
          ],
        ),
        Slider(
          value: ready
              ? current.toDouble().clamp(0, max.toDouble()).toDouble()
              : 0.0,
          min: 0,
          max: ready ? max.toDouble() : 15.0,
          onChanged: ready
              ? (value) => controller.setMusicVolume(value.round())
              : null,
        ),
      ],
    );
  }
}
