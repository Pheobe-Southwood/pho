import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 持久化的本地目录配置与移动台账。
///
/// 台账按 tree URI 分组：不同目标目录互不影响，切换目录后不会误跳过文件。
class LocalDirectoryConfig {
  const LocalDirectoryConfig({required this.uri, required this.name});

  final String uri;
  final String name;
}

class LocalDirectoryStore {
  static const String uriKey = 'local_tree_uri';
  static const String nameKey = 'local_tree_name';
  static const String movedIdsKey = 'local_moved_ids';

  static Future<LocalDirectoryConfig?> loadConfig() async {
    final prefs = await SharedPreferences.getInstance();
    final uri = prefs.getString(uriKey);
    if (uri == null || uri.isEmpty) {
      return null;
    }
    return LocalDirectoryConfig(
      uri: uri,
      name: prefs.getString(nameKey) ?? '本地目录',
    );
  }

  static Future<void> saveConfig(LocalDirectoryConfig config) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(uriKey, config.uri);
    await prefs.setString(nameKey, config.name);
  }

  static Future<List<String>> loadMovedIds(String? treeUri) async {
    if (treeUri == null || treeUri.isEmpty) {
      return [];
    }
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(movedIdsKey);
    if (raw == null || raw.isEmpty) {
      return [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return [];
      }
      final ids = decoded[treeUri];
      if (ids is! List) {
        return [];
      }
      return ids.whereType<String>().toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> markMoved(String treeUri, String assetId) async {
    if (treeUri.isEmpty || assetId.isEmpty) {
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    final Map<String, dynamic> all = _decodeMap(prefs.getString(movedIdsKey));
    final current = all[treeUri];
    final List<String> ids = current is List
        ? current.whereType<String>().toList()
        : <String>[];
    if (!ids.contains(assetId)) {
      ids.add(assetId);
    }
    all[treeUri] = ids;
    await prefs.setString(movedIdsKey, jsonEncode(all));
  }

  static Future<void> clearMovedIds(String treeUri) async {
    final prefs = await SharedPreferences.getInstance();
    final Map<String, dynamic> all = _decodeMap(prefs.getString(movedIdsKey));
    all.remove(treeUri);
    await prefs.setString(movedIdsKey, jsonEncode(all));
  }

  static Map<String, dynamic> _decodeMap(String? raw) {
    if (raw == null || raw.isEmpty) {
      return <String, dynamic>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // 损坏时从空台账开始，避免整个页面无法使用。
    }
    return <String, dynamic>{};
  }
}
