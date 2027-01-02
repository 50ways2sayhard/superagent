import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/data/repositories/hub_repositories.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';

import 'support/fake_repositories.dart';
import 'support/fake_transport.dart';

/// Counting wrapper around [TransportGovernanceRepository] that tracks every
/// read endpoint individually and supports deterministic Completer gating and
/// error injection for testing debounced, kind-scoped remote refreshes.
class _CountingGovernanceRepository extends TransportGovernanceRepository {
  _CountingGovernanceRepository(super.transport);

  final Map<String, int> readCounts = <String, int>{};
  final Map<String, Completer<void>> gates = <String, Completer<void>>{};
  final Map<String, Object> nextErrors = <String, Object>{};

  int get totalReadCalls => readCounts.values.fold<int>(0, (a, b) => a + b);

  int countOf(String method) => readCounts[method] ?? 0;

  void resetCounts() => readCounts.clear();

  Future<void> _record(String method) async {
    readCounts[method] = (readCounts[method] ?? 0) + 1;
    final gate = gates.remove(method);
    if (gate != null) {
      await gate.future;
    }
    final err = nextErrors.remove(method);
    if (err != null) {
      throw err;
    }
  }

  @override
  Future<
    ({
      List<RoleView> roles,
      String? defaultRole,
      List<FleetProfileView> profiles,
      ModelCatalogView? models,
    })
  >
  roles() async {
    await _record('roles');
    return super.roles();
  }

  @override
  Future<List<ProjectView>> projects() async {
    await _record('projects');
    return super.projects();
  }

  @override
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  mainSession() async {
    await _record('mainSession');
    return super.mainSession();
  }

  @override
  Future<({List<CronJobView> jobs, bool configurable})> cronJobs() async {
    await _record('cronJobs');
    return super.cronJobs();
  }

  @override
  Future<({List<HookConfigView> hooks, bool configurable})> hooks({
    String? projectId,
    String? project,
  }) async {
    await _record('hooks');
    return super.hooks(projectId: projectId, project: project);
  }

  @override
  Future<List<HookRunView>> hookRuns({
    int? planId,
    String? hookId,
    String? projectId,
    String? status,
    int? limit,
  }) async {
    await _record('hookRuns');
    return super.hookRuns(
      planId: planId,
      hookId: hookId,
      projectId: projectId,
      status: status,
      limit: limit,
    );
  }

  @override
  Future<({List<LocalSkillSummaryView> skills, bool reloadable})>
  skills() async {
    await _record('skills');
    return super.skills();
  }

  @override
  Future<
    ({
      List<IntegrationView> integrations,
      List<IntegrationDriverView> drivers,
      List<InstalledPluginView> plugins,
      bool configurable,
    })
  >
  integrations() async {
    await _record('integrations');
    return super.integrations();
  }

  @override
  Future<GovernanceSummaryView> governanceSummary() async {
    await _record('governanceSummary');
    return super.governanceSummary();
  }

  @override
  Future<({List<ExternalWatchView> watches, List<ScheduledWakeupView> wakeups})>
  watches({int? planId, String? integrationId}) async {
    await _record('watches');
    return super.watches(planId: planId, integrationId: integrationId);
  }
}

HubRepositories _repositoriesFor(
  FakeTransport transport,
  GovernanceRepository governance,
) {
  return HubRepositories(
    tickets: TransportTicketRepository(transport),
    plans: TransportPlanRepository(transport),
    conversation: TransportConversationRepository(transport),
    governance: governance,
    insights: TransportInsightsRepository(transport),
    workspaceFs: TransportWorkspaceFsRepository(transport),
    terminal: TransportTerminalRepository(transport),
  );
}

HookRunView _hookRun(String id, {String status = 'succeeded'}) {
  return HookRunView(
    id: id,
    hookId: 'hook-1',
    hookName: 'Notify',
    sourceScope: 'global',
    event: 'plan.completed',
    entityId: '1',
    command: 'echo ok',
    cwd: '/tmp',
    status: status,
  );
}

ExternalWatchView _watch(String id) {
  return ExternalWatchView(
    id: id,
    ownerKind: 'plan',
    ownerId: '1',
    integrationId: 'int-1',
    mode: 'mcp_poll',
    label: 'Watch $id',
  );
}

ScheduledWakeupView _wakeup(String id) {
  return ScheduledWakeupView(
    id: id,
    ownerKind: 'plan',
    ownerId: '1',
    wakeKey: 'wake-$id',
    about: 'Wakeup $id',
    wakeAt: 1700000000000,
  );
}

Future<void> _settle(Duration debounce) async {
  await Future<void>.delayed(debounce + const Duration(milliseconds: 30));
  await pumpEventQueue();
}

void main() {
  const debounce = Duration(milliseconds: 25);

  /// Baseline full reload with all deferred views active issues 4 core + 1
  /// summary + 5 deferred governance endpoints.
  const fullReloadEndpointCount = 10;

  late FakeTransport transport;
  late _CountingGovernanceRepository governanceRepo;
  late FakeConnectionSessionPort port;
  late GovernanceBloc bloc;

  setUp(() async {
    transport = FakeTransport();
    governanceRepo = _CountingGovernanceRepository(transport);
    port = FakeConnectionSessionPort(
      connected: true,
      syncGeneration: 1,
      repositories: _repositoriesFor(transport, governanceRepo),
    );
    bloc = GovernanceBloc(connection: port, remoteChangeDebounce: debounce);
    await pumpEventQueue();
    // Staged connect loads only the 4 core slices + slim governance/summary.
    expect(governanceRepo.totalReadCalls, 5);
    // Activate all deferred slices so kind-scoped refresh tests observe live updates.
    bloc.add(GovernanceSlicesActivated(GovernanceSlice.values.toSet()));
    await pumpEventQueue();
    expect(governanceRepo.totalReadCalls, fullReloadEndpointCount);
    governanceRepo.resetCounts();
  });

  tearDown(() async {
    if (!bloc.isClosed) {
      await bloc.close();
    }
    await port.dispose();
  });

  group('GovernanceBloc kind-scoped remote refreshes', () {
    test('hook_run fetches only hookRuns (1 call vs 9 baseline)', () async {
      transport.currentHookRuns = [_hookRun('run-1')];

      port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
      await _settle(debounce);

      expect(governanceRepo.readCounts, {'hookRuns': 1});
      expect(governanceRepo.totalReadCalls, lessThan(fullReloadEndpointCount));
      expect(bloc.state.hookRuns.map((r) => r.id), ['run-1']);
    });

    test('watches fetches only watches (1 call vs 9 baseline)', () async {
      transport.currentWatches = [_watch('w-1')];
      transport.currentWakeups = [_wakeup('wu-1')];

      port.emitRemoteChange(const HubChangeEvent(kind: 'watches'));
      await _settle(debounce);

      expect(governanceRepo.readCounts, {'watches': 1});
      expect(governanceRepo.totalReadCalls, lessThan(fullReloadEndpointCount));
      expect(bloc.state.watches.map((w) => w.id), ['w-1']);
      expect(bloc.state.wakeups.map((w) => w.id), ['wu-1']);
    });

    test('cron fetches only cronJobs (1 call vs 9 baseline)', () async {
      transport.currentCronJobs = const [
        CronJobView(job: 'nightly-audit', cron: '0 2 * * *'),
      ];
      transport.cronConfigurable = false;

      port.emitRemoteChange(const HubChangeEvent(kind: 'cron'));
      await _settle(debounce);

      expect(governanceRepo.readCounts, {'cronJobs': 1});
      expect(governanceRepo.totalReadCalls, lessThan(fullReloadEndpointCount));
      expect(bloc.state.cronJobs.map((j) => j.job), ['nightly-audit']);
      expect(bloc.state.cronConfigurable, isFalse);
    });

    test('hooks fetches only hooks (1 call vs 9 baseline)', () async {
      transport.currentHooks = const [
        HookConfigView(
          id: 'h-1',
          name: 'Deploy hook',
          action: HookCommandActionView(command: 'echo hi'),
        ),
      ];
      transport.hooksConfigurable = false;

      port.emitRemoteChange(const HubChangeEvent(kind: 'hooks'));
      await _settle(debounce);

      expect(governanceRepo.readCounts, {'hooks': 1});
      expect(bloc.state.hooks.map((h) => h.id), ['h-1']);
      expect(bloc.state.hooksConfigurable, isFalse);
    });

    test('skills fetches only skills (1 call vs 9 baseline)', () async {
      transport.currentSkills = const [
        LocalSkillSummaryView(name: 'review', version: '1.0.0'),
      ];
      transport.skillsReloadable = false;

      port.emitRemoteChange(const HubChangeEvent(kind: 'skills'));
      await _settle(debounce);

      expect(governanceRepo.readCounts, {'skills': 1});
      expect(bloc.state.skills.map((s) => s.name), ['review']);
      expect(bloc.state.skillsReloadable, isFalse);
    });

    test('projects fetches only projects (1 call vs 9 baseline)', () async {
      transport.currentProjects = const [
        ProjectView(name: 'web', kind: 'local', path: '/tmp/web'),
      ];

      port.emitRemoteChange(const HubChangeEvent(kind: 'projects'));
      await _settle(debounce);

      expect(governanceRepo.readCounts, {'projects': 1});
      expect(bloc.state.projects.map((p) => p.name), ['web']);
    });

    test(
      'profiles fetches only roles endpoint (1 call vs 9 baseline)',
      () async {
        transport.currentProfiles = const [
          FleetProfileView(
            id: 'fast',
            agent: 'claude_code',
            providerKind: 'anthropic',
            providerName: 'Anthropic',
            model: 'sonnet',
          ),
        ];

        port.emitRemoteChange(const HubChangeEvent(kind: 'profiles'));
        await _settle(debounce);

        expect(governanceRepo.readCounts, {'roles': 1});
        expect(bloc.state.profiles.map((p) => p.id), ['fast']);
      },
    );

    test(
      'main_session fetches only mainSession and requests health refresh',
      () async {
        transport.currentMainSessionModel = const MainSessionModelView(
          provider: 'anthropic',
          modelId: 'claude-sonnet-4-5',
        );
        final beforeHealth = port.healthRefreshCount;

        port.emitRemoteChange(const HubChangeEvent(kind: 'main_session'));
        await _settle(debounce);

        expect(governanceRepo.readCounts, {'mainSession': 1});
        expect(port.healthRefreshCount, beforeHealth + 1);
        expect(bloc.state.mainSessionModel?.modelId, 'claude-sonnet-4-5');
      },
    );

    test('roles fetches roles and projects (2 calls vs 9 baseline) for owner updates', () async {
      transport.currentRoles = [transport.currentRoles.first];
      transport.currentProjects = const [
        ProjectView(
          name: 'api',
          kind: 'local',
          path: '/tmp/api',
          ownerRole: 'engineer',
        ),
      ];

      port.emitRemoteChange(const HubChangeEvent(kind: 'roles'));
      await _settle(debounce);

      expect(governanceRepo.readCounts, {'roles': 1, 'projects': 1});
      expect(governanceRepo.totalReadCalls, 2);
      expect(bloc.state.roles.length, 1);
      expect(bloc.state.projects.map((p) => p.name), ['api']);
    });

    test(
      'integrations fetches integrations and watches (2 calls vs 9 baseline)',
      () async {
        transport.currentIntegrations = const [
          IntegrationView(id: 'gh', kind: 'plugin', name: 'GitHub'),
        ];
        transport.currentWatches = [_watch('w-int')];

        port.emitRemoteChange(const HubChangeEvent(kind: 'integrations'));
        await _settle(debounce);

        expect(governanceRepo.readCounts, {'integrations': 1, 'watches': 1});
        expect(governanceRepo.totalReadCalls, 2);
        expect(bloc.state.integrations.map((i) => i.id), ['gh']);
        expect(bloc.state.watches.map((w) => w.id), ['w-int']);
      },
    );
  });

  group('GovernanceBloc debouncing and coalescing', () {
    test('burst of repeated hook_run events coalesces into one hookRuns() call and one emission', () async {
      final emissions = <GovernanceState>[];
      final sub = bloc.stream.listen(emissions.add);
      addTearDown(sub.cancel);

      transport.currentHookRuns = [_hookRun('run-1')];
      port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
      port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
      transport.currentHookRuns = [_hookRun('run-1'), _hookRun('run-2')];
      port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
      port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));

      // Before the debounce timer fires, no fetches should have started yet.
      await pumpEventQueue();
      expect(governanceRepo.totalReadCalls, 0);
      expect(emissions, isEmpty);

      await _settle(debounce);

      expect(governanceRepo.readCounts, {'hookRuns': 1});
      expect(emissions.length, 1);
      expect(bloc.state.hookRuns.map((r) => r.id), ['run-1', 'run-2']);
    });

    test('multi-kind burst fetches only mapped slices and merges into one state emission', () async {
      final emissions = <GovernanceState>[];
      final sub = bloc.stream.listen(emissions.add);
      addTearDown(sub.cancel);

      transport.currentHookRuns = [_hookRun('run-multi')];
      transport.currentWatches = [_watch('w-multi')];
      transport.currentCronJobs = const [CronJobView(job: 'hourly')];

      port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
      port.emitRemoteChange(const HubChangeEvent(kind: 'watches'));
      port.emitRemoteChange(const HubChangeEvent(kind: 'cron'));
      port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));

      await _settle(debounce);

      expect(governanceRepo.readCounts, {
        'hookRuns': 1,
        'watches': 1,
        'cronJobs': 1,
      });
      expect(emissions.length, 1);
      expect(bloc.state.hookRuns.map((r) => r.id), ['run-multi']);
      expect(bloc.state.watches.map((w) => w.id), ['w-multi']);
      expect(bloc.state.cronJobs.map((j) => j.job), ['hourly']);
    });

    test('kinds arriving while a refresh is in flight run one scoped follow-up pass for only the new kinds', () async {
      final hookRunsGate = Completer<void>();
      governanceRepo.gates['hookRuns'] = hookRunsGate;
      transport.currentHookRuns = [_hookRun('run-first')];

      port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
      await _settle(debounce);

      // First pass is now in flight on hookRuns().
      expect(governanceRepo.readCounts, {'hookRuns': 1});

      // While in flight, watches and cron arrive; they must not trigger a
      // concurrent pass or re-fetch hookRuns once released.
      transport.currentWatches = [_watch('w-followup')];
      transport.currentCronJobs = const [CronJobView(job: 'followup-cron')];
      port.emitRemoteChange(const HubChangeEvent(kind: 'watches'));
      port.emitRemoteChange(const HubChangeEvent(kind: 'cron'));
      await _settle(debounce);
      expect(governanceRepo.readCounts, {'hookRuns': 1});

      // Release first pass -> triggers one coalesced follow-up for watches + cron only.
      hookRunsGate.complete();
      await pumpEventQueue();
      await _settle(debounce);

      expect(governanceRepo.readCounts, {
        'hookRuns': 1,
        'watches': 1,
        'cronJobs': 1,
      });
      expect(bloc.state.hookRuns.map((r) => r.id), ['run-first']);
      expect(bloc.state.watches.map((w) => w.id), ['w-followup']);
      expect(bloc.state.cronJobs.map((j) => j.job), ['followup-cron']);
    });
  });

  group('GovernanceBloc timer cancellation and error handling', () {
    test(
      'disconnect cancels armed debounce timer and prevents stale fetches',
      () async {
        port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
        await pumpEventQueue();
        expect(governanceRepo.totalReadCalls, 0);

        port.disconnect();
        await _settle(debounce);

        expect(governanceRepo.totalReadCalls, 0);
        expect(bloc.state, const GovernanceState());
      },
    );

    test(
      'close() cancels armed debounce timer without post-dispose errors',
      () async {
        port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
        await pumpEventQueue();
        expect(governanceRepo.totalReadCalls, 0);

        await bloc.close();
        await _settle(debounce);

        expect(governanceRepo.totalReadCalls, 0);
      },
    );

    test('syncGeneration refresh cancels armed debounce timer so no redundant follow-up runs', () async {
      port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
      await pumpEventQueue();
      expect(governanceRepo.totalReadCalls, 0);

      port.connect(syncGeneration: 2);
      await _settle(debounce);

      // Only the single full _onSynced reload (9 calls), no extra hookRuns call.
      expect(governanceRepo.totalReadCalls, fullReloadEndpointCount);
      expect(governanceRepo.countOf('hookRuns'), 1);
    });

    test('partial refresh error reports to connection without clearing unrelated slices', () async {
      // Seed state with projects and roles from initial sync.
      expect(bloc.state.roles, isNotEmpty);
      final initialRoles = bloc.state.roles;

      governanceRepo.nextErrors['hookRuns'] = const SuperAgentApiException(
        500,
        'hook_runs_boom',
      );

      port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
      await _settle(debounce);

      expect(governanceRepo.readCounts, {'hookRuns': 1});
      expect(port.reportedErrors, isNotEmpty);
      expect(port.reportedErrors.last, contains('hook_runs_boom'));
      expect(port.reportedErrors.last, isNot(contains('加载角色与项目失败')));
      // Unrelated slices remain intact.
      expect(bloc.state.roles, initialRoles);
    });

    test(
      'scoped refresh error after disconnect does not report stale error',
      () async {
        final gate = Completer<void>();
        governanceRepo.gates['hookRuns'] = gate;
        governanceRepo.nextErrors['hookRuns'] = const SuperAgentApiException(
          500,
          'stale_disconnect_error',
        );

        port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
        await _settle(debounce);
        expect(governanceRepo.readCounts, {'hookRuns': 1});

        port.disconnect();
        await pumpEventQueue();

        gate.complete();
        await pumpEventQueue();

        expect(port.reportedErrors, isEmpty);
      },
    );

    test('scoped refresh error after reconnect with new client does not report stale error', () async {
      final gate = Completer<void>();
      governanceRepo.gates['hookRuns'] = gate;
      governanceRepo.nextErrors['hookRuns'] = const SuperAgentApiException(
        500,
        'stale_reconnect_error',
      );

      port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
      await _settle(debounce);
      expect(governanceRepo.readCounts, {'hookRuns': 1});

      // Swap in a fresh repository instance on reconnect.
      final nextRepo = _CountingGovernanceRepository(transport);
      port.connect(
        syncGeneration: 2,
        repositories: _repositoriesFor(transport, nextRepo),
      );
      await pumpEventQueue();

      gate.complete();
      await pumpEventQueue();

      expect(port.reportedErrors, isEmpty);
    });

    test(
      'scoped refresh error after close() does not report stale error',
      () async {
        final gate = Completer<void>();
        governanceRepo.gates['hookRuns'] = gate;
        governanceRepo.nextErrors['hookRuns'] = const SuperAgentApiException(
          500,
          'stale_close_error',
        );

        port.emitRemoteChange(const HubChangeEvent(kind: 'hook_run'));
        await _settle(debounce);
        expect(governanceRepo.readCounts, {'hookRuns': 1});

        await bloc.close();

        gate.complete();
        await pumpEventQueue();

        expect(port.reportedErrors, isEmpty);
      },
    );
  });
}
