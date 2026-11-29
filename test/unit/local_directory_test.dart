import 'package:flutter_test/flutter_test.dart';
import 'package:img_syncer/local_directory_store.dart';
import 'package:img_syncer/state_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    settingModel = SettingModel();
    stateModel = StateModel();
  });

  test('保存并恢复目录配置', () async {
    await LocalDirectoryStore.saveConfig(
      const LocalDirectoryConfig(uri: 'content://tree/a', name: 'Outbox'),
    );
    final config = await LocalDirectoryStore.loadConfig();
    expect(config, isNotNull);
    expect(config!.uri, 'content://tree/a');
    expect(config.name, 'Outbox');
  });

  test('移动台账按目录隔离且去重', () async {
    await LocalDirectoryStore.markMoved('content://tree/a', 'id-1');
    await LocalDirectoryStore.markMoved('content://tree/a', 'id-1');
    await LocalDirectoryStore.markMoved('content://tree/b', 'id-2');

    expect(await LocalDirectoryStore.loadMovedIds('content://tree/a'), [
      'id-1',
    ]);
    expect(await LocalDirectoryStore.loadMovedIds('content://tree/b'), [
      'id-2',
    ]);
    expect(await LocalDirectoryStore.loadMovedIds(null), isEmpty);
  });

  test('StateModel 只加载当前目录台账', () async {
    await LocalDirectoryStore.markMoved('content://tree/a', 'id-1');
    await LocalDirectoryStore.markMoved('content://tree/b', 'id-2');

    await stateModel.loadLocalMovedIDs('content://tree/a');
    expect(stateModel.isLocalMoved('id-1'), isTrue);
    expect(stateModel.isLocalMoved('id-2'), isFalse);

    await stateModel.markLocalMoved('content://tree/a', 'id-3');
    expect(stateModel.isLocalMoved('id-3'), isTrue);
    expect(
      await LocalDirectoryStore.loadMovedIds('content://tree/a'),
      containsAll(['id-1', 'id-3']),
    );
  });

  test('损坏台账不会阻塞页面', () async {
    SharedPreferences.setMockInitialValues({
      LocalDirectoryStore.movedIdsKey: '{bad json',
    });
    expect(await LocalDirectoryStore.loadMovedIds('content://tree/a'), isEmpty);
    await LocalDirectoryStore.markMoved('content://tree/a', 'id-1');
    expect(await LocalDirectoryStore.loadMovedIds('content://tree/a'), [
      'id-1',
    ]);
  });


  test('搬运模式默认复制并可持久化为移动', () async {
    expect(await LocalDirectoryStore.loadTransferMode(), LocalTransferMode.copy);
    expect(settingModel.localTransferMode, LocalTransferMode.copy);
    await LocalDirectoryStore.saveTransferMode(LocalTransferMode.move);
    expect(await LocalDirectoryStore.loadTransferMode(), LocalTransferMode.move);
    expect(
      LocalDirectoryStore.modeFromValue(LocalTransferMode.move.name),
      LocalTransferMode.move,
    );
    settingModel.setLocalTransferMode(LocalTransferMode.move);
    expect(settingModel.localTransferMode, LocalTransferMode.move);
  });

  test('后台每次处理数量有默认值并做边界收敛', () async {
    expect(
      await LocalDirectoryStore.loadBackgroundBatchSize(),
      LocalDirectoryStore.defaultBackgroundBatchSize,
    );
    await LocalDirectoryStore.saveBackgroundBatchSize(0);
    expect(await LocalDirectoryStore.loadBackgroundBatchSize(), 1);
    await LocalDirectoryStore.saveBackgroundBatchSize(9999);
    expect(await LocalDirectoryStore.loadBackgroundBatchSize(), 500);
    await LocalDirectoryStore.saveBackgroundBatchSize(50);
    expect(await LocalDirectoryStore.loadBackgroundBatchSize(), 50);
  });

  test('本地模式状态可切换', () {
    expect(settingModel.isLocalDirectory, isFalse);
    settingModel.setLocalDirectory(true);
    expect(settingModel.isLocalDirectory, isTrue);
    settingModel.setLocalTree(uri: 'content://tree/a', name: 'Outbox');
    expect(settingModel.localTreeUri, 'content://tree/a');
    expect(settingModel.localTreeName, 'Outbox');
  });
}
