import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../domain/household_book.dart';
import '../domain/homi_household.dart';
import 'homi_cloud_actions.dart';
import 'household_service.dart';

/// Only backend-authored snapshots from the currently verified household can
/// be acted on. Unlike private lists, shared claims are never optimistic.
class HouseholdCloud {
  HouseholdCloud(this.uid, this.changed);
  final String uid;
  final void Function() changed;
  final _service = HouseholdService(firebaseReady: true);
  final _actions = HomiCloudActions(firebaseReady: true);
  StreamSubscription<HomiHousehold?>? _home;
  StreamSubscription<List<HomiHouseholdMember>>? _people;
  StreamSubscription<QuerySnapshot<Fields>>? _data;
  HomiHousehold? home;
  bool active = false;
  bool disposed = false;
  List<Entry> entries = [];
  Map<String, String> names = {};
  bool get verified =>
      !disposed &&
      FirebaseAuth.instance.currentUser?.uid == uid &&
      FirebaseAuth.instance.currentUser?.emailVerified == true;
  void start() {
    _home = _service.watchCurrentHousehold().listen(
      _switch,
      onError: (_) => _switch(null),
    );
  }

  void _clear() {
    entries = [];
    active = false;
    if (!disposed) changed();
  }

  void _switch(HomiHousehold? next) {
    if (disposed) return;
    if (!verified || next?.contains(uid) != true) next = null;
    final id = next?.id;
    if (home?.id == id && next != null) {
      home = next;
      changed();
      return;
    }
    home = next;
    names = {};
    unawaited(_data?.cancel());
    unawaited(_people?.cancel());
    _clear();
    if (id == null) return;
    _people = _service
        .watchMembers(id)
        .listen(
          (people) {
            if (!verified || home?.id != id) return;
            names = {
              for (final p in people)
                if (home!.contains(p.uid)) p.uid: p.displayName,
            };
            changed();
          },
          onError: (_) {
            if (home?.id == id) {
              names = {};
              _clear();
            }
          },
        );
    _data = FirebaseFirestore.instance
        .collection('households')
        .doc(id)
        .collection('tools')
        .snapshots(includeMetadataChanges: true)
        .listen(
          (snapshot) {
            if (home?.id != id || !verified) return;
            if (snapshot.metadata.isFromCache ||
                snapshot.metadata.hasPendingWrites) {
              _clear();
              return;
            }
            try {
              entries = snapshot.docs
                  .map((doc) => Entry.fromJson(doc.data(), shared: true))
                  .toList();
              active = true;
              changed();
            } catch (_) {
              _clear();
            }
          },
          onError: (_) {
            if (home?.id == id) _clear();
          },
        );
  }

  Future<void> send(
    String action,
    Entry target, [
    Fields args = const {},
  ]) async {
    await _request(action, target.id, target.revision, args);
  }

  Future<Fields> access(
    String action,
    Section kind,
    String id, [
    Fields extra = const {},
  ]) => _request(action, id, 0, {'kind': kind.name, ...extra});

  Future<Fields> _request(
    String action,
    String id,
    int revision,
    Fields args,
  ) async {
    if (!active || !verified || home == null) {
      throw const FormatException(
        'Reconnect to your household, then try again.',
      );
    }
    final operation = fingerprint([uid, home!.id, action, id, revision, args]);
    final expected = home!.id;
    final result = await _actions.call('changeHouseholdTools', {
      'household': home!.id,
      'action': action,
      'id': id,
      'revision': revision,
      'operation': operation,
      'args': args,
    });
    if (!verified || !active || home?.id != expected) {
      throw const FormatException('Household access changed.');
    }
    return result;
  }

  void dispose() {
    disposed = true;
    unawaited(_home?.cancel());
    unawaited(_people?.cancel());
    unawaited(_data?.cancel());
    entries = [];
    names = {};
  }
}
