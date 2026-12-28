import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;
import 'package:uuid/uuid.dart';

import '../domain/home_thing.dart';
import '../domain/household_task.dart';
import '../domain/notification_preferences.dart';
import '../domain/routine_item.dart';
import '../domain/supply_item.dart';
import 'homi_cloud_actions.dart';

@pragma('vm:entry-point')
Future<void> homiFirebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
}

class HomiNotificationService extends ChangeNotifier {
  HomiNotificationService({required this.firebaseReady})
      : _cloudActions = HomiCloudActions(firebaseReady: firebaseReady);

  static const _preferencesKey = 'homi.notifications.preferences';
  static const _deviceIdKey = 'homi.notifications.deviceId';
  static const _osPermissionCacheKey =
      'homi.notifications.osPermissionGranted';
  static const _scheduledIdsKey = 'homi.notifications.scheduledIds';
  static const _alertedKeysKey = 'homi.notifications.alertedKeys';
  static const _updatesTopic = 'homi_updates';
  static const _serviceTopic = 'homi_service';
  static const _securityTopic = 'homi_security';

  static const _attentionChannel = AndroidNotificationChannel(
    'homi_attention',
    'Household attention',
    description: 'Important supply, expiry and home maintenance reminders.',
    importance: Importance.high,
  );
  static const _taskChannel = AndroidNotificationChannel(
    'homi_tasks',
    'Tasks and routines',
    description: 'Due tasks and recurring household routines.',
    importance: Importance.high,
  );
  static const _peopleChannel = AndroidNotificationChannel(
    'homi_people',
    'People',
    description: 'Trusted-person connections and small check-in messages.',
    importance: Importance.high,
  );
  static const _updatesChannel = AndroidNotificationChannel(
    'homi_updates',
    'Homi updates',
    description: 'Useful product news and feature information from Homi.',
    importance: Importance.defaultImportance,
  );
  static const _serviceChannel = AndroidNotificationChannel(
    'homi_service',
    'Service notices',
    description: 'Important Homi service, maintenance and security notices.',
    importance: Importance.high,
  );

  final bool firebaseReady;
  final HomiCloudActions _cloudActions;
  final FlutterLocalNotificationsPlugin _local =
      FlutterLocalNotificationsPlugin();
  final Uuid _uuid = const Uuid();
  final StreamController<String> _routeController =
      StreamController<String>.broadcast();

  SharedPreferences? _prefs;
  HomiNotificationPreferences _preferences =
      const HomiNotificationPreferences();
  StreamSubscription<RemoteMessage>? _foregroundSubscription;
  StreamSubscription<RemoteMessage>? _openedSubscription;
  StreamSubscription<String>? _tokenSubscription;
  StreamSubscription<User?>? _authSubscription;
  String? _deviceId;
  String? _pendingRoute;
  bool _initialized = false;
  bool _localStateReady = false;
  bool _osPermissionGranted = false;
  bool _pushRegistrationReady = false;
  bool _pushRegistrationInFlight = false;
  String? _pushRegistrationError;
  Future<void> _preferenceSyncTail = Future<void>.value();

  HomiNotificationPreferences get preferences => _preferences;
  bool get localStateReady => _localStateReady;
  bool get osPermissionGranted => _osPermissionGranted;
  bool get pushRegistrationReady => _pushRegistrationReady;
  bool get pushRegistrationInFlight => _pushRegistrationInFlight;
  String? get pushRegistrationError => _pushRegistrationError;
  bool get initialized => _initialized;
  Stream<String> get routes => _routeController.stream;

  Future<void> initialize() async {
    if (_initialized) return;
    _prefs = await SharedPreferences.getInstance();
    _deviceId = _prefs?.getString(_deviceIdKey);
    if (_deviceId == null || _deviceId!.isEmpty) {
      _deviceId = _uuid.v4();
      await _prefs?.setString(_deviceIdKey, _deviceId!);
    }

    final rawPreferences = _prefs?.getString(_preferencesKey);
    if (rawPreferences != null && rawPreferences.isNotEmpty) {
      try {
        _preferences = HomiNotificationPreferences.decode(rawPreferences);
      } catch (_) {
        _preferences = const HomiNotificationPreferences();
      }
    }

    // Hydrate the last-known Android permission alongside the user's local
    // Homi preferences before any slower plugin/FCM setup. The live Android
    // value is reconciled below, but the UI must never flash a false "off"
    // state while startup work is still running.
    _osPermissionGranted =
        _prefs?.getBool(_osPermissionCacheKey) ?? false;
    _localStateReady = true;
    notifyListeners();

    tz_data.initializeTimeZones();
    try {
      final timezone = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(timezone.identifier));
    } catch (_) {
      // UTC remains a safe fallback and the next app launch retries the lookup.
    }

    // Create Android channels before local-notification initialisation.
    // Release resource shrinking can otherwise make an icon initialisation
    // failure prevent every Homi channel from being registered, which causes
    // FCM to fall back to Android's generic Miscellaneous channel.
    await _createAndroidChannels();

    await _local.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('homi_notification'),
      ),
      onDidReceiveNotificationResponse: (response) {
        final payload = response.payload;
        if (payload == null || payload.isEmpty) return;
        _emitRoute(_actionRoute(payload, response.actionId));
      },
    );

    final localLaunch = await _local.getNotificationAppLaunchDetails();
    final localPayload = localLaunch?.notificationResponse?.payload;
    if (localLaunch?.didNotificationLaunchApp == true &&
        localPayload != null &&
        localPayload.isNotEmpty) {
      _pendingRoute = _actionRoute(localPayload, localLaunch?.notificationResponse?.actionId);
    }

    // Reconcile once more after plugin initialisation so channel creation is
    // idempotent across upgrades and OEM-specific notification state changes.
    await _createAndroidChannels();

    if (firebaseReady) {
      final settings =
          await FirebaseMessaging.instance.getNotificationSettings();
      _osPermissionGranted =
          settings.authorizationStatus == AuthorizationStatus.authorized ||
              settings.authorizationStatus == AuthorizationStatus.provisional;
      await _prefs?.setBool(
        _osPermissionCacheKey,
        _osPermissionGranted,
      );

      _foregroundSubscription = FirebaseMessaging.onMessage.listen(
        _handleForegroundMessage,
      );
      _openedSubscription = FirebaseMessaging.onMessageOpenedApp.listen(
        (message) => _routeFromMessage(message),
      );
      _tokenSubscription = FirebaseMessaging.instance.onTokenRefresh.listen(
        (_) async {
          await _syncDeveloperTopics();
          await refreshDeviceRegistration();
        },
      );
      _authSubscription = FirebaseAuth.instance.authStateChanges().listen((user) {
        if (user != null) unawaited(refreshDeviceRegistration());
      });

      final initial = await FirebaseMessaging.instance.getInitialMessage();
      if (initial != null) _routeFromMessage(initial, holdIfNeeded: true);
      await _syncDeveloperTopics();
      await refreshDeviceRegistration();
    }

    _initialized = true;
    notifyListeners();
  }

  Future<void> _createAndroidChannels() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final android = _local.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (android == null) {
      throw StateError('Android local notification support is unavailable.');
    }
    await android.createNotificationChannel(_attentionChannel);
    await android.createNotificationChannel(_taskChannel);
    await android.createNotificationChannel(_peopleChannel);
    await android.createNotificationChannel(_updatesChannel);
    await android.createNotificationChannel(_serviceChannel);
  }

  Future<void> refreshPermissionState({bool register = true}) async {
    if (!firebaseReady) return;
    final settings = await FirebaseMessaging.instance.getNotificationSettings();
    final granted =
        settings.authorizationStatus == AuthorizationStatus.authorized ||
            settings.authorizationStatus == AuthorizationStatus.provisional;
    final changed = _osPermissionGranted != granted;
    _osPermissionGranted = granted;
    await _prefs?.setBool(_osPermissionCacheKey, granted);
    if (!granted) {
      _setPushRegistrationState(
        ready: false,
        error: 'Android notification permission is not enabled.',
      );
    } else if (register && _preferences.enabled) {
      await refreshDeviceRegistration();
    }
    if (changed) notifyListeners();
  }

  Future<bool> requestPermissionAndEnable() async {
    if (!firebaseReady) return false;

    final settings = await FirebaseMessaging.instance.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );
    _osPermissionGranted =
        settings.authorizationStatus == AuthorizationStatus.authorized ||
            settings.authorizationStatus == AuthorizationStatus.provisional;
    await _prefs?.setBool(
      _osPermissionCacheKey,
      _osPermissionGranted,
    );
    if (_osPermissionGranted) {
      _preferences = _preferences.copyWith(enabled: true);
      notifyListeners();
      await _savePreferences();
      await _syncDeveloperTopics();
      await refreshDeviceRegistration();
    } else {
      _setPushRegistrationState(
        ready: false,
        error: 'Android notification permission is not enabled.',
      );
      notifyListeners();
    }
    return _osPermissionGranted;
  }

  Future<void> setEnabled(bool value) async {
    if (value && !_osPermissionGranted) {
      await requestPermissionAndEnable();
      return;
    }
    _preferences = _preferences.copyWith(enabled: value);
    notifyListeners();
    await _savePreferences();
    _queuePreferenceSync();
  }

  Future<void> updatePreferences(HomiNotificationPreferences value) async {
    _preferences = value;
    notifyListeners();
    await _savePreferences();
    _queuePreferenceSync();
  }

  Future<void> _savePreferences() async {
    await _prefs?.setString(_preferencesKey, _preferences.encode());
  }

  void _queuePreferenceSync() {
    _preferenceSyncTail = _preferenceSyncTail.then(
      (_) => _syncPreferenceStateBestEffort(),
    );
  }

  Future<void> _syncPreferenceStateBestEffort() async {
    await _syncDeveloperTopics();

    if (_preferences.enabled && _osPermissionGranted) {
      try {
        await refreshDeviceRegistration();
      } catch (error) {
        if (kDebugMode) {
          debugPrint('Homi notification registration deferred: $error');
        }
      }
      return;
    }

    try {
      await removeDevicePushRegistration();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Homi notification removal deferred: $error');
      }
    }

    try {
      await _cancelScheduledNotifications();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Homi notification cancellation deferred: $error');
      }
    }
  }

  Future<void> _syncDeveloperTopics() async {
    if (!firebaseReady) return;
    final messaging = FirebaseMessaging.instance;
    final allow = _preferences.enabled && _osPermissionGranted;
    try {
      if (allow && _preferences.homiUpdates) {
        await messaging.subscribeToTopic(_updatesTopic);
      } else {
        await messaging.unsubscribeFromTopic(_updatesTopic);
      }

      if (allow && _preferences.serviceNotices) {
        await messaging.subscribeToTopic(_serviceTopic);
        await messaging.subscribeToTopic(_securityTopic);
      } else {
        await messaging.unsubscribeFromTopic(_serviceTopic);
        await messaging.unsubscribeFromTopic(_securityTopic);
      }
    } catch (_) {
      // Topic sync retries on the next token refresh, settings save or launch.
    }
  }

  Future<void> _registerPushToken(
    String deviceId,
    String pushToken,
  ) async {
    await _cloudActions.call('registerNotificationDevice', <String, dynamic>{
      'deviceId': deviceId,
      'pushToken': pushToken,
      'platform': defaultTargetPlatform.name,
      'householdAttention': _preferences.householdAttention,
      'tasksAndRoutines': _preferences.tasksAndRoutines,
      'peopleNotifications': _preferences.people,
      'homiUpdates': _preferences.homiUpdates,
      'serviceNotices': _preferences.serviceNotices,
    });
  }

  Future<bool> refreshDeviceRegistration() async {
    if (!firebaseReady || !_preferences.enabled || !_osPermissionGranted) {
      _setPushRegistrationState(ready: false);
      return false;
    }
    if (_pushRegistrationInFlight) return _pushRegistrationReady;

    final user = FirebaseAuth.instance.currentUser;
    final deviceId = _deviceId;
    if (user == null || deviceId == null) {
      _setPushRegistrationState(ready: false);
      return false;
    }

    _pushRegistrationInFlight = true;
    _pushRegistrationError = null;
    notifyListeners();

    try {
      final messaging = FirebaseMessaging.instance;
      final token = await messaging.getToken();
      if (token == null || token.isEmpty) {
        _setPushRegistrationState(
          ready: false,
          error: 'Google notification delivery is not ready on this device yet.',
        );
        return false;
      }

      try {
        await _registerPushToken(deviceId, token);
      } on HomiCloudActionException catch (error) {
        final staleToken = error.code == 'failed-precondition' &&
            error.message.contains('notification identity');
        if (!staleToken) rethrow;

        // FCM has explicitly rejected the stored installation token. Ask the
        // client SDK for a fresh identity once, then register that replacement.
        // This is bounded to one recovery attempt and never loops.
        await messaging.deleteToken();
        final replacementToken = await messaging.getToken();
        if (replacementToken == null || replacementToken.isEmpty) {
          rethrow;
        }
        await _registerPushToken(deviceId, replacementToken);
      }

      _setPushRegistrationState(ready: true);
      return true;
    } on HomiCloudActionException catch (error) {
      _setPushRegistrationState(
        ready: false,
        error: error.message,
      );
      if (kDebugMode) {
        debugPrint('Homi push registration deferred: ${error.code}');
      }
      return false;
    } catch (error) {
      _setPushRegistrationState(
        ready: false,
        error: 'Homi could not register this device for push notifications.',
      );
      if (kDebugMode) {
        debugPrint('Homi push registration deferred: $error');
      }
      return false;
    } finally {
      if (_pushRegistrationInFlight) {
        _pushRegistrationInFlight = false;
        notifyListeners();
      }
    }
  }

  void _setPushRegistrationState({
    required bool ready,
    String? error,
  }) {
    final changed = _pushRegistrationReady != ready ||
        _pushRegistrationError != error;
    _pushRegistrationReady = ready;
    _pushRegistrationError = error;
    if (changed) notifyListeners();
  }

  Future<void> removeDevicePushRegistration() async {
    _setPushRegistrationState(ready: false);
    if (!firebaseReady) return;
    final user = FirebaseAuth.instance.currentUser;
    final deviceId = _deviceId;
    if (user == null || deviceId == null) return;
    await _cloudActions.call('removeNotificationDevice', <String, dynamic>{
      'deviceId': deviceId,
    });
  }

  String _actionRoute(String payload, String? action) =>
      payload.startsWith('opportunity/') ? '$payload/${action ?? 'view'}' : payload;

  Future<void> clearOpportunity() async {
    if (_initialized) await _local.cancel(id: _notificationId('opportunity'));
  }

  Future<void> showOpportunity({required bool shopping, required String token}) async {
    if (!_initialized || !_preferences.allowsCategory('nearby') || !_osPermissionGranted) return;
    await _local.show(
      id: _notificationId('opportunity'),
      title: 'Homi reminder',
      body: 'Something nearby needs attention. Check when safe.',
      notificationDetails: NotificationDetails(android: AndroidNotificationDetails(
        _attentionChannel.id, _attentionChannel.name,
        icon: 'homi_notification', visibility: NotificationVisibility.private,
        actions: [
          if (shopping) const AndroidNotificationAction('claim', "I'll get it", showsUserInterface: true),
          const AndroidNotificationAction('later', 'Later', showsUserInterface: true),
          const AndroidNotificationAction('today', 'Not today', showsUserInterface: true),
        ],
      )),
      payload: 'opportunity/$token',
    );
  }

  Future<void> reconcileLocalSchedules({
    List<DateTime> reminders = const [],
    required List<HouseholdTask> tasks,
    required List<RoutineItem> routines,
    required List<SupplyItem> supplies,
    required List<HomeThing> homeThings,
  }) async {
    if (!_initialized) return;
    await _cancelScheduledNotifications();
    if (!_preferences.allowsCategory('nearby') || !_osPermissionGranted) {
      await clearOpportunity();
    }
    if (!_preferences.enabled || !_osPermissionGranted) return;
    final now = DateTime.now();
    final scheduledIds = <int>[];
    final plans = <_LocalNotificationPlan>[];
    for (final date in reminders.toSet().where((date) =>
        _preferences.allowsCategory('calendar') && date.isAfter(now))) {
      plans.add(_LocalNotificationPlan(
        key: 'calendar:${date.toIso8601String()}',
        when: date,
        title: 'Homi reminder',
        body: 'Open your calendar to see what is due.',
        route: 'calendar',
        channel: _taskChannel,
      ));
    }

    if (_preferences.tasksAndRoutines) {
      for (final task in tasks) {
        final due = task.dueAt;
        if (task.completed || due == null || !due.isAfter(now)) continue;
        plans.add(
          _LocalNotificationPlan(
            key: 'task:${task.id}:${due.toIso8601String()}',
            when: due,
            title: 'Task due',
            body: task.assigneeName == null
                ? task.title
                : '${task.title} · ${task.assigneeName}',
            channel: _taskChannel,
            route: 'tasks',
          ),
        );
      }
      for (final routine in routines) {
        final due = routine.nextDueAt;
        if (due == null || !due.isAfter(now)) continue;
        plans.add(
          _LocalNotificationPlan(
            key: 'routine:${routine.id}:${due.toIso8601String()}',
            when: due,
            title: 'Routine due',
            body: routine.title,
            channel: _taskChannel,
            route: 'routines',
          ),
        );
      }
    }

    if (_preferences.householdAttention) {
      for (final supply in supplies) {
        final expiry = supply.expiryDate;
        if (expiry == null) continue;
        final expiryMorning = DateTime(expiry.year, expiry.month, expiry.day, 9);
        final warning = expiryMorning.subtract(const Duration(days: 3));
        if (warning.isAfter(now)) {
          plans.add(
            _LocalNotificationPlan(
              key:
                  'supply-expiry-warning:${supply.id}:${expiry.toIso8601String()}',
              when: warning,
              title: '${supply.name} expires soon',
              body: 'Use it soon or update the supply if your stock changed.',
              channel: _attentionChannel,
              route: 'supplies',
            ),
          );
        }
        if (expiryMorning.isAfter(now)) {
          plans.add(
            _LocalNotificationPlan(
              key: 'supply-expiry:${supply.id}:${expiry.toIso8601String()}',
              when: expiryMorning,
              title: '${supply.name} reaches its expiry date today',
              body:
                  'Open Supplies to check whether it still belongs in your stock.',
              channel: _attentionChannel,
              route: 'supplies',
            ),
          );
        }
      }

      for (final thing in homeThings) {
        final serviceDate = thing.nextServiceDate;
        if (serviceDate == null) continue;
        final dueMorning = DateTime(
          serviceDate.year,
          serviceDate.month,
          serviceDate.day,
          9,
        );
        final warning = dueMorning.subtract(const Duration(days: 7));
        if (warning.isAfter(now)) {
          plans.add(
            _LocalNotificationPlan(
              key:
                  'maintenance-warning:${thing.id}:${serviceDate.toIso8601String()}',
              when: warning,
              title: '${thing.name} needs attention soon',
              body: 'Its saved service date is one week away.',
              channel: _attentionChannel,
              route: 'home',
            ),
          );
        }
        if (dueMorning.isAfter(now)) {
          plans.add(
            _LocalNotificationPlan(
              key:
                  'maintenance-due:${thing.id}:${serviceDate.toIso8601String()}',
              when: dueMorning,
              title: '${thing.name} service is due',
              body: 'Open Home to review the saved maintenance details.',
              channel: _attentionChannel,
              route: 'home',
            ),
          );
        }
      }

      await _showNewHouseholdAttention(supplies, homeThings, now);
    }

    plans.sort((a, b) => a.when.compareTo(b.when));
    for (final plan in plans.take(60)) {
      final id = _notificationId(plan.key);
      final scheduled = tz.TZDateTime.from(plan.when, tz.local);
      await _local.zonedSchedule(
        id: id,
        title: plan.title,
        body: plan.body,
        scheduledDate: scheduled,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            plan.channel.id,
            plan.channel.name,
            channelDescription: plan.channel.description,
            icon: 'homi_notification',
            importance: plan.channel.importance,
            priority: plan.channel.importance == Importance.high
                ? Priority.high
                : Priority.defaultPriority,
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: plan.route,
      );
      scheduledIds.add(id);
    }
    await _prefs?.setStringList(
      _scheduledIdsKey,
      scheduledIds.map((value) => '$value').toList(growable: false),
    );
  }

  Future<void> _showNewHouseholdAttention(
    List<SupplyItem> supplies,
    List<HomeThing> homeThings,
    DateTime now,
  ) async {
    final alreadyAlerted =
        (_prefs?.getStringList(_alertedKeysKey) ?? const <String>[]).toSet();
    final activeKeys = <String>{};
    final newItems = <_ImmediateAttention>[];

    for (final supply in supplies) {
      final effective = supply.effectiveStatus(now);
      String? key;
      String? label;
      var priority = 99;

      if (effective == SupplyStatus.needToBuy) {
        key = 'supply-buy:${supply.id}';
        label = '${supply.name} needs to be bought';
        priority = 0;
      } else if (supply.isExpired(now)) {
        key =
            'supply-expired:${supply.id}:${supply.expiryDate?.toIso8601String() ?? ''}';
        label = '${supply.name} is past its expiry date';
        priority = 1;
      } else if (effective == SupplyStatus.eatSoon) {
        key =
            'supply-use-soon:${supply.id}:${supply.expiryDate?.toIso8601String() ?? ''}';
        label = '${supply.name} expires soon';
        priority = 2;
      }

      if (key != null && label != null) {
        activeKeys.add(key);
        if (!alreadyAlerted.contains(key)) {
          newItems.add(
            _ImmediateAttention(
              key: key,
              label: label,
              route: 'supplies',
              priority: priority,
            ),
          );
        }
      }
    }

    for (final thing in homeThings) {
      final serviceDate = thing.nextServiceDate;
      if (serviceDate == null) continue;
      String? key;
      String? label;
      var priority = 99;
      if (thing.serviceDue(now)) {
        key = 'home-service-due:${thing.id}:${serviceDate.toIso8601String()}';
        label = '${thing.name} service is due';
        priority = 1;
      } else if (thing.serviceSoon(now)) {
        key = 'home-service-soon:${thing.id}:${serviceDate.toIso8601String()}';
        label = '${thing.name} service is coming up';
        priority = 3;
      }
      if (key != null && label != null) {
        activeKeys.add(key);
        if (!alreadyAlerted.contains(key)) {
          newItems.add(
            _ImmediateAttention(
              key: key,
              label: label,
              route: 'home',
              priority: priority,
            ),
          );
        }
      }
    }

    newItems.sort((a, b) {
      final priority = a.priority.compareTo(b.priority);
      if (priority != 0) return priority;
      return a.label.toLowerCase().compareTo(b.label.toLowerCase());
    });

    if (newItems.isNotEmpty) {
      final visible = newItems.take(3).map((item) => item.label).join(' · ');
      final remaining = newItems.length - 3;
      final onlyRoute = newItems.map((item) => item.route).toSet();
      final route = onlyRoute.length == 1 ? onlyRoute.first : 'overview';
      final notificationKey = newItems.map((item) => item.key).join('|');
      await _local.show(
        id: _notificationId('household-attention:$notificationKey'),
        title: newItems.length == 1
            ? 'Something needs your attention'
            : '${newItems.length} things need your attention',
        body: remaining > 0 ? '$visible · +$remaining more' : visible,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'homi_attention',
            'Household attention',
            channelDescription:
                'Important supply, expiry and home maintenance reminders.',
            icon: 'homi_notification',
            importance: Importance.high,
            priority: Priority.high,
          ),
        ),
        payload: route,
      );
    }

    await _prefs?.setStringList(_alertedKeysKey, activeKeys.toList());
  }

  Future<void> _cancelScheduledNotifications() async {
    final ids = _prefs?.getStringList(_scheduledIdsKey) ?? const <String>[];
    for (final raw in ids) {
      final id = int.tryParse(raw);
      if (id != null) await _local.cancel(id: id);
    }
    await _prefs?.remove(_scheduledIdsKey);
  }

  Future<void> _handleForegroundMessage(RemoteMessage message) async {
    final category = message.data['category'] ?? 'update';
    if (!_preferences.allowsCategory(category)) return;
    final title = message.notification?.title ?? message.data['title'];
    final body = message.notification?.body ?? message.data['body'];
    if ((title == null || title.isEmpty) && (body == null || body.isEmpty)) {
      return;
    }
    final channel = _channelForCategory(category);
    await _local.show(
      id: _notificationId(
        message.messageId ??
            'remote:${DateTime.now().microsecondsSinceEpoch}:${title ?? ''}',
      ),
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          channel.id,
          channel.name,
          channelDescription: channel.description,
          icon: 'homi_notification',
          importance: channel.importance,
          priority: channel.importance == Importance.high
              ? Priority.high
              : Priority.defaultPriority,
        ),
      ),
      payload: message.data['route'] ?? 'overview',
    );
  }

  AndroidNotificationChannel _channelForCategory(String category) {
    return switch (category) {
      'household' || 'supply' || 'maintenance' => _attentionChannel,
      'task' || 'routine' => _taskChannel,
      'people' || 'heart' || 'connection' => _peopleChannel,
      'service' || 'security' => _serviceChannel,
      _ => _updatesChannel,
    };
  }

  void _routeFromMessage(RemoteMessage message, {bool holdIfNeeded = false}) {
    final route = message.data['route'];
    if (route == null || route.isEmpty) return;
    if (holdIfNeeded) {
      _pendingRoute = route;
      return;
    }
    _emitRoute(route);
  }

  void _emitRoute(String route) {
    if (_routeController.hasListener) {
      _routeController.add(route);
    } else {
      _pendingRoute = route;
    }
  }

  String? takePendingRoute() {
    final value = _pendingRoute;
    _pendingRoute = null;
    return value;
  }

  int _notificationId(String value) {
    var hash = 0x811C9DC5;
    for (final unit in utf8.encode(value)) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    return hash == 0 ? 1 : hash;
  }

  Future<void> disposeService() async {
    await _foregroundSubscription?.cancel();
    await _openedSubscription?.cancel();
    await _tokenSubscription?.cancel();
    await _authSubscription?.cancel();
    await _routeController.close();
  }
}

class _LocalNotificationPlan {
  const _LocalNotificationPlan({
    required this.key,
    required this.when,
    required this.title,
    required this.body,
    required this.channel,
    required this.route,
  });

  final String key;
  final DateTime when;
  final String title;
  final String body;
  final AndroidNotificationChannel channel;
  final String route;
}

class _ImmediateAttention {
  const _ImmediateAttention({
    required this.key,
    required this.label,
    required this.route,
    required this.priority,
  });

  final String key;
  final String label;
  final String route;
  final int priority;
}
