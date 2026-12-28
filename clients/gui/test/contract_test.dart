import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';

Map<String, dynamic> _loadGolden(String name) {
  final file = File('../../test/contracts/golden/$name.json');
  expect(
    file.existsSync(),
    isTrue,
    reason: 'Missing golden contract fixture: ${file.path}',
  );
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  group('Cross-stack golden JSON contract parsing', () {
    test('health.json parses into HubBuildInfo', () {
      final json = _loadGolden('health');
      final info = HubBuildInfo.fromJson(json);
      expect(info.commit, 'deadbeef0000');
      expect(info.dirty, isFalse);
      expect(info.startedAt, 1700000000000);
    });

    test('whoami.json parses into HubUser', () {
      final json = _loadGolden('whoami');
      final user = HubUser.fromJson(json);
      expect(user.login, 'alice');
      expect(user.admin, isTrue);
      expect(user.scope, 'full');
    });

    test('status.json parses into HubStatus', () {
      final json = _loadGolden('status');
      final status = HubStatus.fromJson(json);
      expect(status.code, isA<int>());
      expect(status.items, isA<List<HubStatusItem>>());
    });

    test('roles.json parses RoleView and FleetProfileView lists', () {
      final json = _loadGolden('roles');
      final roles = (json['roles'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(RoleView.fromJson)
          .toList();
      expect(roles.map((r) => r.name), containsAll(['coder', 'researcher']));
      final profiles = (json['profiles'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(FleetProfileView.fromJson)
          .toList();
      expect(profiles.map((p) => p.id), contains('claude-high'));
    });

    test('roles_save_409.json carries error and non-empty activeTickets', () {
      final json = _loadGolden('roles_save_409');
      expect(json['error'], isA<String>());
      expect((json['error'] as String).isNotEmpty, isTrue);
      final activeTickets =
          (json['activeTickets'] as List<dynamic>? ?? const [])
              .map((e) => e.toString())
              .toList();
      expect(activeTickets, ['T-00000001']);
    });

    test('profiles.json parses FleetProfileView list', () {
      final json = _loadGolden('profiles');
      final profiles = (json['profiles'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(FleetProfileView.fromJson)
          .toList();
      expect(profiles, hasLength(1));
      expect(profiles.first.id, 'claude-high');
      expect(profiles.first.agent, 'claude_code');
    });

    test('projects.json parses ProjectView list', () {
      final json = _loadGolden('projects');
      final projects = (json['projects'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(ProjectView.fromJson)
          .toList();
      expect(projects, hasLength(1));
      expect(projects.first.name, 'demo-app');
      expect(projects.first.ownerRole, 'coder');
    });

    test('tickets.json parses TicketSummary list', () {
      final json = _loadGolden('tickets');
      final tickets = (json['tickets'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(TicketSummary.fromJson)
          .toList();
      expect(tickets, hasLength(1));
      expect(tickets.first.id, 'T-00000001');
      expect(tickets.first.phase, isNot(TicketPhase.unknown));
    });

    test('conversation.json parses ConversationItemView list', () {
      final json = _loadGolden('conversation');
      final items = (json['items'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(ConversationItemView.fromJson)
          .toList();
      expect(items, isNotEmpty);
      expect(items.any((i) => i.speaker == 'person'), isTrue);
    });

    test('plans.json parses PlanSummary list', () {
      final json = _loadGolden('plans');
      final plans = (json['plans'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(PlanSummary.fromJson)
          .toList();
      expect(plans, hasLength(1));
      expect(plans.first.slug, 'contract-demo-plan');
      expect(plans.first.status, PlanStatus.pendingReview);
      expect(plans.first.stepCount, 1);
    });

    test('decision_log.json parses DecisionLogEntryView list', () {
      final json = _loadGolden('decision_log');
      final entries = (json['entries'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(DecisionLogEntryView.fromJson)
          .toList();
      expect(entries, hasLength(1));
      expect(entries.first.topic, 'API contract');
      expect(entries.first.kind, 'decided');
    });

    test('usage.json parses UsageSummaryView', () {
      final json = _loadGolden('usage');
      final usage = UsageSummaryView.fromJson(json);
      expect(usage.runs, 1);
      expect(usage.tickets, hasLength(1));
      expect(usage.tickets.first.ticketId, 'T-00000001');
    });

    test('cron.json parses CronJobView list', () {
      final json = _loadGolden('cron');
      final jobs = (json['jobs'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(CronJobView.fromJson)
          .toList();
      expect(jobs, hasLength(1));
      expect(jobs.first.job, 'nightly-check');
      expect(jobs.first.everyMs, 86400000);
    });

    test('questions.json parses QuestionCardMeta list', () {
      final json = _loadGolden('questions');
      final questions = (json['questions'] as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(QuestionCardMeta.fromJson)
          .toList();
      expect(questions, isEmpty);
    });
  });
}
