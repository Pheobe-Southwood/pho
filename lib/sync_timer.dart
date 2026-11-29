import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:img_syncer/asset.dart';
import 'package:img_syncer/state_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:img_syncer/storage/storage.dart';
import 'package:img_syncer/global.dart';
import 'package:img_syncer/logger/logger.dart';
import 'package:img_syncer/sync/background_runner.dart';
import 'package:img_syncer/sync/bg_task_scheduler.dart';
import 'package:img_syncer/local_directory_client.dart';
import 'package:img_syncer/local_directory_store.dart';
import 'package:img_syncer/sync/local_transfer_runner.dart';

Timer? autoSyncTimer;

/// 后台本地搬运是否正在执行。后台任务运行期间，应用切到后台不应被
/// 生命周期回调当作手动搬运而取消。
bool localBackgroundTransferActive = false;

Future<void> reloadAutoSyncTimer() async {
  if (autoSyncTimer != null) {
    autoSyncTimer!.cancel();
    autoSyncTimer = null;
  }
  final prefs = await SharedPreferences.getInstance();
  final backgroundSyncEnable =
      prefs.getBool('backgroundSyncEnabled') ?? false;
  if (settingModel.isLocalDirectory) {
    if (!backgroundSyncEnable || !Platform.isAndroid) {
      return;
    }
    final interval =
        Duration(minutes: prefs.getInt('backgroundSyncInterval') ?? 60);
    print("local background transfer interval: $interval");
    autoSyncTimer =
        Timer.periodic(interval, (timer) => _runLocalBackgroundTransfer());
    return;
  }
  // iOS 不使用 Timer.periodic：由系统 BGProcessingTask 调度后台同步。
  // 但仍需读 backgroundSyncEnabled：用户未开后台同步时不提交 BG task，
  // 与 Android 路径行为一致（避免每次启动都无条件 schedule）。
  // scheduleBgTaskViaChannel 内部已捕获异常，模拟器上的 .unavailable 不会冒泡。
  if (Platform.isIOS) {
    if (!backgroundSyncEnable) return;
    await scheduleBgTaskViaChannel();
    return;
  }
  if (!backgroundSyncEnable) return;
  final backgroundSyncInterval =
      Duration(minutes: prefs.getInt('backgroundSyncInterval') ?? 60 * 12);
  print("backgroundSyncInterval: $backgroundSyncInterval");
  autoSyncTimer = Timer.periodic(backgroundSyncInterval, (timer) async {
    print("start auto sync");
    if (settingModel.isLocalDirectory ||
        settingModel.localFolder == "" ||
        !settingModel.isRemoteStorageSetted) {
      return;
    }
    final wifiOnly = prefs.getBool('backgroundSyncWifiOnly') ?? true;
    if (wifiOnly) {
      final results = await Connectivity().checkConnectivity();
      if (!results.contains(ConnectivityResult.wifi)) {
        return;
      }
    }
    if (stateModel.isUploading() || stateModel.isDownloading()) return;
    await refreshUnsynchronizedPhotos();
    final Map<String, bool> uploadedIds = {};
    for (final id in stateModel.syncedIDs) {
      uploadedIds[id] = true;
    }
    final entities = await getPhotos();
    final all = entities.map((e) => Asset(local: e)).toList();
    // 重置中断标志：后台定时同步独立于手动 sync 的 stop 状态。
    stateModel.needStopSync = false;
    // 过滤逻辑（视频/图片跳过、日期边界、扩展名白名单）由 runSyncOnce
    // 内部调用 shouldSyncAsset 统一处理，替代原 sync_timer 内联 if 过滤段。
    // 行为变更：日期上界从原 +1day 宽限对齐为 canonical（无 offset）；
    // 新增按扩展名白名单过滤（原内联段无此检查）。
    await runSyncOnce(
      storage: storageClient,
      assets: all,
      uploadedIds: uploadedIds,
      parallelCount: 1,
      shouldStop: () => stateModel.needStopSync,
      refreshUnSync: true,
    );
  });
}

Future<void> _runLocalBackgroundTransfer() async {
  if (localBackgroundTransferActive) {
    return;
  }
  if (!settingModel.isLocalDirectory || !settingModel.isRemoteStorageSetted) {
    return;
  }
  final treeUri = settingModel.localTreeUri;
  if (treeUri == null || treeUri.isEmpty) {
    return;
  }
  if (stateModel.isUploading() || stateModel.isDownloading()) {
    return;
  }

  final prefs = await SharedPreferences.getInstance();
  final wifiOnly = prefs.getBool('backgroundSyncWifiOnly') ?? true;
  if (wifiOnly) {
    final results = await Connectivity().checkConnectivity();
    if (!results.contains(ConnectivityResult.wifi)) {
      return;
    }
  }

  localBackgroundTransferActive = true;
  stateModel.needStopSync = false;
  try {
    final entities = await getPhotos();
    final all = entities.map((e) => Asset(local: e)).toList();
    final batchSize = await LocalDirectoryStore.loadBackgroundBatchSize();
    final mode = settingModel.localTransferMode;
    final canDelete = mode == LocalTransferMode.copy ||
        await LocalDirectoryClient.canManageMedia();
    if (mode == LocalTransferMode.move && !canDelete) {
      // 没有媒体管理权限时不要先写文件：否则会记入已处理台账，
      // 用户之后授权也无法再删除这些原图。
      logger.addLog(
        'local background move skipped: media management permission missing',
      );
      return;
    }
    final result = await runLocalTransferOnce(
      treeUri: treeUri,
      assets: all,
      doneIds: stateModel.localMovedIDs.toSet(),
      mode: mode,
      maxItems: batchSize,
      deleteOriginals: canDelete,
      shouldStop: () => stateModel.needStopSync,
    );
    logger.addLog(
      'local background ${mode.name} finished: '
      'succeeded=${result.succeeded}, failed=${result.failed}, '
      'deleted=${result.deleted}, total=${result.total}',
    );
    if (result.deletionSkipped) {
      logger.addLog(
        'local background move wrote files but originals were not deleted; '
        'grant media management permission to allow automatic deletion',
      );
    }
  } catch (e) {
    logger.addLog('local background transfer failed: $e');
  } finally {
    localBackgroundTransferActive = false;
  }
}

Future<List<AssetEntity>> getPhotos() async {
  List<AssetEntity> all = [];
  final re = await requestPermission();
  if (!re) return all;
  final List<AssetPathEntity> paths =
      await PhotoManager.getAssetPathList(type: RequestType.common);
  for (var path in paths) {
    if (path.name == settingModel.localFolder) {
      final newpath = await path.fetchPathProperties(
          filterOptionGroup: FilterOptionGroup(
        orders: [
          const OrderOption(
            type: OrderOptionType.createDate,
            asc: false,
          ),
        ],
      ));
      int assetOffset = 0;
      int assetPageSize = 100;
      while (true) {
        final List<AssetEntity> assets = await newpath!.getAssetListRange(
            start: assetOffset, end: assetOffset + assetPageSize);
        if (assets.isEmpty) {
          break;
        }
        all.addAll(assets);
        assetOffset += assetPageSize;
      }
      break;
    }
  }
  return all;
}