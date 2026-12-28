import 'dart:convert';

/// Per-device Homi notification preferences.
///
/// Homi's useful operational notification categories default on for a fresh
/// install, while Android still controls whether the app may actually display
/// notifications. Product/update announcements remain separately opt-in.
class HomiNotificationPreferences {
  const HomiNotificationPreferences({
    this.enabled = true,
    this.householdAttention = true,
    this.tasksAndRoutines = true,
    this.calendar = true,
    this.nearby = true,
    this.people = true,
    this.homiUpdates = false,
    this.serviceNotices = true,
  });

  final bool enabled;
  final bool householdAttention;
  final bool tasksAndRoutines;
  final bool calendar;
  final bool nearby;
  final bool people;
  final bool homiUpdates;
  final bool serviceNotices;

  HomiNotificationPreferences copyWith({
    bool? enabled,
    bool? householdAttention,
    bool? tasksAndRoutines,
    bool? calendar,
    bool? nearby,
    bool? people,
    bool? homiUpdates,
    bool? serviceNotices,
  }) {
    return HomiNotificationPreferences(
      enabled: enabled ?? this.enabled,
      householdAttention: householdAttention ?? this.householdAttention,
      tasksAndRoutines: tasksAndRoutines ?? this.tasksAndRoutines,
      calendar: calendar ?? this.calendar,
      nearby: nearby ?? this.nearby,
      people: people ?? this.people,
      homiUpdates: homiUpdates ?? this.homiUpdates,
      serviceNotices: serviceNotices ?? this.serviceNotices,
    );
  }

  bool allowsCategory(String category) {
    if (!enabled) return false;
    return switch (category) {
      'household' || 'supply' || 'maintenance' => householdAttention,
      'task' || 'routine' => tasksAndRoutines,
      'calendar' => calendar,
      'nearby' => nearby,
      'people' || 'heart' || 'connection' => people,
      'update' || 'product' => homiUpdates,
      'service' || 'security' => serviceNotices,
      _ => true,
    };
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'householdAttention': householdAttention,
        'tasksAndRoutines': tasksAndRoutines,
        'calendar': calendar,
        'nearby': nearby,
        'people': people,
        'homiUpdates': homiUpdates,
        'serviceNotices': serviceNotices,
      };

  factory HomiNotificationPreferences.fromJson(Map<String, dynamic> json) {
    bool read(String key, bool fallback) {
      final value = json[key];
      return value is bool ? value : fallback;
    }

    return HomiNotificationPreferences(
      enabled: read('enabled', true),
      householdAttention: read('householdAttention', true),
      tasksAndRoutines: read('tasksAndRoutines', true),
      calendar: read('calendar', read('tasksAndRoutines', true)),
      nearby: read('nearby', read('householdAttention', true)),
      people: read('people', true),
      homiUpdates: read('homiUpdates', false),
      serviceNotices: read('serviceNotices', true),
    );
  }

  String encode() => jsonEncode(toJson());

  factory HomiNotificationPreferences.decode(String value) {
    final decoded = jsonDecode(value);
    if (decoded is! Map) {
      throw const FormatException('Notification preferences must be an object.');
    }
    return HomiNotificationPreferences.fromJson(
      Map<String, dynamic>.from(decoded),
    );
  }
}
