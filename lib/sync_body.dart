import 'dart:io';
import 'package:flutter/material.dart';
import 'package:img_syncer/storage/storage.dart';
import 'package:img_syncer/util.dart';
import 'package:path/path.dart';
import 'package:img_syncer/state_model.dart';
import 'package:provider/provider.dart';
import 'package:rxdart/rxdart.dart';
import 'package:img_syncer/choose_album_route.dart';
import 'package:img_syncer/setting_storage_route.dart';
import 'package:img_syncer/global.dart';
import 'package:img_syncer/settings_route.dart';
import 'package:img_syncer/background_sync_route.dart';
import 'package:img_syncer/design_tokens.dart';
import 'package:img_syncer/widgets/thumbnail_skeleton.dart';
import 'package:img_syncer/sync/background_runner.dart';
import 'package:img_syncer/local_directory_client.dart';
import 'package:img_syncer/local_directory_store.dart';
import 'package:img_syncer/sync/local_transfer_runner.dart';
import 'package:img_syncer/sync_timer.dart';

export 'package:img_syncer/sync/background_runner.dart'
    show shouldSyncAsset;

class SyncBody extends StatefulWidget {
  const SyncBody({
    Key? key,
    required this.localFolder,
  }) : super(key: key);

  final String localFolder;

  @override
  SyncBodyState createState() => SyncBodyState();
}

class SyncBodyState extends State<SyncBody> with WidgetsBindingObserver {
  final ScrollController _scrollController = ScrollController();
  final _scrollSubject = PublishSubject<double>();

  @protected
  int pageSize = 20;
  Map<String, String> uploadFailedMap = {};
  bool syncing = false;
  double scrollOffset = 0;
  bool _supportsMediaManagement = false;
  bool _canManageMedia = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshMediaPermission();
    _scrollSubject.stream
        .debounceTime(const Duration(milliseconds: 150))
        .listen((scrollPosition) {
      if (_scrollController.position.pixels >=
          _scrollController.position.maxScrollExtent - 1500) {
        // loadMore();
      }
      setState(() {
        scrollOffset = scrollPosition;
      });
    });
    _scrollController.addListener(() {
      _scrollSubject.add(_scrollController.position.pixels);
    });
  }

  @override
  void didUpdateWidget(SyncBody oldWidget) {
    super.didUpdateWidget(oldWidget);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
    _scrollController.dispose();
    _scrollSubject.close();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshMediaPermission();
    }
  }

  Future<void> _refreshMediaPermission() async {
    if (!Platform.isAndroid) return;
    final supported = await LocalDirectoryClient.supportsMediaManagement();
    final granted = supported && await LocalDirectoryClient.canManageMedia();
    if (!mounted) return;
    setState(() {
      _supportsMediaManagement = supported;
      _canManageMedia = granted;
    });
  }

  Future<void> _requestMediaManagement() async {
    final opened = await LocalDirectoryClient.requestManageMedia();
    if (!mounted) return;
    if (!opened) {
      SnackBarManager.showSnackBar(l10n.mediaManageUnavailable);
      return;
    }
    await _refreshMediaPermission();
  }

  Widget settingRows() {
    final ButtonStyle style = FilledButton.styleFrom(
        shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.buttonFull),
    ));
    return LayoutBuilder(
      builder: (context, constraints) {
        return Column(
          children: [
            Row(
              children: [
                Container(
                  height: 60,
                  width: constraints.maxWidth * 0.5,
                  padding: const EdgeInsets.fromLTRB(
                      AppSpacing.paddingStandard,
                      AppSpacing.sm,
                      AppSpacing.paddingSmall,
                      AppSpacing.sm),
                  child: FilledButton.tonal(
                    style: style,
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (context) => const ChooseAlbumRoute()),
                      );
                    },
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.folder_outlined,
                        ),
                        const SizedBox(width: 10),
                        Text(l10n.localFolder),
                      ],
                    ),
                  ),
                ),
                Container(
                  height: 60,
                  width: constraints.maxWidth * 0.5,
                  padding: const EdgeInsets.fromLTRB(
                      AppSpacing.paddingSmall,
                      AppSpacing.sm,
                      AppSpacing.paddingStandard,
                      AppSpacing.sm),
                  child: FilledButton.tonal(
                    style: style,
                    onPressed: () {
                      Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (context) => const SettingStorageRoute(),
                          ));
                    },
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          settingModel.isLocalDirectory
                              ? Icons.folder_outlined
                              : Icons.cloud_outlined,
                        ),
                        const SizedBox(width: 10),
                        Text(settingModel.isLocalDirectory
                            ? l10n.localDirectory
                            : l10n.cloudStorage),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (settingModel.isLocalDirectory) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    AppSpacing.paddingStandard,
                    AppSpacing.xs,
                    AppSpacing.paddingStandard,
                    AppSpacing.xs),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (context) =>
                                  const BackgroundSyncSettingRoute()),
                        );
                      },
                      icon: const Icon(Icons.schedule_outlined),
                      label: Text(l10n.localBackgroundTransfer),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Row(
                      children: [
                        Text(
                          l10n.transferMode,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        const Spacer(),
                        SegmentedButton<LocalTransferMode>(
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment<LocalTransferMode>(
                              value: LocalTransferMode.move,
                              icon: const Icon(Icons.drive_file_move_outlined),
                              label: Text(l10n.transferModeMove),
                            ),
                            ButtonSegment<LocalTransferMode>(
                              value: LocalTransferMode.copy,
                              icon: const Icon(Icons.copy_outlined),
                              label: Text(l10n.transferModeCopy),
                            ),
                          ],
                          selected: {settingModel.localTransferMode},
                          onSelectionChanged: (selection) =>
                              setLocalTransferMode(selection.first),
                        ),
                      ],
                    ),
                    if (Platform.isAndroid &&
                        settingModel.localTransferMode ==
                            LocalTransferMode.move &&
                        !_canManageMedia)
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpacing.xs),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _supportsMediaManagement
                                  ? l10n.mediaManagePermissionDescription
                                  : l10n.mediaManageUnsupported,
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                            ),
                            if (_supportsMediaManagement)
                              TextButton.icon(
                                onPressed: _requestMediaManagement,
                                icon: const Icon(Icons.settings_outlined),
                                label: Text(l10n.grantMediaManagePermission),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
            (!settingModel.isLocalDirectory &&
                    (Platform.isIOS || Platform.isAndroid || isDebug)
                ? Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          if (Platform.isAndroid || Platform.isIOS)
                            Container(
                              height: 60,
                              width: constraints.maxWidth * 0.5,
                              padding: const EdgeInsets.fromLTRB(
                                  AppSpacing.paddingStandard,
                                  AppSpacing.sm,
                                  AppSpacing.paddingSmall,
                                  AppSpacing.sm),
                              child: FilledButton.tonal(
                                style: style,
                                onPressed: () {
                                  Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                        builder: (context) =>
                                            const BackgroundSyncSettingRoute()),
                                  );
                                },
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const Icon(
                                      Icons.cloud_sync_outlined,
                                    ),
                                    const SizedBox(width: 10),
                                    Text(l10n.backgroundSync),
                                  ],
                                ),
                              ),
                            ),
                          Container(
                            height: 60,
                            width: constraints.maxWidth * 0.5,
                            padding: const EdgeInsets.fromLTRB(
                                AppSpacing.paddingSmall,
                                AppSpacing.sm,
                                AppSpacing.paddingStandard,
                                AppSpacing.sm),
                            child: FilledButton.tonal(
                              style: FilledButton.styleFrom(
                                  shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                    AppRadius.buttonFull),
                              )),
                              onPressed: () {
                                Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                      builder: (context) =>
                                          const SettingsRoute()),
                                );
                              },
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const Icon(Icons.settings_outlined),
                                  const SizedBox(width: 10),
                                  Text(l10n.settings),
                                ],
                              ),
                            ),
                          ),
                        ],
                      )
                    : const SizedBox(height: 0, width: 0)),
          ],
        );
      },
    );
  }

  Future<void> setLocalTransferMode(LocalTransferMode mode) async {
    settingModel.setLocalTransferMode(mode);
    await LocalDirectoryStore.saveTransferMode(mode);
    if (mode == LocalTransferMode.move) {
      await _refreshMediaPermission();
    }
    await reloadAutoSyncTimer();
    if (mounted) setState(() {});
  }

  void syncPhotos() async {
    stateModel.needStopSync = false;
    if (syncing) {
      return;
    }
    setState(() {
      syncing = true;
    });
    uploadFailedMap.clear();
    await keepScreenOn(true);
    final all = assetModel.localAssets;
    try {
      if (settingModel.isLocalDirectory) {
        final treeUri = settingModel.localTreeUri;
        if (treeUri == null || treeUri.isEmpty) {
          SnackBarManager.showSnackBar(l10n.localDirectoryNotConfigured);
          return;
        }
        await runLocalTransferOnce(
          treeUri: treeUri,
          assets: all,
          doneIds: stateModel.localMovedIDs.toSet(),
          mode: settingModel.localTransferMode,
          callbacks: LocalTransferCallbacks(
            onProgress: (completed, total, failed) {
              if (mounted) {
                stateModel.setSyncProgress(total, completed, failed);
              }
            },
            onAssetFailed: (assetId, error) {
              if (mounted) {
                uploadFailedMap[assetId] = error;
              }
            },
          ),
          shouldStop: () => stateModel.needStopSync,
        );
      } else {
        final Map<String, bool> uploadedIds = {};
        for (final id in stateModel.syncedIDs) {
          uploadedIds[id] = true;
        }
        await runSyncOnce(
          storage: storageClient,
          assets: all,
          uploadedIds: uploadedIds,
          parallelCount: 1,
          callbacks: SyncCallbacks(
            onProgress: (completed, total, failed) {
              if (mounted) {
                stateModel.setSyncProgress(total, completed, failed);
              }
            },
            onAssetFailed: (assetId, error) {
              if (mounted) {
                uploadFailedMap[assetId] = error;
              }
            },
          ),
          shouldStop: () => stateModel.needStopSync,
        );
      }
    } catch (e) {
      SnackBarManager.showSnackBar(
          '${settingModel.isLocalDirectory ? (settingModel.localTransferMode == LocalTransferMode.copy ? l10n.copyFailed : l10n.moveFailed) : l10n.uploadFailed}: $e');
    } finally {
      await keepScreenOn(false);
      if (mounted) {
        setState(() {
          syncing = false;
        });
      }
      stateModel.setSyncProgress(0, 0, 0);
    }
  }

  void stopSync() {
    stateModel.needStopSync = true;
    if (settingModel.isLocalDirectory) {
      LocalDirectoryClient.cancelMove();
    }
  }

  Widget columnBuilder(BuildContext context, StateModel model, Widget? child) {
    final Map<String, bool> uploadedIds = {};
    final visualIds = settingModel.isLocalDirectory
        ? stateModel.localMovedIDs
        : stateModel.syncedIDs;
    for (final id in visualIds) {
      uploadedIds[id] = true;
    }
    final all = assetModel.localAssets;
    List<Widget> listChildren = [];
    double currentScrollOffset = 0;
    for (var asset in all) {
      // columnBuilder 为同步函数，使用 localTitle 获取扩展名；
      // 若 localTitle 为空则扩展名为空字符串，filterTypeMap 不会匹配到空串，
      // 等效于跳过类型过滤（与原有行为一致）。
      final ext = asset.localTitle != null
          ? extension(asset.localTitle!)
          : '';
      if (!shouldSyncAsset(asset, asset.local!.id, uploadedIds, ext)) {
        continue;
      }
      final totalHeight = MediaQuery.of(context).size.height;
      bool needLoadThumbnail = false;
      if (currentScrollOffset > scrollOffset - (2 * totalHeight) &&
          currentScrollOffset < scrollOffset + (3 * totalHeight)) {
        needLoadThumbnail = true;
        if (!asset.loadThumbnailFinished()) {
          asset.thumbnailDataAsync().then((value) {
            if (mounted) setState(() {});
          });
        }
        if (!asset.hasGotTitle()) {
          asset.getLocalFile().then((value) {
            if (mounted) setState(() {});
          });
        }
      }
      Widget child = ListTile(
        leading: SizedBox(
          width: 60,
          height: 60,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.small),
            child: needLoadThumbnail && asset.loadThumbnailFinished()
                ? Image(image: asset.thumbnailProvider(), fit: BoxFit.cover)
                : ThumbnailSkeleton(width: 60, height: 60),
          ),
        ),
        title: needLoadThumbnail
            ? FutureBuilder(
                future: asset.name(),
                builder: (context, name) => Text(
                  name.data ?? "",
                  overflow: TextOverflow.ellipsis,
                ),
              )
            : null,
        subtitle: needLoadThumbnail
            ? Consumer<StateModel>(
                builder: (context, stateModel, child) {
                  final percent = stateModel.getUploadPercent(asset.local!.id);
                  if (percent > 0) {
                    return Container(
                      padding: const EdgeInsets.fromLTRB(0, 0, 10, 0),
                      child: LinearProgressIndicator(value: percent),
                    );
                  }
                  final localMode = settingModel.isLocalDirectory;
                  final done = localMode
                      ? stateModel.isLocalMoved(asset.local!.id)
                      : stateModel.syncedIDs.contains(asset.local!.id);
                  if (!done) {
                    if (uploadFailedMap.containsKey(asset.local!.id)) {
                      final localFailure =
                          settingModel.localTransferMode ==
                                  LocalTransferMode.copy
                              ? l10n.copyFailed
                              : l10n.moveFailed;
                      return Text(
                        "${localMode ? localFailure : l10n.uploadFailed}: ${uploadFailedMap[asset.local!.id]}",
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error),
                      );
                    }
                    return Text(
                        localMode ? l10n.notWritten : l10n.notUploaded,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.secondary));
                  }
                  return Text(
                    localMode ? l10n.written : l10n.uploaded,
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.primary),
                  );
                },
              )
            : Container(),
      );
      listChildren.add(child);
      currentScrollOffset += 72; // ListTile's height
    }
    return Scaffold(
      appBar: AppBar(
        title: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            settingModel.isLocalDirectory
                ? (settingModel.localTransferMode == LocalTransferMode.copy
                    ? l10n.localCopyTitle
                    : l10n.movePhotos)
                : l10n.cloudSync,
            style: Theme.of(context).textTheme.headlineMedium,
          ),
        ),
        actions: [
          Container(
            padding: const EdgeInsets.fromLTRB(0, 0, AppSpacing.xs, AppSpacing.xs),
            alignment: Alignment.bottomRight,
            constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.5),
            child: Text(
              syncing
                  ? "${stateModel.syncCompleted}/${stateModel.syncTotal} (${(stateModel.syncPercent * 100).toInt()}%)"
                  : "${listChildren.length} ${settingModel.isLocalDirectory ? (settingModel.localTransferMode == LocalTransferMode.copy ? l10n.toCopy : l10n.toMove) : l10n.notSync}",
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
              style: TextStyle(
                  color:
                      Theme.of(context).colorScheme.secondary.withAlpha(172)),
            ),
          ),
        ],
      ),
      floatingActionButton: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (!settingModel.isLocalDirectory)
            FloatingActionButton(
              heroTag: "refresh",
              tooltip: l10n.refreshUnsynchronizedPhotos,
              elevation: 2,
              onPressed: () => syncing ||
                      model.refreshingUnsynchronized ||
                      model.isDownloading() ||
                      model.isUploading()
                  ? null
                  : refreshUnsynchronized(),
              child: model.refreshingUnsynchronized
                  ? CircularProgress()
                  : const Icon(Icons.refresh),
            ),
          Container(
            padding: const EdgeInsets.only(left: AppSpacing.md),
            child: FloatingActionButton.extended(
                heroTag: "sync",
                elevation: 2,
                onPressed: () {
                  if (!settingModel.isRemoteStorageSetted) {
                    Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => const SettingStorageRoute(),
                        ));
                    return;
                  }
                  if (syncing ||
                      model.refreshingUnsynchronized ||
                      model.isDownloading() ||
                      model.isUploading()) {
                    stopSync();
                  } else {
                    syncPhotos();
                  }
                },
                icon: syncing
                    ? CircularProgress()
                    : Icon(settingModel.isLocalDirectory
                        ? (settingModel.localTransferMode == LocalTransferMode.copy
                            ? Icons.copy_outlined
                            : Icons.drive_file_move_outlined)
                        : Icons.sync),
                label: Text(syncing
                    ? l10n.stop
                    : (settingModel.isLocalDirectory
                        ? (settingModel.localTransferMode == LocalTransferMode.copy
                            ? l10n.copy
                            : l10n.move)
                        : l10n.sync))),
          ),
        ],
      ),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          settingRows(),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(AppSpacing.md, 0, AppSpacing.sm, 0),
                child: Text(
                  settingModel.isLocalDirectory
                      ? (settingModel.localTransferMode == LocalTransferMode.copy
                          ? l10n.localCopyTitle
                          : l10n.localMoveTitle)
                      : l10n.unsynchronizedPhotos,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              const Flexible(
                child: Divider(
                  height: 10,
                  thickness: 1,
                  indent: 0,
                  endIndent: AppSpacing.md,
                ),
              ),
            ],
          ),
          if (!settingModel.isRemoteStorageSetted)
            Container(
              height: 250,
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
              child: Center(
                heightFactor: 10,
                child: Text(
                    settingModel.isLocalDirectory
                        ? l10n.localDirectoryNotConfigured
                        : l10n.setRemoteStroage,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ),
            ),
          model.refreshingUnsynchronized && listChildren.isEmpty
              ? Container(
                  height: 250,
                  padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
                  child: Center(
                    heightFactor: 10,
                    child: Text(l10n.refreshingPleaseWait,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: Theme.of(context).colorScheme.onSurfaceVariant)),
                  ),
                )
              : Flexible(
                  child: ListView(
                  controller: _scrollController,
                  children: listChildren,
                )),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<StateModel>(
      builder: columnBuilder,
    );
  }

  Widget CircularProgress() {
    final cs = Theme.of(this.context).colorScheme;
    return SizedBox(
      height: 20,
      width: 20,
      child: CircularProgressIndicator(
        valueColor: AlwaysStoppedAnimation<Color>(cs.onPrimary),
        strokeWidth: 2,
      ),
    );
  }

  Future<void> refreshUnsynchronized() async {
    if (settingModel.isLocalDirectory) {
      return;
    }
    if (!settingModel.isRemoteStorageSetted) {
      stateModel.setSyncedPhotos([]);
      return;
    }
    uploadFailedMap.clear();
    await refreshUnsynchronizedPhotos();
  }
}
