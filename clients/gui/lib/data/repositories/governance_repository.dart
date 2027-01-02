import '../../core/models/hub_models.dart';
import '../../core/protocol/superagent_client.dart';

/// Narrow repository port for Roles, Worker Profiles, Main Session model,
/// Projects, Hub Settings, Cron Jobs, Skills, and Runtime Probes.
abstract interface class GovernanceRepository {
  Future<
    ({
      List<RoleView> roles,
      String? defaultRole,
      List<FleetProfileView> profiles,
      ModelCatalogView? models,
    })
  >
  roles();
  Future<({List<RoleView> roles, List<FleetProfileView> profiles})> saveRole(
    RoleView role, {
    String? renameFrom,
  });
  Future<
    ({
      List<RoleView> roles,
      List<FleetProfileView> profiles,
      List<String> clearedProjectOwners,
    })
  >
  deleteRole(String name, {bool force = false});
  Future<List<FleetProfileView>> profiles({String? nodeId});
  Future<({List<FleetProfileView> profiles, List<RoleView>? roles})>
  saveProfile(FleetProfileView profile, {String? renameFrom});
  Future<({List<FleetProfileView> profiles, List<RoleView>? roles})>
  deleteProfile(String id);
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  mainSession();
  Future<({MainSessionModelView? model, bool configurable})>
  saveMainSessionModel(MainSessionModelView model);
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  activateMainSession({
    required String provider,
    required String modelId,
    String? apiKey,
    String? baseUrl,
    String? api,
    String? thinkingLevel,
  });
  Future<SessionContextView?> compactMainSession({String? instructions});
  Future<List<ProjectView>> projects();
  Future<List<ProjectView>> saveProject(
    ProjectView project, {
    String? renameFrom,
  });
  Future<List<ProjectView>> deleteProject(String name, {String? projectId});
  Future<({int autoArchiveDays, String controlConfirmMode, bool configurable})>
  hubSettings();
  Future<({int autoArchiveDays, String controlConfirmMode})> saveHubSettings({
    int? autoArchiveDays,
    String? controlConfirmMode,
  });
  Future<({List<CronJobView> jobs, bool configurable})> cronJobs();
  Future<GovernanceSummaryView> governanceSummary();
  Future<List<CronJobView>> saveCronJob(CronJobView job, {String? renameFrom});
  Future<List<CronJobView>> deleteCronJob(String job);
  Future<({String triggerId, String job})> runCronJobNow(String job);
  Future<({List<HookConfigView> hooks, bool configurable})> hooks({
    String? projectId,
    String? project,
  });
  Future<List<HookConfigView>> saveHook(
    HookConfigView hook, {
    String? renameFrom,
  });
  Future<List<HookConfigView>> deleteHook(String id);
  Future<List<HookRunView>> hookRuns({
    int? planId,
    String? hookId,
    String? projectId,
    String? status,
    int? limit,
  });
  Future<HookRunLogView> hookRunLog(String runId, {int? tailBytes});
  Future<HookRunView> retryHookRun(String runId);
  Future<HookTestResultView> testHook({
    String? id,
    HookConfigView? hook,
    String? event,
  });
  Future<
    ({
      List<IntegrationView> integrations,
      List<IntegrationDriverView> drivers,
      List<InstalledPluginView> plugins,
      bool configurable,
    })
  >
  integrations();
  Future<({IntegrationView integration, List<IntegrationView> integrations})>
  saveIntegration(
    IntegrationView integration, {
    String? renameFrom,
    List<String>? clearSecrets,
  });
  Future<McpJsonImportResultView> importMcpJson({
    required String json,
    bool dryRun = false,
    String conflictMode = 'skip',
    List<String>? selectedIds,
  });
  Future<List<IntegrationView>> deleteIntegration(
    String id, {
    bool force = false,
  });
  Future<IntegrationTestResultView> testIntegration({
    String? id,
    IntegrationView? integration,
    List<String>? clearSecrets,
  });
  Future<Map<String, dynamic>> syncIntegrations({String? id});
  Future<PluginInstallPreviewView> previewPluginInstall({
    required String source,
    String? mode,
    String? ref,
  });
  Future<PluginInstallResultView> installPlugin({
    required String source,
    String? mode,
    String? ref,
    bool force = false,
    bool runPrerequisites = false,
    bool runSetup = true,
  });
  Future<PluginInstallResultView> setupPlugin({
    required String id,
    bool runPrerequisites = false,
    bool runSetup = true,
  });
  Future<PluginInstallResultView> updatePlugin({
    required String id,
    String? source,
    String? ref,
    bool runPrerequisites = false,
    bool runSetup = true,
  });
  Future<
    ({
      bool ok,
      String id,
      List<InstalledPluginView> plugins,
      List<String> activeIntegrations,
      String? error,
    })
  >
  removePlugin({required String id, bool force = false});
  Future<({bool ok, String id, int reloadedCount, List<String> integrations})>
  reloadPlugin({required String id});
  Future<PluginLogsView> pluginLogs({required String id, int? tailBytes});
  Future<IntegrationAuthBeginView> beginIntegrationAuth({
    required String id,
    String? mode,
  });
  Future<IntegrationAuthPollView> pollIntegrationAuth({
    required String id,
    required String sessionId,
  });
  Future<({bool ok, String? message, VaultCredentialSummaryView? vault})>
  completeIntegrationAuth({
    required String id,
    required String sessionId,
    String? code,
    String? state,
    Map<String, String>? params,
  });
  Future<({bool ok, bool cleared, String? message})> logoutIntegrationAuth({
    required String id,
  });
  Future<({List<ExternalWatchView> watches, List<ScheduledWakeupView> wakeups})>
  watches({int? planId, String? integrationId});
  Future<bool> cancelWatch({required String id, String kind = 'watch'});
  Future<({List<LocalSkillSummaryView> skills, bool reloadable})> skills();
  Future<SkillFileView> readSkillFile({
    required String name,
    required String path,
  });
  Future<List<LocalSkillSummaryView>> reloadSkills();
  Future<List<RuntimeProbeView>> probeRuntimes();
  Future<SessionContextView> fetchContext({String target = 'main'});
}

class TransportGovernanceRepository implements GovernanceRepository {
  final SuperAgentTransport _transport;

  const TransportGovernanceRepository(this._transport);

  @override
  Future<
    ({
      List<RoleView> roles,
      String? defaultRole,
      List<FleetProfileView> profiles,
      ModelCatalogView? models,
    })
  >
  roles() => _transport.roles();

  @override
  Future<({List<RoleView> roles, List<FleetProfileView> profiles})> saveRole(
    RoleView role, {
    String? renameFrom,
  }) => _transport.saveRole(role, renameFrom: renameFrom);

  @override
  Future<
    ({
      List<RoleView> roles,
      List<FleetProfileView> profiles,
      List<String> clearedProjectOwners,
    })
  >
  deleteRole(String name, {bool force = false}) =>
      _transport.deleteRole(name, force: force);

  @override
  Future<List<FleetProfileView>> profiles({String? nodeId}) =>
      _transport.profiles(nodeId: nodeId);

  @override
  Future<({List<FleetProfileView> profiles, List<RoleView>? roles})>
  saveProfile(FleetProfileView profile, {String? renameFrom}) =>
      _transport.saveProfile(profile, renameFrom: renameFrom);

  @override
  Future<({List<FleetProfileView> profiles, List<RoleView>? roles})>
  deleteProfile(String id) => _transport.deleteProfile(id);

  @override
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  mainSession() => _transport.mainSession();

  @override
  Future<({MainSessionModelView? model, bool configurable})>
  saveMainSessionModel(MainSessionModelView model) =>
      _transport.saveMainSessionModel(model);

  @override
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  activateMainSession({
    required String provider,
    required String modelId,
    String? apiKey,
    String? baseUrl,
    String? api,
    String? thinkingLevel,
  }) => _transport.activateMainSession(
    provider: provider,
    modelId: modelId,
    apiKey: apiKey,
    baseUrl: baseUrl,
    api: api,
    thinkingLevel: thinkingLevel,
  );

  @override
  Future<SessionContextView?> compactMainSession({String? instructions}) =>
      _transport.compactMainSession(instructions: instructions);

  @override
  Future<List<ProjectView>> projects() => _transport.projects();

  @override
  Future<List<ProjectView>> saveProject(
    ProjectView project, {
    String? renameFrom,
  }) => _transport.saveProject(project, renameFrom: renameFrom);

  @override
  Future<List<ProjectView>> deleteProject(String name, {String? projectId}) =>
      _transport.deleteProject(name, projectId: projectId);

  @override
  Future<({int autoArchiveDays, String controlConfirmMode, bool configurable})>
  hubSettings() => _transport.hubSettings();

  @override
  Future<({int autoArchiveDays, String controlConfirmMode})> saveHubSettings({
    int? autoArchiveDays,
    String? controlConfirmMode,
  }) => _transport.saveHubSettings(
    autoArchiveDays: autoArchiveDays,
    controlConfirmMode: controlConfirmMode,
  );

  @override
  Future<({List<CronJobView> jobs, bool configurable})> cronJobs() =>
      _transport.cronJobs();

  @override
  Future<GovernanceSummaryView> governanceSummary() =>
      _transport.governanceSummary();

  @override
  Future<List<CronJobView>> saveCronJob(
    CronJobView job, {
    String? renameFrom,
  }) => _transport.saveCronJob(job, renameFrom: renameFrom);

  @override
  Future<List<CronJobView>> deleteCronJob(String job) =>
      _transport.deleteCronJob(job);

  @override
  Future<({String triggerId, String job})> runCronJobNow(String job) =>
      _transport.runCronJobNow(job);

  @override
  Future<({List<HookConfigView> hooks, bool configurable})> hooks({
    String? projectId,
    String? project,
  }) => _transport.hooks(projectId: projectId, project: project);

  @override
  Future<List<HookConfigView>> saveHook(
    HookConfigView hook, {
    String? renameFrom,
  }) => _transport.saveHook(hook, renameFrom: renameFrom);

  @override
  Future<List<HookConfigView>> deleteHook(String id) =>
      _transport.deleteHook(id);

  @override
  Future<List<HookRunView>> hookRuns({
    int? planId,
    String? hookId,
    String? projectId,
    String? status,
    int? limit,
  }) => _transport.hookRuns(
    planId: planId,
    hookId: hookId,
    projectId: projectId,
    status: status,
    limit: limit,
  );

  @override
  Future<HookRunLogView> hookRunLog(String runId, {int? tailBytes}) =>
      _transport.hookRunLog(runId, tailBytes: tailBytes);

  @override
  Future<HookRunView> retryHookRun(String runId) =>
      _transport.retryHookRun(runId);

  @override
  Future<HookTestResultView> testHook({
    String? id,
    HookConfigView? hook,
    String? event,
  }) => _transport.testHook(id: id, hook: hook, event: event);

  @override
  Future<
    ({
      List<IntegrationView> integrations,
      List<IntegrationDriverView> drivers,
      List<InstalledPluginView> plugins,
      bool configurable,
    })
  >
  integrations() => _transport.integrations();

  @override
  Future<({IntegrationView integration, List<IntegrationView> integrations})>
  saveIntegration(
    IntegrationView integration, {
    String? renameFrom,
    List<String>? clearSecrets,
  }) => _transport.saveIntegration(
    integration,
    renameFrom: renameFrom,
    clearSecrets: clearSecrets,
  );

  @override
  Future<McpJsonImportResultView> importMcpJson({
    required String json,
    bool dryRun = false,
    String conflictMode = 'skip',
    List<String>? selectedIds,
  }) => _transport.importMcpJson(
    json: json,
    dryRun: dryRun,
    conflictMode: conflictMode,
    selectedIds: selectedIds,
  );

  @override
  Future<List<IntegrationView>> deleteIntegration(
    String id, {
    bool force = false,
  }) => _transport.deleteIntegration(id, force: force);

  @override
  Future<IntegrationTestResultView> testIntegration({
    String? id,
    IntegrationView? integration,
    List<String>? clearSecrets,
  }) => _transport.testIntegration(
    id: id,
    integration: integration,
    clearSecrets: clearSecrets,
  );

  @override
  Future<Map<String, dynamic>> syncIntegrations({String? id}) =>
      _transport.syncIntegrations(id: id);

  @override
  Future<PluginInstallPreviewView> previewPluginInstall({
    required String source,
    String? mode,
    String? ref,
  }) async {
    final raw = await _transport.previewPluginInstall(
      source: source,
      mode: mode,
      ref: ref,
    );
    return PluginInstallPreviewView.fromJson(raw);
  }

  @override
  Future<PluginInstallResultView> installPlugin({
    required String source,
    String? mode,
    String? ref,
    bool force = false,
    bool runPrerequisites = false,
    bool runSetup = true,
  }) async {
    final raw = await _transport.installPlugin(
      source: source,
      mode: mode,
      ref: ref,
      force: force,
      runPrerequisites: runPrerequisites,
      runSetup: runSetup,
    );
    return PluginInstallResultView.fromJson(raw);
  }

  @override
  Future<PluginInstallResultView> setupPlugin({
    required String id,
    bool runPrerequisites = false,
    bool runSetup = true,
  }) async {
    final raw = await _transport.setupPlugin(
      id: id,
      runPrerequisites: runPrerequisites,
      runSetup: runSetup,
    );
    return PluginInstallResultView.fromJson(raw);
  }

  @override
  Future<PluginInstallResultView> updatePlugin({
    required String id,
    String? source,
    String? ref,
    bool runPrerequisites = false,
    bool runSetup = true,
  }) async {
    final raw = await _transport.updatePlugin(
      id: id,
      source: source,
      ref: ref,
      runPrerequisites: runPrerequisites,
      runSetup: runSetup,
    );
    return PluginInstallResultView.fromJson(raw);
  }

  @override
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
    try {
      final raw = await _transport.removePlugin(id: id, force: force);
      final rawPlugins = raw['plugins'] as List<dynamic>? ?? const [];
      final rawActive = raw['activeIntegrations'] as List<dynamic>? ?? const [];
      return (
        ok: raw['ok'] == true,
        id: (raw['id'] as String? ?? id).trim(),
        plugins: rawPlugins
            .whereType<Map<String, dynamic>>()
            .map(InstalledPluginView.fromJson)
            .toList(),
        activeIntegrations: rawActive.map((e) => e.toString()).toList(),
        error: (raw['error'] as String?)?.trim(),
      );
    } on SuperAgentApiException catch (e) {
      if (e.status == 409) {
        final rawActive =
            e.details?['activeIntegrations'] as List<dynamic>? ?? const [];
        return (
          ok: false,
          id: id,
          plugins: const <InstalledPluginView>[],
          activeIntegrations: rawActive.map((x) => x.toString()).toList(),
          error: e.message,
        );
      }
      rethrow;
    }
  }

  @override
  Future<({bool ok, String id, int reloadedCount, List<String> integrations})>
  reloadPlugin({required String id}) async {
    final raw = await _transport.reloadPlugin(id: id);
    final rawList = raw['integrations'] as List<dynamic>? ?? const [];
    return (
      ok: raw['ok'] == true,
      id: (raw['id'] as String? ?? id).trim(),
      reloadedCount: (raw['reloadedCount'] as num?)?.toInt() ?? 0,
      integrations: rawList.map((e) => e.toString()).toList(),
    );
  }

  @override
  Future<PluginLogsView> pluginLogs({
    required String id,
    int? tailBytes,
  }) async {
    final raw = await _transport.pluginLogs(id: id, tailBytes: tailBytes);
    return PluginLogsView.fromJson(raw);
  }

  @override
  Future<IntegrationAuthBeginView> beginIntegrationAuth({
    required String id,
    String? mode,
  }) async {
    final raw = await _transport.beginIntegrationAuth(id: id, mode: mode);
    return IntegrationAuthBeginView.fromJson(raw);
  }

  @override
  Future<IntegrationAuthPollView> pollIntegrationAuth({
    required String id,
    required String sessionId,
  }) async {
    final raw = await _transport.pollIntegrationAuth(
      id: id,
      sessionId: sessionId,
    );
    return IntegrationAuthPollView.fromJson(raw);
  }

  @override
  Future<({bool ok, String? message, VaultCredentialSummaryView? vault})>
  completeIntegrationAuth({
    required String id,
    required String sessionId,
    String? code,
    String? state,
    Map<String, String>? params,
  }) async {
    final raw = await _transport.completeIntegrationAuth(
      id: id,
      sessionId: sessionId,
      code: code,
      state: state,
      params: params,
    );
    final rawVault = raw['vault'] is Map<String, dynamic>
        ? VaultCredentialSummaryView.fromJson(
            raw['vault'] as Map<String, dynamic>,
          )
        : null;
    return (
      ok: raw['ok'] == true,
      message: (raw['message'] as String?)?.trim(),
      vault: rawVault,
    );
  }

  @override
  Future<({bool ok, bool cleared, String? message})> logoutIntegrationAuth({
    required String id,
  }) async {
    final raw = await _transport.logoutIntegrationAuth(id: id);
    return (
      ok: raw['ok'] == true,
      cleared: raw['cleared'] == true,
      message: (raw['message'] as String?)?.trim(),
    );
  }

  @override
  Future<({List<ExternalWatchView> watches, List<ScheduledWakeupView> wakeups})>
  watches({int? planId, String? integrationId}) =>
      _transport.watches(planId: planId, integrationId: integrationId);

  @override
  Future<bool> cancelWatch({required String id, String kind = 'watch'}) =>
      _transport.cancelWatch(id: id, kind: kind);

  @override
  Future<({List<LocalSkillSummaryView> skills, bool reloadable})> skills() =>
      _transport.skills();

  @override
  Future<SkillFileView> readSkillFile({
    required String name,
    required String path,
  }) => _transport.readSkillFile(name: name, path: path);

  @override
  Future<List<LocalSkillSummaryView>> reloadSkills() =>
      _transport.reloadSkills();

  @override
  Future<List<RuntimeProbeView>> probeRuntimes() => _transport.probeRuntimes();

  @override
  Future<SessionContextView> fetchContext({String target = 'main'}) =>
      _transport.fetchContext(target: target);
}
