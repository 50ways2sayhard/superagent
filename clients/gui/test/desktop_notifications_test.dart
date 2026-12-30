import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/desktop_notifications.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/attention_summary.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/desktop_notification_coordinator.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

class _FakeDesktopNotificationsPort implements DesktopNotificationsPort {
  @override
  bool isSupported;

  final bool? _systemSettingsOverride;
  final bool? _dockBadgeOverride;
  final bool? _autoPermissionRequestOverride;

  @override
  bool get supportsSystemSettings => _systemSettingsOverride ?? isSupported;

  @override
  bool get supportsDockBadge => _dockBadgeOverride ?? isSupported;

  @override
  bool get supportsAutoPermissionRequest =>
      _autoPermissionRequestOverride ?? isSupported;

  NotificationPermissionStatus permissionStatus;
  bool showNotificationResult;

  final List<DesktopNotificationPayload> shownNotifications = [];
  final List<int> dockBadges = [];
  final List<List<String>> removedDeliveredIds = [];
  int getPermissionStatusCalls = 0;
  int openSystemSettingsCalls = 0;
  int requestPermissionCalls = 0;
  int checkPendingClickCalls = 0;

  final StreamController<DesktopNotificationClick> _clicksController =
      StreamController<DesktopNotificationClick>.broadcast();

  _FakeDesktopNotificationsPort({
    this.isSupported = true,
    bool? supportsSystemSettings,
    bool? supportsDockBadge,
    bool? supportsAutoPermissionRequest,
    this.permissionStatus = NotificationPermissionStatus.authorized,
    this.showNotificationResult = true,
  }) : _systemSettingsOverride = supportsSystemSettings,
       _dockBadgeOverride = supportsDockBadge,
       _autoPermissionRequestOverride = supportsAutoPermissionRequest;

  @override
  Stream<DesktopNotificationClick> get clicks => _clicksController.stream;

  void emitClick(DesktopNotificationClick click) {
    _clicksController.add(click);
  }

  @override
  Future<NotificationPermissionStatus> getPermissionStatus() async {
    getPermissionStatusCalls++;
    return permissionStatus;
  }

  @override
  Future<NotificationPermissionStatus> requestPermission() async {
    requestPermissionCalls++;
    permissionStatus = NotificationPermissionStatus.authorized;
    return permissionStatus;
  }

  @override
  Future<bool> showNotification(DesktopNotificationPayload payload) async {
    shownNotifications.add(payload);
    return showNotificationResult;
  }

  @override
  Future<void> setDockBadge(int count) async {
    dockBadges.add(count);
  }

  @override
  Future<void> removeDeliveredNotifications(List<String> ids) async {
    removedDeliveredIds.add(List<String>.from(ids));
  }

  @override
  Future<bool> openSystemSettings() async {
    openSystemSettingsCalls++;
    return true;
  }

  @override
  Future<void> checkPendingClick() async {
    checkPendingClickCalls++;
  }

  @override
  void dispose() {
    unawaited(_clicksController.close());
  }
}

class _DelayedPermissionWebPort extends _FakeDesktopNotificationsPort {
  final Future<NotificationPermissionStatus> _permissionFuture;

  _DelayedPermissionWebPort(this._permissionFuture)
    : super(
        isSupported: true,
        supportsSystemSettings: false,
        supportsDockBadge: false,
        supportsAutoPermissionRequest: false,
      );

  @override
  Future<NotificationPermissionStatus> getPermissionStatus() {
    getPermissionStatusCalls++;
    return _permissionFuture;
  }
}

class _DelayedPlansTransport extends FakeTransport {
  Completer<void>? plansGate;

  @override
  Future<List<PlanSummary>> plans({
    String? project,
    String? status,
    bool includeArchived = false,
  }) async {
    final gate = plansGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    return super.plans(
      project: project,
      status: status,
      includeArchived: includeArchived,
    );
  }
}

TicketSummary _makeTicket(
  String id, {
  required TicketPhase phase,
  String? title,
  String? project = 'superagent',
  int? snoozedUntil,
}) {
  return TicketSummary(
    id: id,
    shortName: id,
    title: title ?? 'Ticket $id',
    project: project,
    phase: phase,
    snoozedUntil: snoozedUntil,
  );
}

PlanSummary _makePlan(
  int id, {
  required PlanStatus status,
  String title = 'Plan title',
  String? project = 'superagent',
  int? snoozedUntil,
}) {
  return PlanSummary(
    id: id,
    slug: 'plan-$id',
    title: title,
    summary: '',
    status: status,
    project: project,
    initiator: 'human',
    version: 1,
    syncToProjectFile: false,
    stepCount: 1,
    expandedStepCount: 0,
    completedTaskCount: 0,
    totalTaskCount: 0,
    backlogTaskCount: 0,
    needsAttentionCount: 0,
    artifactCount: 0,
    roles: const [],
    createdAt: 1000,
    updatedAt: 1000,
    snoozedUntil: snoozedUntil,
  );
}

void main() {
  group('AttentionSummary diffing', () {
    setUp(() {
      debugResetAttentionSummaryCache();
    });

    test('detects newly added unsnoozed tickets, plans, proposals, and human questions', () {
      const now = 1_700_000_000_000;
      final before = computeAttentionSummary(
        tickets: [
          _makeTicket('t-1', phase: TicketPhase.working),
          _makeTicket(
            't-snoozed',
            phase: TicketPhase.personReview,
            snoozedUntil: now + 60_000,
          ),
        ],
        plans: [_makePlan(1, status: PlanStatus.executing)],
        conversationItems: const [],
        nowMs: now,
      );
      expect(before.totalCount, 0);
      expect(before.items, isEmpty);

      final after = computeAttentionSummary(
        tickets: [
          _makeTicket(
            't-1',
            phase: TicketPhase.personReview,
            title: 'Auth middleware refactor',
            project: 'backend',
          ),
          _makeTicket(
            't-2',
            phase: TicketPhase.personFailed,
            title: 'Migration script failed',
            project: 'infra',
          ),
          _makeTicket(
            't-snoozed',
            phase: TicketPhase.personReview,
            snoozedUntil: now + 60_000,
          ),
        ],
        plans: [
          _makePlan(
            1,
            status: PlanStatus.pendingReview,
            title: 'Rollout plan',
            project: 'backend',
          ),
        ],
        conversationItems: [
          const ConversationItemView(
            id: 42,
            at: now,
            speaker: 'router',
            author: 'router',
            text: 'Please confirm',
            proposalCard: ControlProposalCardMeta(
              proposalId: 'prop-1',
              domain: 'roles',
              action: 'update',
              riskLevel: 'L2',
              status: 'pending',
              summary: 'Update reviewer role',
            ),
          ),
          const ConversationItemView(
            id: 43,
            at: now,
            speaker: 'router',
            author: 'router',
            text: 'Question',
            questionCard: QuestionCardMeta(
              questionId: 'q-1',
              callerKind: 'router',
              targetKind: 'human',
              title: 'Pick target branch',
              questions: [
                QuestionItemMeta(id: 'item-1', prompt: 'Which branch?'),
              ],
              status: 'pending',
              createdAt: now,
            ),
          ),
        ],
        nowMs: now,
      );

      final added = diffNewAttentionItems(previous: before, current: after);
      expect(added.map((e) => e.key).toSet(), {
        'ticket:t-1',
        'ticket:t-2',
        'plan:1',
        'proposal:prop-1',
        'question:q-1',
      });

      final ticket1 = after.items['ticket:t-1']!;
      expect(ticket1.kind, AttentionItemKind.ticket);
      expect(ticket1.title, 'Auth middleware refactor');
      expect(ticket1.project, 'backend');

      final prop = after.items['proposal:prop-1']!;
      expect(prop.conversationTargetId, 'conv:42');

      // Repeated identical snapshot yields zero new items.
      expect(diffNewAttentionItems(previous: after, current: after), isEmpty);
    });

    test('buildDesktopNotificationPayload collapses whitespace and caps body length', () {
      final longTitle =
          'Line 1\n\t  Line 2   ${List.filled(60, 'word').join(' ')}';
      final payload = buildDesktopNotificationPayload(
        AttentionItem(
          key: 'ticket:t-long',
          kind: AttentionItemKind.ticket,
          targetId: 't-long',
          title: longTitle,
          subtitle: '  待验收\n详情  ',
          project: '  core\n\tapi  ',
        ),
      );
      expect(payload.subtitle, 'core api');
      expect(payload.body, isNot(contains('\n')));
      expect(payload.body, isNot(contains('\t')));
      expect(payload.body.startsWith('Line 1 Line 2 '), isTrue);
      expect(payload.body.characters.length, lessThanOrEqualTo(160));
      expect(payload.body.endsWith('…'), isTrue);
    });
  });

  group('Preferences persistence', () {
    test('ConnectionStorage and ShellLayoutCubit persist osNotificationsEnabled and dockBadgeEnabled', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);

      final cubit1 = ShellLayoutCubit(storage: storage);
      expect(cubit1.state.osNotificationsEnabled, isTrue);
      expect(cubit1.state.dockBadgeEnabled, isTrue);

      cubit1.setOsNotificationsEnabled(false);
      cubit1.setDockBadgeEnabled(false);
      await Future<void>.delayed(Duration.zero);
      expect(cubit1.state.osNotificationsEnabled, isFalse);
      expect(cubit1.state.dockBadgeEnabled, isFalse);
      await cubit1.close();

      // Reload in a fresh cubit (simulating app restart).
      final cubit2 = ShellLayoutCubit(storage: storage);
      expect(cubit2.state.osNotificationsEnabled, isFalse);
      expect(cubit2.state.dockBadgeEnabled, isFalse);
      await cubit2.close();
    });
  });

  group('MethodChannelDesktopNotificationsPort', () {
    const channel = MethodChannel('superagent/notifications');
    final recordedCalls = <MethodCall>[];

    setUp(() {
      recordedCalls.clear();
      debugDesktopNotificationsSupportedOverride = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            recordedCalls.add(call);
            switch (call.method) {
              case 'getPermissionStatus':
                return 'authorized';
              case 'requestPermission':
                return 'authorized';
              case 'showNotification':
                return true;
              case 'setDockBadge':
                return null;
              case 'openSystemSettings':
                return true;
              case 'consumePendingNotificationClick':
                return null;
              default:
                return null;
            }
          });
    });

    tearDown(() {
      debugDesktopNotificationsSupportedOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('forwards method calls and emits click callbacks', () async {
      final port = MethodChannelDesktopNotificationsPort();
      addTearDown(port.dispose);

      expect(
        await port.getPermissionStatus(),
        NotificationPermissionStatus.authorized,
      );
      expect(
        await port.requestPermission(),
        NotificationPermissionStatus.authorized,
      );
      expect(
        await port.showNotification(
          const DesktopNotificationPayload(
            id: 'ticket:t-9',
            title: 'SuperAgent · 待你决定',
            subtitle: 'superagent',
            body: 'Fix build — 待验收',
            targetKey: 'ticket:t-9',
            targetKind: 'ticket',
            targetId: 't-9',
          ),
        ),
        isTrue,
      );
      await port.setDockBadge(3);
      await port.setDockBadge(0);
      expect(await port.openSystemSettings(), isTrue);

      expect(recordedCalls.map((c) => c.method).toList(), [
        'getPermissionStatus',
        'requestPermission',
        'showNotification',
        'setDockBadge',
        'setDockBadge',
        'openSystemSettings',
      ]);
      expect(recordedCalls[3].arguments, {'count': 3});
      expect(recordedCalls[4].arguments, {'count': 0});

      final clicks = <DesktopNotificationClick>[];
      final sub = port.clicks.listen(clicks.add);
      addTearDown(sub.cancel);

      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            channel.name,
            const StandardMethodCodec().encodeMethodCall(
              const MethodCall('onNotificationClicked', {
                'targetKey': 'ticket:t-9',
                'targetKind': 'ticket',
                'targetId': 't-9',
              }),
            ),
            (_) {},
          );

      expect(clicks, [
        const DesktopNotificationClick(
          targetKey: 'ticket:t-9',
          targetKind: 'ticket',
          targetId: 't-9',
        ),
      ]);

      await port.removeDeliveredNotifications(const ['ticket:t-9']);
      expect(recordedCalls.last.method, 'removeDeliveredNotifications');
      expect(recordedCalls.last.arguments, {
        'ids': ['ticket:t-9'],
      });
    });

    test('capability getters mirror isSupported on MethodChannelDesktopNotificationsPort', () {
      debugDesktopNotificationsSupportedOverride = true;
      final supportedPort = MethodChannelDesktopNotificationsPort();
      addTearDown(supportedPort.dispose);
      expect(supportedPort.isSupported, isTrue);
      expect(supportedPort.supportsSystemSettings, isTrue);
      expect(supportedPort.supportsDockBadge, isTrue);
      expect(supportedPort.supportsAutoPermissionRequest, isTrue);

      debugDesktopNotificationsSupportedOverride = false;
      final unsupportedPort = MethodChannelDesktopNotificationsPort();
      addTearDown(unsupportedPort.dispose);
      expect(unsupportedPort.isSupported, isFalse);
      expect(unsupportedPort.supportsSystemSettings, isFalse);
      expect(unsupportedPort.supportsDockBadge, isFalse);
      expect(unsupportedPort.supportsAutoPermissionRequest, isFalse);
    });

    test('buffers clicks when no listener is attached and replays on checkPendingClick()', () async {
      Map<String, Object?>? nativePending = const {
        'targetKey': 'plan:12',
        'targetKind': 'plan',
        'targetId': '12',
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            recordedCalls.add(call);
            if (call.method == 'consumePendingNotificationClick') {
              final next = nativePending;
              nativePending = null;
              return next;
            }
            return null;
          });

      final port = MethodChannelDesktopNotificationsPort();
      addTearDown(port.dispose);

      // 1. Native invokes onNotificationClicked while broadcast stream has zero listeners.
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            channel.name,
            const StandardMethodCodec().encodeMethodCall(
              const MethodCall('onNotificationClicked', {
                'targetKey': 'ticket:t-buffered',
                'targetKind': 'ticket',
                'targetId': 't-buffered',
              }),
            ),
            (_) {},
          );

      // 2. Listener attaches later and calls checkPendingClick() -> replays both
      //    Dart-buffered click and native pending click.
      final received = <DesktopNotificationClick>[];
      final sub = port.clicks.listen(received.add);
      addTearDown(sub.cancel);

      await port.checkPendingClick();
      await Future<void>.delayed(Duration.zero);
      expect(received, const [
        DesktopNotificationClick(
          targetKey: 'ticket:t-buffered',
          targetKind: 'ticket',
          targetId: 't-buffered',
        ),
        DesktopNotificationClick(
          targetKey: 'plan:12',
          targetKind: 'plan',
          targetId: '12',
        ),
      ]);
    });
  });

  group('SuperAgentGuiApp & DesktopNotificationCoordinator integration', () {
    testWidgets(
      'AppLifecycleState.inactive marks unfocused, posts one banner per new attention ticket, deduplicates, syncs dock badge, and deep-links on click',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final transport = FakeTransport();
        transport.currentTickets = [
          _makeTicket(
            't-100',
            phase: TicketPhase.working,
            title: 'Auth middleware refactor',
            project: 'core-api',
          ),
        ];
        transport.currentPlans = [
          const PlanDetailView(
            id: 7,
            slug: 'plan-7',
            title: 'Release v0.7',
            status: PlanStatus.executing,
            project: 'core-api',
            createdAt: 1000,
            updatedAt: 1000,
          ),
        ];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final layoutCubit = ShellLayoutCubit();
        final boardCubit = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: boardCubit,
        );
        final plansBloc = PlansBloc(connection: conn);
        final notifications = _FakeDesktopNotificationsPort();

        addTearDown(() {
          conn.close();
          layoutCubit.close();
          boardCubit.close();
          detailBloc.close();
          plansBloc.close();
          notifications.dispose();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn,
            layoutCubit: layoutCubit,
            ticketBoardCubit: boardCubit,
            ticketDetailBloc: detailBloc,
            plansBloc: plansBloc,
            desktopNotifications: notifications,
          ),
        );

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        expect(conn.state.isConnected, isTrue);
        expect(conn.state.isForeground, isTrue);
        expect(notifications.shownNotifications, isEmpty);
        expect(notifications.dockBadges.last, 0);

        // 1. Focused transition updates dock badge without posting OS banner.
        transport.currentTickets = [
          _makeTicket(
            't-100',
            phase: TicketPhase.personReview,
            title: 'Auth middleware refactor',
            project: 'core-api',
          ),
        ];
        transport.emitHubChange('ticket', ticketId: 't-100');
        await tester.pumpAndSettle();

        expect(notifications.dockBadges.last, 1);
        expect(notifications.shownNotifications, isEmpty);

        // 2. Window loses focus via AppLifecycleState.inactive:
        //    WindowFocusNotifier becomes false (enabling OS banners) while
        //    ConnectionBloc stays foreground so Hub sync keeps running.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(conn.state.isForeground, isTrue);

        // 3. While unfocused, a new ticket transitions into person/answer -> posts 1 banner.
        transport.currentTickets = [
          _makeTicket(
            't-100',
            phase: TicketPhase.personReview,
            title: 'Auth middleware refactor',
            project: 'core-api',
          ),
          _makeTicket(
            't-200',
            phase: TicketPhase.personAnswer,
            title: 'Database migration review',
            project: 'payments',
          ),
        ];
        transport.emitHubChange('ticket', ticketId: 't-200');
        await tester.pumpAndSettle();

        expect(notifications.dockBadges.last, 2);
        expect(notifications.shownNotifications, hasLength(1));
        final sent = notifications.shownNotifications.single;
        expect(sent.targetKey, 'ticket:t-200');
        expect(sent.subtitle, 'payments');
        expect(sent.body, contains('Database migration review'));

        // 4. Repeated updates for the same ticket do not spam duplicate banners.
        transport.currentTickets = [
          _makeTicket(
            't-100',
            phase: TicketPhase.personReview,
            title: 'Auth middleware refactor',
            project: 'core-api',
          ),
          _makeTicket(
            't-200',
            phase: TicketPhase.personBlocked,
            title: 'Database migration review',
            project: 'payments',
          ),
        ];
        transport.emitHubChange('ticket', ticketId: 't-200');
        await tester.pumpAndSettle();
        expect(notifications.shownNotifications, hasLength(1));

        // 5. Disabling OS banners stops new banners immediately.
        layoutCubit.setOsNotificationsEnabled(false);
        await tester.pump();
        transport.currentTickets = [
          ...transport.currentTickets,
          _makeTicket(
            't-300',
            phase: TicketPhase.personFailed,
            title: 'Nightly build failed',
            project: 'ci',
          ),
        ];
        transport.emitHubChange('ticket', ticketId: 't-300');
        await tester.pumpAndSettle();
        expect(notifications.shownNotifications, hasLength(1));
        expect(notifications.dockBadges.last, 3);

        // 6. Disabling dock badges immediately clears dock badge to 0.
        layoutCubit.setDockBadgeEnabled(false);
        await tester.pump();
        expect(notifications.dockBadges.last, 0);

        // Re-enable dock badge -> restores live count (3).
        layoutCubit.setDockBadgeEnabled(true);
        await tester.pump();
        expect(notifications.dockBadges.last, 3);

        // 7. Clicking a ticket banner opens that ticket in the detail view.
        notifications.emitClick(
          const DesktopNotificationClick(
            targetKey: 'ticket:t-200',
            targetKind: 'ticket',
            targetId: 't-200',
          ),
        );
        await tester.pumpAndSettle();
        expect(detailBloc.state.ticket?.id, 't-200');

        // 8. Clicking a plan banner navigates to Work -> Plans and selects the plan.
        notifications.emitClick(
          const DesktopNotificationClick(
            targetKey: 'plan:7',
            targetKind: 'plan',
            targetId: '7',
          ),
        );
        await tester.pumpAndSettle();
        expect(layoutCubit.state.section, NavSection.work);
        expect(layoutCubit.state.boardViewMode, 'plans');
        expect(plansBloc.state.selectedPlanId, 7);

        // 9. Returning to resumed restores foreground state.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(conn.state.isForeground, isTrue);

        // 10. Clearing all attention items resets dock badge to 0.
        transport.currentTickets = [
          _makeTicket('t-100', phase: TicketPhase.ended),
          _makeTicket('t-200', phase: TicketPhase.ended),
          _makeTicket('t-300', phase: TicketPhase.ended),
        ];
        transport.emitHubChange('ticket', ticketId: 't-300');
        await tester.pumpAndSettle();
        expect(notifications.dockBadges.last, 0);
      },
    );

    testWidgets(
      'Settings > App & Hub > Notifications renders permission status, toggles, and test notification button',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final storage = ConnectionStorage(prefs);

        final transport = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        final notifications = _FakeDesktopNotificationsPort(
          isSupported: true,
          permissionStatus: NotificationPermissionStatus.authorized,
        );

        addTearDown(() {
          conn.close();
          layoutCubit.close();
          notifications.dispose();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn,
            layoutCubit: layoutCubit,
            desktopNotifications: notifications,
          ),
        );

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        layoutCubit.openSettings(NavSection.appearance);
        await tester.pumpAndSettle();

        // Notifications nav item appears under App & Hub.
        final navItem = find.byKey(const Key('shell.nav.notifications'));
        expect(navItem, findsOneWidget);
        await tester.tap(navItem);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.notificationsSettingsStage')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.settings.notificationPermissionBadge')),
          findsOneWidget,
        );
        expect(find.text('已授权'), findsOneWidget);
        expect(find.text('打开系统设置'), findsOneWidget);

        // Toggle OS notifications off.
        await tester.tap(
          find.byKey(const Key('shell.settings.osNotificationsSwitch')),
        );
        await tester.pumpAndSettle();
        expect(layoutCubit.state.osNotificationsEnabled, isFalse);
        expect(storage.loadOsNotificationsEnabled(), isFalse);

        // Toggle dock badge off.
        await tester.tap(
          find.byKey(const Key('shell.settings.dockBadgeSwitch')),
        );
        await tester.pumpAndSettle();
        expect(layoutCubit.state.dockBadgeEnabled, isFalse);
        expect(storage.loadDockBadgeEnabled(), isFalse);

        // Send test notification.
        await tester.tap(
          find.byKey(const Key('shell.settings.sendTestNotificationButton')),
        );
        await tester.pumpAndSettle();
        expect(notifications.shownNotifications, hasLength(1));
        expect(notifications.shownNotifications.single.isTest, isTrue);

        // Open System Settings action.
        await tester.tap(
          find.byKey(const Key('shell.settings.notificationPermissionAction')),
        );
        await tester.pumpAndSettle();
        expect(notifications.openSystemSettingsCalls, 1);

        // Narrow viewport check (390x600) — must render without overflow.
        tester.view.physicalSize = const Size(390, 600);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.notificationsSettingsStage')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Hydration gate suppresses banners during unfocused initial connect even when tickets arrive before plans, then notifies on new items and clears delivered on resolve',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final transport = _DelayedPlansTransport();
        final plansGate = Completer<void>();
        transport.plansGate = plansGate;
        // Pre-existing attention items including a planning ticket covered by a plan.
        transport.currentTickets = [
          _makeTicket(
            't-plan',
            phase: TicketPhase.personReview,
            title: 'Plan ticket',
            project: 'core',
          ),
          _makeTicket(
            't-existing',
            phase: TicketPhase.personAnswer,
            title: 'Existing question ticket',
            project: 'core',
          ),
        ];
        transport.currentPlans = [
          const PlanDetailView(
            id: 9,
            slug: 'plan-9',
            title: 'Rollout plan',
            status: PlanStatus.pendingReview,
            project: 'core',
            planningTicketId: 't-plan',
            createdAt: 1000,
            updatedAt: 1000,
          ),
        ];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final layoutCubit = ShellLayoutCubit();
        final boardCubit = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: boardCubit,
        );
        final plansBloc = PlansBloc(connection: conn);
        final notifications = _FakeDesktopNotificationsPort();

        addTearDown(() {
          if (!plansGate.isCompleted) plansGate.complete();
          conn.close();
          layoutCubit.close();
          boardCubit.close();
          detailBloc.close();
          plansBloc.close();
          notifications.dispose();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn,
            layoutCubit: layoutCubit,
            ticketBoardCubit: boardCubit,
            ticketDetailBloc: detailBloc,
            plansBloc: plansBloc,
            desktopNotifications: notifications,
          ),
        );

        // Unfocus window BEFORE connecting.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        // Let MainSessionBloc + TicketBoardCubit finish while PlansBloc is still gated.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(notifications.shownNotifications, isEmpty);
        // Dock badge updates silently during hydration (2 tickets before plan deduplication).
        expect(notifications.dockBadges.last, 2);

        // Now complete PlansBloc hydration -> coveredPlanningTicketIds deduplicates t-plan,
        // still ZERO banners emitted!
        plansGate.complete();
        await tester.pumpAndSettle();
        expect(notifications.shownNotifications, isEmpty);
        expect(notifications.dockBadges.last, 2);

        // A genuinely new attention item arriving AFTER hydration fires 1 banner.
        transport.currentTickets = [
          ...transport.currentTickets,
          _makeTicket(
            't-brand-new',
            phase: TicketPhase.personFailed,
            title: 'Deploy failed',
            project: 'infra',
          ),
        ];
        transport.emitHubChange('ticket', ticketId: 't-brand-new');
        await tester.pumpAndSettle();
        expect(notifications.shownNotifications, hasLength(1));
        expect(
          notifications.shownNotifications.single.targetKey,
          'ticket:t-brand-new',
        );
        expect(notifications.dockBadges.last, 3);

        // Resolving the notified ticket removes its delivered notification.
        transport.currentTickets = [
          transport.currentTickets[0],
          transport.currentTickets[1],
          _makeTicket(
            't-brand-new',
            phase: TicketPhase.ended,
            project: 'infra',
          ),
        ];
        transport.emitHubChange('ticket', ticketId: 't-brand-new');
        await tester.pumpAndSettle();
        expect(notifications.dockBadges.last, 2);
        expect(
          notifications.removedDeliveredIds.expand((e) => e),
          contains('ticket:t-brand-new'),
        );
      },
    );

    testWidgets(
      'Disconnect, switchingHub, and coordinator dispose clear dock badge to 0',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final transport = FakeTransport();
        transport.currentTickets = [
          _makeTicket('t-1', phase: TicketPhase.personReview),
        ];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final layoutCubit = ShellLayoutCubit();
        final boardCubit = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: boardCubit,
        );
        final plansBloc = PlansBloc(connection: conn);
        final notifications = _FakeDesktopNotificationsPort();

        addTearDown(() {
          conn.close();
          layoutCubit.close();
          boardCubit.close();
          detailBloc.close();
          plansBloc.close();
          notifications.dispose();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn,
            layoutCubit: layoutCubit,
            ticketBoardCubit: boardCubit,
            ticketDetailBloc: detailBloc,
            plansBloc: plansBloc,
            desktopNotifications: notifications,
          ),
        );

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();
        expect(notifications.dockBadges.last, 1);

        // switchingHub unmounts LobeShellView -> dispose() resets dock badge to 0.
        conn.add(const ConnectionSwitchRequested());
        await tester.pumpAndSettle();
        expect(notifications.dockBadges.last, 0);

        // Reconnect restores badge to 1, then disconnect clears badge to 0.
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();
        expect(notifications.dockBadges.last, 1);

        conn.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();
        expect(notifications.dockBadges.last, 0);
      },
    );

    testWidgets(
      'Auto-requests permission once from notDetermined, does not suppress retry when showNotification returns false, and navigates proposal/question clicks (with empty-string fallback and QuickSearch close)',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final transport = FakeTransport()..currentTickets = const [];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final layoutCubit = ShellLayoutCubit();
        final boardCubit = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: boardCubit,
        );
        final plansBloc = PlansBloc(connection: conn);
        final notifications = _FakeDesktopNotificationsPort(
          permissionStatus: NotificationPermissionStatus.notDetermined,
          showNotificationResult: false,
        );

        addTearDown(() {
          conn.close();
          layoutCubit.close();
          boardCubit.close();
          detailBloc.close();
          plansBloc.close();
          notifications.dispose();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn,
            layoutCubit: layoutCubit,
            ticketBoardCubit: boardCubit,
            ticketDetailBloc: detailBloc,
            plansBloc: plansBloc,
            desktopNotifications: notifications,
          ),
        );

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        // Coordinator automatically requested permission once from notDetermined.
        expect(notifications.requestPermissionCalls, 1);

        // Unfocus and trigger a new ticket while showNotification returns false.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        transport.currentTickets = [
          _makeTicket('t-fail-once', phase: TicketPhase.personReview),
        ];
        transport.emitHubChange('ticket', ticketId: 't-fail-once');
        await tester.pumpAndSettle();
        expect(notifications.shownNotifications, hasLength(1));

        // Removing the ticket should NOT call removeDeliveredNotifications since
        // failed delivery was never recorded in _notifiedKeys.
        transport.currentTickets = const [];
        transport.emitHubChange('ticket', ticketId: 't-fail-once');
        await tester.pumpAndSettle();
        expect(notifications.removedDeliveredIds, isEmpty);

        // Navigate away to Work, then click a proposal notification with empty
        // targetKind/targetId (forcing targetKey fallback) and conversationTargetId.
        layoutCubit.openWork();
        await tester.pumpAndSettle();
        notifications.emitClick(
          const DesktopNotificationClick(
            targetKey: 'proposal:prop-1',
            targetKind: '',
            targetId: '',
            conversationTargetId: 'conv:42',
          ),
        );
        await tester.pumpAndSettle();
        expect(layoutCubit.state.section, NavSection.workbench);

        // Navigate away to Work, then click a question notification without
        // conversationTargetId -> opens workbench.
        layoutCubit.openWork();
        await tester.pumpAndSettle();
        notifications.emitClick(
          const DesktopNotificationClick(
            targetKey: 'question:q-1',
            targetKind: 'question',
            targetId: 'q-1',
          ),
        );
        await tester.pumpAndSettle();
        expect(layoutCubit.state.section, NavSection.workbench);
      },
    );

    testWidgets(
      'Settings UI handles notDetermined, denied (no false-positive test toast + resume refresh), and unsupported states',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // 1. Denied state: test notification must not send or claim success;
        //    AppLifecycleState.resumed refreshes permission status.
        final transport1 = FakeTransport();
        final conn1 = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport1,
        );
        final layout1 = ShellLayoutCubit();
        final portDenied = _FakeDesktopNotificationsPort(
          isSupported: true,
          permissionStatus: NotificationPermissionStatus.denied,
        );
        addTearDown(() {
          conn1.close();
          layout1.close();
          portDenied.dispose();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn1,
            layoutCubit: layout1,
            desktopNotifications: portDenied,
          ),
        );
        conn1.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();
        layout1.openSettings(NavSection.notifications);
        await tester.pumpAndSettle();

        expect(find.text('已拒绝'), findsOneWidget);
        expect(find.text('打开系统设置'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('shell.settings.sendTestNotificationButton')),
        );
        await tester.pumpAndSettle();
        expect(portDenied.shownNotifications, isEmpty);
        expect(find.text('已发送测试通知'), findsNothing);

        // User grants permission in System Settings and returns to SuperAgent.
        portDenied.permissionStatus = NotificationPermissionStatus.authorized;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('已授权'), findsOneWidget);

        // 2. notDetermined state: shows 未授权 and 请求权限 button.
        portDenied.permissionStatus =
            NotificationPermissionStatus.notDetermined;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('未授权'), findsOneWidget);
        expect(find.text('请求权限'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('shell.settings.notificationPermissionAction')),
        );
        await tester.pumpAndSettle();
        expect(portDenied.requestPermissionCalls, 1);
        expect(find.text('已授权'), findsOneWidget);

        // 3. Unsupported state: shows platform-accurate unsupported badge.
        portDenied.isSupported = false;
        portDenied.permissionStatus = NotificationPermissionStatus.unsupported;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('当前平台不支持'), findsOneWidget);
      },
    );

    test('Web permission mapping and notification body formatting', () {
      expect(
        NotificationPermissionStatus.fromWebPermission('granted'),
        NotificationPermissionStatus.authorized,
      );
      expect(
        NotificationPermissionStatus.fromWebPermission('denied'),
        NotificationPermissionStatus.denied,
      );
      expect(
        NotificationPermissionStatus.fromWebPermission('default'),
        NotificationPermissionStatus.notDetermined,
      );
      expect(
        NotificationPermissionStatus.fromWebPermission('  granted  '),
        NotificationPermissionStatus.authorized,
      );
      expect(
        NotificationPermissionStatus.fromWebPermission('unknown'),
        NotificationPermissionStatus.unsupported,
      );
      expect(
        NotificationPermissionStatus.fromWebPermission(null),
        NotificationPermissionStatus.unsupported,
      );

      expect(
        formatWebNotificationBody(
          const DesktopNotificationPayload(
            id: 'ticket:1',
            title: 'SuperAgent · 待你决定',
            subtitle: 'backend',
            body: 'Review PR #42',
          ),
        ),
        'backend · Review PR #42',
      );
      expect(
        formatWebNotificationBody(
          const DesktopNotificationPayload(
            id: 'ticket:2',
            title: 'SuperAgent · 待你决定',
            body: 'Review PR #42',
          ),
        ),
        'Review PR #42',
      );
      expect(
        formatWebNotificationBody(
          const DesktopNotificationPayload(
            id: 'ticket:3',
            title: 'SuperAgent · 待你决定',
            subtitle: 'backend',
            body: '   ',
          ),
        ),
        'backend',
      );

      const noop = NoopDesktopNotificationsPort();
      expect(noop.isSupported, isFalse);
      expect(noop.supportsSystemSettings, isFalse);
      expect(noop.supportsDockBadge, isFalse);
      expect(noop.supportsAutoPermissionRequest, isFalse);
    });

    test('WebDesktopNotificationsPort lifecycle: capabilities, token overwrite safety, onerror/onclose/onclick handler cleanup, buffering, remove, and dispose', () async {
      var supported = true;
      String? permission = 'default';
      Future<String?> Function() requestPermissionHandler = () async {
        permission = 'granted';
        return permission;
      };
      var focusCount = 0;
      final created =
          <
            ({
              String title,
              String body,
              String tag,
              void Function() onClick,
              void Function() onClose,
              void Function() onError,
              List<String> events,
            })
          >[];

      final port = WebDesktopNotificationsPort(
        driver: WebNotificationsDriver(
          isSupported: () => supported,
          getPermission: () => permission,
          requestPermission: () => requestPermissionHandler(),
          focusWindow: () => focusCount++,
          createNotification:
              ({
                required title,
                required body,
                required tag,
                required onClick,
                required onClose,
                required onError,
              }) {
                final events = <String>[];
                created.add((
                  title: title,
                  body: body,
                  tag: tag,
                  onClick: onClick,
                  onClose: onClose,
                  onError: onError,
                  events: events,
                ));
                return (
                  clearHandlers: () => events.add('clearHandlers'),
                  close: () {
                    events.add('clearHandlers');
                    events.add('close');
                  },
                );
              },
        ),
      );
      addTearDown(port.dispose);

      // Capabilities are always false on Web.
      expect(port.isSupported, isTrue);
      expect(port.supportsSystemSettings, isFalse);
      expect(port.supportsDockBadge, isFalse);
      expect(port.supportsAutoPermissionRequest, isFalse);
      expect(await port.openSystemSettings(), isFalse);
      await port.setDockBadge(5);

      // Permission status + requestPermission + error fallback.
      expect(
        await port.getPermissionStatus(),
        NotificationPermissionStatus.notDetermined,
      );
      expect(
        await port.showNotification(
          const DesktopNotificationPayload(
            id: 't-ungranted',
            title: 'Title',
            body: 'Body',
          ),
        ),
        isFalse,
      );
      expect(created, isEmpty);

      requestPermissionHandler = () async => throw StateError('blocked');
      expect(
        await port.requestPermission(),
        NotificationPermissionStatus.notDetermined,
      );

      requestPermissionHandler = () async {
        permission = 'granted';
        return permission;
      };
      expect(
        await port.requestPermission(),
        NotificationPermissionStatus.authorized,
      );

      // Show notification #1 then overwrite with same ID -> old closed & handlers cleared.
      expect(
        await port.showNotification(
          const DesktopNotificationPayload(
            id: 'ticket:1',
            title: 'SuperAgent',
            subtitle: 'api',
            body: 'First',
            targetKey: 'ticket:1',
            targetKind: 'ticket',
            targetId: '1',
          ),
        ),
        isTrue,
      );
      expect(created, hasLength(1));
      expect(created[0].body, 'api · First');
      expect(created[0].tag, 'ticket:1');
      expect(port.debugActiveNotificationCount, 1);

      expect(
        await port.showNotification(
          const DesktopNotificationPayload(
            id: 'ticket:1',
            title: 'SuperAgent',
            body: 'Second',
            targetKey: 'ticket:1',
            targetKind: 'ticket',
            targetId: '1',
          ),
        ),
        isTrue,
      );
      expect(created, hasLength(2));
      expect(created[0].events, ['clearHandlers', 'close']);
      expect(port.debugActiveNotificationCount, 1);

      // Stale onClose / onError from superseded notification #1 must NOT remove #2.
      created[0].onClose();
      created[0].onError();
      expect(port.debugActiveNotificationCount, 1);

      // onError on active notification #2 clears handlers and removes entry.
      created[1].onError();
      expect(created[1].events, ['clearHandlers']);
      expect(port.debugActiveNotificationCount, 0);

      // Show notification #3, click while no listener is attached -> buffers click,
      // focuses window, clears handlers & closes, removes entry, replays on checkPendingClick.
      expect(
        await port.showNotification(
          const DesktopNotificationPayload(
            id: 'ticket:3',
            title: 'SuperAgent',
            body: 'Click me',
            targetKey: 'ticket:3',
            targetKind: 'ticket',
            targetId: '3',
          ),
        ),
        isTrue,
      );
      expect(port.debugActiveNotificationCount, 1);
      created[2].onClick();
      expect(focusCount, 1);
      expect(created[2].events, ['clearHandlers', 'close']);
      expect(port.debugActiveNotificationCount, 0);

      final receivedClicks = <DesktopNotificationClick>[];
      final sub = port.clicks.listen(receivedClicks.add);
      addTearDown(sub.cancel);
      await port.checkPendingClick();
      await Future<void>.delayed(Duration.zero);
      expect(receivedClicks, const [
        DesktopNotificationClick(
          targetKey: 'ticket:3',
          targetKind: 'ticket',
          targetId: '3',
        ),
      ]);

      // Show notifications #4 and #5: onClose cleans up #4, removeDeliveredNotifications cleans up #5.
      await port.showNotification(
        const DesktopNotificationPayload(id: 'n-4', title: 'T', body: '4'),
      );
      await port.showNotification(
        const DesktopNotificationPayload(id: 'n-5', title: 'T', body: '5'),
      );
      await port.showNotification(
        const DesktopNotificationPayload(id: 'n-6', title: 'T', body: '6'),
      );
      expect(port.debugActiveNotificationCount, 3);

      created[3].onClose();
      expect(created[3].events, ['clearHandlers']);
      expect(port.debugActiveNotificationCount, 2);

      await port.removeDeliveredNotifications(const ['n-5']);
      expect(created[4].events, ['clearHandlers', 'close']);
      expect(port.debugActiveNotificationCount, 1);

      // Unsupported state returns unsupported/false.
      supported = false;
      expect(
        await port.getPermissionStatus(),
        NotificationPermissionStatus.unsupported,
      );
      expect(
        await port.requestPermission(),
        NotificationPermissionStatus.unsupported,
      );
      expect(
        await port.showNotification(
          const DesktopNotificationPayload(id: 'n-7', title: 'T', body: '7'),
        ),
        isFalse,
      );

      // dispose() clears handlers & closes remaining active notification (#6).
      port.dispose();
      expect(created[5].events, ['clearHandlers', 'close']);
      expect(port.debugActiveNotificationCount, 0);
    });

    testWidgets(
      'Web Settings UI preserves synchronous requestPermission on test send, avoids loading hint flash, and renders authorized & unsupported hints',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // 1. Loading state must NOT flash the unauthorized hint while awaiting permission.
        final permissionGate = Completer<NotificationPermissionStatus>();
        final delayedPort = _DelayedPermissionWebPort(permissionGate.future);
        final transport1 = FakeTransport();
        final conn1 = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport1,
        );
        final layout1 = ShellLayoutCubit();
        addTearDown(() {
          if (!permissionGate.isCompleted) {
            permissionGate.complete(NotificationPermissionStatus.authorized);
          }
          conn1.close();
          layout1.close();
          delayedPort.dispose();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn1,
            layoutCubit: layout1,
            desktopNotifications: delayedPort,
          ),
        );
        conn1.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();
        layout1.openSettings(NavSection.notifications);
        await tester.pump();
        await tester.pump();

        expect(find.text('检测中'), findsOneWidget);
        expect(find.text('授予浏览器通知权限后，切换标签页也能收到提醒。'), findsNothing);
        expect(
          find.byKey(const Key('shell.settings.notificationPermissionHint')),
          findsNothing,
        );

        // Once permission resolves to authorized, show authorized hint copy.
        permissionGate.complete(NotificationPermissionStatus.authorized);
        await tester.pumpAndSettle();
        expect(find.text('已授权'), findsOneWidget);
        expect(find.text('已授予浏览器通知权限，切换标签页也能收到提醒。'), findsOneWidget);

        // 2. When notDetermined on Web, tapping "发送测试通知" must call
        //    requestPermission() directly without awaiting getPermissionStatus() first.
        final webPortNotDetermined = _FakeDesktopNotificationsPort(
          isSupported: true,
          supportsSystemSettings: false,
          supportsDockBadge: false,
          supportsAutoPermissionRequest: false,
          permissionStatus: NotificationPermissionStatus.notDetermined,
        );
        final transport2 = FakeTransport();
        final conn2 = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport2,
        );
        final layout2 = ShellLayoutCubit();
        addTearDown(() {
          conn2.close();
          layout2.close();
          webPortNotDetermined.dispose();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn2,
            layoutCubit: layout2,
            desktopNotifications: webPortNotDetermined,
          ),
        );
        conn2.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();
        layout2.openSettings(NavSection.notifications);
        await tester.pumpAndSettle();

        final getStatusCallsBeforeTestSend =
            webPortNotDetermined.getPermissionStatusCalls;
        await tester.tap(
          find.byKey(const Key('shell.settings.sendTestNotificationButton')),
        );
        await tester.pumpAndSettle();

        expect(
          webPortNotDetermined.getPermissionStatusCalls,
          getStatusCallsBeforeTestSend,
          reason: 'Web test notification must call requestPermission() synchronously without awaiting getPermissionStatus() first',
        );
        expect(webPortNotDetermined.requestPermissionCalls, 1);
        expect(webPortNotDetermined.shownNotifications, hasLength(1));
        expect(
          webPortNotDetermined.shownNotifications.single.body,
          contains('浏览器通知投递正常'),
        );

        // 3. Unsupported Web context renders browser-specific unsupported badge and hint.
        final unsupportedWebPort = WebDesktopNotificationsPort(
          driver: WebNotificationsDriver(isSupported: () => false),
        );
        final transport3 = FakeTransport();
        final conn3 = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport3,
        );
        final layout3 = ShellLayoutCubit();
        addTearDown(() {
          conn3.close();
          layout3.close();
          unsupportedWebPort.dispose();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn3,
            layoutCubit: layout3,
            desktopNotifications: unsupportedWebPort,
          ),
        );
        conn3.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();
        layout3.openSettings(NavSection.notifications);
        await tester.pumpAndSettle();

        expect(find.text('浏览器通知权限'), findsOneWidget);
        expect(find.text('当前浏览器不支持'), findsOneWidget);
        expect(
          find.text('需要 HTTPS 或 localhost 安全上下文且浏览器支持通知 API。'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Web-capability port skips auto-request & dock badge, renders browser Settings UI, handles denied refresh hint, and dispatches test notification',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final transport = FakeTransport()
          ..currentTickets = [
            _makeTicket('t-web-1', phase: TicketPhase.personReview),
          ];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final layoutCubit = ShellLayoutCubit();
        final webPort = _FakeDesktopNotificationsPort(
          isSupported: true,
          supportsSystemSettings: false,
          supportsDockBadge: false,
          supportsAutoPermissionRequest: false,
          permissionStatus: NotificationPermissionStatus.notDetermined,
        );

        addTearDown(() {
          conn.close();
          layoutCubit.close();
          webPort.dispose();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn,
            layoutCubit: layoutCubit,
            desktopNotifications: webPort,
          ),
        );

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        // Coordinator must NOT auto-request permission or set dock badges on Web.
        expect(webPort.requestPermissionCalls, 0);
        expect(webPort.dockBadges, isEmpty);

        layoutCubit.openSettings(NavSection.notifications);
        await tester.pumpAndSettle();

        // Browser labels rendered; macOS dock badge row hidden.
        expect(find.text('浏览器通知权限'), findsOneWidget);
        expect(find.text('macOS 通知权限'), findsNothing);
        expect(find.text('未授权'), findsOneWidget);
        expect(find.text('请求权限'), findsOneWidget);
        expect(find.text('授予浏览器通知权限后，切换标签页也能收到提醒。'), findsOneWidget);
        expect(
          find.text('当任务或计划需要你输入时发送浏览器通知，点击通知将聚焦当前标签页与对应条目。'),
          findsOneWidget,
        );
        expect(find.text('发送一条示例浏览器通知，确认通知横幅正常显示。'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.settings.dockBadgeSwitch')),
          findsNothing,
        );
        expect(find.text('程序坞图标角标计数'), findsNothing);

        // Request permission button is enabled and requests browser permission.
        await tester.tap(
          find.byKey(const Key('shell.settings.notificationPermissionAction')),
        );
        await tester.pumpAndSettle();
        expect(webPort.requestPermissionCalls, 1);
        expect(find.text('已授权'), findsOneWidget);
        expect(find.text('刷新状态'), findsOneWidget);

        // Test notification button is enabled and dispatches test notification.
        await tester.tap(
          find.byKey(const Key('shell.settings.sendTestNotificationButton')),
        );
        await tester.pumpAndSettle();
        expect(webPort.shownNotifications, hasLength(1));
        expect(webPort.shownNotifications.single.isTest, isTrue);

        // Denied state shows browser site-settings guidance and refresh button.
        webPort.permissionStatus = NotificationPermissionStatus.denied;
        final callsBeforeRefresh = webPort.getPermissionStatusCalls;
        await tester.tap(
          find.byKey(const Key('shell.settings.notificationPermissionAction')),
        );
        await tester.pumpAndSettle();
        expect(webPort.openSystemSettingsCalls, 0);
        expect(
          webPort.getPermissionStatusCalls,
          greaterThan(callsBeforeRefresh),
        );
        expect(find.text('已拒绝'), findsOneWidget);
        expect(find.text('刷新状态'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.settings.notificationPermissionHint')),
          findsOneWidget,
        );
        expect(find.textContaining('站点设置'), findsOneWidget);

        // Narrow viewport check (390x600) — must render without overflow.
        tester.view.physicalSize = const Size(390, 600);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.notificationsSettingsStage')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'ticket.activity bursts trigger zero computeAttentionSummary scans',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        debugResetAttentionSummaryCache();
        final transport = FakeTransport();
        transport.currentTickets = [
          _makeTicket('t-act', phase: TicketPhase.working),
        ];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final layoutCubit = ShellLayoutCubit();
        final boardCubit = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: boardCubit,
        );
        final plansBloc = PlansBloc(connection: conn);
        final notifications = _FakeDesktopNotificationsPort();

        addTearDown(() {
          conn.close();
          layoutCubit.close();
          boardCubit.close();
          detailBloc.close();
          plansBloc.close();
          notifications.dispose();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn,
            layoutCubit: layoutCubit,
            ticketBoardCubit: boardCubit,
            ticketDetailBloc: detailBloc,
            plansBloc: plansBloc,
            desktopNotifications: notifications,
          ),
        );

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        final baselineComputes = debugAttentionSummaryComputeCount;
        for (var i = 1; i <= 25; i++) {
          transport.emitHubChange(
            'ticket.activity',
            ticketId: 't-act',
            activity: TicketActivity(
              id: i,
              assignmentId: 'A-1',
              kind: 'tool',
              text: 'Step $i',
              at: 1_700_000_000_000 + i * 1000,
            ),
          );
        }
        await tester.pumpAndSettle();

        expect(debugAttentionSummaryComputeCount, baselineComputes);
      },
    );
  });
}
