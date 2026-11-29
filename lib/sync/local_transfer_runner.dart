import 'dart:async';
import 'dart:io';

import 'package:img_syncer/asset.dart';
import 'package:img_syncer/event_bus.dart';
import 'package:img_syncer/local_directory_client.dart';
import 'package:img_syncer/local_directory_store.dart';
import 'package:img_syncer/logger/logger.dart';
import 'package:img_syncer/state_model.dart';
import 'package:img_syncer/util.dart';
import 'package:path/path.dart';
import 'package:photo_manager/photo_manager.dart';

class LocalDirectoryMovePermissionException implements Exception {
  @override
  String toString() => '请先授予“媒体管理”权限，再移动原图 / Grant Media management access first';
}

class LocalTransferCallbacks {
  final void Function(int completed, int total, int failed)? onProgress;
  final void Function(String assetId, String error)? onAssetFailed;

  const LocalTransferCallbacks({this.onProgress, this.onAssetFailed});
}

class LocalTransferResult {
  const LocalTransferResult({
    required this.mode,
    required this.succeeded,
    required this.failed,
    required this.total,
    required this.deleted,
    required this.deletionSkipped,
    required this.stopped,
    required this.failures,
    required this.duration,
  });

  final LocalTransferMode mode;
  final int succeeded;
  final int failed;
  final int total;
  final int deleted;
  final bool deletionSkipped;
  final bool stopped;
  final Map<String, String> failures;
  final Duration duration;
}

/// 一次本地目录搬运。
///
/// 负责“写入目标目录 → 记账”，移动模式还会删除本轮成功写入的本地原图。
/// 复制模式保留原图；两种模式共用按目录隔离的已处理台账。
/// 后台调用可以设置 [deleteOriginals] 为 false，避免在没有系统权限时弹窗失败。
Future<LocalTransferResult> runLocalTransferOnce({
  required String treeUri,
  required List<Asset> assets,
  required Set<String> doneIds,
  required bool Function() shouldStop,
  LocalTransferMode mode = LocalTransferMode.move,
  int? maxItems,
  bool deleteOriginals = true,
  LocalTransferCallbacks? callbacks,
}) async {
  final startTime = DateTime.now();
  if (mode == LocalTransferMode.move && deleteOriginals && Platform.isAndroid) {
    final supported = await LocalDirectoryClient.supportsMediaManagement();
    if (supported && !await LocalDirectoryClient.canManageMedia()) {
      throw LocalDirectoryMovePermissionException();
    }
  }
  final failures = <String, String>{};
  var completed = 0;
  var failed = 0;
  var failedTimes = 0;
  var stopped = false;
  var deletionSkipped = false;
  var deletedCount = 0;
  final transferredIds = <String>{};

  final pending = <Asset>[];
  for (final asset in assets) {
    final id = asset.local?.id;
    if (id == null || doneIds.contains(id)) {
      continue;
    }
    pending.add(asset);
    if (maxItems != null && pending.length >= maxItems) {
      break;
    }
  }
  final total = pending.length;
  callbacks?.onProgress?.call(completed, total, failed);

  LocalDirectoryClient.bindProgress();
  LocalDirectoryClient.onProgress = (assetId, transmitted, totalBytes) {
    if (stateModel.uploadProgress.containsKey(assetId) || transmitted == 0) {
      stateModel.updateUploadProgress(
        assetId,
        transmitted,
        totalBytes <= 0 ? 1 : totalBytes,
      );
    }
  };

  await keepScreenOn(true);
  try {
    for (final asset in pending) {
      if (shouldStop()) {
        stopped = true;
        await LocalDirectoryClient.cancelMove();
        break;
      }
      if (failedTimes > 10) {
        break;
      }
      final id = asset.local!.id;
      var succeeded = false;
      Object? lastError;
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          await _writeAsset(treeUri, asset);
          succeeded = true;
          break;
        } on LocalDirectoryCancelledException catch (e) {
          lastError = e;
          stopped = true;
          break;
        } catch (e) {
          lastError = e;
          if (shouldStop()) {
            stopped = true;
            break;
          }
          if (attempt < 2) {
            await Future<void>.delayed(const Duration(milliseconds: 300));
          }
        }
      }

      if (succeeded) {
        await stateModel.markLocalMoved(treeUri, id);
        doneIds.add(id);
        transferredIds.add(id);
        completed++;
        if (failedTimes > 0) {
          failedTimes--;
        }
      } else {
        failed++;
        completed++;
        failedTimes++;
        final message = lastError?.toString() ?? '写入失败';
        failures[id] = message;
        callbacks?.onAssetFailed?.call(id, message);
        logger.addLog('local transfer failed: $id $message');
      }
      stateModel.clearUploadProgress(id);
      callbacks?.onProgress?.call(completed, total, failed);
      if (stopped) {
        break;
      }
    }
  } finally {
    await keepScreenOn(false);
    LocalDirectoryClient.onProgress = null;
  }

  // 复制模式始终保留原图；移动模式只删除本轮成功写入的资产。
  // 不能遍历整个台账：之前复制或删除被系统跳过的资产也在台账中，
  // 若在这里一并删除，切换模式后可能误删用户原图。
  if (mode == LocalTransferMode.move) {
    if (!deleteOriginals) {
      // 后台任务无法替用户确认系统删除弹窗；没有媒体管理权限时保持原图。
      deletionSkipped = transferredIds.isNotEmpty;
    } else if (stopped) {
      deletionSkipped = transferredIds.isNotEmpty;
    } else if (transferredIds.isNotEmpty) {
      final toDelete = transferredIds.toList();
      try {
        final deleted = await PhotoManager.editor.deleteWithIds(toDelete);
        if (deleted.isEmpty) {
          deletionSkipped = true;
        } else {
          deletedCount = deleted.length;
          assetModel.removeLocalAssetsByIDs(deleted);
          deletionSkipped = deleted.length < toDelete.length;
        }
      } catch (e) {
        deletionSkipped = true;
        logger.addLog('delete local originals failed: $e');
      }
    }
  }

  eventBus.fire(LocalRefreshEvent(refreshUnSync: false));

  return LocalTransferResult(
    mode: mode,
    succeeded: completed - failed,
    failed: failed,
    total: total,
    deleted: deletedCount,
    deletionSkipped: deletionSkipped,
    stopped: stopped,
    failures: failures,
    duration: DateTime.now().difference(startTime),
  );
}

Future<void> _writeAsset(String treeUri, Asset asset) async {
  final entity = asset.local;
  if (entity == null) {
    throw Exception('本地文件不可用');
  }
  final origin = await entity.originFile;
  if (origin == null) {
    throw Exception('无法读取原图文件');
  }

  final name = await _assetName(entity);
  final date = _assetDate(entity);
  final dateDir = _datePath(date);
  final isLive = entity.isLivePhoto;

  File? liveVideo;
  String? liveVideoName;
  if (isLive) {
    liveVideo = await entity.originFileWithSubtype;
    if (liveVideo == null) {
      throw Exception('实况照片视频不可用');
    }
    liveVideoName = await entity.titleAsyncWithSubtype;
    if (liveVideoName.isEmpty) {
      throw Exception('无法获取实况照片视频文件名');
    }
    liveVideoName = _sanitizeFileName(liveVideoName);
  }

  final baseName = basenameWithoutExtension(name);
  final directory = isLive ? '$dateDir/live_$baseName' : dateDir;
  final stillPath = '$directory/$name';
  final stillLength = await origin.length();
  final videoLength = liveVideo == null ? 0 : await liveVideo.length();
  final totalLength = stillLength + videoLength;

  stateModel.updateUploadProgress(
    entity.id,
    0,
    totalLength <= 0 ? 1 : totalLength,
  );

  final mime = await _mimeType(asset, name);
  await LocalDirectoryClient.writeFile(
    treeUri: treeUri,
    sourcePath: origin.path,
    relativePath: stillPath,
    mimeType: mime,
    assetId: entity.id,
    progressOffset: 0,
    progressTotal: totalLength <= 0 ? 1 : totalLength,
  );

  if (isLive && liveVideo != null) {
    try {
      await LocalDirectoryClient.writeFile(
        treeUri: treeUri,
        sourcePath: liveVideo.path,
        relativePath: '$directory/$liveVideoName',
        mimeType: _mimeTypeByPath(liveVideoName!),
        assetId: entity.id,
        progressOffset: stillLength,
        progressTotal: totalLength <= 0 ? 1 : totalLength,
      );
    } catch (e) {
      await LocalDirectoryClient.deleteFile(
        treeUri: treeUri,
        relativePath: stillPath,
      );
      rethrow;
    }
  }
}

Future<String> _assetName(AssetEntity entity) async {
  final name = entity.title ?? await entity.titleAsync;
  return _sanitizeFileName(name);
}

DateTime _assetDate(AssetEntity entity) {
  var date = entity.createDateTime;
  if (date.isBefore(DateTime(1990, 1, 1))) {
    date = entity.modifiedDateTime;
  }
  if (date.isBefore(DateTime(1990, 1, 1))) {
    date = DateTime.now();
  }
  return date;
}

String _datePath(DateTime date) {
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$year/$month/$day';
}

String _sanitizeFileName(String raw) {
  var name = raw.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  if (name.isEmpty || name == '.' || name == '..') {
    name = 'pho_${DateTime.now().millisecondsSinceEpoch}';
  }
  if (name.length > 180) {
    final ext = extension(name);
    if (ext.isNotEmpty && ext.length <= 16) {
      name = '${name.substring(0, 180 - ext.length)}$ext';
    } else {
      name = name.substring(0, 180);
    }
  }
  return name;
}

Future<String> _mimeType(Asset asset, String name) async {
  final mime = await asset.mimeType();
  if (mime != null && mime.isNotEmpty) {
    return mime;
  }
  return _mimeTypeByPath(name);
}

String _mimeTypeByPath(String path) {
  var ext = extension(path).toLowerCase();
  if (ext.startsWith('.')) {
    ext = ext.substring(1);
  }
  return mimeTypeByExtension(ext) ?? 'application/octet-stream';
}
