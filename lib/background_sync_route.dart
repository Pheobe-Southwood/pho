import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:img_syncer/sync_timer.dart';
import 'package:img_syncer/global.dart';
import 'package:img_syncer/state_model.dart';
import 'package:img_syncer/notifications/local_notifier.dart';
import 'package:img_syncer/design_tokens.dart';
import 'package:img_syncer/local_directory_client.dart';
import 'package:img_syncer/local_directory_store.dart';

class BackgroundSyncSettingRoute extends StatefulWidget {
  const BackgroundSyncSettingRoute({Key? key}) : super(key: key);

  @override
  _BackgroundSyncSettingRouteState createState() =>
      _BackgroundSyncSettingRouteState();
}

class _BackgroundSyncSettingRouteState
    extends State<BackgroundSyncSettingRoute> with WidgetsBindingObserver {
  bool _backgroundSyncEnabled = false;
  bool _backgroundSyncWifiOnly = true;
  Duration _backgroundSyncInterval = const Duration(minutes: 60);
  LocalTransferMode _localMode = LocalTransferMode.copy;
  int _localBatchSize = LocalDirectoryStore.defaultBackgroundBatchSize;
  List<AssetPathEntity> albums = [];
  bool _notificationDenied = false;
  int _backgroundRefreshStatus = 2; // 0=restricted, 1=denied, 2=available
  bool _supportsMediaManagement = false;
  bool _canManageMedia = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadSettings();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.mediaManageUnavailable)),
      );
      return;
    }
    await _refreshMediaPermission();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _backgroundSyncEnabled = prefs.getBool('backgroundSyncEnabled') ?? false;
      _backgroundSyncWifiOnly = prefs.getBool('backgroundSyncWifiOnly') ?? true;
      _backgroundSyncInterval =
          Duration(minutes: prefs.getInt('backgroundSyncInterval') ?? 60);
      _localMode = LocalDirectoryStore.modeFromValue(
        prefs.getString(LocalDirectoryStore.transferModeKey),
      );
      _localBatchSize = LocalDirectoryStore.normalizeBackgroundBatchSize(
        prefs.getInt(LocalDirectoryStore.backgroundBatchSizeKey),
      );
    });
    settingModel.setLocalTransferMode(_localMode);
    await _refreshMediaPermission();
    if (Platform.isIOS && _backgroundSyncEnabled) {
      final granted = await LocalNotifier.checkAuthorizationStatus();
      if (mounted) {
        setState(() {
          _notificationDenied = !granted;
        });
      }
    }
    if (Platform.isIOS) {
      try {
        final result = await const MethodChannel('com.example.img_syncer/notifications')
            .invokeMethod('getBackgroundRefreshStatus');
        if (mounted) {
          setState(() {
            _backgroundRefreshStatus = result as int;
          });
        }
      } catch (_) {
        // 非 iOS 平台或 channel 未注册时忽略
      }
    }
    final re = await requestPermission();
    if (!re) return;
    albums = await PhotoManager.getAssetPathList(type: RequestType.common);
    for (var path in albums) {
      if (path.name == 'Recent') {
        albums.remove(path);
        break;
      }
    }
    setState(() {});
  }

  Future<void> _setLocalMode(LocalTransferMode mode) async {
    setState(() {
      _localMode = mode;
    });
    settingModel.setLocalTransferMode(mode);
    await LocalDirectoryStore.saveTransferMode(mode);
    if (mode == LocalTransferMode.move) {
      await _refreshMediaPermission();
    }
    await reloadAutoSyncTimer();
  }

  Future<void> _setLocalBatchSize(int size) async {
    final normalized = LocalDirectoryStore.normalizeBackgroundBatchSize(size);
    setState(() {
      _localBatchSize = normalized;
    });
    await LocalDirectoryStore.saveBackgroundBatchSize(normalized);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: Theme.of(context).appBarTheme.backgroundColor,
        iconTheme: Theme.of(context).iconTheme,
        elevation: 0,
        title: Text(
            settingModel.isLocalDirectory
                ? l10n.localBackgroundTransfer
                : l10n.backgroundSync,
            style: Theme.of(context).textTheme.titleLarge),
      ),
      body: ListView(
        children: [
          if (settingModel.isLocalDirectory)
            Card(
              margin: const EdgeInsets.all(AppSpacing.paddingStandard),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.medium),
              ),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.paddingStandard),
                child: Text(
                  l10n.localBackgroundDescription,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ),
          if (settingModel.isLocalDirectory &&
              _localMode == LocalTransferMode.move &&
              !_canManageMedia)
            Card(
              margin: const EdgeInsets.symmetric(
                horizontal: AppSpacing.paddingStandard,
              ),
              color: Theme.of(context).colorScheme.errorContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.medium),
              ),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.paddingStandard),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.localBackgroundMoveWarning,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Theme.of(context).colorScheme.onErrorContainer,
                          ),
                    ),
                    if (_supportsMediaManagement && !_canManageMedia)
                      TextButton.icon(
                        onPressed: _requestMediaManagement,
                        icon: const Icon(Icons.settings_outlined),
                        label: Text(l10n.grantMediaManagePermission),
                      ),
                  ],
                ),
              ),
            ),
          if (Platform.isIOS)
            Card(
              margin: const EdgeInsets.all(AppSpacing.paddingStandard),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.medium),
              ),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.paddingStandard),
                child: Text(
                  l10n.iosBackgroundSyncDescription,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ),
          if (Platform.isIOS && _backgroundRefreshStatus != 2)
            Card(
              margin: const EdgeInsets.all(AppSpacing.paddingStandard),
              color: Theme.of(context).colorScheme.errorContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.medium),
              ),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.paddingStandard),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          color: Theme.of(context).colorScheme.error,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            l10n.backgroundRefreshDisabledTitle,
                            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                  color: Theme.of(context).colorScheme.onErrorContainer,
                                ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      l10n.backgroundRefreshDisabledDesc,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Theme.of(context).colorScheme.onErrorContainer,
                          ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: () {
                          launchUrl(Uri.parse('app-settings:'));
                        },
                        icon: Icon(
                          Icons.open_in_new,
                          size: 16,
                          color: Theme.of(context).colorScheme.error,
                        ),
                        label: Text(l10n.backgroundRefreshDisabledAction),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ListTile(
            title: Text(settingModel.isLocalDirectory
                ? l10n.enableLocalBackgroundTransfer
                : l10n.enableBackgroundSync),
            trailing: Switch(
              value: _backgroundSyncEnabled,
              onChanged: (value) async {
                final prefs = await SharedPreferences.getInstance();
                await prefs.setBool('backgroundSyncEnabled', value);
                setState(() {
                  _backgroundSyncEnabled = value;
                });
                if (value && Platform.isIOS) {
                  final granted =
                      await LocalNotifier.requestNotificationPermission();
                  if (!granted) {
                    // 不阻止 enable，但记录拒绝状态供后续 banner 显示
                  }
                  if (mounted) {
                    setState(() {
                      _notificationDenied = !granted;
                    });
                  }
                }
                reloadAutoSyncTimer();
              },
            ),
          ),
          ListTile(
            title: Text(l10n.syncOnlyOnWifi),
            trailing: Switch(
              value: _backgroundSyncWifiOnly,
              onChanged: (value) async {
                final prefs = await SharedPreferences.getInstance();
                await prefs.setBool('backgroundSyncWifiOnly', value);
                setState(() {
                  _backgroundSyncWifiOnly = value;
                });
                reloadAutoSyncTimer();
              },
            ),
          ),
          if (settingModel.isLocalDirectory)
            ListTile(
              title: Text(l10n.transferMode),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: SegmentedButton<LocalTransferMode>(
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
                  selected: {_localMode},
                  onSelectionChanged: (selection) =>
                      _setLocalMode(selection.first),
                ),
              ),
            ),
          if (settingModel.isLocalDirectory)
            ListTile(
              title: Text(l10n.localBackgroundBatchSize),
              trailing: DropdownMenu<int>(
                initialSelection: _localBatchSize,
                dropdownMenuEntries: const [5, 10, 20, 50, 100, 200]
                    .map(
                      (size) => DropdownMenuEntry<int>(
                        value: size,
                        label: '$size',
                      ),
                    )
                    .toList(),
                onSelected: (value) {
                  if (value != null) _setLocalBatchSize(value);
                },
              ),
            ),
          if (!Platform.isIOS)
            ListTile(
              title: Text(l10n.syncInterval),
              trailing: DropdownMenu<Duration>(
              initialSelection: _backgroundSyncInterval,
              dropdownMenuEntries: [
                DropdownMenuEntry(
                  value: const Duration(minutes: 10),
                  label: '10 ${l10n.minite}',
                ),
                DropdownMenuEntry(
                  value: const Duration(hours: 1),
                  label: '1 ${l10n.hour}',
                ),
                DropdownMenuEntry(
                  value: const Duration(hours: 3),
                  label: '3 ${l10n.hour}',
                ),
                DropdownMenuEntry(
                  value: const Duration(hours: 6),
                  label: '6 ${l10n.hour}',
                ),
                DropdownMenuEntry(
                  value: const Duration(hours: 12),
                  label: '12 ${l10n.hour}',
                ),
                DropdownMenuEntry(
                  value: const Duration(days: 1),
                  label: '1 ${l10n.day}',
                ),
                DropdownMenuEntry(
                  value: const Duration(days: 3),
                  label: '3 ${l10n.day}',
                ),
                DropdownMenuEntry(
                  value: const Duration(days: 7),
                  label: '1 ${l10n.week}',
                ),
              ],
              onSelected: (value) async {
                if (value == null) return;
                final prefs = await SharedPreferences.getInstance();
                await prefs.setInt('backgroundSyncInterval', value.inMinutes);
                setState(() {
                  _backgroundSyncInterval = value;
                });
                reloadAutoSyncTimer();
              },
            ),
          ),
          if (Platform.isIOS && _backgroundSyncEnabled && _notificationDenied)
            ListTile(
              leading: Icon(
                Icons.notifications_off_outlined,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text(
                l10n.notificationDenied,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
