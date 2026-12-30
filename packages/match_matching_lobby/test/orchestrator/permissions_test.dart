import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:match_matching_lobby/src/orchestrator/lobby_state.dart';

import 'harness.dart';

void main() {
  test('permission denied -> FAILED, no browsing ever starts', () {
    fakeAsync((async) {
      final h = Harness(permissionsResult: false);
      h.start(async);
      expect(h.orch.state, isA<LobbyFailed>());
      expect((h.orch.state as LobbyFailed).reason, 'permissions denied');
      expect(h.backend.permissionRequests, 1);
      expect(h.backend.startBrowsingCalls, 0);
    });
  });

  test('FAILED is restartable', () {
    fakeAsync((async) {
      final h = Harness(permissionsResult: false);
      h.start(async);
      expect(h.orch.state, isA<LobbyFailed>());
      h.backend.permissionsResult = true;
      h.start(async);
      expect(h.orch.state, isA<LobbyBrowsing>());
    });
  });

  test('permission result arriving after stop() is ignored (token pattern)',
      () {
    fakeAsync((async) {
      final h = Harness(permissionDelay: const Duration(milliseconds: 500));
      h.start(async);
      expect(h.orch.state, isA<LobbyRequestingPermissions>());

      async.elapse(const Duration(milliseconds: 100));
      h.orch.stop();
      async.flushMicrotasks();
      expect(h.orch.state, isA<LobbyIdle>());

      async.elapse(const Duration(milliseconds: 500));
      expect(h.orch.state, isA<LobbyIdle>(),
          reason: 'late permission grant must not resurrect the node');
      expect(h.backend.startBrowsingCalls, 0);
    });
  });

  test('start() while already running is a no-op', () {
    fakeAsync((async) {
      final h = Harness();
      h.start(async);
      expect(h.orch.state, isA<LobbyBrowsing>());
      h.start(async);
      expect(h.backend.permissionRequests, 1);
      expect(h.backend.startBrowsingCalls, 1);
    });
  });
}
