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
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

class _FakeDesktopNotificationsPort implements DesktopNotificationsPort {
  @override
  bool isSupported;

  NotificationPermissionStatus permissionStatus;

  final List<DesktopNotificationPayload> shownNotifications = [];
  final List<int> dockBadges = [];
  int openSystemSettingsCalls = 0;
  int requestPermissionCalls = 0;
  int checkPendingClickCalls = 0;

  final StreamController<DesktopNotificationClick> _clicksController =
      StreamController<DesktopNotificationClick>.broadcast();

  _FakeDesktopNotificationsPort({
    this.isSupported = true,
    this.permissionStatus = NotificationPermissionStatus.authorized,
  });

  @override
  Stream<DesktopNotificationClick> get clicks => _clicksController.stream;

  void emitClick(DesktopNotificationClick click) {
    _clicksController.add(click);
  }

  @override
  Future<NotificationPermissionStatus> getPermissionStatus() async =>
      permissionStatus;

  @override
  Future<NotificationPermissionStatus> requestPermission() async {
    requestPermissionCalls++;
    permissionStatus = NotificationPermissionStatus.authorized;
    return permissionStatus;
  }

  @override
  Future<bool> showNotification(DesktopNotificationPayload payload) async {
    shownNotifications.add(payload);
    return true;
  }

  @override
  Future<void> setDockBadge(int count) async {
    dockBadges.add(count);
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
  });
}
