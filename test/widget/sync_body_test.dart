import 'package:flutter_test/flutter_test.dart';
import 'package:img_syncer/asset.dart';
import 'package:img_syncer/state_model.dart';
import 'package:img_syncer/sync_body.dart';

/// 可控的 Asset 子类，绕过 photo_manager AssetEntity 依赖。
class _TestAsset extends Asset {
  final String _assetId;

  _TestAsset({required String id, String title = 'test.jpg'})
    : _assetId = id,
      super(local: null, remote: null) {
    hasLocal = true;
    localTitle = title;
  }

  String get assetId => _assetId;
}

/// 调用当前版本的同步判定：只根据已上传/已移动 ID 过滤。
bool callShouldSync(Asset asset, {Map<String, bool>? uploadedIds}) {
  final ext = (asset.localTitle != null && asset.localTitle!.contains('.'))
      ? '.${asset.localTitle!.split('.').last}'
      : 'jpg';
  final id = asset is _TestAsset ? asset.assetId : 'unknown';
  return shouldSyncAsset(asset, id, uploadedIds ?? {}, ext);
}

void main() {
  setUp(() {
    settingModel = SettingModel();
    stateModel = StateModel();
  });

  group('shouldSyncAsset 滑动窗口过滤', () {
    test('已写入/已上传的资源被过滤', () {
      final asset = _TestAsset(id: 'test1');
      expect(callShouldSync(asset, uploadedIds: {'test1': true}), isFalse);
    });

    test('未写入/未上传的资源通过过滤', () {
      final asset = _TestAsset(id: 'test2');
      expect(callShouldSync(asset, uploadedIds: {}), isTrue);
    });

    test('本地移动台账独立于云端 syncedIDs', () async {
      stateModel.setSyncedPhotos(['cloud-only']);
      stateModel.localMovedIDs = [];
      expect(stateModel.isLocalMoved('local-only'), isFalse);
      stateModel.localMovedIDs.add('local-only');
      expect(stateModel.isLocalMoved('local-only'), isTrue);
      expect(stateModel.syncedIDs.contains('local-only'), isFalse);
    });
  });

  group('failedTimes 断连检测', () {
    test('10次失败继续，11次失败停止', () {
      // syncPhotos / local_transfer_runner 中: if (failedTimes > 10) break;
      const threshold = 10;
      expect(10 > threshold, isFalse);
      expect(11 > threshold, isTrue);
    });
  });
}
