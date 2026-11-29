import 'dart:io';

import 'package:flutter/material.dart';
import 'package:img_syncer/design_tokens.dart';
import 'package:img_syncer/event_bus.dart';
import 'package:img_syncer/global.dart';
import 'package:img_syncer/local_directory_client.dart';
import 'package:img_syncer/local_directory_store.dart';
import 'package:img_syncer/state_model.dart';
import 'package:img_syncer/sync_timer.dart';
import 'package:shared_preferences/shared_preferences.dart';

class LocalDirectoryForm extends StatefulWidget {
  const LocalDirectoryForm({Key? key}) : super(key: key);

  @override
  LocalDirectoryFormState createState() => LocalDirectoryFormState();
}

class LocalDirectoryFormState extends State<LocalDirectoryForm>
    with WidgetsBindingObserver {
  final TextEditingController _nameController = TextEditingController();
  LocalDirectoryInfo? info;
  String? _savedUri;
  bool testSuccess = false;
  bool picking = false;
  bool loading = true;
  String? errormsg;
  LocalTransferMode _mode = LocalTransferMode.copy;
  bool _supportsMediaManagement = false;
  bool _canManageMedia = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshMediaPermission();
    SharedPreferences.getInstance().then((prefs) {
      if (!mounted) return;
      _savedUri = prefs.getString(LocalDirectoryStore.uriKey);
      _mode = LocalDirectoryStore.modeFromValue(
        prefs.getString(LocalDirectoryStore.transferModeKey),
      );
      settingModel.setLocalTransferMode(_mode);
      final uri = _savedUri;
      final name = prefs.getString(LocalDirectoryStore.nameKey);
      if (uri != null && uri.isNotEmpty) {
        setState(() {
          info = LocalDirectoryInfo(
            uri: uri,
            name: name?.isNotEmpty == true ? name! : l10n.localDirectory,
            isLocalStorage: true,
          );
          _nameController.text = info!.name;
          loading = false;
        });
      } else {
        setState(() {
          loading = false;
        });
        if (Platform.isAndroid) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              pickDirectory();
            }
          });
        }
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _nameController.dispose();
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

  Future<void> pickDirectory() async {
    if (picking) return;
    if (!Platform.isAndroid) {
      showErrorDialog(l10n.localDirectoryNotConfigured);
      return;
    }
    setState(() {
      picking = true;
      errormsg = null;
    });
    try {
      final picked = await LocalDirectoryClient.pickDirectory();
      if (!mounted) return;
      if (picked != null) {
        setState(() {
          info = picked;
          testSuccess = false;
          _nameController.text = picked.name;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          errormsg = e.toString();
        });
        showErrorDialog(errormsg!);
      }
    } finally {
      if (mounted) {
        setState(() {
          picking = false;
        });
      }
    }
  }

  Future<void> testStorage() async {
    final current = info;
    if (current == null) {
      setState(() {
        errormsg = l10n.noDirectorySelected;
      });
      showErrorDialog(errormsg!);
      return;
    }
    try {
      final validated = await LocalDirectoryClient.validateDirectory(
        current.uri,
      );
      if (!mounted) return;
      setState(() {
        info = validated;
        errormsg = null;
        testSuccess = true;
        _nameController.text = validated.name;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        testSuccess = false;
        errormsg = e.toString();
      });
    }
  }

  Future<void> _setMode(LocalTransferMode mode) async {
    setState(() {
      _mode = mode;
    });
    settingModel.setLocalTransferMode(mode);
    await LocalDirectoryStore.saveTransferMode(mode);
    if (mode == LocalTransferMode.move) {
      await _refreshMediaPermission();
    }
    await reloadAutoSyncTimer();
  }

  Widget testStorageButtun() {
    return Container(
      width: 180,
      padding: EdgeInsets.symmetric(
        horizontal: AppSpacing.paddingLarge,
        vertical: AppSpacing.paddingSmall,
      ),
      child: FilledButton.tonal(
        onPressed: testStorage,
        child: Text(l10n.testDirectory),
      ),
    );
  }

  Widget saveButtun() {
    return Container(
      width: 150,
      padding: EdgeInsets.symmetric(
        horizontal: AppSpacing.paddingLarge,
        vertical: AppSpacing.paddingSmall,
      ),
      child: FilledButton(
        onPressed: !testSuccess || info == null
            ? null
            : () async {
                final selected = info!;
                await LocalDirectoryStore.saveConfig(
                  LocalDirectoryConfig(uri: selected.uri, name: selected.name),
                );
                if (_savedUri != null && _savedUri != selected.uri) {
                  await LocalDirectoryClient.releaseDirectory(_savedUri!);
                }
                settingModel.setLocalDirectory(true);
                settingModel.setLocalTree(
                  uri: selected.uri,
                  name: selected.name,
                );
                settingModel.setLocalTransferMode(_mode);
                await LocalDirectoryStore.saveTransferMode(_mode);
                await stateModel.loadLocalMovedIDs(selected.uri);
                settingModel.setRemoteStorageSetted(true);
                assetModel.remoteLastError = null;
                eventBus.fire(LocalRefreshEvent(refreshUnSync: false));
                await reloadAutoSyncTimer();
                if (mounted) {
                  Navigator.pop(context);
                }
              },
        child: Text(l10n.save),
      ),
    );
  }

  void showErrorDialog(String msg) {
    showDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(l10n.connectFailed),
        content: Text(msg),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    return Column(
      children: [
        Container(
          padding: EdgeInsets.symmetric(
            horizontal: AppSpacing.paddingLarge,
            vertical: AppSpacing.paddingSmall,
          ),
          child: TextFormField(
            controller: _nameController,
            readOnly: true,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: l10n.directory,
              hintText: l10n.noDirectorySelected,
              suffixIcon: IconButton(
                tooltip: info == null
                    ? l10n.selectDirectory
                    : l10n.changeDirectory,
                onPressed: picking ? null : pickDirectory,
                icon: picking
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.folder_open_outlined),
              ),
            ),
          ),
        ),
        Container(
          width: double.infinity,
          padding: EdgeInsets.symmetric(
            horizontal: AppSpacing.paddingLarge,
            vertical: AppSpacing.xs,
          ),
          child: Text(
            l10n.directoryMoveDescription,
            style: textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Container(
          width: double.infinity,
          padding: EdgeInsets.symmetric(
            horizontal: AppSpacing.paddingLarge,
            vertical: AppSpacing.sm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.transferMode,
                style: textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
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
                selected: {_mode},
                onSelectionChanged: (selection) =>
                    _setMode(selection.first),
              ),
            ],
          ),
        ),
        if (Platform.isAndroid &&
            _mode == LocalTransferMode.move &&
            !_canManageMedia)
          Container(
            width: double.infinity,
            margin: EdgeInsets.symmetric(
              horizontal: AppSpacing.paddingLarge,
              vertical: AppSpacing.xs,
            ),
            padding: EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: colorScheme.errorContainer,
              borderRadius: BorderRadius.circular(AppRadius.medium),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.mediaManagePermissionTitle,
                  style: textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onErrorContainer,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  _supportsMediaManagement
                      ? l10n.mediaManagePermissionDescription
                      : l10n.mediaManageUnsupported,
                  style: textTheme.bodySmall?.copyWith(
                    color: colorScheme.onErrorContainer,
                  ),
                ),
                if (_supportsMediaManagement)
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xs),
                    child: TextButton.icon(
                      onPressed: _requestMediaManagement,
                      icon: const Icon(Icons.settings_outlined),
                      label: Text(l10n.grantMediaManagePermission),
                    ),
                  ),
              ],
            ),
          ),
        if (info != null && !info!.isLocalStorage)
          Container(
            width: double.infinity,
            padding: EdgeInsets.symmetric(
              horizontal: AppSpacing.paddingLarge,
              vertical: AppSpacing.xs,
            ),
            child: Text(
              l10n.directoryWriteWarning,
              style: textTheme.bodySmall?.copyWith(color: colorScheme.error),
            ),
          ),
        if (loading)
          const Padding(
            padding: EdgeInsets.all(AppSpacing.md),
            child: CircularProgressIndicator(),
          )
        else
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [testStorageButtun(), saveButtun()],
          ),
      ],
    );
  }
}
