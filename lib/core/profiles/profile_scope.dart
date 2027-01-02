import 'dart:convert';

import '../hive/hive_key.dart';

const String kDefaultProfileId = 'default';
const String kGuestProfileId = '__device_guest__';

String profileScopePrefix(String profileId) =>
    'p:${hiveKey(profileId, maxBytes: 96)}::';

// The active profile's prefix, kept because every library lookup builds a key:
// one unread count asks for thousands of them.
String? _lastProfileId;
String _lastPrefix = '';
int _lastMaxBytes = 255;

String profileScopedKey(String profileId, String legacyKey) {
  if (profileId == kDefaultProfileId) return legacyKey;
  if (profileId != _lastProfileId) {
    _lastPrefix = profileScopePrefix(profileId);
    _lastMaxBytes = 255 - utf8.encode(_lastPrefix).length;
    _lastProfileId = profileId;
  }
  return '$_lastPrefix${hiveKey(legacyKey, maxBytes: _lastMaxBytes)}';
}

bool profileOwnsKey(Object? key, String profileId) {
  if (key is! String) return false;
  if (profileId == kDefaultProfileId) return !key.startsWith('p:');
  return key.startsWith(profileScopePrefix(profileId));
}
