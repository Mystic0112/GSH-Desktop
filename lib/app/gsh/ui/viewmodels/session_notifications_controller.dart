import 'dart:async';

import 'package:gsh_desktop/app/gsh/domain/contracts/notifier.dart';
import 'package:gsh_desktop/app/gsh/ui/session/pane_item.dart';
import 'package:gsh_desktop/app/gsh/ui/session/terminal_session.dart';
import 'package:gsh_desktop/app/core/domain/entities/sound_event.dart';
import 'package:gsh_desktop/app/core/ui/window_activity_controller.dart';
import 'package:gsh_desktop/app/core/utils/platform_kind.dart';
import 'package:flutter/foundation.dart';

/// Avisos de fim de turno: badge na aba, notificação do SO e chime, com as
/// preferências que a `GshPage` empurra do `SettingsController` app-scoped.
///
/// Extraído do `GshViewModel`: o VM só diz *qual sessão* terminou e *qual
/// está em foco*; a matriz foco/janela/preferência mora aqui.
class SessionNotificationsController extends ChangeNotifier {
  SessionNotificationsController(this._notifier, this._windowActivity);

  final Notifier _notifier;
  final WindowActivityController _windowActivity;

  // ---- contexto injetado pelo VM dono (mesma vida page-scoped) -------------

  /// Id da aba que o usuário está olhando (aba ativa da pane focada).
  String? Function()? focusedTabId;

  /// Nome do workspace de uma sessão (vai no corpo da notificação do SO).
  String Function(String projectId)? workspaceName;

  /// A aba tem um pedido de permissão esperando (a notificação com botões
  /// já cobre: a genérica "precisa de você" seria repetida).
  bool Function(String tabId)? hasPendingAsk;

  /// Cliques nas notificações e nos botões delas.
  Stream<NotifierAction> get actions => _notifier.actions;

  // ---- preferências (espelham AppSettings) ---------------------------------

  bool _enabled = true;
  bool _islandAvailable = false;
  Map<SoundEvent, bool> _events = const <SoundEvent, bool>{};
  Map<SoundEvent, String> _overrides = const <SoundEvent, String>{};
  Map<SoundEvent, bool> _onActiveTab = const <SoundEvent, bool>{};
  double _volume = 50;

  set notificationsEnabled(bool value) => _enabled = value;

  set islandAvailable(bool value) => _islandAvailable = value;

  void setSoundPrefs({
    required Map<SoundEvent, bool> events,
    required Map<SoundEvent, String> overrides,
    required Map<SoundEvent, bool> onActiveTab,
    required double volume,
  }) {
    _events = events;
    _overrides = overrides;
    _onActiveTab = onActiveTab;
    _volume = volume;
  }

  bool _soundEnabledFor(SoundEvent event) => _events[event] ?? true;

  /// O bootstrap mantém este estado sincronizado com foco e minimização.
  /// Consultar o plugin nativo a cada fim de turno enfileirava uma chamada
  /// por terminal quando vários agentes terminavam juntos.
  bool get _windowFocused => isMobilePlatform || _windowActivity.isActive;

  /// A janela do GSH está na frente (o usuário está olhando o app).
  bool get windowFocused => _windowFocused;

  /// Badge (ponto na aba) → só se a sessão NÃO for a aba ativa.
  /// Notificação do SO → só se a janela não estiver focada.
  /// Separar as duas responsabilidades evita badge preso: se o usuário já está
  /// na aba, não há nada a marcar — ele verá a resposta ao olhar para a janela.
  ///
  /// Chega aqui tanto o fim de turno (`idle`) quanto o pedido de ação
  /// (`waiting`: permissão/pergunta/plano) — o `onTurnFinished` do terminal
  /// dispara nos dois. O status corrente da sessão decide qual [SoundEvent] é.
  Future<void> turnFinished(PaneItem s) async {
    final actionRequired =
        s is TerminalSession && s.status == TerminalStatus.waiting;
    final event = actionRequired
        ? SoundEvent.actionRequired
        : SoundEvent.turnDone;
    final isActiveTab = _markUnseenIfHidden(s);

    if (!_windowFocused) {
      // A ilha é uma superfície layer-shell independente; ela já mostra os
      // estados e pedidos. Só usa a notificação nativa quando não abriu.
      if (_islandAvailable) {
        await _play(event);
        return;
      }
      // Janela em outro app → notificação do SO (tem som próprio).
      if (!_enabled) return;
      if (actionRequired && (hasPendingAsk?.call(s.id) ?? false)) return;
      final workspace = workspaceName?.call(s.projectId) ?? '';
      if (actionRequired) {
        await _notifier.agentNeedsAction(
          key: 'tab:${s.id}',
          agentName: s.displayTitle,
          workspace: workspace,
        );
      } else {
        await _notifier.agentFinished(
          key: 'tab:${s.id}',
          agentName: s.displayTitle,
          workspace: workspace,
        );
      }
      return;
    }
    // Janela focada → som curto pra chamar atenção. Nunca junto da notificação
    // → não se confunde com o som dela. Aba ativa não toca por padrão (o
    // usuário está olhando a resposta/prompt), a menos que ele tenha ligado
    // "tocar mesmo na aba ativa" pro evento.
    if (isActiveTab && !(_onActiveTab[event] ?? false)) return;
    await _play(event);
  }

  /// Pedido de permissão de um agente de terminal. Janela em outro app →
  /// notificação com Permitir/Sempre/Negar; focada → só o som (a ilha
  /// mostra os botões).
  Future<void> permissionAsked({
    required String askId,
    required PaneItem tab,
    required String detail,
    required bool canAlways,
  }) async {
    if (_windowFocused || _islandAvailable) {
      return _play(SoundEvent.actionRequired);
    }
    if (!_enabled) return;
    await _notifier.permissionAsk(
      key: 'ask:$askId',
      agentName: tab.displayTitle,
      workspace: workspaceName?.call(tab.projectId) ?? '',
      detail: detail,
      canAlways: canAlways,
    );
  }

  /// O pedido foi decidido (na ilha, no terminal, ou a aba fechou).
  Future<void> permissionSettled(String askId) =>
      _notifier.dismiss('ask:$askId');

  /// O usuário viu a aba: a notificação dela já não serve.
  Future<void> tabSeen(String tabId) => _notifier.dismiss('tab:$tabId');

  /// Marca a sessão como "não vista" se ela não é a aba ativa. Devolve `true`
  /// quando **é** a ativa (o chamador decide o som).
  bool _markUnseenIfHidden(PaneItem s) {
    final isActiveTab = s.id == focusedTabId?.call();
    if ((!isActiveTab || !_windowFocused) && !s.unseenFinish) {
      s.markUnseen();
      notifyListeners();
    }
    return isActiveTab;
  }

  Future<void> _play(SoundEvent event) async {
    if (!_soundEnabledFor(event)) return;
    await _notifier.play(event, customPath: _overrides[event], volume: _volume);
  }
}
