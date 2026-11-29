import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 持久化的本地目录配置、搬运模式与已处理台账。
///
/// 台账按 tree URI 分组：不同目标目录互不影响，切换目录后不会误跳过文件。
/// 移动与复制共用台账，表示该资产已经写入当前目标目录。
/// 本地目录搬运方式。
enum LocalTransferMode { move, copy }

class LocalDirectoryConfig {
  const LocalDirectoryConfig({required this.uri, required this.name});

  final String uri;
  final String name;
}

class LocalDirectoryStore {
  static const String uriKey = 'local_tree_uri';
  static const String nameKey = 'local_tree_name';
  static const String movedIdsKey = 'local_moved_ids';
  static const String transferModeKey = 'local_transfer_mode';
  static const String backgroundBatchSizeKey = 'local_background_batch_size';

  static const int defaultBackgroundBatchSize = 20;
  static const int minBackgroundBatchSize = 1;
  static const int maxBackgroundBatchSize = 500;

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

  static LocalTransferMode modeFromValue(String? value) {
    return value == 'move' ? LocalTransferMode.move : LocalTransferMode.copy;
  }

  static Future<LocalTransferMode> loadTransferMode() async {
    final prefs = await SharedPreferences.getInstance();
    return modeFromValue(prefs.getString(transferModeKey));
  }

  static Future<void> saveTransferMode(LocalTransferMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(transferModeKey, mode.name);
  }

  static Future<int> loadBackgroundBatchSize() async {
    final prefs = await SharedPreferences.getInstance();
    return normalizeBackgroundBatchSize(
      prefs.getInt(backgroundBatchSizeKey),
    );
  }

  static Future<void> saveBackgroundBatchSize(int size) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
      backgroundBatchSizeKey,
      normalizeBackgroundBatchSize(size),
    );
  }

  /// 把后台批量大小限制在可用范围，避免异常配置导致一次处理过少或过多。
  static int normalizeBackgroundBatchSize(int? size) {
    final value = size ?? defaultBackgroundBatchSize;
    return value.clamp(minBackgroundBatchSize, maxBackgroundBatchSize).toInt();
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
