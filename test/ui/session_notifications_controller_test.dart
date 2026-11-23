import 'package:gsh_desktop/app/gsh/domain/contracts/notifier.dart';
import 'package:gsh_desktop/app/gsh/ui/session/pane_item.dart';
import 'package:gsh_desktop/app/gsh/ui/viewmodels/session_notifications_controller.dart';
import 'package:gsh_desktop/app/core/domain/entities/sound_event.dart';
import 'package:gsh_desktop/app/core/ui/window_activity_controller.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePane extends PaneItem {
  _FakePane(this.id);

  @override
  final String id;
  @override
  String get projectId => 'workspace';
  @override
  String get title => id;
  @override
  String get workingDirectory => '';

  bool _unseen = false;
  @override
  bool get unseenFinish => _unseen;
  @override
  void markUnseen() {
    if (_unseen) return;
    _unseen = true;
    notifyListeners();
  }
}

class _FakeNotifier implements Notifier {
  int finished = 0;
  int played = 0;

  @override
  Future<void> init() async {}

  final asked = <String>[];
  final dismissed = <String>[];
  int needsAction = 0;

  @override
  Stream<NotifierAction> get actions => const Stream.empty();

  @override
  Future<void> agentFinished({
    required String key,
    required String agentName,
    required String workspace,
  }) async {
    finished++;
  }

  @override
  Future<void> agentNeedsAction({
    required String key,
    required String agentName,
    required String workspace,
  }) async {
    needsAction++;
  }

  @override
  Future<void> permissionAsk({
    required String key,
    required String agentName,
    required String workspace,
    required String detail,
    required bool canAlways,
  }) async => asked.add(key);

  @override
  Future<void> dismiss(String key) async => dismissed.add(key);

  @override
  Future<void> play(
    SoundEvent event, {
    String? customPath,
    double volume = 50,
  }) async {
    played++;
  }
}

void main() {
  test('multiple completions only notify when a badge changes', () async {
    final activity = WindowActivityController();
    final notifier = _FakeNotifier();
    final controller = SessionNotificationsController(notifier, activity)
      ..focusedTabId = () => 'focused';
    final tabs = List.generate(8, (i) => _FakePane('tab-$i'));
    var changes = 0;
    controller.addListener(() => changes++);

    await Future.wait(tabs.map(controller.turnFinished));
    expect(changes, 8);
    expect(tabs.every((t) => t.unseenFinish), isTrue);

    await Future.wait(tabs.map(controller.turnFinished));
    expect(changes, 8);
    controller.dispose();
    activity.dispose();
    for (final tab in tabs) {
      tab.dispose();
    }
  });

  test('window activity routes completion to OS or in-app sound', () async {
    final activity = WindowActivityController()..blur();
    final notifier = _FakeNotifier();
    final controller = SessionNotificationsController(notifier, activity)
      ..focusedTabId = () => 'focused';
    controller.workspaceName = (_) => 'Workspace';
    final tab = _FakePane('tab');

    await controller.turnFinished(tab);
    expect(notifier.finished, 1);
    expect(notifier.played, 0);

    activity.focus();
    await controller.turnFinished(tab);
    expect(notifier.finished, 1);
    expect(notifier.played, 1);
    controller.dispose();
    activity.dispose();
    tab.dispose();
  });

  test('ilha ativa substitui banner nativo mesmo na aba focada', () async {
    final activity = WindowActivityController()..blur();
    final notifier = _FakeNotifier();
    final controller = SessionNotificationsController(notifier, activity)
      ..focusedTabId = (() => 'tab')
      ..islandAvailable = true;
    final tab = _FakePane('tab');

    await controller.turnFinished(tab);

    expect(tab.unseenFinish, isTrue);
    expect(notifier.finished, 0);
    expect(notifier.played, 1);

    controller.dispose();
    activity.dispose();
    tab.dispose();
  });

  test(
    'pedido de permissão: botões só com a janela fora; some ao decidir',
    () async {
      final activity = WindowActivityController()..blur();
      final notifier = _FakeNotifier();
      final controller = SessionNotificationsController(notifier, activity)
        ..focusedTabId = (() => 'focused')
        ..workspaceName = ((_) => 'ws');
      final tab = _FakePane('t1');

      await controller.permissionAsked(
        askId: 'p1',
        tab: tab,
        detail: 'Bash · npm test',
        canAlways: true,
      );
      expect(notifier.asked, ['ask:p1']);
      await controller.permissionSettled('p1');
      await controller.tabSeen('t1');
      expect(notifier.dismissed, ['ask:p1', 'tab:t1']);

      activity.focus(); // janela na frente: a ilha mostra, só toca o som
      await controller.permissionAsked(
        askId: 'p2',
        tab: tab,
        detail: 'Bash · ls',
        canAlways: false,
      );
      expect(notifier.asked, ['ask:p1']);
      expect(notifier.played, 1);

      controller.islandAvailable = true;
      await controller.permissionAsked(
        askId: 'p3',
        tab: tab,
        detail: 'Bash · pwd',
        canAlways: false,
      );
      expect(notifier.asked, ['ask:p1']);
      expect(notifier.played, 2);
      controller.dispose();
      activity.dispose();
      tab.dispose();
    },
  );
}
