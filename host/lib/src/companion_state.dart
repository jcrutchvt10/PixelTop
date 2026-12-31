import 'dart:convert';

import 'package:flutter/foundation.dart';

class DeviceNotification {
  const DeviceNotification({
    required this.id,
    required this.packageName,
    required this.title,
    required this.text,
    required this.postedAt,
    this.key = '',
    this.appLabel = '',
    this.category = '',
    this.bigText = '',
    this.subText = '',
    this.isOngoing = false,
    this.replyable = false,
  });

  final int id;
  final String packageName;
  final String title;
  final String text;
  final int postedAt;

  /// Stable notification key from StatusBarNotification.getKey(): survives
  /// updates and is unique across users/profiles, unlike package:id.
  final String key;
  final String appLabel;
  final String category;
  final String bigText;
  final String subText;
  final bool isOngoing;

  /// The notification carries a free-form RemoteInput action (Messaging-style
  /// reply); the companion has cached its PendingIntent under [key].
  final bool replyable;

  String get dedupeKey => key.isNotEmpty ? key : '$packageName:$id';
}

class MediaSessionState {
  const MediaSessionState({
    required this.packageName,
    this.title = '',
    this.artist = '',
    this.album = '',
    this.positionMs = 0,
    this.durationMs = 0,
    this.playing = false,
    this.speed = 1.0,
    this.receivedAt,
    this.artworkBase64,
  });

  final String packageName;
  final String title;
  final String artist;
  final String album;
  final int positionMs;
  final int durationMs;
  final bool playing;

  /// Playback rate at the time of the report, used to interpolate position.
  final double speed;

  /// Host clock time when this state was received (for interpolation).
  final DateTime? receivedAt;
  final String? artworkBase64;

  String get label => title.isNotEmpty ? title : packageName.split('.').last;

  /// Position interpolated between companion reports (companion sends every
  /// 5 s; without this the progress bar moves in 5 s steps).
  int get estimatedPositionMs {
    final at = receivedAt;
    if (at == null || !playing || speed <= 0) return positionMs;
    final elapsed = DateTime.now().difference(at).inMilliseconds;
    return positionMs + (elapsed * speed).round();
  }

  MediaSessionState copyWith({
    String? packageName,
    String? title,
    String? artist,
    String? album,
    int? positionMs,
    int? durationMs,
    bool? playing,
    double? speed,
    DateTime? receivedAt,
    String? artworkBase64,
  }) {
    return MediaSessionState(
      packageName: packageName ?? this.packageName,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
      playing: playing ?? this.playing,
      speed: speed ?? this.speed,
      receivedAt: receivedAt ?? this.receivedAt,
      artworkBase64: artworkBase64 ?? this.artworkBase64,
    );
  }

  static final _artworkCache = <String, Uint8List>{};
  static const _maxCachedArtworks = 16;

  Uint8List? get artworkBytes {
    final artwork = artworkBase64;
    if (artwork == null || artwork.isEmpty) return null;
    final cached = _artworkCache[artwork];
    if (cached != null) return cached;
    try {
      final decoded = base64Decode(artwork);
      if (_artworkCache.length >= _maxCachedArtworks) {
        _artworkCache.remove(_artworkCache.keys.first);
      }
      _artworkCache[artwork] = decoded;
      return decoded;
    } catch (_) {
      return null;
    }
  }
}

class VolumeStreamState {
  const VolumeStreamState({this.current = -1, this.max = 0, this.available = false});

  final int current;
  final int max;
  final bool available;
}

class CompanionState extends ChangeNotifier {
  static const maxNotifications = 100;

  bool connected = false;
  String deviceModel = '';
  int androidSdk = 0;
  int protocolVersion = 0;
  List<String> capabilities = const [];
  DateTime? lastHello;

  /// True when the connected companion advertised [capability] in its hello
  /// frame. Unknown capabilities are always false (forward-compatible).
  bool supports(String capability) => capabilities.contains(capability);


  int batteryPercentage = -1;
  bool batteryCharging = false;
  int batteryPlugged = 0;
  bool batterySaver = false;
  double batteryTemperatureC = 0;
  double batteryVoltageV = 0;
  int batteryCurrentMa = 0;
  String batteryHealth = '';
  String batteryTechnology = '';
  String batteryPlugType = '';

  bool wifi = false;
  String wifiName = '';
  bool bluetooth = false;
  String bluetoothName = '';
  bool mobileData = false;
  bool airplane = false;
  bool mute = false;
  bool rotationLock = false;
  bool location = false;

  String permissionLevel = 'unknown';
  String permissionMessage = 'Waiting for companion permission report.';
  int permissionTimestamp = 0;
  bool notificationAccess = false;

  /// Whether the companion's NotificationListenerService is currently bound,
  /// reported by the listener itself (null = unknown).
  bool? listenerConnected;

  Map<String, bool> permissions = const {};

  final volumes = <String, VolumeStreamState>{
    'music': const VolumeStreamState(),
    'ring': const VolumeStreamState(),
    'notification': const VolumeStreamState(),
    'alarm': const VolumeStreamState(),
  };

  final notifications = <DeviceNotification>[];
  final mediaSessions = <MediaSessionState>[];

  /// Latest foreground package per Android display id, reported by the
  /// companion (`display.focus` frames, UsageStats-based). Used instead of
  /// scraping `dumpsys activity` when available. Display 0 = the phone.
  final Map<int, String> displayFocus = {};

  bool get hasMediaSessions => mediaSessions.isNotEmpty;
  MediaSessionState? get primaryMediaSession => mediaSessions.isEmpty ? null : mediaSessions.first;
  int get notificationCount => notifications.length;

  void updateFromMessage(Map<String, dynamic> message) {
    switch (_stringValue(message, 'type')) {
      case 'companion.hello':
        _applyHello(message);
        break;
      case 'companion.disconnected':
        connected = false;
        notifyListeners();
        break;
      case 'battery_small':
        _applyBatterySmall(message);
        break;
      case 'battery_update':
        _applyBatteryUpdate(message);
        break;
      case 'volume_update':
        _applyVolumeUpdate(message);
        break;
      case 'companion.permissions':
        _applyPermissions(message);
        break;
      case 'listener.connected':
        listenerConnected = true;
        notifyListeners();
        break;
      case 'listener.disconnected':
        listenerConnected = false;
        notifyListeners();
        break;
      case 'notification':
        _applyNotification(message);
        break;
      case 'media.state':
        _applyMediaState(message);
        break;
      case 'media.remove':
        _applyMediaRemove(message);
        break;
      case 'display.focus':
        final displayId = _intValue(message, 'display_id', -1);
        final pkg = _stringValue(message, 'package');
        if (displayId >= 0 && pkg.isNotEmpty && displayFocus[displayId] != pkg) {
          displayFocus[displayId] = pkg;
          notifyListeners();
        }
        break;
      case 'device.pong':
        break;
      case 'log':
        _applyCompanionLog(message);
        break;
    }
  }

  /// Free-form diagnostic lines from the companion (`log` frames), newest last.
  final companionLogs = <String>[];
  static const maxCompanionLogs = 200;

  void _applyCompanionLog(Map<String, dynamic> message) {
    final level = _stringValue(message, 'level', 'info');
    final text = _stringValue(message, 'message');
    companionLogs.add('[$level] $text');
    if (companionLogs.length > maxCompanionLogs) {
      companionLogs.removeAt(0);
    }
    notifyListeners();
  }

  void setConnected(bool value) {
    if (connected == value) return;
    connected = value;
    if (!value) displayFocus.clear();
    notifyListeners();
  }

  void clearNotifications() {
    if (notifications.isEmpty) return;
    notifications.clear();
    notifyListeners();
  }

  void dismissNotification(String key) {
    notifications.removeWhere((notification) => notification.dedupeKey == key);
    notifyListeners();
  }

  void _applyHello(Map<String, dynamic> message) {
    connected = true;
    lastHello = DateTime.now();
    deviceModel = _stringValue(message, 'device', 'Unknown device');
    androidSdk = _intValue(message, 'android');
    protocolVersion = _intValue(message, 'version');
    final caps = message['capabilities'];
    capabilities = (caps is List ? caps : const <dynamic>[])
        .map((value) => value?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    notifyListeners();
  }

  void _applyBatterySmall(Map<String, dynamic> message) {
    batteryPercentage = _intValue(message, 'percentage', batteryPercentage);
    batteryCharging = _boolValue(message, 'charging', batteryCharging);
    batteryPlugged = _intValue(message, 'plugged', batteryPlugged);
    batterySaver = _boolValue(message, 'battery_saver', batterySaver);
    _applyStates(message['states']);
    notifyListeners();
  }

  void _applyBatteryUpdate(Map<String, dynamic> message) {
    final battery = _mapValue(message['battery']);
    if (battery != null) {
      batteryPercentage = _intValue(battery, 'percentage', batteryPercentage);
      batteryCharging = _boolValue(battery, 'charging', batteryCharging);
      batteryPlugged = _intValue(battery, 'plugged', batteryPlugged);
      batteryVoltageV = _doubleValue(battery, 'voltage', batteryVoltageV);
      batteryTemperatureC = _doubleValue(battery, 'temperature', batteryTemperatureC);
      batteryCurrentMa = _intValue(battery, 'current_ma', batteryCurrentMa);
      batteryHealth = _stringValue(battery, 'health', batteryHealth);
      batteryTechnology = _stringValue(battery, 'technology', batteryTechnology);
      batteryPlugType = _stringValue(battery, 'plug_type', batteryPlugType);
      batterySaver = _boolValue(battery, 'battery_saver', batterySaver);
    }
    _applyStates(message['states']);
    notifyListeners();
  }

  void _applyStates(Object? raw) {
    final states = _mapValue(raw);
    if (states == null) return;
    wifi = _boolValue(states, 'wifi', wifi);
    wifiName = _stringValue(states, 'wifi_name', wifiName);
    bluetooth = _boolValue(states, 'bluetooth', bluetooth);
    bluetoothName = _stringValue(states, 'bluetooth_name', bluetoothName);
    mobileData = _boolValue(states, 'mobile_data', mobileData);
    airplane = _boolValue(states, 'airplane_mode', airplane);
    mute = _boolValue(states, 'mute', mute);
    rotationLock = _boolValue(states, 'rotation_lock', rotationLock);
    location = _boolValue(states, 'location', location);
  }

  void _applyVolumeUpdate(Map<String, dynamic> message) {
    final streams = message['streams'];
    if (streams is! List<dynamic>) return;
    for (final raw in streams) {
      final stream = _mapValue(raw);
      if (stream == null) continue;
      final name = _stringValue(stream, 'stream_name');
      if (!volumes.containsKey(name)) continue;
      volumes[name] = VolumeStreamState(
        current: _intValue(stream, 'current', -1),
        max: _intValue(stream, 'max'),
        available: _boolValue(stream, 'available'),
      );
    }
    notifyListeners();
  }

  void _applyPermissions(Map<String, dynamic> message) {
    permissionLevel = _stringValue(message, 'level', permissionLevel);
    permissionMessage = _stringValue(message, 'message', permissionMessage);
    permissionTimestamp = _intValue(message, 'timestamp');
    final rawData = _mapValue(message['data']);
    if (rawData != null) {
      permissions = rawData.map((key, value) => MapEntry(key, value == true));
      notificationAccess = permissions['BIND_NOTIFICATION_LISTENER_SERVICE'] == true;
    }
    notifyListeners();
  }

  void _applyNotification(Map<String, dynamic> message) {
    final id = _intValue(message, 'id');
    final packageName = _stringValue(message, 'package');
    final key = _stringValue(message, 'key');
    final dedupe = key.isNotEmpty ? key : '$packageName:$id';
    final removed = _boolValue(message, 'removed', _isNull(message['text']) && _isNull(message['title']));
    if (removed) {
      notifications.removeWhere((item) => item.dedupeKey == dedupe);
      notifyListeners();
      return;
    }

    final notification = DeviceNotification(
      id: id,
      packageName: packageName,
      title: _stringValue(message, 'title', packageName),
      text: _stringValue(message, 'text'),
      postedAt: _intValue(message, 'posted_at', DateTime.now().millisecondsSinceEpoch),
      key: key,
      appLabel: _stringValue(message, 'app_label'),
      category: _stringValue(message, 'category'),
      bigText: _stringValue(message, 'big_text'),
      subText: _stringValue(message, 'sub_text'),
      isOngoing: _boolValue(message, 'is_ongoing'),
      replyable: _boolValue(message, 'replyable'),
    );
    notifications.removeWhere((item) => item.dedupeKey == dedupe);
    notifications.insert(0, notification);
    if (notifications.length > maxNotifications) {
      notifications.removeLast();
    }
    notifyListeners();
  }

  void _applyMediaState(Map<String, dynamic> message) {
    final packageName = _stringValue(message, 'package');
    if (packageName.isEmpty) return;
    final existing = mediaSessions.where((session) => session.packageName == packageName).toList();
    final previous = existing.isEmpty ? null : existing.first;
    final next = MediaSessionState(
      packageName: packageName,
      title: _stringValue(message, 'title', previous?.title ?? ''),
      artist: _stringValue(message, 'artist', previous?.artist ?? ''),
      album: _stringValue(message, 'album', previous?.album ?? ''),
      positionMs: _intValue(message, 'position_ms', previous?.positionMs ?? 0),
      durationMs: _intValue(message, 'duration_ms', previous?.durationMs ?? 0),
      playing: _boolValue(message, 'playing', previous?.playing ?? false),
      speed: _doubleValue(message, 'speed', previous?.speed ?? 1.0) == 0 ? 1.0 : _doubleValue(message, 'speed', previous?.speed ?? 1.0),
      receivedAt: DateTime.now(),
      artworkBase64: message.containsKey('artwork_base64') ? message['artwork_base64']?.toString() : previous?.artworkBase64,
    );
    mediaSessions.removeWhere((session) => session.packageName == packageName);
    mediaSessions.insert(0, next);
    notifyListeners();
  }

  void _applyMediaRemove(Map<String, dynamic> message) {
    final packageName = _stringValue(message, 'package');
    mediaSessions.removeWhere((session) => session.packageName == packageName);
    notifyListeners();
  }

  static bool _isNull(Object? value) => value == null || value == 'null';

  static Map<String, dynamic>? _mapValue(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return value.map((key, val) => MapEntry(key.toString(), val));
    return null;
  }

  static String _stringValue(Map<String, dynamic> map, String key, [String fallback = '']) {
    final value = map[key];
    if (value == null || value == 'null') return fallback;
    return value.toString();
  }

  static int _intValue(Map<String, dynamic> map, String key, [int fallback = 0]) {
    final value = map[key];
    if (value is num) return value.round();
    if (value is String) return int.tryParse(value) ?? double.tryParse(value)?.round() ?? fallback;
    return fallback;
  }

  static double _doubleValue(Map<String, dynamic> map, String key, [double fallback = 0]) {
    final value = map[key];
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? fallback;
    return fallback;
  }

  static bool _boolValue(Map<String, dynamic> map, String key, [bool fallback = false]) {
    final value = map[key];
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final normalized = value.toLowerCase();
      return normalized == 'true' || normalized == '1' || normalized == 'yes';
    }
    return fallback;
  }
}
