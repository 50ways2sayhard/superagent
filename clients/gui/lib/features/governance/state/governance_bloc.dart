import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/state/async_data_slice.dart';
import '../../../core/ui_labels.dart';
import '../../../data/repositories/governance_repository.dart';
import '../../../data/repositories/workspace_fs_repository.dart';
import '../../../data/sync/connection_session_port.dart';
import '../../../data/sync/hub_sync_coordinator.dart';

/// Deferred governance slices hydrated on demand when their consumer views
/// activate, rather than eagerly on every Hub connect.
enum GovernanceSlice { hooks, hookRuns, cron, watches, integrations }

/// Extracts plugin display metadata from full [IntegrationView] records so
/// `SourceDisplayScope` stays consistent across slim summary and full loads.
List<GovernancePluginSourceDisplayView> extractPluginSourceDisplays(
  List<IntegrationView> integrations,
) {
  final bySource = <String, GovernancePluginSourceDisplayView>{};
  for (final intg in integrations) {
    if (!intg.isPlugin) continue;
    final src = intg.pluginSourceName?.toLowerCase();
    if (src == null || src.isEmpty) continue;
    final display = intg.effectiveDisplay;
    bySource[src] = GovernancePluginSourceDisplayView(
      source: src,
      label: display?.label ?? intg.name,
      avatar: display?.avatar,
      accentColorHex: display?.accentColor,
      humanChannel: intg.status.pluginMeta?.humanChannel,
      integrationId: intg.id,
    );
  }
  return bySource.values.toList(growable: false);
}

/// Roles, projects, and worker profiles of the connected Hub.
class GovernanceState extends Equatable {
  final List<RoleView> roles;
  final String? defaultRole;
  final List<ProjectView> projects;
  final AsyncDataSlice<List<CronJobView>>? _explicitCronJobsSlice;
  final List<CronJobView> _cronJobsFallback;
  final bool cronConfigurable;
  final Set<String> runningCronJobs;
  final AsyncDataSlice<List<HookConfigView>>? _explicitHooksSlice;
  final List<HookConfigView> _hooksFallback;
  final bool hooksConfigurable;
  final bool hooksSupported;
  final List<HookRunView> hookRuns;
  final String? testingHookId;
  final HookTestResultView? lastHookTestResult;
  final AsyncDataSlice<List<IntegrationView>>? _explicitIntegrationsSlice;
  final List<IntegrationView> _integrationsFallback;
  final List<IntegrationDriverView> integrationDrivers;
  final List<InstalledPluginView> installedPlugins;
  final bool integrationsConfigurable;
  final List<ExternalWatchView> watches;
  final List<ScheduledWakeupView> wakeups;
  final int? summaryCronCount;
  final int? summaryPendingWakeupCount;
  final int? summaryActiveWatchCount;
  final List<GovernancePluginSourceDisplayView>? summaryPluginSources;
  final Set<String> cancellingWatchKeys;
  final String? testingIntegrationId;
  final IntegrationTestResultView? lastIntegrationTestResult;
  final List<LocalSkillSummaryView> skills;
  final bool skillsReloadable;
  final List<RuntimeProbeView> runtimeProbes;
  final bool probingRuntimes;
  final bool runtimeProbingSupported;
  final bool runtimeProbeAttempted;
  final List<FleetProfileView> profiles;
  final ModelCatalogView? modelCatalog;
  final MainSessionModelView? mainSessionModel;
  final bool mainSessionConfigurable;
  final bool isLoading;
  final bool hasLoaded;
  final bool isSaving;
  final int saveSuccessNonce;
  final int integrationSyncSuccessNonce;
  final int saveErrorNonce;
  final String? lastSaveAction;
  final String? lastSaveTargetId;
  final String? saveError;
  final ({String roleName, List<String> activeTickets})? pendingForceDeleteRole;
  final List<String> lastClearedProjectOwners;

  const GovernanceState({
    this.roles = const [],
    this.defaultRole,
    this.projects = const [],
    AsyncDataSlice<List<CronJobView>>? cronJobsSlice,
    List<CronJobView> cronJobs = const [],
    this.cronConfigurable = false,
    this.runningCronJobs = const {},
    AsyncDataSlice<List<HookConfigView>>? hooksSlice,
    List<HookConfigView> hooks = const [],
    this.hooksConfigurable = false,
    this.hooksSupported = true,
    this.hookRuns = const [],
    this.testingHookId,
    this.lastHookTestResult,
    AsyncDataSlice<List<IntegrationView>>? integrationsSlice,
    List<IntegrationView> integrations = const [],
    this.integrationDrivers = const [],
    this.installedPlugins = const [],
    this.integrationsConfigurable = false,
    this.watches = const [],
    this.wakeups = const [],
    this.summaryCronCount,
    this.summaryPendingWakeupCount,
    this.summaryActiveWatchCount,
    this.summaryPluginSources,
    this.cancellingWatchKeys = const {},
    this.testingIntegrationId,
    this.lastIntegrationTestResult,
    this.skills = const [],
    this.skillsReloadable = false,
    this.runtimeProbes = const [],
    this.probingRuntimes = false,
    this.runtimeProbingSupported = true,
    this.runtimeProbeAttempted = false,
    this.profiles = const [],
    this.modelCatalog,
    this.mainSessionModel,
    this.mainSessionConfigurable = false,
    this.isLoading = false,
    this.hasLoaded = false,
    this.isSaving = false,
    this.saveSuccessNonce = 0,
    this.integrationSyncSuccessNonce = 0,
    this.saveErrorNonce = 0,
    this.lastSaveAction,
    this.lastSaveTargetId,
    this.saveError,
    this.pendingForceDeleteRole,
    this.lastClearedProjectOwners = const [],
  }) : _explicitCronJobsSlice = cronJobsSlice,
       _cronJobsFallback = cronJobs,
       _explicitHooksSlice = hooksSlice,
       _hooksFallback = hooks,
       _explicitIntegrationsSlice = integrationsSlice,
       _integrationsFallback = integrations;

  /// Async slice backing the scheduled cron jobs list.
  AsyncDataSlice<List<CronJobView>> get cronJobsSlice =>
      _explicitCronJobsSlice ??
      AsyncDataSlice<List<CronJobView>>(
        data: _cronJobsFallback,
        isLoading: isLoading,
        hasLoaded: hasLoaded,
      );

  /// Async slice backing the lifecycle hooks list.
  AsyncDataSlice<List<HookConfigView>> get hooksSlice =>
      _explicitHooksSlice ??
      AsyncDataSlice<List<HookConfigView>>(
        data: _hooksFallback,
        isLoading: isLoading,
        hasLoaded: hasLoaded,
      );

  /// Async slice backing the MCP & plugin integrations list.
  AsyncDataSlice<List<IntegrationView>> get integrationsSlice =>
      _explicitIntegrationsSlice ??
      AsyncDataSlice<List<IntegrationView>>(
        data: _integrationsFallback,
        isLoading: isLoading,
        hasLoaded: hasLoaded,
      );

  /// Backward-compatible read-only view of [cronJobsSlice].
  List<CronJobView> get cronJobs => cronJobsSlice.data;

  /// Backward-compatible read-only view of [hooksSlice].
  List<HookConfigView> get hooks => hooksSlice.data;

  /// Backward-compatible read-only view of [integrationsSlice].
  List<IntegrationView> get integrations => integrationsSlice.data;

  /// Cron job count backed by the slim connect summary until full cron jobs
  /// load, and kept synchronized with full loads and mutations thereafter.
  int get effectiveCronCount => summaryCronCount ?? cronJobs.length;

  /// Pending scheduled wakeup count backed by the slim connect summary.
  int get effectivePendingWakeupCount =>
      summaryPendingWakeupCount ??
      wakeups.where((w) => w.status == 'pending').length;

  /// Active external watch count backed by the slim connect summary.
  int get effectiveActiveWatchCount =>
      summaryActiveWatchCount ??
      watches.where((w) => w.status == 'active').length;

  /// Combined badge count for the left sidebar Cron item and Cron header.
  int get cronActiveCount =>
      effectiveCronCount +
      effectivePendingWakeupCount +
      effectiveActiveWatchCount;

  /// Looks up the configured avatar string (emoji or image URL) for [roleName].
  String? avatarForRole(String? roleName) {
    final name = roleName?.trim();
    if (name == null || name.isEmpty) return null;
    for (final role in roles) {
      if (role.name == name) return role.avatar;
    }
    return null;
  }

  ProjectView? projectById(String? id) {
    final target = id?.trim();
    if (target == null || target.isEmpty) return null;
    for (final p in projects) {
      if (p.id == target) return p;
    }
    return null;
  }

  ProjectView? projectByName(String? name) {
    final n = name?.trim();
    if (n == null || n.isEmpty) return null;
    for (final p in projects) {
      if (p.name == n) return p;
    }
    return null;
  }

  List<HookConfigView> hooksForProject(ProjectView project) {
    final pid = project.id?.trim();
    return hooks.where((h) {
      if (h.scope != 'project') return false;
      if (pid != null && pid.isNotEmpty && h.projectId == pid) return true;
      return h.project == project.name;
    }).toList();
  }

  /// Distinct project scopes across all configured projects and [tickets],
  /// for filtering in the Board and Sidebar.
  List<String> projectScopesWith(Iterable<TicketSummary> tickets) {
    final seen = <String>{
      for (final p in projects) p.name,
      for (final t in tickets) t.projectLabel,
    };
    return seen.toList()..sort();
  }

  /// Whether configured executor profiles exist, runtime auth status was probed
  /// for at least one configured agent, and none of the configured agents are
  /// authenticated (or exclusively `unknown` API-key setups).
  bool get executorsNeedLogin {
    if (profiles.isEmpty) return false;
    final configuredAgents = {for (final p in profiles) p.agent};
    final configuredProbes = [
      for (final probe in runtimeProbes)
        if (configuredAgents.contains(probe.agent)) probe,
    ];
    final hasProbedAuth = configuredProbes.any((p) => p.authStatus != null);
    if (!hasProbedAuth) return false;
    final hasAuthenticatedRuntime = configuredProbes.any(
      (p) => p.isAuthenticated,
    );
    if (hasAuthenticatedRuntime) return false;
    final hasOnlyUnknownAuth =
        configuredProbes.any((p) => p.isAuthUnknown) &&
        !configuredProbes.any((p) => p.isUnauthenticated);
    return !hasOnlyUnknownAuth;
  }

  /// Whether at least one configured executor profile is ready to run tasks.
  bool get executorsReady => profiles.isNotEmpty && !executorsNeedLogin;

  GovernanceState copyWith({
    List<RoleView>? roles,
    String? defaultRole,
    bool clearDefaultRole = false,
    List<ProjectView>? projects,
    AsyncDataSlice<List<CronJobView>>? cronJobsSlice,
    List<CronJobView>? cronJobs,
    bool? cronConfigurable,
    Set<String>? runningCronJobs,
    AsyncDataSlice<List<HookConfigView>>? hooksSlice,
    List<HookConfigView>? hooks,
    bool? hooksConfigurable,
    bool? hooksSupported,
    List<HookRunView>? hookRuns,
    String? testingHookId,
    bool clearTestingHookId = false,
    HookTestResultView? lastHookTestResult,
    bool clearLastHookTestResult = false,
    AsyncDataSlice<List<IntegrationView>>? integrationsSlice,
    List<IntegrationView>? integrations,
    List<IntegrationDriverView>? integrationDrivers,
    List<InstalledPluginView>? installedPlugins,
    bool? integrationsConfigurable,
    List<ExternalWatchView>? watches,
    List<ScheduledWakeupView>? wakeups,
    int? summaryCronCount,
    int? summaryPendingWakeupCount,
    int? summaryActiveWatchCount,
    List<GovernancePluginSourceDisplayView>? summaryPluginSources,
    Set<String>? cancellingWatchKeys,
    String? testingIntegrationId,
    bool clearTestingIntegrationId = false,
    IntegrationTestResultView? lastIntegrationTestResult,
    bool clearLastIntegrationTestResult = false,
    List<LocalSkillSummaryView>? skills,
    bool? skillsReloadable,
    List<RuntimeProbeView>? runtimeProbes,
    bool? probingRuntimes,
    bool? runtimeProbingSupported,
    bool? runtimeProbeAttempted,
    List<FleetProfileView>? profiles,
    ModelCatalogView? modelCatalog,
    MainSessionModelView? mainSessionModel,
    bool clearMainSessionModel = false,
    bool? mainSessionConfigurable,
    bool? isLoading,
    bool? hasLoaded,
    bool? isSaving,
    int? saveSuccessNonce,
    int? integrationSyncSuccessNonce,
    int? saveErrorNonce,
    String? lastSaveAction,
    bool clearLastSaveAction = false,
    String? lastSaveTargetId,
    bool clearLastSaveTargetId = false,
    String? saveError,
    bool clearSaveError = false,
    ({String roleName, List<String> activeTickets})? pendingForceDeleteRole,
    bool clearPendingForceDeleteRole = false,
    List<String>? lastClearedProjectOwners,
  }) {
    final nextCronCount =
        summaryCronCount ??
        (cronJobs != null
            ? cronJobs.length
            : (cronJobsSlice != null &&
                      !cronJobsSlice.isLoading &&
                      cronJobsSlice.hasLoaded &&
                      !cronJobsSlice.hasError
                  ? cronJobsSlice.data.length
                  : this.summaryCronCount));
    final nextPendingWakeupCount =
        summaryPendingWakeupCount ??
        (wakeups != null
            ? wakeups.where((w) => w.status == 'pending').length
            : this.summaryPendingWakeupCount);
    final nextActiveWatchCount =
        summaryActiveWatchCount ??
        (watches != null
            ? watches.where((w) => w.status == 'active').length
            : this.summaryActiveWatchCount);
    final nextPluginSources =
        summaryPluginSources ??
        (integrations != null
            ? extractPluginSourceDisplays(integrations)
            : (integrationsSlice != null &&
                      !integrationsSlice.isLoading &&
                      integrationsSlice.hasLoaded &&
                      !integrationsSlice.hasError
                  ? extractPluginSourceDisplays(integrationsSlice.data)
                  : this.summaryPluginSources));
    return GovernanceState(
      roles: roles ?? this.roles,
      defaultRole: clearDefaultRole ? null : (defaultRole ?? this.defaultRole),
      projects: projects ?? this.projects,
      cronJobsSlice:
          cronJobsSlice ??
          (cronJobs != null
              ? this.cronJobsSlice.loaded(cronJobs)
              : _explicitCronJobsSlice),
      cronJobs: cronJobs ?? _cronJobsFallback,
      cronConfigurable: cronConfigurable ?? this.cronConfigurable,
      runningCronJobs: runningCronJobs ?? this.runningCronJobs,
      hooksSlice:
          hooksSlice ??
          (hooks != null ? this.hooksSlice.loaded(hooks) : _explicitHooksSlice),
      hooks: hooks ?? _hooksFallback,
      hooksConfigurable: hooksConfigurable ?? this.hooksConfigurable,
      hooksSupported: hooksSupported ?? this.hooksSupported,
      hookRuns: hookRuns ?? this.hookRuns,
      testingHookId: clearTestingHookId
          ? null
          : (testingHookId ?? this.testingHookId),
      lastHookTestResult: clearLastHookTestResult
          ? null
          : (lastHookTestResult ?? this.lastHookTestResult),
      integrationsSlice:
          integrationsSlice ??
          (integrations != null
              ? this.integrationsSlice.loaded(integrations)
              : _explicitIntegrationsSlice),
      integrations: integrations ?? _integrationsFallback,
      integrationDrivers: integrationDrivers ?? this.integrationDrivers,
      installedPlugins: installedPlugins ?? this.installedPlugins,
      integrationsConfigurable:
          integrationsConfigurable ?? this.integrationsConfigurable,
      watches: watches ?? this.watches,
      wakeups: wakeups ?? this.wakeups,
      summaryCronCount: nextCronCount,
      summaryPendingWakeupCount: nextPendingWakeupCount,
      summaryActiveWatchCount: nextActiveWatchCount,
      summaryPluginSources: nextPluginSources,
      cancellingWatchKeys: cancellingWatchKeys ?? this.cancellingWatchKeys,
      testingIntegrationId: clearTestingIntegrationId
          ? null
          : (testingIntegrationId ?? this.testingIntegrationId),
      lastIntegrationTestResult: clearLastIntegrationTestResult
          ? null
          : (lastIntegrationTestResult ?? this.lastIntegrationTestResult),
      skills: skills ?? this.skills,
      skillsReloadable: skillsReloadable ?? this.skillsReloadable,
      runtimeProbes: runtimeProbes ?? this.runtimeProbes,
      probingRuntimes: probingRuntimes ?? this.probingRuntimes,
      runtimeProbingSupported:
          runtimeProbingSupported ?? this.runtimeProbingSupported,
      runtimeProbeAttempted:
          runtimeProbeAttempted ?? this.runtimeProbeAttempted,
      profiles: profiles ?? this.profiles,
      modelCatalog: modelCatalog ?? this.modelCatalog,
      mainSessionModel: clearMainSessionModel
          ? null
          : (mainSessionModel ?? this.mainSessionModel),
      mainSessionConfigurable:
          mainSessionConfigurable ?? this.mainSessionConfigurable,
      isLoading: isLoading ?? this.isLoading,
      hasLoaded: hasLoaded ?? this.hasLoaded,
      isSaving: isSaving ?? this.isSaving,
      saveSuccessNonce: saveSuccessNonce ?? this.saveSuccessNonce,
      integrationSyncSuccessNonce:
          integrationSyncSuccessNonce ?? this.integrationSyncSuccessNonce,
      saveErrorNonce: saveErrorNonce ?? this.saveErrorNonce,
      lastSaveAction: clearLastSaveAction
          ? null
          : (lastSaveAction ?? this.lastSaveAction),
      lastSaveTargetId: clearLastSaveTargetId
          ? null
          : (lastSaveTargetId ?? this.lastSaveTargetId),
      saveError: clearSaveError ? null : (saveError ?? this.saveError),
      pendingForceDeleteRole: clearPendingForceDeleteRole
          ? null
          : (pendingForceDeleteRole ?? this.pendingForceDeleteRole),
      lastClearedProjectOwners:
          lastClearedProjectOwners ?? this.lastClearedProjectOwners,
    );
  }

  @override
  List<Object?> get props => [
    roles,
    defaultRole,
    projects,
    cronJobsSlice,
    cronConfigurable,
    runningCronJobs,
    hooksSlice,
    hooksConfigurable,
    hooksSupported,
    hookRuns,
    testingHookId,
    lastHookTestResult,
    integrationsSlice,
    integrationDrivers,
    installedPlugins,
    integrationsConfigurable,
    watches,
    wakeups,
    summaryCronCount,
    summaryPendingWakeupCount,
    summaryActiveWatchCount,
    summaryPluginSources,
    cancellingWatchKeys,
    testingIntegrationId,
    lastIntegrationTestResult,
    skills,
    skillsReloadable,
    runtimeProbes,
    probingRuntimes,
    runtimeProbingSupported,
    runtimeProbeAttempted,
    profiles,
    modelCatalog,
    mainSessionModel,
    mainSessionConfigurable,
    isLoading,
    hasLoaded,
    isSaving,
    saveSuccessNonce,
    integrationSyncSuccessNonce,
    saveErrorNonce,
    lastSaveAction,
    lastSaveTargetId,
    saveError,
    pendingForceDeleteRole,
    lastClearedProjectOwners,
  ];
}

sealed class GovernanceEvent extends Equatable {
  const GovernanceEvent();

  @override
  List<Object?> get props => [];
}

final class GovernanceRoleSaved extends GovernanceEvent {
  final RoleView role;
  final String? renameFrom;

  const GovernanceRoleSaved({required this.role, this.renameFrom});

  @override
  List<Object?> get props => [role, renameFrom];
}

final class GovernanceRoleDeleted extends GovernanceEvent {
  final String name;
  final bool force;

  const GovernanceRoleDeleted(this.name, {this.force = false});

  @override
  List<Object?> get props => [name, force];
}

final class GovernanceSaveErrorCleared extends GovernanceEvent {
  const GovernanceSaveErrorCleared();
}

final class GovernanceForceDeleteDismissed extends GovernanceEvent {
  const GovernanceForceDeleteDismissed();
}

final class GovernanceProjectSaved extends GovernanceEvent {
  final ProjectView project;
  final String? renameFrom;

  const GovernanceProjectSaved({required this.project, this.renameFrom});

  @override
  List<Object?> get props => [project, renameFrom];
}

final class GovernanceProjectDeleted extends GovernanceEvent {
  final String name;
  final String? projectId;

  const GovernanceProjectDeleted(this.name, {this.projectId});

  @override
  List<Object?> get props => [name, projectId];
}

final class GovernanceProfileSaved extends GovernanceEvent {
  final FleetProfileView profile;
  final String? renameFrom;

  const GovernanceProfileSaved({required this.profile, this.renameFrom});

  @override
  List<Object?> get props => [profile, renameFrom];
}

final class GovernanceProfileDeleted extends GovernanceEvent {
  final String id;

  const GovernanceProfileDeleted(this.id);

  @override
  List<Object?> get props => [id];
}

final class GovernanceMainSessionModelSaved extends GovernanceEvent {
  final MainSessionModelView model;

  const GovernanceMainSessionModelSaved(this.model);

  @override
  List<Object?> get props => [model];
}

final class GovernanceMainSessionActivated extends GovernanceEvent {
  final String provider;
  final String modelId;
  final String? apiKey;
  final String? baseUrl;
  final String? api;
  final String? thinkingLevel;

  const GovernanceMainSessionActivated({
    required this.provider,
    required this.modelId,
    this.apiKey,
    this.baseUrl,
    this.api,
    this.thinkingLevel,
  });

  // Intentionally omit `apiKey` from props/stringification so raw credentials
  // never appear in BLoC observer logs or state snapshots.
  @override
  List<Object?> get props => [provider, modelId, baseUrl, api, thinkingLevel];
}

final class GovernanceCronJobSaved extends GovernanceEvent {
  final CronJobView job;
  final String? renameFrom;

  const GovernanceCronJobSaved({required this.job, this.renameFrom});

  @override
  List<Object?> get props => [job, renameFrom];
}

final class GovernanceCronJobDeleted extends GovernanceEvent {
  final String job;

  const GovernanceCronJobDeleted(this.job);

  @override
  List<Object?> get props => [job];
}

final class GovernanceCronJobRunNow extends GovernanceEvent {
  final String job;

  const GovernanceCronJobRunNow(this.job);

  @override
  List<Object?> get props => [job];
}

final class GovernanceHookSaved extends GovernanceEvent {
  final HookConfigView hook;
  final String? renameFrom;

  const GovernanceHookSaved({required this.hook, this.renameFrom});

  @override
  List<Object?> get props => [hook, renameFrom];
}

final class GovernanceHookDeleted extends GovernanceEvent {
  final String id;

  const GovernanceHookDeleted(this.id);

  @override
  List<Object?> get props => [id];
}

final class GovernanceHookRunsRequested extends GovernanceEvent {
  final int? planId;
  final String? hookId;
  final String? projectId;
  final String? status;

  const GovernanceHookRunsRequested({
    this.planId,
    this.hookId,
    this.projectId,
    this.status,
  });

  @override
  List<Object?> get props => [planId, hookId, projectId, status];
}

final class GovernanceHookRunRetried extends GovernanceEvent {
  final String runId;

  const GovernanceHookRunRetried(this.runId);

  @override
  List<Object?> get props => [runId];
}

final class GovernanceHooksReloadRequested extends GovernanceEvent {
  const GovernanceHooksReloadRequested();
}

final class GovernanceCronReloadRequested extends GovernanceEvent {
  const GovernanceCronReloadRequested();
}

final class GovernanceHookTested extends GovernanceEvent {
  final String? id;
  final HookConfigView? hook;
  final String? event;

  const GovernanceHookTested({this.id, this.hook, this.event});

  @override
  List<Object?> get props => [id, hook, event];
}

final class GovernanceIntegrationSaved extends GovernanceEvent {
  final IntegrationView integration;
  final String? renameFrom;
  final List<String>? clearSecrets;

  const GovernanceIntegrationSaved({
    required this.integration,
    this.renameFrom,
    this.clearSecrets,
  });

  @override
  List<Object?> get props => [integration, renameFrom, clearSecrets];
}

final class GovernanceMcpJsonImported extends GovernanceEvent {
  final String json;
  final String conflictMode;
  final List<String>? selectedIds;

  const GovernanceMcpJsonImported({
    required this.json,
    this.conflictMode = 'skip',
    this.selectedIds,
  });

  // Intentionally omit `json` from props/stringification so raw env/header
  // secrets never appear in BLoC observer logs or state snapshots.
  @override
  List<Object?> get props => [conflictMode, selectedIds];
}

final class GovernanceIntegrationDeleted extends GovernanceEvent {
  final String id;
  final bool force;

  const GovernanceIntegrationDeleted(this.id, {this.force = false});

  @override
  List<Object?> get props => [id, force];
}

final class GovernanceIntegrationTested extends GovernanceEvent {
  final String? id;
  final IntegrationView? integration;
  final List<String>? clearSecrets;

  const GovernanceIntegrationTested({
    this.id,
    this.integration,
    this.clearSecrets,
  });

  @override
  List<Object?> get props => [id, integration, clearSecrets];
}

final class GovernanceIntegrationsSynced extends GovernanceEvent {
  final String? id;

  const GovernanceIntegrationsSynced({this.id});

  @override
  List<Object?> get props => [id];
}

final class GovernanceIntegrationsReloadRequested extends GovernanceEvent {
  const GovernanceIntegrationsReloadRequested();
}

final class GovernanceWatchCancelled extends GovernanceEvent {
  final String id;
  final String kind; // 'watch' | 'wakeup'

  const GovernanceWatchCancelled({required this.id, this.kind = 'watch'});

  @override
  List<Object?> get props => [id, kind];
}

final class GovernanceWatchesReloadRequested extends GovernanceEvent {
  const GovernanceWatchesReloadRequested();
}

final class GovernanceSkillsReloadRequested extends GovernanceEvent {
  const GovernanceSkillsReloadRequested();
}

final class GovernanceRuntimesProbeRequested extends GovernanceEvent {
  final bool silent;

  const GovernanceRuntimesProbeRequested({this.silent = false});

  @override
  List<Object?> get props => [silent];
}

/// Notifies [GovernanceBloc] that a view consuming [slices] has mounted and
/// needs those deferred slices hydrated if not yet loaded or marked stale.
final class GovernanceSlicesActivated extends GovernanceEvent {
  final Set<GovernanceSlice> slices;

  const GovernanceSlicesActivated(this.slices);

  @override
  List<Object?> get props => [slices];
}

/// Notifies [GovernanceBloc] that a view consuming [slices] has unmounted.
final class GovernanceSlicesDeactivated extends GovernanceEvent {
  final Set<GovernanceSlice> slices;

  const GovernanceSlicesDeactivated(this.slices);

  @override
  List<Object?> get props => [slices];
}

/// The connection finished a connect/refresh; reload everything.
final class _GovernanceSynced extends GovernanceEvent {
  const _GovernanceSynced();
}

/// The Hub pushed one or more `hub.changed` invalidations for governance data
/// (a role, project, profile, cron job, skill, hook, integration, watch, or the
/// main-session model mutated server-side — e.g. by the Router's own `sa_*`
/// tools or another client).
final class _GovernanceRemoteChanged extends GovernanceEvent {
  final Set<String> kinds;

  const _GovernanceRemoteChanged(this.kinds);

  @override
  List<Object?> get props => [kinds];
}

/// The connection was dropped; forget the previous Hub's data.
final class _GovernanceReset extends GovernanceEvent {
  const _GovernanceReset();
}

/// `hub.changed` kinds whose data [GovernanceBloc] holds.
const _governanceChangeKinds = {
  'roles',
  'projects',
  'profiles',
  'cron',
  'hooks',
  'hook_run',
  'skills',
  'main_session',
  'integrations',
  'watches',
};

/// Loads and edits roles, projects and fleet data for the session owned by
/// [ConnectionBloc].
///
/// Reloads whenever the connection completes a connect or refresh
/// ([HubConnectionState.syncGeneration] changes) and resets when the session ends.
/// Failures are reported to the connection's error banner through
/// [ConnectionErrorReported]; a successful action clears it, matching the
/// connection's own actions.
class GovernanceBloc extends Bloc<GovernanceEvent, GovernanceState> {
  final ConnectionSessionPort _connection;
  final Duration remoteChangeDebounce;
  late final HubSyncCoordinator _sync;
  final Set<String> _pendingRemoteKinds = <String>{};
  final Map<GovernanceSlice, int> _activeSliceCounts = <GovernanceSlice, int>{};
  final Set<GovernanceSlice> _loadedSlices = <GovernanceSlice>{};
  final Set<GovernanceSlice> _staleSlices = <GovernanceSlice>{};
  bool _summarySupported = true;
  Timer? _remoteChangeDebounceTimer;
  bool _remoteReloadActive = false;
  int _hookTestSeq = 0;

  bool _isSliceActive(GovernanceSlice slice) =>
      (_activeSliceCounts[slice] ?? 0) > 0;

  Set<GovernanceSlice> get _activeSlices => {
    for (final slice in GovernanceSlice.values)
      if (_isSliceActive(slice)) slice,
  };

  GovernanceBloc({
    required ConnectionSessionPort connection,
    this.remoteChangeDebounce = const Duration(milliseconds: 200),
  }) : _connection = connection,
       super(const GovernanceState()) {
    on<_GovernanceSynced>(_onSynced);
    on<_GovernanceRemoteChanged>(_onRemoteChanged);
    on<_GovernanceReset>(_onReset);
    on<GovernanceSlicesActivated>(_onSlicesActivated);
    on<GovernanceSlicesDeactivated>(_onSlicesDeactivated);
    on<GovernanceRoleSaved>(_onRoleSaved);
    on<GovernanceRoleDeleted>(_onRoleDeleted);
    on<GovernanceSaveErrorCleared>(
      (event, emit) => emit(
        state.copyWith(
          clearSaveError: true,
          clearLastSaveAction: true,
          clearLastSaveTargetId: true,
        ),
      ),
    );
    on<GovernanceForceDeleteDismissed>(
      (event, emit) => emit(state.copyWith(clearPendingForceDeleteRole: true)),
    );
    on<GovernanceProjectSaved>(_onProjectSaved);
    on<GovernanceProjectDeleted>(_onProjectDeleted);
    on<GovernanceProfileSaved>(_onProfileSaved);
    on<GovernanceProfileDeleted>(_onProfileDeleted);
    on<GovernanceMainSessionModelSaved>(_onMainSessionModelSaved);
    on<GovernanceMainSessionActivated>(_onMainSessionActivated);
    on<GovernanceCronJobSaved>(_onCronJobSaved);
    on<GovernanceCronJobDeleted>(_onCronJobDeleted);
    on<GovernanceCronJobRunNow>(_onCronJobRunNow);
    on<GovernanceCronReloadRequested>(_onCronReloadRequested);
    on<GovernanceHookSaved>(_onHookSaved);
    on<GovernanceHookDeleted>(_onHookDeleted);
    on<GovernanceHookRunsRequested>(_onHookRunsRequested);
    on<GovernanceHookRunRetried>(_onHookRunRetried);
    on<GovernanceHooksReloadRequested>(_onHooksReloadRequested);
    on<GovernanceHookTested>(_onHookTested);
    on<GovernanceIntegrationSaved>(_onIntegrationSaved);
    on<GovernanceMcpJsonImported>(_onMcpJsonImported);
    on<GovernanceIntegrationDeleted>(_onIntegrationDeleted);
    on<GovernanceIntegrationTested>(_onIntegrationTested);
    on<GovernanceIntegrationsSynced>(_onIntegrationsSynced);
    on<GovernanceIntegrationsReloadRequested>(_onIntegrationsReloadRequested);
    on<GovernanceWatchCancelled>(_onWatchCancelled);
    on<GovernanceWatchesReloadRequested>(_onWatchesReloadRequested);
    on<GovernanceSkillsReloadRequested>(_onSkillsReloadRequested);
    on<GovernanceRuntimesProbeRequested>(_onRuntimesProbeRequested);
    _sync = HubSyncCoordinator(
      sessionPort: connection,
      onSync: (session, {required fresh}) => add(const _GovernanceSynced()),
      onReset: () => add(const _GovernanceReset()),
      changeFilter: (event) => _governanceChangeKinds.contains(event.kind),
      onChange: (event, session) {
        if (!isClosed) {
          _scheduleRemoteChange(event.kind);
        }
      },
    );
  }

  /// The narrow governance repository, or null when disconnected.
  GovernanceRepository? get _client =>
      _connection.currentSession.repositories?.governance;

  WorkspaceFsRepository? get _fsRepo =>
      _connection.currentSession.repositories?.workspaceFs;

  /// Loads Hub-level settings (`autoArchiveDays`, `controlConfirmMode`).
  Future<({int autoArchiveDays, String controlConfirmMode, bool configurable})?>
  fetchHubSettings() async {
    final active = _client;
    if (active == null) return null;
    return active.hubSettings();
  }

  /// Saves Hub-level settings (`autoArchiveDays` and/or `controlConfirmMode`).
  Future<({int autoArchiveDays, String controlConfirmMode})?> saveHubSettings({
    int? autoArchiveDays,
    String? controlConfirmMode,
  }) async {
    final active = _client;
    if (active == null) return null;
    return active.saveHubSettings(
      autoArchiveDays: autoArchiveDays,
      controlConfirmMode: controlConfirmMode,
    );
  }

  /// Reads a file from a local skill directory.
  Future<SkillFileView?> readSkillFile({
    required String name,
    required String path,
  }) async {
    final active = _client;
    if (active == null) return null;
    return active.readSkillFile(name: name, path: path);
  }

  /// Compacts the main session context, optionally guided by [instructions].
  Future<SessionContextView?> compactMainSession({String? instructions}) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    return active.compactMainSession(instructions: instructions);
  }

  /// Reads the log tail of a lifecycle Hook execution run.
  Future<HookRunLogView?> readHookRunLog(String runId, {int? tailBytes}) async {
    final active = _client;
    if (active == null) return null;
    return active.hookRunLog(runId, tailBytes: tailBytes);
  }

  /// Runs a redacted dry-run preview for bulk-importing an `mcpServers` JSON
  /// block without mutating Hub configuration.
  Future<McpJsonImportResultView> previewMcpJsonImport({
    required String json,
    String conflictMode = 'skip',
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    return active.importMcpJson(
      json: json,
      dryRun: true,
      conflictMode: conflictMode,
    );
  }

  /// Dry-runs a draft lifecycle Hook directly for caller-scoped surfaces such as
  /// `HookEditorDialog`, without mutating `GovernanceState.lastHookTestResult`.
  Future<HookTestResultView> testHookDraft({
    String? id,
    HookConfigView? hook,
    String? event,
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    return active.testHook(id: id, hook: hook, event: event);
  }

  Future<PluginInstallPreviewView> previewPluginInstall({
    required String source,
    String? mode,
    String? ref,
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    return active.previewPluginInstall(source: source, mode: mode, ref: ref);
  }

  Future<PluginInstallResultView> installPlugin({
    required String source,
    String? mode,
    String? ref,
    bool force = false,
    bool runPrerequisites = false,
    bool runSetup = true,
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    final res = await active.installPlugin(
      source: source,
      mode: mode,
      ref: ref,
      force: force,
      runPrerequisites: runPrerequisites,
      runSetup: runSetup,
    );
    if (res.ok && !isClosed) {
      add(const GovernanceIntegrationsReloadRequested());
    }
    return res;
  }

  Future<PluginInstallResultView> setupPlugin({
    required String id,
    bool runPrerequisites = false,
    bool runSetup = true,
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    final res = await active.setupPlugin(
      id: id,
      runPrerequisites: runPrerequisites,
      runSetup: runSetup,
    );
    if (!isClosed) {
      add(const GovernanceIntegrationsReloadRequested());
    }
    return res;
  }

  Future<PluginInstallResultView> updatePlugin({
    required String id,
    String? source,
    String? ref,
    bool runPrerequisites = false,
    bool runSetup = true,
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    final res = await active.updatePlugin(
      id: id,
      source: source,
      ref: ref,
      runPrerequisites: runPrerequisites,
      runSetup: runSetup,
    );
    if (!isClosed) {
      add(const GovernanceIntegrationsReloadRequested());
    }
    return res;
  }

  Future<
    ({
      bool ok,
      String id,
      List<InstalledPluginView> plugins,
      List<String> activeIntegrations,
      String? error,
    })
  >
  removePlugin({required String id, bool force = false}) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    final res = await active.removePlugin(id: id, force: force);
    if (res.ok && !isClosed) {
      add(const GovernanceIntegrationsReloadRequested());
    }
    return res;
  }

  Future<({bool ok, String id, int reloadedCount, List<String> integrations})>
  reloadPlugin({required String id}) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    final res = await active.reloadPlugin(id: id);
    if (!isClosed) {
      add(const GovernanceIntegrationsReloadRequested());
    }
    return res;
  }

  Future<PluginLogsView> readPluginInstallLog({
    required String id,
    int? tailBytes,
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    return active.pluginLogs(id: id, tailBytes: tailBytes);
  }

  Future<IntegrationAuthBeginView> beginIntegrationAuth({
    required String id,
    String? mode,
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    return active.beginIntegrationAuth(id: id, mode: mode);
  }

  Future<IntegrationAuthPollView> pollIntegrationAuth({
    required String id,
    required String sessionId,
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    final res = await active.pollIntegrationAuth(id: id, sessionId: sessionId);
    if (res.status == 'completed' && !isClosed) {
      add(const GovernanceIntegrationsReloadRequested());
    }
    return res;
  }

  Future<({bool ok, String? message, VaultCredentialSummaryView? vault})>
  completeIntegrationAuth({
    required String id,
    required String sessionId,
    String? code,
    String? state,
    Map<String, String>? params,
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    final res = await active.completeIntegrationAuth(
      id: id,
      sessionId: sessionId,
      code: code,
      state: state,
      params: params,
    );
    if (res.ok && !isClosed) {
      add(const GovernanceIntegrationsReloadRequested());
    }
    return res;
  }

  Future<({bool ok, bool cleared, String? message})> logoutIntegrationAuth({
    required String id,
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    final res = await active.logoutIntegrationAuth(id: id);
    if (res.ok && !isClosed) {
      add(const GovernanceIntegrationsReloadRequested());
    }
    return res;
  }

  /// Lists remote directories on the Hub host for the directory picker dialog.
  Future<DirectoryListingView> listDirectories({
    String? path,
    bool showHidden = false,
  }) async {
    final fs = _fsRepo;
    if (fs == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    return fs.listDirectories(path: path, showHidden: showHidden);
  }

  /// Lists authenticated GitHub repositories via the Hub host's `gh` CLI.
  Future<GithubRepoListView> listGithubRepos({
    String? query,
    int limit = 30,
  }) async {
    final fs = _fsRepo;
    if (fs == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    return fs.listGithubRepos(query: query, limit: limit);
  }

  void _reportError(Object e, String fallback) {
    _connection.reportError(formatHubError(e, fallbackPrefix: fallback));
  }

  void _scheduleRemoteChange(String kind) {
    if (kind == 'main_session') {
      _connection.requestHealthRefresh();
    }
    _pendingRemoteKinds.add(kind);
    if (_remoteReloadActive) return;
    _remoteChangeDebounceTimer?.cancel();
    _remoteChangeDebounceTimer = Timer(
      remoteChangeDebounce,
      _flushPendingRemoteChanges,
    );
  }

  void _flushPendingRemoteChanges() {
    _remoteChangeDebounceTimer = null;
    if (isClosed || _pendingRemoteKinds.isEmpty || _remoteReloadActive) return;
    final kinds = Set<String>.unmodifiable(_pendingRemoteKinds);
    _pendingRemoteKinds.clear();
    add(_GovernanceRemoteChanged(kinds));
  }

  void _cancelPendingRemoteChanges() {
    _remoteChangeDebounceTimer?.cancel();
    _remoteChangeDebounceTimer = null;
    _pendingRemoteKinds.clear();
  }

  Future<void> _onSynced(
    _GovernanceSynced event,
    Emitter<GovernanceState> emit,
  ) async {
    _cancelPendingRemoteChanges();
    final active = _client;
    if (active == null) return;
    _summarySupported = true;
    await _syncGovernance(active, emit, showLoading: true);
  }

  Future<void> _onSlicesActivated(
    GovernanceSlicesActivated event,
    Emitter<GovernanceState> emit,
  ) async {
    for (final slice in event.slices) {
      _activeSliceCounts[slice] = (_activeSliceCounts[slice] ?? 0) + 1;
    }
    final active = _client;
    if (active == null) return;
    final toFetch = <GovernanceSlice>{
      for (final slice in event.slices)
        if (!_loadedSlices.contains(slice) ||
            _staleSlices.contains(slice) ||
            _sliceHasError(slice))
          slice,
    };
    if (toFetch.isEmpty) return;
    await _fetchDeferredSlices(active, emit, toFetch, showSliceLoading: true);
  }

  void _onSlicesDeactivated(
    GovernanceSlicesDeactivated event,
    Emitter<GovernanceState> emit,
  ) {
    for (final slice in event.slices) {
      final current = _activeSliceCounts[slice] ?? 0;
      if (current <= 1) {
        _activeSliceCounts.remove(slice);
      } else {
        _activeSliceCounts[slice] = current - 1;
      }
    }
  }

  bool _sliceHasError(GovernanceSlice slice) => switch (slice) {
    GovernanceSlice.cron => state.cronJobsSlice.hasError,
    GovernanceSlice.hooks => state.hooksSlice.hasError,
    GovernanceSlice.integrations => state.integrationsSlice.hasError,
    GovernanceSlice.hookRuns || GovernanceSlice.watches => false,
  };

  /// Reloads only the governance slices affected by server-pushed
  /// invalidations. Mutations are committed before their change event is
  /// pushed, so a fetch triggered by any event already sees the post-mutation
  /// state; kinds arriving mid-reload accumulate in [_pendingRemoteKinds] and
  /// run one coalesced follow-up pass for only those new kinds.
  Future<void> _onRemoteChanged(
    _GovernanceRemoteChanged event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    if (_remoteReloadActive) {
      _pendingRemoteKinds.addAll(event.kinds);
      return;
    }
    _remoteReloadActive = true;
    var batch = event.kinds;
    try {
      while (!isClosed) {
        await _loadKinds(active, emit, batch);
        if (isClosed || _pendingRemoteKinds.isEmpty || _client != active) {
          break;
        }
        batch = Set<String>.unmodifiable(_pendingRemoteKinds);
        _pendingRemoteKinds.clear();
      }
    } finally {
      _remoteReloadActive = false;
    }
  }

  void _onReset(_GovernanceReset event, Emitter<GovernanceState> emit) {
    _cancelPendingRemoteChanges();
    _loadedSlices.clear();
    _staleSlices.clear();
    _summarySupported = true;
    emit(const GovernanceState());
  }

  Future<void> _loadKinds(
    GovernanceRepository active,
    Emitter<GovernanceState> emit,
    Set<String> kinds,
  ) async {
    if (kinds.isEmpty) return;

    var needRoles = false;
    var needProjects = false;
    var needMainSession = false;
    var needCron = false;
    var needHooks = false;
    var needHookRuns = false;
    var needSkills = false;
    var needIntegrations = false;
    var needWatches = false;
    var needSummary = false;
    var fallbackCron = false;
    var fallbackWatches = false;
    var fallbackIntegrations = false;

    for (final kind in kinds) {
      switch (kind) {
        case 'hook_run':
          if (_isSliceActive(GovernanceSlice.hookRuns)) {
            needHookRuns = true;
          } else {
            _staleSlices.add(GovernanceSlice.hookRuns);
          }
        case 'watches':
          if (_isSliceActive(GovernanceSlice.watches)) {
            needWatches = true;
          } else {
            _staleSlices.add(GovernanceSlice.watches);
            needSummary = true;
            fallbackWatches = true;
          }
        case 'cron':
          if (_isSliceActive(GovernanceSlice.cron)) {
            needCron = true;
          } else {
            _staleSlices.add(GovernanceSlice.cron);
            needSummary = true;
            fallbackCron = true;
          }
        case 'hooks':
          if (_isSliceActive(GovernanceSlice.hooks)) {
            needHooks = true;
          } else {
            _staleSlices.add(GovernanceSlice.hooks);
          }
        case 'skills':
          needSkills = true;
        case 'projects':
          needProjects = true;
        case 'main_session':
          needMainSession = true;
        case 'profiles':
          needRoles = true;
        case 'roles':
          needRoles = true;
          needProjects = true;
        case 'integrations':
          if (_isSliceActive(GovernanceSlice.integrations)) {
            needIntegrations = true;
          } else {
            _staleSlices.add(GovernanceSlice.integrations);
            needSummary = true;
            fallbackIntegrations = true;
          }
          if (_isSliceActive(GovernanceSlice.watches)) {
            needWatches = true;
          } else {
            _staleSlices.add(GovernanceSlice.watches);
            needSummary = true;
            fallbackWatches = true;
          }
        default:
          await _syncGovernance(active, emit, showLoading: false);
          return;
      }
    }

    if (needSummary && !_summarySupported) {
      needSummary = false;
      if (fallbackCron) needCron = true;
      if (fallbackWatches) needWatches = true;
      if (fallbackIntegrations) needIntegrations = true;
    }

    ({
      ({
        List<RoleView> roles,
        String? defaultRole,
        List<FleetProfileView> profiles,
        ModelCatalogView? models,
      })?
      data,
      String? error,
    })?
    rolesRes;
    ({List<ProjectView>? data, String? error})? projectsRes;
    ({
      ({
        MainSessionModelView? model,
        bool configurable,
        ModelCatalogView? models,
      })?
      data,
      String? error,
    })?
    mainRes;
    ({({List<CronJobView> jobs, bool configurable})? data, String? error})?
    cronRes;
    ({
      ({List<HookConfigView> hooks, bool configurable, bool supported})? data,
      String? error,
    })?
    hooksRes;
    ({List<HookRunView>? data, String? error})? hookRunsRes;
    ({
      ({List<LocalSkillSummaryView> skills, bool reloadable})? data,
      String? error,
    })?
    skillsRes;
    ({
      ({
        List<IntegrationView> integrations,
        List<IntegrationDriverView> drivers,
        List<InstalledPluginView> plugins,
        bool configurable,
      })?
      data,
      String? error,
    })?
    integrationsRes;
    ({
      ({List<ExternalWatchView> watches, List<ScheduledWakeupView> wakeups})?
      data,
      String? error,
    })?
    watchesRes;
    ({
      ({GovernanceSummaryView? summary, bool unsupported})? data,
      String? error,
    })?
    summaryRes;

    final tasks = <Future<void>>[
      if (needRoles)
        _fetchIsolated(
          () => _fetchRolesSafe(active),
          '加载角色失败',
        ).then((v) => rolesRes = v),
      if (needProjects)
        _fetchIsolated(
          () => _fetchProjectsSafe(active),
          '加载项目失败',
        ).then((v) => projectsRes = v),
      if (needMainSession)
        _fetchIsolated(
          () => _fetchMainSessionSafe(active),
          '加载主会话配置失败',
        ).then((v) => mainRes = v),
      if (needCron)
        _fetchIsolated(
          () => _fetchCronJobsSafe(active),
          '加载定时任务失败',
        ).then((v) => cronRes = v),
      if (needHooks)
        _fetchIsolated(
          () => _fetchHooksSafe(active),
          '加载$hookTabLabel失败',
        ).then((v) => hooksRes = v),
      if (needHookRuns)
        _fetchIsolated(
          () => _fetchHookRunsSafe(active),
          '加载 Hook 执行记录失败',
        ).then((v) => hookRunsRes = v),
      if (needSkills)
        _fetchIsolated(
          () => _fetchSkillsSafe(active),
          '加载技能失败',
        ).then((v) => skillsRes = v),
      if (needIntegrations)
        _fetchIsolated(
          () => _fetchIntegrationsSafe(active),
          '加载外部接入失败',
        ).then((v) => integrationsRes = v),
      if (needWatches)
        _fetchIsolated(
          () => _fetchWatchesSafe(active),
          '加载监听与唤醒失败',
        ).then((v) => watchesRes = v),
      if (needSummary)
        _fetchIsolated(
          () => _fetchSummarySafe(active),
          '加载治理摘要失败',
        ).then((v) => summaryRes = v),
    ];
    if (tasks.isEmpty) return;
    await Future.wait(tasks);
    if (isClosed || _client != active) return;

    if (summaryRes?.data?.unsupported == true) {
      _summarySupported = false;
      final legacyTasks = <Future<void>>[
        if (fallbackCron && cronRes == null)
          _fetchIsolated(
            () => _fetchCronJobsSafe(active),
            '加载定时任务失败',
          ).then((v) => cronRes = v),
        if (fallbackIntegrations && integrationsRes == null)
          _fetchIsolated(
            () => _fetchIntegrationsSafe(active),
            '加载外部接入失败',
          ).then((v) => integrationsRes = v),
        if (fallbackWatches && watchesRes == null)
          _fetchIsolated(
            () => _fetchWatchesSafe(active),
            '加载监听与唤醒失败',
          ).then((v) => watchesRes = v),
      ];
      if (legacyTasks.isNotEmpty) {
        await Future.wait(legacyTasks);
        if (isClosed || _client != active) return;
      }
    }

    if (cronRes != null && cronRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.cron);
      _staleSlices.remove(GovernanceSlice.cron);
    }
    if (hooksRes != null && hooksRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.hooks);
      _staleSlices.remove(GovernanceSlice.hooks);
    }
    if (hookRunsRes != null && hookRunsRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.hookRuns);
      _staleSlices.remove(GovernanceSlice.hookRuns);
    }
    if (integrationsRes != null && integrationsRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.integrations);
      _staleSlices.remove(GovernanceSlice.integrations);
    }
    if (watchesRes != null && watchesRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.watches);
      _staleSlices.remove(GovernanceSlice.watches);
    }

    final summary = summaryRes?.data?.summary;
    emit(
      state.copyWith(
        profiles: rolesRes?.data?.profiles,
        roles: rolesRes?.data?.roles,
        defaultRole: rolesRes?.data?.defaultRole,
        clearDefaultRole:
            rolesRes?.data != null && rolesRes!.data!.defaultRole == null,
        modelCatalog: rolesRes?.data?.models ?? mainRes?.data?.models,
        mainSessionModel: mainRes?.data?.model,
        clearMainSessionModel:
            mainRes?.data != null && mainRes!.data!.model == null,
        mainSessionConfigurable: mainRes?.data?.configurable,
        projects: projectsRes?.data,
        cronJobsSlice: cronRes == null
            ? null
            : _resolveSlice(state.cronJobsSlice, cronRes!, (v) => v.jobs),
        cronConfigurable: cronRes?.data?.configurable,
        hooksSlice: hooksRes == null
            ? null
            : _resolveSlice(state.hooksSlice, hooksRes!, (v) => v.hooks),
        hooksConfigurable: hooksRes?.data?.configurable,
        hooksSupported: hooksRes?.data?.supported ?? summary?.hooksSupported,
        hookRuns: hookRunsRes?.data,
        integrationsSlice: integrationsRes == null
            ? null
            : _resolveSlice(
                state.integrationsSlice,
                integrationsRes!,
                (v) => v.integrations,
              ),
        integrationDrivers: integrationsRes?.data?.drivers,
        installedPlugins: integrationsRes?.data?.plugins,
        integrationsConfigurable: integrationsRes?.data?.configurable,
        watches: watchesRes?.data?.watches,
        wakeups: watchesRes?.data?.wakeups,
        summaryCronCount: cronRes?.data != null
            ? cronRes!.data!.jobs.length
            : summary?.cronCount,
        summaryPendingWakeupCount: watchesRes?.data != null
            ? watchesRes!.data!.wakeups
                  .where((w) => w.status == 'pending')
                  .length
            : summary?.pendingWakeupCount,
        summaryActiveWatchCount: watchesRes?.data != null
            ? watchesRes!.data!.watches
                  .where((w) => w.status == 'active')
                  .length
            : summary?.activeWatchCount,
        summaryPluginSources: integrationsRes?.data != null
            ? extractPluginSourceDisplays(integrationsRes!.data!.integrations)
            : summary?.pluginSources,
        skills: skillsRes?.data?.skills,
        skillsReloadable: skillsRes?.data?.reloadable,
        hasLoaded: true,
      ),
    );
    final firstError =
        rolesRes?.error ??
        projectsRes?.error ??
        mainRes?.error ??
        cronRes?.error ??
        hooksRes?.error ??
        hookRunsRes?.error ??
        skillsRes?.error ??
        integrationsRes?.error ??
        watchesRes?.error ??
        summaryRes?.error;
    if (firstError != null) {
      _connection.reportError(firstError);
    }
  }

  Future<({T? data, String? error})> _fetchIsolated<T>(
    Future<T> Function() run,
    String fallbackPrefix,
  ) async {
    try {
      return (data: await run(), error: null);
    } catch (e) {
      return (
        data: null,
        error: formatHubError(e, fallbackPrefix: fallbackPrefix),
      );
    }
  }

  AsyncDataSlice<T> _resolveSlice<T, R>(
    AsyncDataSlice<T> current,
    ({R? data, String? error}) result,
    T Function(R data) select,
  ) {
    if (result.error != null) {
      return current.failed(result.error!);
    }
    return current.loaded(select(result.data as R));
  }

  Future<({GovernanceSummaryView? summary, bool unsupported})>
  _fetchSummarySafe(GovernanceRepository client) async {
    try {
      return (summary: await client.governanceSummary(), unsupported: false);
    } on SuperAgentApiException catch (e) {
      if (e.status == 404 || e.status == 501) {
        return (summary: null, unsupported: true);
      }
      rethrow;
    }
  }

  Future<void> _fetchDeferredSlices(
    GovernanceRepository active,
    Emitter<GovernanceState> emit,
    Set<GovernanceSlice> slices, {
    required bool showSliceLoading,
  }) async {
    if (slices.isEmpty) return;
    final loadCron = slices.contains(GovernanceSlice.cron);
    final loadHooks = slices.contains(GovernanceSlice.hooks);
    final loadHookRuns = slices.contains(GovernanceSlice.hookRuns);
    final loadIntegrations = slices.contains(GovernanceSlice.integrations);
    final loadWatches = slices.contains(GovernanceSlice.watches);

    if (showSliceLoading && (loadCron || loadHooks || loadIntegrations)) {
      emit(
        state.copyWith(
          cronJobsSlice: loadCron ? state.cronJobsSlice.loading() : null,
          hooksSlice: loadHooks ? state.hooksSlice.loading() : null,
          integrationsSlice: loadIntegrations
              ? state.integrationsSlice.loading()
              : null,
        ),
      );
    }

    ({({List<CronJobView> jobs, bool configurable})? data, String? error})?
    cronRes;
    ({
      ({List<HookConfigView> hooks, bool configurable, bool supported})? data,
      String? error,
    })?
    hooksRes;
    ({List<HookRunView>? data, String? error})? hookRunsRes;
    ({
      ({
        List<IntegrationView> integrations,
        List<IntegrationDriverView> drivers,
        List<InstalledPluginView> plugins,
        bool configurable,
      })?
      data,
      String? error,
    })?
    integrationsRes;
    ({
      ({List<ExternalWatchView> watches, List<ScheduledWakeupView> wakeups})?
      data,
      String? error,
    })?
    watchesRes;

    final tasks = <Future<void>>[
      if (loadCron)
        _fetchIsolated(
          () => _fetchCronJobsSafe(active),
          '加载定时任务失败',
        ).then((v) => cronRes = v),
      if (loadHooks)
        _fetchIsolated(
          () => _fetchHooksSafe(active),
          '加载$hookTabLabel失败',
        ).then((v) => hooksRes = v),
      if (loadHookRuns)
        _fetchIsolated(
          () => _fetchHookRunsSafe(active),
          '加载 Hook 执行记录失败',
        ).then((v) => hookRunsRes = v),
      if (loadIntegrations)
        _fetchIsolated(
          () => _fetchIntegrationsSafe(active),
          '加载外部接入失败',
        ).then((v) => integrationsRes = v),
      if (loadWatches)
        _fetchIsolated(
          () => _fetchWatchesSafe(active),
          '加载监听与唤醒失败',
        ).then((v) => watchesRes = v),
    ];
    await Future.wait(tasks);
    if (isClosed || _client != active) return;

    if (cronRes != null && cronRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.cron);
      _staleSlices.remove(GovernanceSlice.cron);
    }
    if (hooksRes != null && hooksRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.hooks);
      _staleSlices.remove(GovernanceSlice.hooks);
    }
    if (hookRunsRes != null && hookRunsRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.hookRuns);
      _staleSlices.remove(GovernanceSlice.hookRuns);
    }
    if (integrationsRes != null && integrationsRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.integrations);
      _staleSlices.remove(GovernanceSlice.integrations);
    }
    if (watchesRes != null && watchesRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.watches);
      _staleSlices.remove(GovernanceSlice.watches);
    }

    emit(
      state.copyWith(
        cronJobsSlice: cronRes == null
            ? null
            : _resolveSlice(state.cronJobsSlice, cronRes!, (v) => v.jobs),
        cronConfigurable: cronRes?.data?.configurable,
        hooksSlice: hooksRes == null
            ? null
            : _resolveSlice(state.hooksSlice, hooksRes!, (v) => v.hooks),
        hooksConfigurable: hooksRes?.data?.configurable,
        hooksSupported: hooksRes?.data?.supported,
        hookRuns: hookRunsRes?.data,
        integrationsSlice: integrationsRes == null
            ? null
            : _resolveSlice(
                state.integrationsSlice,
                integrationsRes!,
                (v) => v.integrations,
              ),
        integrationDrivers: integrationsRes?.data?.drivers,
        installedPlugins: integrationsRes?.data?.plugins,
        integrationsConfigurable: integrationsRes?.data?.configurable,
        watches: watchesRes?.data?.watches,
        wakeups: watchesRes?.data?.wakeups,
      ),
    );
    final firstError =
        cronRes?.error ??
        hooksRes?.error ??
        hookRunsRes?.error ??
        integrationsRes?.error ??
        watchesRes?.error;
    if (firstError != null) {
      _connection.reportError(firstError);
    }
  }

  Future<void> _syncGovernance(
    GovernanceRepository active,
    Emitter<GovernanceState> emit, {
    required bool showLoading,
  }) async {
    final activeSlices = _activeSlices;
    final loadCron =
        activeSlices.contains(GovernanceSlice.cron) || !_summarySupported;
    final loadHooks = activeSlices.contains(GovernanceSlice.hooks);
    final loadHookRuns = activeSlices.contains(GovernanceSlice.hookRuns);
    final loadIntegrations =
        activeSlices.contains(GovernanceSlice.integrations) ||
        !_summarySupported;
    final loadWatches =
        activeSlices.contains(GovernanceSlice.watches) || !_summarySupported;
    final loadSummary = _summarySupported;

    _staleSlices.addAll(GovernanceSlice.values);

    if (showLoading) {
      emit(
        state.copyWith(
          isLoading: true,
          cronJobsSlice: loadCron
              ? state.cronJobsSlice.loading()
              : (state._explicitCronJobsSlice ??
                    const AsyncDataSlice<List<CronJobView>>(data: [])),
          hooksSlice: loadHooks
              ? state.hooksSlice.loading()
              : (state._explicitHooksSlice ??
                    const AsyncDataSlice<List<HookConfigView>>(data: [])),
          integrationsSlice: loadIntegrations
              ? state.integrationsSlice.loading()
              : (state._explicitIntegrationsSlice ??
                    const AsyncDataSlice<List<IntegrationView>>(data: [])),
        ),
      );
    }

    ({
      ({
        List<RoleView> roles,
        String? defaultRole,
        List<FleetProfileView> profiles,
        ModelCatalogView? models,
      })?
      data,
      String? error,
    })?
    rolesRes;
    ({List<ProjectView>? data, String? error})? projectsRes;
    ({
      ({
        MainSessionModelView? model,
        bool configurable,
        ModelCatalogView? models,
      })?
      data,
      String? error,
    })?
    mainRes;
    ({
      ({List<LocalSkillSummaryView> skills, bool reloadable})? data,
      String? error,
    })?
    skillsRes;
    ({
      ({GovernanceSummaryView? summary, bool unsupported})? data,
      String? error,
    })?
    summaryRes;
    ({({List<CronJobView> jobs, bool configurable})? data, String? error})?
    cronRes;
    ({
      ({List<HookConfigView> hooks, bool configurable, bool supported})? data,
      String? error,
    })?
    hooksRes;
    ({List<HookRunView>? data, String? error})? hookRunsRes;
    ({
      ({
        List<IntegrationView> integrations,
        List<IntegrationDriverView> drivers,
        List<InstalledPluginView> plugins,
        bool configurable,
      })?
      data,
      String? error,
    })?
    integrationsRes;
    ({
      ({List<ExternalWatchView> watches, List<ScheduledWakeupView> wakeups})?
      data,
      String? error,
    })?
    watchesRes;

    final tasks = <Future<void>>[
      _fetchIsolated(
        () => _fetchRolesSafe(active),
        '加载角色失败',
      ).then((v) => rolesRes = v),
      _fetchIsolated(
        () => _fetchProjectsSafe(active),
        '加载项目失败',
      ).then((v) => projectsRes = v),
      _fetchIsolated(
        () => _fetchMainSessionSafe(active),
        '加载主会话配置失败',
      ).then((v) => mainRes = v),
      _fetchIsolated(
        () => _fetchSkillsSafe(active),
        '加载技能失败',
      ).then((v) => skillsRes = v),
      if (loadSummary)
        _fetchIsolated(
          () => _fetchSummarySafe(active),
          '加载治理摘要失败',
        ).then((v) => summaryRes = v),
      if (loadCron)
        _fetchIsolated(
          () => _fetchCronJobsSafe(active),
          '加载定时任务失败',
        ).then((v) => cronRes = v),
      if (loadHooks)
        _fetchIsolated(
          () => _fetchHooksSafe(active),
          '加载$hookTabLabel失败',
        ).then((v) => hooksRes = v),
      if (loadHookRuns)
        _fetchIsolated(
          () => _fetchHookRunsSafe(active),
          '加载 Hook 执行记录失败',
        ).then((v) => hookRunsRes = v),
      if (loadIntegrations)
        _fetchIsolated(
          () => _fetchIntegrationsSafe(active),
          '加载外部接入失败',
        ).then((v) => integrationsRes = v),
      if (loadWatches)
        _fetchIsolated(
          () => _fetchWatchesSafe(active),
          '加载监听与唤醒失败',
        ).then((v) => watchesRes = v),
    ];
    await Future.wait(tasks);
    if (isClosed || _client != active) return;

    if (summaryRes?.data?.unsupported == true) {
      _summarySupported = false;
      final legacyTasks = <Future<void>>[
        if (cronRes == null)
          _fetchIsolated(
            () => _fetchCronJobsSafe(active),
            '加载定时任务失败',
          ).then((v) => cronRes = v),
        if (integrationsRes == null)
          _fetchIsolated(
            () => _fetchIntegrationsSafe(active),
            '加载外部接入失败',
          ).then((v) => integrationsRes = v),
        if (watchesRes == null)
          _fetchIsolated(
            () => _fetchWatchesSafe(active),
            '加载监听与唤醒失败',
          ).then((v) => watchesRes = v),
      ];
      if (legacyTasks.isNotEmpty) {
        await Future.wait(legacyTasks);
        if (isClosed || _client != active) return;
      }
    }

    if (cronRes != null && cronRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.cron);
      _staleSlices.remove(GovernanceSlice.cron);
    }
    if (hooksRes != null && hooksRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.hooks);
      _staleSlices.remove(GovernanceSlice.hooks);
    }
    if (hookRunsRes != null && hookRunsRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.hookRuns);
      _staleSlices.remove(GovernanceSlice.hookRuns);
    }
    if (integrationsRes != null && integrationsRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.integrations);
      _staleSlices.remove(GovernanceSlice.integrations);
    }
    if (watchesRes != null && watchesRes!.error == null) {
      _loadedSlices.add(GovernanceSlice.watches);
      _staleSlices.remove(GovernanceSlice.watches);
    }

    final summary = summaryRes?.data?.summary;
    emit(
      state.copyWith(
        profiles: rolesRes?.data?.profiles,
        roles: rolesRes?.data?.roles,
        defaultRole: rolesRes?.data?.defaultRole,
        clearDefaultRole:
            rolesRes?.data != null && rolesRes!.data!.defaultRole == null,
        modelCatalog: rolesRes?.data?.models ?? mainRes?.data?.models,
        mainSessionModel: mainRes?.data?.model,
        clearMainSessionModel:
            mainRes?.data != null && mainRes!.data!.model == null,
        mainSessionConfigurable: mainRes?.data?.configurable,
        projects: projectsRes?.data,
        cronJobsSlice: cronRes != null
            ? _resolveSlice(state.cronJobsSlice, cronRes!, (v) => v.jobs)
            : (state._explicitCronJobsSlice ??
                  const AsyncDataSlice<List<CronJobView>>(data: [])),
        cronConfigurable: cronRes?.data?.configurable,
        hooksSlice: hooksRes != null
            ? _resolveSlice(state.hooksSlice, hooksRes!, (v) => v.hooks)
            : (state._explicitHooksSlice ??
                  const AsyncDataSlice<List<HookConfigView>>(data: [])),
        hooksConfigurable: hooksRes?.data?.configurable,
        hooksSupported: hooksRes?.data?.supported ?? summary?.hooksSupported,
        hookRuns: hookRunsRes?.data,
        integrationsSlice: integrationsRes != null
            ? _resolveSlice(
                state.integrationsSlice,
                integrationsRes!,
                (v) => v.integrations,
              )
            : (state._explicitIntegrationsSlice ??
                  const AsyncDataSlice<List<IntegrationView>>(data: [])),
        integrationDrivers: integrationsRes?.data?.drivers,
        installedPlugins: integrationsRes?.data?.plugins,
        integrationsConfigurable: integrationsRes?.data?.configurable,
        watches: watchesRes?.data?.watches,
        wakeups: watchesRes?.data?.wakeups,
        summaryCronCount: cronRes?.data != null
            ? cronRes!.data!.jobs.length
            : summary?.cronCount,
        summaryPendingWakeupCount: watchesRes?.data != null
            ? watchesRes!.data!.wakeups
                  .where((w) => w.status == 'pending')
                  .length
            : summary?.pendingWakeupCount,
        summaryActiveWatchCount: watchesRes?.data != null
            ? watchesRes!.data!.watches
                  .where((w) => w.status == 'active')
                  .length
            : summary?.activeWatchCount,
        summaryPluginSources: integrationsRes?.data != null
            ? extractPluginSourceDisplays(integrationsRes!.data!.integrations)
            : summary?.pluginSources,
        skills: skillsRes?.data?.skills,
        skillsReloadable: skillsRes?.data?.reloadable,
        isLoading: false,
        hasLoaded: true,
      ),
    );
    final firstError =
        rolesRes?.error ??
        projectsRes?.error ??
        mainRes?.error ??
        hooksRes?.error ??
        integrationsRes?.error ??
        cronRes?.error ??
        skillsRes?.error ??
        watchesRes?.error ??
        hookRunsRes?.error ??
        summaryRes?.error;
    if (firstError != null) {
      _connection.reportError(firstError);
    }
  }

  Future<
    ({
      List<RoleView> roles,
      String? defaultRole,
      List<FleetProfileView> profiles,
      ModelCatalogView? models,
    })
  >
  _fetchRolesSafe(GovernanceRepository client) async {
    try {
      return await client.roles();
    } on SuperAgentApiException catch (e) {
      if (e.status != 404 && e.status != 409) rethrow;
      return (
        roles: const <RoleView>[],
        defaultRole: null,
        profiles: const <FleetProfileView>[],
        models: null,
      );
    }
  }

  Future<List<ProjectView>> _fetchProjectsSafe(
    GovernanceRepository client,
  ) async {
    try {
      return await client.projects();
    } on SuperAgentApiException catch (e) {
      if (e.status != 404 && e.status != 409) rethrow;
      return const [];
    }
  }

  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  _fetchMainSessionSafe(GovernanceRepository client) async {
    try {
      return await client.mainSession();
    } on SuperAgentApiException catch (e) {
      if (e.status != 404 && e.status != 409) rethrow;
      return (model: null, configurable: false, models: null);
    }
  }

  Future<void> _onRoleSaved(
    GovernanceRoleSaved event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: '未连接到 Hub，无法保存角色',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'role.save',
          clearLastSaveTargetId: true,
        ),
      );
      return;
    }
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      final res = await active.saveRole(
        event.role,
        renameFrom: event.renameFrom,
      );
      final projects = await _fetchProjectsSafe(active);
      emit(
        state.copyWith(
          roles: res.roles,
          projects: projects,
          profiles: res.profiles.isNotEmpty ? res.profiles : state.profiles,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'role.save',
          clearLastSaveTargetId: true,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      final msg = formatHubError(e, fallbackPrefix: '保存角色失败');
      emit(
        state.copyWith(
          isSaving: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'role.save',
          clearLastSaveTargetId: true,
        ),
      );
      _reportError(e, '保存角色失败');
    }
  }

  Future<void> _onRoleDeleted(
    GovernanceRoleDeleted event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(clearPendingForceDeleteRole: true));
    try {
      final res = await active.deleteRole(event.name, force: event.force);
      final projects = await _fetchProjectsSafe(active);
      emit(
        state.copyWith(
          roles: res.roles,
          projects: projects,
          profiles: res.profiles.isNotEmpty ? res.profiles : state.profiles,
          lastClearedProjectOwners: res.clearedProjectOwners,
          clearPendingForceDeleteRole: true,
        ),
      );
      _connection.clearError();
    } on SuperAgentApiException catch (e) {
      if (e.status == 409 && !event.force) {
        final rawActive =
            e.details?['activeTickets'] as List<dynamic>? ?? const [];
        final activeTickets = rawActive.map((e) => e.toString()).toList();
        emit(
          state.copyWith(
            pendingForceDeleteRole: (
              roleName: event.name,
              activeTickets: activeTickets,
            ),
          ),
        );
        return;
      }
      _reportError(e, '删除角色失败');
    } catch (e) {
      _reportError(e, '删除角色失败');
    }
  }

  Future<void> _onProjectSaved(
    GovernanceProjectSaved event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: '未连接到 Hub，无法保存项目',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'project.save',
          clearLastSaveTargetId: true,
        ),
      );
      return;
    }
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      final projects = await active.saveProject(
        event.project,
        renameFrom: event.renameFrom,
      );
      emit(
        state.copyWith(
          projects: projects,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'project.save',
          clearLastSaveTargetId: true,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      final msg = formatHubError(e, fallbackPrefix: '保存项目失败');
      emit(
        state.copyWith(
          isSaving: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'project.save',
          clearLastSaveTargetId: true,
        ),
      );
      _reportError(e, '保存项目失败');
    }
  }

  Future<void> _onProjectDeleted(
    GovernanceProjectDeleted event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    try {
      final projects = await active.deleteProject(
        event.name,
        projectId: event.projectId,
      );
      emit(state.copyWith(projects: projects));
      _connection.clearError();
    } catch (e) {
      _reportError(e, '删除项目失败');
    }
  }

  Future<void> _onProfileSaved(
    GovernanceProfileSaved event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: '未连接到 Hub，无法保存执行器',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'profile.save',
          clearLastSaveTargetId: true,
        ),
      );
      return;
    }
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      final res = await active.saveProfile(
        event.profile,
        renameFrom: event.renameFrom,
      );
      emit(
        state.copyWith(
          profiles: res.profiles,
          roles: res.roles ?? state.roles,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'profile.save',
          clearLastSaveTargetId: true,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      final msg = formatHubError(e, fallbackPrefix: '保存执行器失败');
      emit(
        state.copyWith(
          isSaving: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'profile.save',
          clearLastSaveTargetId: true,
        ),
      );
      _reportError(e, '保存执行器失败');
    }
  }

  Future<void> _onProfileDeleted(
    GovernanceProfileDeleted event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    try {
      final res = await active.deleteProfile(event.id);
      emit(
        state.copyWith(profiles: res.profiles, roles: res.roles ?? state.roles),
      );
      _connection.clearError();
    } catch (e) {
      _reportError(e, '删除执行器失败');
    }
  }

  Future<void> _onMainSessionModelSaved(
    GovernanceMainSessionModelSaved event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: '未连接到 Hub，无法保存主会话模型',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'main_session.save',
          clearLastSaveTargetId: true,
        ),
      );
      return;
    }
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      final res = await active.saveMainSessionModel(event.model);
      emit(
        state.copyWith(
          mainSessionModel: res.model ?? event.model,
          mainSessionConfigurable: res.configurable,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'main_session.save',
          clearLastSaveTargetId: true,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      final msg = formatHubError(e, fallbackPrefix: '保存主会话模型失败');
      emit(
        state.copyWith(
          isSaving: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'main_session.save',
          clearLastSaveTargetId: true,
        ),
      );
      _reportError(e, '保存主会话模型失败');
    }
  }

  Future<void> _onMainSessionActivated(
    GovernanceMainSessionActivated event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: '未连接到 Hub，无法启用主会话',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'main_session.activate',
          clearLastSaveTargetId: true,
        ),
      );
      return;
    }
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    final rawKey = event.apiKey?.trim() ?? '';
    String redact(String text) =>
        rawKey.length < 4 ? text : text.replaceAll(rawKey, '[REDACTED]');
    try {
      final res = await active.activateMainSession(
        provider: event.provider,
        modelId: event.modelId,
        apiKey: event.apiKey,
        baseUrl: event.baseUrl,
        api: event.api,
        thinkingLevel: event.thinkingLevel,
      );
      emit(
        state.copyWith(
          mainSessionModel:
              res.model ??
              MainSessionModelView(
                provider: event.provider,
                modelId: event.modelId,
                thinkingLevel: event.thinkingLevel,
              ),
          mainSessionConfigurable: res.configurable,
          modelCatalog: res.models ?? state.modelCatalog,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'main_session.activate',
          clearLastSaveTargetId: true,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
      _connection.requestHealthRefresh();
    } catch (e) {
      final msg = redact(formatHubError(e, fallbackPrefix: '启用主会话失败'));
      emit(
        state.copyWith(
          isSaving: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'main_session.activate',
          clearLastSaveTargetId: true,
        ),
      );
      _connection.reportError(msg);
    }
  }

  Future<({List<CronJobView> jobs, bool configurable})> _fetchCronJobsSafe(
    GovernanceRepository client,
  ) async {
    try {
      return await client.cronJobs();
    } on SuperAgentApiException catch (e) {
      if (e.status != 404 && e.status != 409 && e.status != 501) rethrow;
      return (jobs: const <CronJobView>[], configurable: false);
    }
  }

  Future<({List<HookConfigView> hooks, bool configurable, bool supported})>
  _fetchHooksSafe(GovernanceRepository client) async {
    try {
      final res = await client.hooks();
      return (
        hooks: res.hooks,
        configurable: res.configurable,
        supported: true,
      );
    } on SuperAgentApiException catch (e) {
      if (e.status == 404 || e.status == 501) {
        return (
          hooks: const <HookConfigView>[],
          configurable: false,
          supported: false,
        );
      }
      if (e.status == 409) {
        return (
          hooks: const <HookConfigView>[],
          configurable: false,
          supported: true,
        );
      }
      rethrow;
    }
  }

  Future<List<HookRunView>> _fetchHookRunsSafe(
    GovernanceRepository client,
  ) async {
    try {
      return await client.hookRuns(limit: 50);
    } on SuperAgentApiException catch (e) {
      if (e.status != 404 && e.status != 409 && e.status != 501) rethrow;
      return const <HookRunView>[];
    }
  }

  Future<void> _onHookSaved(
    GovernanceHookSaved event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: '未连接到 Hub，无法保存$hookTabLabel',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'hook.save',
          lastSaveTargetId: event.hook.id,
        ),
      );
      return;
    }
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      final hooks = await active.saveHook(
        event.hook,
        renameFrom: event.renameFrom,
      );
      final matchesInFlight =
          state.testingHookId == event.hook.id ||
          (event.renameFrom != null && state.testingHookId == event.renameFrom);
      if (matchesInFlight) {
        _hookTestSeq++;
      }
      emit(
        state.copyWith(
          hooks: hooks,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'hook.save',
          lastSaveTargetId: event.hook.id,
          clearSaveError: true,
          clearLastHookTestResult: true,
          clearTestingHookId: matchesInFlight,
        ),
      );
      _connection.clearError();
      _connection.emitLocalChange(const HubChangeEvent(kind: 'hooks'));
    } catch (e) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: formatHubError(e, fallbackPrefix: '保存$hookTabLabel失败'),
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'hook.save',
          lastSaveTargetId: event.hook.id,
        ),
      );
    }
  }

  Future<void> _onHookDeleted(
    GovernanceHookDeleted event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      final hooks = await active.deleteHook(event.id);
      final matchesInFlight = state.testingHookId == event.id;
      if (matchesInFlight) {
        _hookTestSeq++;
      }
      emit(
        state.copyWith(
          hooks: hooks,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'hook.delete',
          lastSaveTargetId: event.id,
          clearSaveError: true,
          clearLastHookTestResult: true,
          clearTestingHookId: matchesInFlight,
        ),
      );
      _connection.clearError();
      _connection.emitLocalChange(const HubChangeEvent(kind: 'hooks'));
    } catch (e) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: formatHubError(e, fallbackPrefix: '删除$hookTabLabel失败'),
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'hook.delete',
          lastSaveTargetId: event.id,
        ),
      );
    }
  }

  Future<void> _onHooksReloadRequested(
    GovernanceHooksReloadRequested event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(hooksSlice: state.hooksSlice.loading()));
    final (hooksRes, hookRunsRes) = await (
      _fetchIsolated(() => _fetchHooksSafe(active), '加载$hookTabLabel失败'),
      _fetchIsolated(() => _fetchHookRunsSafe(active), '加载 Hook 执行记录失败'),
    ).wait;
    if (isClosed || _client != active) return;
    if (hooksRes.error == null) {
      _loadedSlices.add(GovernanceSlice.hooks);
      _staleSlices.remove(GovernanceSlice.hooks);
    }
    if (hookRunsRes.error == null) {
      _loadedSlices.add(GovernanceSlice.hookRuns);
      _staleSlices.remove(GovernanceSlice.hookRuns);
    }
    emit(
      state.copyWith(
        hooksSlice: _resolveSlice(state.hooksSlice, hooksRes, (v) => v.hooks),
        hooksConfigurable: hooksRes.data?.configurable,
        hooksSupported: hooksRes.data?.supported,
        hookRuns: hookRunsRes.data,
      ),
    );
    final firstError = hooksRes.error ?? hookRunsRes.error;
    if (firstError != null) {
      _connection.reportError(firstError);
    }
  }

  Future<void> _onCronReloadRequested(
    GovernanceCronReloadRequested event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(cronJobsSlice: state.cronJobsSlice.loading()));
    final cronRes = await _fetchIsolated(
      () => _fetchCronJobsSafe(active),
      '加载定时任务失败',
    );
    if (isClosed || _client != active) return;
    if (cronRes.error == null) {
      _loadedSlices.add(GovernanceSlice.cron);
      _staleSlices.remove(GovernanceSlice.cron);
    }
    emit(
      state.copyWith(
        cronJobsSlice: _resolveSlice(
          state.cronJobsSlice,
          cronRes,
          (v) => v.jobs,
        ),
        cronConfigurable: cronRes.data?.configurable,
      ),
    );
    if (cronRes.error != null) {
      _connection.reportError(cronRes.error!);
    }
  }

  Future<void> _onHookRunsRequested(
    GovernanceHookRunsRequested event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    try {
      final runs = await active.hookRuns(
        planId: event.planId,
        hookId: event.hookId,
        projectId: event.projectId,
        status: event.status,
        limit: 50,
      );
      emit(state.copyWith(hookRuns: runs));
    } on SuperAgentApiException catch (e) {
      if (e.status == 404 || e.status == 501) {
        emit(
          state.copyWith(
            hooks: const [],
            hooksConfigurable: false,
            hooksSupported: false,
            hookRuns: const [],
          ),
        );
        return;
      }
      _reportError(e, '加载 Hook 执行记录失败');
    } catch (e) {
      _reportError(e, '加载 Hook 执行记录失败');
    }
  }

  Future<void> _onHookRunRetried(
    GovernanceHookRunRetried event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null || state.isSaving) return;
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      await active.retryHookRun(event.runId);
      final runs = await _fetchHookRunsSafe(active);
      if (isClosed || !identical(_client, active)) return;
      emit(state.copyWith(hookRuns: runs, isSaving: false));
      _connection.clearError();
      _connection.emitLocalChange(const HubChangeEvent(kind: 'hook_run'));
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      final msg = formatHubError(e, fallbackPrefix: '重试 Hook 失败');
      emit(
        state.copyWith(
          isSaving: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'hook_run.retry',
          lastSaveTargetId: event.runId,
        ),
      );
      _reportError(e, '重试 Hook 失败');
    }
  }

  Future<void> _onHookTested(
    GovernanceHookTested event,
    Emitter<GovernanceState> emit,
  ) async {
    final seq = ++_hookTestSeq;
    final active = _client;
    final targetId = event.id ?? event.hook?.id ?? '__draft__';
    if (active == null) {
      emit(
        state.copyWith(
          clearTestingHookId: true,
          lastHookTestResult: HookTestResultView(
            ok: false,
            hookId: event.id ?? event.hook?.id ?? '',
            hookName: event.hook?.name ?? event.id ?? '',
            event: event.event ?? 'plan.completed',
            cwd: '',
            status: 'failed',
            durationMs: 0,
            timedOut: false,
            error: '未连接到 Hub，无法测试$hookTabLabel',
          ),
        ),
      );
      return;
    }
    emit(
      state.copyWith(
        testingHookId: targetId,
        clearLastHookTestResult: true,
        clearSaveError: true,
      ),
    );
    try {
      final res = await active.testHook(
        id: event.id,
        hook: event.hook,
        event: event.event,
      );
      if (isClosed || !identical(_client, active) || seq != _hookTestSeq) {
        return;
      }
      emit(state.copyWith(clearTestingHookId: true, lastHookTestResult: res));
      _connection.clearError();
    } catch (e) {
      if (isClosed || !identical(_client, active) || seq != _hookTestSeq) {
        return;
      }
      emit(
        state.copyWith(
          clearTestingHookId: true,
          lastHookTestResult: HookTestResultView(
            ok: false,
            hookId: event.id ?? event.hook?.id ?? '',
            hookName: event.hook?.name ?? event.id ?? '',
            event: event.event ?? 'plan.completed',
            cwd: '',
            status: 'failed',
            durationMs: 0,
            timedOut: false,
            error: formatHubError(e, fallbackPrefix: '测试$hookTabLabel失败'),
          ),
        ),
      );
    }
  }

  Future<void> _onCronJobSaved(
    GovernanceCronJobSaved event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      final jobs = await active.saveCronJob(
        event.job,
        renameFrom: event.renameFrom,
      );
      emit(
        state.copyWith(
          cronJobs: jobs,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'cron.save',
          lastSaveTargetId: event.job.job,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: formatHubError(e, fallbackPrefix: '保存定时任务失败'),
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'cron.save',
          lastSaveTargetId: event.job.job,
        ),
      );
    }
  }

  Future<void> _onCronJobDeleted(
    GovernanceCronJobDeleted event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      final jobs = await active.deleteCronJob(event.job);
      emit(
        state.copyWith(
          cronJobs: jobs,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'cron.delete',
          lastSaveTargetId: event.job,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: formatHubError(e, fallbackPrefix: '删除定时任务失败'),
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'cron.delete',
          lastSaveTargetId: event.job,
        ),
      );
    }
  }

  Future<void> _onCronJobRunNow(
    GovernanceCronJobRunNow event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    if (state.runningCronJobs.contains(event.job)) return;
    emit(
      state.copyWith(runningCronJobs: {...state.runningCronJobs, event.job}),
    );
    try {
      await active.runCronJobNow(event.job);
      if (isClosed || _client != active) return;
      final refreshed = await _fetchCronJobsSafe(active);
      if (isClosed || _client != active) return;
      emit(
        state.copyWith(
          cronJobs: refreshed.jobs,
          cronConfigurable: refreshed.configurable,
          runningCronJobs: {
            for (final j in state.runningCronJobs)
              if (j != event.job) j,
          },
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'cron.run',
          lastSaveTargetId: event.job,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      if (isClosed || _client != active) return;
      final msg = formatHubError(e, fallbackPrefix: '立即执行定时任务失败');
      emit(
        state.copyWith(
          runningCronJobs: {
            for (final j in state.runningCronJobs)
              if (j != event.job) j,
          },
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'cron.run',
          lastSaveTargetId: event.job,
        ),
      );
      _reportError(e, '立即执行定时任务失败');
    }
  }

  Future<({List<LocalSkillSummaryView> skills, bool reloadable})>
  _fetchSkillsSafe(GovernanceRepository client) async {
    try {
      return await client.skills();
    } on SuperAgentApiException catch (e) {
      if (e.status != 404 && e.status != 409 && e.status != 501) rethrow;
      return (skills: const <LocalSkillSummaryView>[], reloadable: false);
    }
  }

  Future<void> _onSkillsReloadRequested(
    GovernanceSkillsReloadRequested event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(isLoading: true));
    try {
      final skills = await active.reloadSkills();
      emit(state.copyWith(skills: skills, isLoading: false));
      _connection.clearError();
    } catch (e) {
      emit(state.copyWith(isLoading: false));
      _reportError(e, '刷新本地 Skills 失败');
    }
  }

  Future<
    ({
      List<IntegrationView> integrations,
      List<IntegrationDriverView> drivers,
      List<InstalledPluginView> plugins,
      bool configurable,
    })
  >
  _fetchIntegrationsSafe(GovernanceRepository client) async {
    try {
      return await client.integrations();
    } on SuperAgentApiException catch (e) {
      if (e.status != 404 && e.status != 409 && e.status != 501) rethrow;
      return (
        integrations: const <IntegrationView>[],
        drivers: const <IntegrationDriverView>[],
        plugins: const <InstalledPluginView>[],
        configurable: false,
      );
    }
  }

  Future<({List<ExternalWatchView> watches, List<ScheduledWakeupView> wakeups})>
  _fetchWatchesSafe(GovernanceRepository client) async {
    try {
      return await client.watches();
    } on SuperAgentApiException catch (e) {
      if (e.status != 404 && e.status != 409 && e.status != 501) rethrow;
      return (
        watches: const <ExternalWatchView>[],
        wakeups: const <ScheduledWakeupView>[],
      );
    }
  }

  Future<void> _onIntegrationSaved(
    GovernanceIntegrationSaved event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: '未连接到 Hub，无法保存外部接入',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'integration.save',
          lastSaveTargetId: event.integration.id,
        ),
      );
      return;
    }
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      final res = await active.saveIntegration(
        event.integration,
        renameFrom: event.renameFrom,
        clearSecrets: event.clearSecrets,
      );
      emit(
        state.copyWith(
          integrations: res.integrations,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'integration.save',
          lastSaveTargetId: event.integration.id,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: formatHubError(e, fallbackPrefix: '保存外部接入失败'),
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'integration.save',
          lastSaveTargetId: event.integration.id,
        ),
      );
    }
  }

  Future<void> _onMcpJsonImported(
    GovernanceMcpJsonImported event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: '未连接到 Hub，无法导入 MCP 服务',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'integration.import',
          clearLastSaveTargetId: true,
        ),
      );
      return;
    }
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      final res = await active.importMcpJson(
        json: event.json,
        dryRun: false,
        conflictMode: event.conflictMode,
        selectedIds: event.selectedIds,
      );
      if (isClosed || !identical(_client, active)) return;
      final nextIntegrations =
          res.integrations ??
          (await _fetchIntegrationsSafe(active)).integrations;
      if (isClosed || !identical(_client, active)) return;
      if (!res.ok || res.summary.failed > 0) {
        final failedDetails = res.entries
            .where((e) => e.status == 'error' && (e.error?.isNotEmpty ?? false))
            .map((e) => '${e.id.isNotEmpty ? e.id : e.sourceKey}: ${e.error}')
            .take(3)
            .join('；');
        final String message;
        if (res.summary.savedCount > 0) {
          message =
              '部分 MCP 服务导入失败（成功 ${res.summary.savedCount}，失败 ${res.summary.failed}）'
              '${failedDetails.isNotEmpty ? '：$failedDetails' : ''}';
        } else {
          message =
              '导入 MCP 服务失败'
              '${failedDetails.isNotEmpty ? '：$failedDetails' : ''}';
        }
        emit(
          state.copyWith(
            integrations: nextIntegrations,
            isSaving: false,
            saveError: message,
            saveErrorNonce: state.saveErrorNonce + 1,
            lastSaveAction: 'integration.import',
            clearLastSaveTargetId: true,
          ),
        );
        if (res.summary.savedCount > 0) {
          _connection.emitLocalChange(
            const HubChangeEvent(kind: 'integrations'),
          );
        }
        return;
      }
      emit(
        state.copyWith(
          integrations: nextIntegrations,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'integration.import',
          clearLastSaveTargetId: true,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
      _connection.emitLocalChange(const HubChangeEvent(kind: 'integrations'));
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      emit(
        state.copyWith(
          isSaving: false,
          saveError: formatHubError(e, fallbackPrefix: '导入 MCP 服务失败'),
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'integration.import',
          clearLastSaveTargetId: true,
        ),
      );
    }
  }

  Future<void> _onIntegrationDeleted(
    GovernanceIntegrationDeleted event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      final next = await active.deleteIntegration(event.id, force: event.force);
      final watchesRes = await _fetchWatchesSafe(active);
      emit(
        state.copyWith(
          integrations: next,
          watches: watchesRes.watches,
          wakeups: watchesRes.wakeups,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'integration.delete',
          lastSaveTargetId: event.id,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: formatHubError(e, fallbackPrefix: '删除外部接入失败'),
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'integration.delete',
          lastSaveTargetId: event.id,
        ),
      );
    }
  }

  Future<void> _onIntegrationTested(
    GovernanceIntegrationTested event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(
      state.copyWith(
        testingIntegrationId: event.id ?? event.integration?.id ?? '__draft__',
        clearLastIntegrationTestResult: true,
        clearSaveError: true,
      ),
    );
    try {
      final res = await active.testIntegration(
        id: event.id,
        integration: event.integration,
        clearSecrets: event.clearSecrets,
      );
      final listRes = await _fetchIntegrationsSafe(active);
      emit(
        state.copyWith(
          integrations: listRes.integrations,
          clearTestingIntegrationId: true,
          lastIntegrationTestResult: res,
        ),
      );
      _connection.clearError();
    } catch (e) {
      emit(
        state.copyWith(
          clearTestingIntegrationId: true,
          lastIntegrationTestResult: IntegrationTestResultView(
            ok: false,
            summary: formatHubError(e, fallbackPrefix: '测试连接失败'),
          ),
        ),
      );
    }
  }

  Future<void> _onIntegrationsSynced(
    GovernanceIntegrationsSynced event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(isLoading: true));
    try {
      await active.syncIntegrations(id: event.id);
      final listRes = await _fetchIntegrationsSafe(active);
      final watchesRes = await _fetchWatchesSafe(active);
      emit(
        state.copyWith(
          integrations: listRes.integrations,
          integrationDrivers: listRes.drivers,
          installedPlugins: listRes.plugins,
          integrationsConfigurable: listRes.configurable,
          watches: watchesRes.watches,
          wakeups: watchesRes.wakeups,
          isLoading: false,
          integrationSyncSuccessNonce: state.integrationSyncSuccessNonce + 1,
          lastSaveAction: 'integration.sync',
          lastSaveTargetId: event.id,
          clearLastSaveTargetId: event.id == null,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      final msg = formatHubError(e, fallbackPrefix: '同步外部接入失败');
      emit(
        state.copyWith(
          isLoading: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'integration.sync',
          lastSaveTargetId: event.id,
          clearLastSaveTargetId: event.id == null,
        ),
      );
      _reportError(e, '同步外部接入失败');
    }
  }

  Future<void> _onIntegrationsReloadRequested(
    GovernanceIntegrationsReloadRequested event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(integrationsSlice: state.integrationsSlice.loading()));
    final (listRes, watchesRes) = await (
      _fetchIsolated(() => _fetchIntegrationsSafe(active), '加载外部接入失败'),
      _fetchIsolated(() => _fetchWatchesSafe(active), '加载监听与唤醒失败'),
    ).wait;
    if (isClosed || _client != active) return;
    if (listRes.error == null) {
      _loadedSlices.add(GovernanceSlice.integrations);
      _staleSlices.remove(GovernanceSlice.integrations);
    }
    if (watchesRes.error == null) {
      _loadedSlices.add(GovernanceSlice.watches);
      _staleSlices.remove(GovernanceSlice.watches);
    }
    emit(
      state.copyWith(
        integrationsSlice: _resolveSlice(
          state.integrationsSlice,
          listRes,
          (v) => v.integrations,
        ),
        integrationDrivers: listRes.data?.drivers,
        installedPlugins: listRes.data?.plugins,
        integrationsConfigurable: listRes.data?.configurable,
        watches: watchesRes.data?.watches,
        wakeups: watchesRes.data?.wakeups,
      ),
    );
    final firstError = listRes.error ?? watchesRes.error;
    if (firstError != null) {
      _connection.reportError(firstError);
    }
  }

  Future<void> _onWatchesReloadRequested(
    GovernanceWatchesReloadRequested event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    try {
      final watchesRes = await _fetchWatchesSafe(active);
      if (isClosed || _client != active) return;
      _loadedSlices.add(GovernanceSlice.watches);
      _staleSlices.remove(GovernanceSlice.watches);
      emit(
        state.copyWith(
          watches: watchesRes.watches,
          wakeups: watchesRes.wakeups,
        ),
      );
      _connection.clearError();
    } catch (e) {
      _reportError(e, '刷新监听与复查失败');
    }
  }

  Future<void> _onWatchCancelled(
    GovernanceWatchCancelled event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    final key = watchCancelKey(kind: event.kind, id: event.id);
    if (state.cancellingWatchKeys.contains(key)) return;
    final action = event.kind == 'wakeup' ? 'wakeup.cancel' : 'watch.cancel';
    final fallback = event.kind == 'wakeup' ? '取消复查失败' : '取消监听失败';
    emit(
      state.copyWith(
        cancellingWatchKeys: {...state.cancellingWatchKeys, key},
        clearSaveError: true,
      ),
    );
    try {
      await active.cancelWatch(id: event.id, kind: event.kind);
      if (isClosed || !identical(_client, active)) return;
      final watchesRes = await _fetchWatchesSafe(active);
      if (isClosed || !identical(_client, active)) return;
      emit(
        state.copyWith(
          watches: watchesRes.watches,
          wakeups: watchesRes.wakeups,
          cancellingWatchKeys: {
            for (final k in state.cancellingWatchKeys)
              if (k != key) k,
          },
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: action,
          lastSaveTargetId: event.id,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      final msg = formatHubError(e, fallbackPrefix: fallback);
      emit(
        state.copyWith(
          cancellingWatchKeys: {
            for (final k in state.cancellingWatchKeys)
              if (k != key) k,
          },
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: action,
          lastSaveTargetId: event.id,
        ),
      );
      _reportError(e, fallback);
    }
  }

  Future<void> _onRuntimesProbeRequested(
    GovernanceRuntimesProbeRequested event,
    Emitter<GovernanceState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(probingRuntimes: true));
    try {
      final probes = await active.probeRuntimes();
      emit(
        state.copyWith(
          runtimeProbes: probes,
          probingRuntimes: false,
          runtimeProbingSupported: true,
          runtimeProbeAttempted: true,
        ),
      );
      _connection.clearError();
    } on SuperAgentApiException catch (e) {
      if (e.status == 404 || e.status == 501) {
        emit(
          state.copyWith(
            runtimeProbes: const [],
            probingRuntimes: false,
            runtimeProbingSupported: false,
            runtimeProbeAttempted: true,
          ),
        );
        return;
      }
      emit(state.copyWith(probingRuntimes: false, runtimeProbeAttempted: true));
      if (!event.silent) {
        _reportError(e, '检测本机运行环境失败');
      }
    } catch (e) {
      emit(state.copyWith(probingRuntimes: false, runtimeProbeAttempted: true));
      if (!event.silent) {
        _reportError(e, '检测本机运行环境失败');
      }
    }
  }

  @override
  Future<void> close() async {
    _cancelPendingRemoteChanges();
    await _sync.dispose();
    return super.close();
  }
}
