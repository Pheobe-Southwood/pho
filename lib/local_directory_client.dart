import 'package:flutter/services.dart';

/// 系统目录选择与写入的平台桥接。
///
/// 选择、测试、写入都由系统目录授权完成，不依赖原始文件系统路径。
class LocalDirectoryInfo {
  const LocalDirectoryInfo({
    required this.uri,
    required this.name,
    required this.isLocalStorage,
  });

  final String uri;
  final String name;

  /// 目录是否位于本机共享存储。仅用于提示，不作为拒绝条件。
  final bool isLocalStorage;
}

class LocalDirectoryWriteResult {
  const LocalDirectoryWriteResult({required this.name, required this.bytes});

  final String name;
  final int bytes;
}

class LocalDirectoryCancelledException implements Exception {
  @override
  String toString() => '目录写入已取消';
}

class LocalDirectoryClient {
  static const MethodChannel _channel = MethodChannel(
    'com.example.img_syncer/LocalDirectory',
  );

  static void Function(String assetId, int transmitted, int total)? onProgress;
  static bool _progressBound = false;

  static void bindProgress() {
    if (_progressBound) {
      return;
    }
    _progressBound = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'moveProgress') {
        return null;
      }
      final args = call.arguments;
      if (args is! Map) {
        return null;
      }
      final assetId = args['assetId'];
      final transmitted = args['transmitted'];
      final total = args['total'];
      if (assetId is String && transmitted is num && total is num) {
        onProgress?.call(assetId, transmitted.toInt(), total.toInt());
      }
      return null;
    });
  }

  /// 当前 Android 是否支持“媒体管理”特殊权限（Android 12+）。
  static Future<bool> supportsMediaManagement() async {
    try {
      return await _channel.invokeMethod<bool>('supportsManageMedia') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 是否已经授予“媒体管理”权限。授予后删除本机照片不再弹系统确认。
  static Future<bool> canManageMedia() async {
    try {
      return await _channel.invokeMethod<bool>('canManageMedia') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 打开系统的“媒体管理应用”授权页面。
  static Future<bool> requestManageMedia() async {
    try {
      return await _channel.invokeMethod<bool>('requestManageMedia') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<LocalDirectoryInfo?> pickDirectory() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'pickDirectory',
      );
      if (result == null) {
        return null;
      }
      final uri = result['uri'] as String?;
      if (uri == null || uri.isEmpty) {
        return null;
      }
      return LocalDirectoryInfo(
        uri: uri,
        name: (result['name'] as String?)?.trim().isNotEmpty == true
            ? result['name'] as String
            : '本地目录',
        isLocalStorage: result['isLocalStorage'] == true,
      );
    } on PlatformException catch (e) {
      if (e.code == 'cancelled') {
        return null;
      }
      rethrow;
    }
  }

  static Future<LocalDirectoryInfo> validateDirectory(String uri) async {
    bindProgress();
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'validateDirectory',
      <String, dynamic>{'uri': uri},
    );
    if (result == null || result['success'] != true) {
      throw Exception(result?['message'] ?? '目录测试失败');
    }
    return LocalDirectoryInfo(
      uri: uri,
      name: (result['name'] as String?)?.trim().isNotEmpty == true
          ? result['name'] as String
          : '本地目录',
      isLocalStorage: result['isLocalStorage'] == true,
    );
  }

  static Future<LocalDirectoryWriteResult> writeFile({
    required String treeUri,
    required String sourcePath,
    required String relativePath,
    required String mimeType,
    required String assetId,
    required int progressOffset,
    required int progressTotal,
  }) async {
    bindProgress();
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'moveFile',
        <String, dynamic>{
          'uri': treeUri,
          'sourcePath': sourcePath,
          'relativePath': relativePath,
          'mimeType': mimeType,
          'assetId': assetId,
          'progressOffset': progressOffset,
          'progressTotal': progressTotal,
        },
      );
      if (result == null || result['success'] != true) {
        throw Exception(result?['message'] ?? '写入目录失败');
      }
      return LocalDirectoryWriteResult(
        name: (result['name'] as String?) ?? relativePath.split('/').last,
        bytes: (result['bytes'] as num?)?.toInt() ?? 0,
      );
    } on PlatformException catch (e) {
      if (e.code == 'cancelled') {
        throw LocalDirectoryCancelledException();
      }
      throw Exception(e.message ?? e.code);
    }
  }

  static Future<void> deleteFile({
    required String treeUri,
    required String relativePath,
  }) async {
    try {
      await _channel.invokeMethod<void>('deleteFile', <String, dynamic>{
        'uri': treeUri,
        'relativePath': relativePath,
      });
    } catch (_) {
      // 回滚失败不应覆盖原始错误。
    }
  }

  static Future<void> cancelMove() async {
    try {
      await _channel.invokeMethod<void>('cancelMove');
    } catch (_) {
      // 取消是尽力而为。
    }
  }

  static Future<void> releaseDirectory(String uri) async {
    try {
      await _channel.invokeMethod<void>('releaseDirectory', <String, dynamic>{
        'uri': uri,
      });
    } catch (_) {
      // 授权可能已失效。
    }
  }
}
