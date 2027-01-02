import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/directory_picker.dart';
import '../../../../core/ui_labels.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../state/governance_bloc.dart';
import '../../../shell/ui/dialogs/directory_picker_dialog.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/form_error_banner.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../shared/governance_unsaved_guard.dart';
import 'github_repo_picker_panel.dart';

import 'package:superagent_ui/superagent_ui.dart';

enum _ProjectSourceMode { local, github, git }

/// Pattern for valid POSIX environment variable names.
final RegExp kProjectEnvKeyPattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

const Set<String> _kBlockedProjectEnvVars = {
  'CLAUDECODE',
  'CLAUDE_CODE_ENTRYPOINT',
  'CLAUDE_CODE_SSE_PORT',
  'CODEX_THREAD_ID',
  'PI_SESSION_ID',
  'SUPERAGENT_CONFIG',
  'GITHUB_WEBHOOK_SECRET',
  'LD_PRELOAD',
  'NODE_OPTIONS',
};

/// Validates project editor fields and returns a localized error message, or `null` when valid.
String? validateProjectForm({
  required String name,
  required String kind,
  required String path,
  required String gitUrl,
  required String branch,
  required Iterable<String> existingProjectNames,
  String? editingOriginalName,
  List<({String key, String value})> envEntries = const [],
  Set<String> savedEnvKeys = const {},
}) {
  final cleanName = name.trim();
  if (cleanName.isEmpty) {
    return '请填写项目名称';
  }
  if (RegExp(r'[\s@]').hasMatch(cleanName)) {
    return '项目名称不能包含空格或 @ 符号';
  }
  final duplicate = existingProjectNames.any(
    (p) => p == cleanName && p != editingOriginalName,
  );
  if (duplicate) {
    return '项目名称「$cleanName」已存在';
  }
  if (kind == 'local') {
    if (path.trim().isEmpty) {
      return '请填写本地目录路径';
    }
  } else {
    final cleanGitUrl = gitUrl.trim();
    final cleanBranch = branch.trim();
    if (cleanGitUrl.isEmpty) {
      return '请填写 Git 仓库地址';
    }
    if (cleanGitUrl.startsWith('-') || cleanBranch.startsWith('-')) {
      return '仓库地址或分支名称不能以 - 开头';
    }
  }
  final seenEnvKeys = <String>{};
  for (final entry in envEntries) {
    final k = entry.key.trim();
    final v = entry.value;
    if (k.isEmpty && v.isEmpty) continue;
    if (k.isEmpty) {
      return '环境变量名称不能为空';
    }
    if (!kProjectEnvKeyPattern.hasMatch(k)) {
      return '环境变量名称「$k」格式无效（仅支持字母、数字和下划线，且不能以数字开头）';
    }
    final upper = k.toUpperCase();
    if (upper.startsWith('SA_')) {
      return '环境变量「$k」使用了系统保留前缀 SA_，不允许覆盖';
    }
    if (upper.startsWith('DYLD_') || _kBlockedProjectEnvVars.contains(upper)) {
      return '环境变量「$k」为系统受限变量，不允许在项目中配置';
    }
    if (v == kProfileEnvMask && !savedEnvKeys.contains(k)) {
      return '环境变量「$k」不能直接使用脱敏占位符，请输入真实变量值';
    }
    if (!seenEnvKeys.add(k)) {
      return '环境变量「$k」重复';
    }
  }
  return null;
}

class _ProjectEnvRow {
  final TextEditingController keyCtrl;
  final TextEditingController valueCtrl;
  final FocusNode valueFocusNode;
  final String? originalSavedKey;
  bool isReplacing;
  bool obscure;

  _ProjectEnvRow({
    String key = '',
    String value = '',
    this.originalSavedKey,
    this.isReplacing = false,
    this.obscure = false,
  }) : keyCtrl = TextEditingController(text: key),
       valueCtrl = TextEditingController(text: value),
       valueFocusNode = FocusNode();

  bool get hasUnchangedSavedValue =>
      originalSavedKey != null &&
      !isReplacing &&
      keyCtrl.text.trim() == originalSavedKey;

  void dispose() {
    keyCtrl.dispose();
    valueCtrl.dispose();
    valueFocusNode.dispose();
  }
}

/// Form card for creating or editing a `projects.yaml` entry.
class ProjectEditorCard extends StatefulWidget {
  final HubConnectionState conn;
  final GovernanceState gov;
  final ProjectView? initialProject;
  final VoidCallback onCancel;
  final void Function(ProjectView project, String? renameFrom) onSave;
  final bool embeddedInDialog;

  const ProjectEditorCard({
    super.key,
    required this.conn,
    required this.gov,
    this.initialProject,
    required this.onCancel,
    required this.onSave,
    this.embeddedInDialog = false,
  });

  @override
  State<ProjectEditorCard> createState() => _ProjectEditorCardState();
}

class _ProjectEditorCardState extends State<ProjectEditorCard> {
  final _nameController = TextEditingController();
  final _pathController = TextEditingController();
  final _gitUrlController = TextEditingController();
  final _branchController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _githubRepoController = TextEditingController();
  final _linearTeamKeyController = TextEditingController();
  final _githubSearchController = TextEditingController();
  final List<_ProjectEnvRow> _envRows = [];

  String _kind = 'local';
  _ProjectSourceMode _sourceMode = _ProjectSourceMode.local;
  String _isolation = 'worktree';
  String _ownerRole = '';
  String? _editingOriginalName;
  String? _formError;
  bool _pickingDir = false;
  bool _nameManuallyEdited = false;
  bool _settingNameProgrammatically = false;
  bool _settingGitUrlProgrammatically = false;
  GovernanceEditorDirtyRegistry? _dirtyRegistry;

  bool _checkDirty() => _isDirty;

  GithubRepoListView? _githubRepos;
  bool _loadingGithubRepos = false;
  String? _githubLoadError;
  String? _selectedGithubRepoFullName;
  int _githubLoadEpoch = 0;

  void _setAutoSuggestedName(String suggested) {
    if (suggested.isEmpty) return;
    _settingNameProgrammatically = true;
    _nameController.text = suggested;
    _settingNameProgrammatically = false;
  }

  @override
  void initState() {
    super.initState();
    final project = widget.initialProject;
    if (project != null) {
      _editingOriginalName = project.name;
      _kind = project.kind;
      _sourceMode = project.kind == 'local'
          ? _ProjectSourceMode.local
          : _ProjectSourceMode.git;
      _isolation = project.isolation == 'direct' ? 'direct' : 'worktree';
      _ownerRole = project.ownerRole ?? '';
      _nameController.text = project.name;
      _pathController.text = project.path ?? '';
      _gitUrlController.text = project.gitUrl ?? '';
      _branchController.text = project.branch ?? '';
      _descriptionController.text = project.description ?? '';
      _githubRepoController.text = project.githubRepo ?? '';
      _linearTeamKeyController.text = project.linearTeamKey ?? '';
      for (final entry in project.env.entries) {
        final isMasked = entry.value == kProfileEnvMask;
        _envRows.add(
          _ProjectEnvRow(
            key: entry.key,
            value: isMasked ? '' : entry.value,
            originalSavedKey: isMasked ? entry.key : null,
            isReplacing: false,
            obscure: false,
          ),
        );
      }
      _nameManuallyEdited = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextRegistry = GovernanceEditorGuardScope.maybeOf(context);
    if (!identical(_dirtyRegistry, nextRegistry)) {
      _dirtyRegistry?.unregister(_checkDirty);
      _dirtyRegistry = nextRegistry;
      _dirtyRegistry?.register(
        _checkDirty,
        title: '放弃未保存的项目修改？',
        description: '当前项目配置有尚未保存的更改，关闭后将丢失。',
      );
    }
  }

  Map<String, String> _parsedEnvMap() {
    final map = <String, String>{};
    for (final row in _envRows) {
      final k = row.keyCtrl.text.trim();
      final v = row.valueCtrl.text;
      if (k.isEmpty && v.isEmpty) continue;
      if (k.isNotEmpty) {
        map[k] = row.hasUnchangedSavedValue ? kProfileEnvMask : v;
      }
    }
    return map;
  }

  bool get _hasIncompleteEnvRow => _envRows.any((row) {
    final k = row.keyCtrl.text.trim();
    final v = row.valueCtrl.text;
    return (k.isEmpty && v.isNotEmpty) ||
        (row.originalSavedKey == null && (k.isNotEmpty || v.isNotEmpty));
  });

  void _addEnvRow() {
    setState(() {
      _envRows.add(_ProjectEnvRow());
      _formError = null;
    });
  }

  void _replaceEnvRow(int index) {
    if (index < 0 || index >= _envRows.length) return;
    final row = _envRows[index];
    setState(() {
      row.isReplacing = true;
      row.valueCtrl.clear();
      _formError = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        row.valueFocusNode.requestFocus();
      }
    });
  }

  void _removeEnvRow(int index) {
    if (index < 0 || index >= _envRows.length) return;
    final removed = _envRows.removeAt(index);
    setState(() {
      _formError = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => removed.dispose());
  }

  bool get _isDirty {
    final p = widget.initialProject;
    final currentEnv = _parsedEnvMap();
    if (p == null) {
      return (_kind == 'local' && _isolation != 'worktree') ||
          _nameController.text.trim().isNotEmpty ||
          _pathController.text.trim().isNotEmpty ||
          _gitUrlController.text.trim().isNotEmpty ||
          _branchController.text.trim().isNotEmpty ||
          _descriptionController.text.trim().isNotEmpty ||
          _githubRepoController.text.trim().isNotEmpty ||
          _linearTeamKeyController.text.trim().isNotEmpty ||
          _ownerRole.isNotEmpty ||
          currentEnv.isNotEmpty ||
          _hasIncompleteEnvRow;
    }
    return _kind != p.kind ||
        (_kind == 'local' &&
            _isolation != (p.isolation == 'direct' ? 'direct' : 'worktree')) ||
        _nameController.text.trim() != p.name ||
        _pathController.text.trim() != (p.path ?? '') ||
        _gitUrlController.text.trim() != (p.gitUrl ?? '') ||
        _branchController.text.trim() != (p.branch ?? '') ||
        _ownerRole.trim() != (p.ownerRole ?? '') ||
        _descriptionController.text.trim() != (p.description ?? '') ||
        _githubRepoController.text.trim() != (p.githubRepo ?? '') ||
        _linearTeamKeyController.text.trim().toUpperCase() !=
            (p.linearTeamKey ?? '').toUpperCase() ||
        !mapEquals(currentEnv, p.env) ||
        _envRows.any(
          (row) =>
              row.keyCtrl.text.trim().isEmpty && row.valueCtrl.text.isNotEmpty,
        );
  }

  Future<void> _handleCancel() async {
    if (_dirtyRegistry != null) {
      widget.onCancel();
      return;
    }
    if (_isDirty) {
      final discard = await confirmDiscardGovernanceChanges(
        context,
        title: '放弃未保存的项目修改？',
        description: '当前项目配置有尚未保存的更改，关闭后将丢失。',
      );
      if (!discard || !mounted) return;
    }
    widget.onCancel();
  }

  String _suggestProjectNameFromGitUrl(String raw) {
    final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) return '';
    final withoutGit = trimmed.endsWith('.git')
        ? trimmed.substring(0, trimmed.length - 4)
        : trimmed;
    final slashIdx = withoutGit.lastIndexOf('/');
    final colonIdx = withoutGit.lastIndexOf(':');
    final cut = slashIdx > colonIdx ? slashIdx : colonIdx;
    final candidate = cut >= 0 ? withoutGit.substring(cut + 1) : withoutGit;
    return candidate.replaceAll(RegExp(r'[\s@]+'), '-');
  }

  @override
  void dispose() {
    _dirtyRegistry?.unregister(_checkDirty);
    _nameController.dispose();
    _pathController.dispose();
    _gitUrlController.dispose();
    _branchController.dispose();
    _descriptionController.dispose();
    _githubRepoController.dispose();
    _linearTeamKeyController.dispose();
    _githubSearchController.dispose();
    for (final row in _envRows) {
      row.dispose();
    }
    super.dispose();
  }

  void _selectSourceMode(_ProjectSourceMode mode) {
    setState(() {
      _sourceMode = mode;
      _kind = mode == _ProjectSourceMode.local ? 'local' : 'git';
      _formError = null;
    });
    if (mode == _ProjectSourceMode.github &&
        _githubRepos == null &&
        !_loadingGithubRepos) {
      unawaited(_loadGithubRepos());
    }
  }

  Future<void> _loadGithubRepos() async {
    final epoch = ++_githubLoadEpoch;
    if (!widget.conn.isConnected) {
      setState(() {
        _loadingGithubRepos = false;
        _githubLoadError = '当前未连接到 Hub，无法读取 GitHub 仓库列表';
      });
      return;
    }
    setState(() {
      _loadingGithubRepos = true;
      _githubLoadError = null;
    });
    try {
      final govBloc = context.read<GovernanceBloc>();
      final result = await govBloc.listGithubRepos(limit: 100);
      if (!mounted || epoch != _githubLoadEpoch) return;
      setState(() {
        _githubRepos = result;
        _loadingGithubRepos = false;
        _githubLoadError = null;
      });
    } catch (e) {
      if (!mounted || epoch != _githubLoadEpoch) return;
      setState(() {
        _loadingGithubRepos = false;
        _githubLoadError = formatHubError(e, fallbackPrefix: '读取 GitHub 仓库失败');
      });
    }
  }

  void _onGithubSearchChanged(String _) {
    // Always filter locally over the loaded 100-repo window so typing during
    // initial load never drops repos and truncated lists never spam `gh api`.
    setState(() {});
  }

  void _onGithubRepoSelected(GithubRepoView repo) {
    setState(() {
      _selectedGithubRepoFullName = repo.nameWithOwner;
      _kind = 'git';
      _settingGitUrlProgrammatically = true;
      _gitUrlController.text = repo.cloneUrl;
      _settingGitUrlProgrammatically = false;
      _branchController.text = repo.defaultBranch ?? '';
      _formError = null;
      if (!_nameManuallyEdited || _nameController.text.trim().isEmpty) {
        final suggested = repo.slug.isNotEmpty
            ? repo.slug
            : _suggestProjectNameFromGitUrl(repo.cloneUrl);
        _setAutoSuggestedName(suggested);
      }
    });
  }

  Map<String, String> _ownerRoleItems() {
    final map = <String, String>{projectOwnerUnassignedLabel: ''};
    for (final r in widget.gov.roles) {
      map[r.name] = r.name;
    }
    if (_ownerRole.isNotEmpty && !map.containsValue(_ownerRole)) {
      map[_ownerRole] = _ownerRole;
    }
    return map;
  }

  Future<void> _pickDirectory() async {
    if (_pickingDir) return;
    setState(() {
      _pickingDir = true;
      _formError = null;
    });
    String? chosen;
    try {
      final currentPath = _pathController.text.trim();
      if (NativeDirectoryPicker.shouldPreferNative(
        hubUrl: widget.conn.hubUrl,
      )) {
        try {
          chosen = await NativeDirectoryPicker.pickDirectory(
            initialDirectory: currentPath.isEmpty ? null : currentPath,
            prompt: '选择目录',
          );
        } on MissingPluginException {
          if (mounted) {
            chosen = await _pickViaHubDialog(currentPath);
          }
        } on PlatformException {
          if (mounted) {
            chosen = await _pickViaHubDialog(currentPath);
          }
        }
      } else {
        chosen = await _pickViaHubDialog(currentPath);
      }
      if (!mounted || chosen == null || chosen.trim().isEmpty) return;
      final cleanPath = chosen.trim();
      setState(() {
        _pathController.text = cleanPath;
        _formError = null;
        final suggested = suggestProjectNameFromPath(cleanPath);
        if (suggested.isNotEmpty &&
            (cleanPath != currentPath || _nameController.text.trim().isEmpty)) {
          _setAutoSuggestedName(suggested);
          _nameManuallyEdited = false;
        }
      });
    } finally {
      if (mounted) {
        setState(() => _pickingDir = false);
      }
    }
  }

  Future<String?> _pickViaHubDialog(String initialPath) async {
    final conn = context.read<ConnectionBloc>().state;
    if (!conn.isConnected) {
      if (mounted) {
        setState(() => _formError = '当前未连接到 Hub，无法浏览目录');
      }
      return null;
    }
    final govBloc = context.read<GovernanceBloc>();
    return showDirectoryPickerDialog(
      context: context,
      listDirectories: govBloc.listDirectories,
      initialPath: initialPath,
    );
  }

  void _save() {
    final envEntries = [
      for (final row in _envRows)
        (
          key: row.keyCtrl.text,
          value: row.hasUnchangedSavedValue
              ? kProfileEnvMask
              : row.valueCtrl.text,
        ),
    ];
    final savedEnvKeys = {
      for (final row in _envRows)
        if (row.originalSavedKey != null) row.originalSavedKey!,
    };
    final error = validateProjectForm(
      name: _nameController.text,
      kind: _kind,
      path: _pathController.text,
      gitUrl: _gitUrlController.text,
      branch: _branchController.text,
      existingProjectNames: widget.gov.projects.map((p) => p.name),
      editingOriginalName: _editingOriginalName,
      envEntries: envEntries,
      savedEnvKeys: savedEnvKeys,
    );
    if (error != null) {
      setState(() => _formError = error);
      return;
    }

    final name = _nameController.text.trim();
    final path = _pathController.text.trim();
    final gitUrl = _gitUrlController.text.trim();
    final branch = _branchController.text.trim();
    final description = _descriptionController.text.trim();
    final githubRepo = _githubRepoController.text.trim();
    final linearTeamKey = _linearTeamKeyController.text.trim().toUpperCase();
    final env = _parsedEnvMap();

    final project = ProjectView(
      id: widget.initialProject?.id,
      name: name,
      kind: _kind,
      path: _kind == 'local' ? path : null,
      gitUrl: _kind == 'git' ? gitUrl : null,
      branch: _kind == 'git' && branch.isNotEmpty ? branch : null,
      isolation: _kind == 'local' ? _isolation : null,
      baseBranch: widget.initialProject?.baseBranch,
      ownerRole: _ownerRole.trim().isNotEmpty ? _ownerRole.trim() : null,
      description: description.isNotEmpty ? description : null,
      githubRepo: githubRepo.isNotEmpty ? githubRepo : null,
      linearTeamKey: linearTeamKey.isNotEmpty ? linearTeamKey : null,
      env: env,
    );
    setState(() => _formError = null);
    widget.onSave(project, _editingOriginalName);
  }

  Widget _buildEnvSection(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;

    if (_envRows.isEmpty) {
      return Container(
        key: const Key('shell.projects.envSection'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: tokens.panel,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
          border: Border.all(color: tokens.borderSubtle),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '环境变量',
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w600,
                      color: theme.colors.foreground,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '仅覆盖此项目的全局执行器环境变量，系统保留前缀 SA_* 将自动拦截。',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            SaButton.custom(
              key: const Key('shell.projects.addEnvButton'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              leading: const Icon(LucideIcons.plus, size: 13),
              onPressed: _addEnvRow,
              child: const Text('添加变量'),
            ),
          ],
        ),
      );
    }

    return Column(
      key: const Key('shell.projects.envSection'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '环境变量',
          style: theme.typography.body.sm.copyWith(
            fontWeight: FontWeight.w600,
            color: theme.colors.foreground,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          '仅覆盖此项目的全局执行器环境变量，已保存的值默认脱敏显示。',
          style: theme.typography.body.xs.copyWith(
            color: theme.colors.mutedForeground,
          ),
        ),
        const SizedBox(height: 10),
        Container(
          decoration: BoxDecoration(
            color: tokens.panel,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            border: Border.all(color: tokens.borderSubtle),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: tokens.hover,
                  border: Border(
                    bottom: BorderSide(color: tokens.borderSubtle),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      flex: 5,
                      child: Text(
                        'Key',
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w500,
                          color: theme.colors.mutedForeground,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 6,
                      child: Text(
                        'Value',
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w500,
                          color: theme.colors.mutedForeground,
                        ),
                      ),
                    ),
                    const SizedBox(width: 36),
                  ],
                ),
              ),
              for (var i = 0; i < _envRows.length; i++) ...[
                if (i > 0) const AppDivider(),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        flex: 5,
                        child: Semantics(
                          label: '环境变量名 ${i + 1}',
                          child: SaTextField(
                            key: Key('shell.projects.envKey.$i'),
                            controller: _envRows[i].keyCtrl,
                            onChanged: (_) => setState(() {
                              if (_formError != null) _formError = null;
                            }),
                            hint: 'NEW_KEY',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 6,
                        child: _envRows[i].hasUnchangedSavedValue
                            ? Container(
                                key: Key('shell.projects.envMasked.$i'),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: tokens.hover,
                                  borderRadius: BorderRadius.circular(
                                    AppVisualTokens.radiusSm,
                                  ),
                                  border: Border.all(
                                    color: tokens.borderSubtle,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      LucideIcons.lock,
                                      size: 13,
                                      color: theme.colors.mutedForeground,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        kProfileEnvMask,
                                        style: theme.typography.body.sm
                                            .copyWith(
                                              color:
                                                  theme.colors.mutedForeground,
                                              letterSpacing: 1.5,
                                            ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    SaButton.custom(
                                      key: Key('shell.projects.envReplace.$i'),
                                      variant: SaButtonVariant.outline,
                                      size: SaButtonSize.xs,
                                      mainAxisSize: MainAxisSize.min,
                                      onPressed: () => _replaceEnvRow(i),
                                      child: const Text('替换'),
                                    ),
                                  ],
                                ),
                              )
                            : Row(
                                children: [
                                  Expanded(
                                    child: Semantics(
                                      label: '环境变量值 ${i + 1}',
                                      child: SaTextField(
                                        key: Key('shell.projects.envValue.$i'),
                                        controller: _envRows[i].valueCtrl,
                                        focusNode: _envRows[i].valueFocusNode,
                                        onChanged: (_) => setState(() {
                                          if (_formError != null) {
                                            _formError = null;
                                          }
                                        }),
                                        obscureText: _envRows[i].obscure,
                                        clearable: true,
                                        hint: _envRows[i].isReplacing
                                            ? '输入新变量值'
                                            : '输入变量值',
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  AppIconButton.compact(
                                    key: Key('shell.projects.envReveal.$i'),
                                    semanticLabel: _envRows[i].obscure
                                        ? '显示变量值'
                                        : '隐藏变量值',
                                    tooltip: _envRows[i].obscure
                                        ? '显示变量值'
                                        : '隐藏变量值',
                                    onPress: () => setState(
                                      () => _envRows[i].obscure =
                                          !_envRows[i].obscure,
                                    ),
                                    child: Icon(
                                      _envRows[i].obscure
                                          ? LucideIcons.eye
                                          : LucideIcons.eyeOff,
                                      size: 14,
                                      color: theme.colors.mutedForeground,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                      const SizedBox(width: 4),
                      AppIconButton.compact(
                        key: Key('shell.projects.envRemove.$i'),
                        semanticLabel: '删除环境变量',
                        tooltip: '删除环境变量',
                        onPress: () => _removeEnvRow(i),
                        child: Icon(
                          LucideIcons.trash2,
                          size: 15,
                          color: theme.colors.destructive,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            SaButton.custom(
              key: const Key('shell.projects.addEnvButton'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              leading: const Icon(LucideIcons.plus, size: 13),
              onPressed: _addEnvRow,
              child: const Text('添加变量'),
            ),
            Text(
              '系统保留前缀 SA_* 将自动拦截',
              style: theme.typography.body.xs.copyWith(
                color: theme.colors.mutedForeground,
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final ownerItems = _ownerRoleItems();
    final isLocalNative = NativeDirectoryPicker.shouldPreferNative(
      hubUrl: widget.conn.hubUrl,
    );
    final liveName = _nameController.text.trim();

    final formContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              _editingOriginalName == null
                  ? LucideIcons.folderPlus
                  : LucideIcons.pencil,
              size: 16,
              color: theme.colors.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SemanticHeading(
                    level: widget.embeddedInDialog ? 2 : 3,
                    child: Text(
                      _editingOriginalName == null
                          ? '新建项目'
                          : '编辑项目：$_editingOriginalName',
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '配置项目工作区与默认负责人',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ],
              ),
            ),
            AppIconButton(
              key: const Key('shell.projects.closeEditorButton'),
              semanticLabel: '关闭编辑器',
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              onPress: widget.gov.isSaving ? null : _handleCancel,
              child: const Icon(LucideIcons.x, size: 15),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          '项目来源',
          style: theme.typography.body.sm.copyWith(fontWeight: FontWeight.w500),
        ),
        const SizedBox(height: 6),
        Container(
          key: const Key('shell.projects.kindSelect'),
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: tokens.hover,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              SaButton.custom(
                key: const Key('shell.projects.kind.local'),
                variant: _sourceMode == _ProjectSourceMode.local
                    ? SaButtonVariant.primary
                    : SaButtonVariant.ghost,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                leading: const Icon(LucideIcons.folder, size: 14),
                onPressed: () => _selectSourceMode(_ProjectSourceMode.local),
                child: const Text('本地目录'),
              ),
              SaButton.custom(
                key: const Key('shell.projects.kind.github'),
                variant: _sourceMode == _ProjectSourceMode.github
                    ? SaButtonVariant.primary
                    : SaButtonVariant.ghost,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                leading: const Icon(LucideIcons.folderGit2, size: 14),
                onPressed: () => _selectSourceMode(_ProjectSourceMode.github),
                child: const Text('GitHub 仓库'),
              ),
              SaButton.custom(
                key: const Key('shell.projects.kind.git'),
                variant: _sourceMode == _ProjectSourceMode.git
                    ? SaButtonVariant.primary
                    : SaButtonVariant.ghost,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                leading: const Icon(LucideIcons.gitBranch, size: 14),
                onPressed: () => _selectSourceMode(_ProjectSourceMode.git),
                child: const Text('远程 Git 仓库'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (_kind == 'local') ...[
          Row(
            children: [
              Text(
                '本地目录路径',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${isLocalNative ? '选择或输入本机目录' : '选择或输入 Hub 主机目录'}，支持 ~ 简写',
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Semantics(
                  label: '项目目录',
                  child: SaTextField(
                    key: const Key('shell.projects.pathField'),
                    controller: _pathController,
                    onChanged: (value) {
                      final raw = value.trim();
                      if (RegExp(
                            r'^(https?://|git@|ssh://)',
                            caseSensitive: false,
                          ).hasMatch(raw) ||
                          raw.endsWith('.git')) {
                        setState(() {
                          _kind = 'git';
                          _sourceMode = _ProjectSourceMode.git;
                          _gitUrlController.text = raw;
                          _pathController.clear();
                          _formError = null;
                          if (!_nameManuallyEdited) {
                            final suggested = _suggestProjectNameFromGitUrl(
                              raw,
                            );
                            _setAutoSuggestedName(suggested);
                          }
                        });
                        return;
                      }
                      if (_formError != null) {
                        setState(() => _formError = null);
                      }
                    },
                    hint: '例如：~/Documents/projects/my-app 或 /abs/path（粘贴 Git 地址可自动切换）',
                    clearable: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SaButton.custom(
                key: const Key('shell.projects.pickDirButton'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.md,
                mainAxisSize: MainAxisSize.min,
                leading: const Icon(LucideIcons.folderOpen, size: 15),
                onPressed: _pickingDir ? null : _pickDirectory,
                child: Text(_pickingDir ? '选择中…' : '选择目录'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '工作区隔离模式',
            style: theme.typography.body.sm.copyWith(
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            key: const Key('shell.projects.isolationSelect'),
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: tokens.hover,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SaButton.custom(
                  key: const Key('shell.projects.isolation.worktree'),
                  variant: _isolation == 'worktree'
                      ? SaButtonVariant.primary
                      : SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  leading: const Icon(LucideIcons.gitBranch, size: 14),
                  onPressed: () => setState(() {
                    _isolation = 'worktree';
                    _formError = null;
                  }),
                  child: const Text('Worktree 隔离'),
                ),
                const SizedBox(width: 4),
                SaButton.custom(
                  key: const Key('shell.projects.isolation.direct'),
                  variant: _isolation == 'direct'
                      ? SaButtonVariant.primary
                      : SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  leading: const Icon(LucideIcons.folder, size: 14),
                  onPressed: () => setState(() {
                    _isolation = 'direct';
                    _formError = null;
                  }),
                  child: const Text('直接编辑目录'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            _isolation == 'worktree'
                ? '为每个工单自动创建独立 Git Worktree 与分支，互不冲突（非 Git 目录自动回退为直接模式）'
                : '直接在本地目录中运行并修改文件，不创建隔离 Worktree',
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
          ),
        ] else ...[
          if (_sourceMode == _ProjectSourceMode.github) ...[
            GithubRepoPickerPanel(
              result: _githubRepos,
              isLoading: _loadingGithubRepos,
              loadError: _githubLoadError,
              searchController: _githubSearchController,
              selectedRepoFullName: _selectedGithubRepoFullName,
              onSearchChanged: _onGithubSearchChanged,
              onSelectRepo: _onGithubRepoSelected,
              onRefresh: () => unawaited(_loadGithubRepos()),
              onSwitchToManualGit: () =>
                  _selectSourceMode(_ProjectSourceMode.git),
            ),
            const SizedBox(height: 12),
          ],
          LayoutBuilder(
            builder: (context, constraints) {
              final gitUrlField = SaTextField(
                key: const Key('shell.projects.gitUrlField'),
                controller: _gitUrlController,
                onChanged: (value) {
                  if (_settingGitUrlProgrammatically) return;
                  final raw = value.trim();
                  if ((raw.startsWith('/') || raw.startsWith('~/')) &&
                      !raw.endsWith('.git')) {
                    setState(() {
                      _kind = 'local';
                      _sourceMode = _ProjectSourceMode.local;
                      _selectedGithubRepoFullName = null;
                      _pathController.text = raw;
                      _gitUrlController.clear();
                      _formError = null;
                    });
                    return;
                  }
                  setState(() {
                    _selectedGithubRepoFullName = null;
                    if (!_nameManuallyEdited) {
                      final suggested = _suggestProjectNameFromGitUrl(raw);
                      _setAutoSuggestedName(suggested);
                    }
                    if (_formError != null) _formError = null;
                  });
                },
                labelWidget: const Text('Git 仓库地址'),
                hint: '例如：https://github.com/org/repo.git',
              );
              final branchField = SaTextField(
                key: const Key('shell.projects.branchField'),
                controller: _branchController,
                labelWidget: const Text('分支（可选）'),
                hint: '默认主分支',
              );
              if (constraints.maxWidth >= 540) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 2, child: gitUrlField),
                    const SizedBox(width: 10),
                    Expanded(child: branchField),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  gitUrlField,
                  const SizedBox(height: 10),
                  branchField,
                ],
              );
            },
          ),
        ],
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final nameField = SaTextField(
              key: const Key('shell.projects.nameField'),
              controller: _nameController,
              onChanged: (value) => setState(() {
                if (!_settingNameProgrammatically) {
                  _nameManuallyEdited = value.trim().isNotEmpty;
                }
                if (_formError != null) _formError = null;
              }),
              labelWidget: const Text('项目名称'),
              hint: '例如：superagent / app-web',
              descriptionWidget: liveName.isNotEmpty
                  ? Text('在对话中输入 @$liveName 即可关联')
                  : null,
            );
            final ownerField = SaSelect<String>(
              key: const Key('shell.projects.ownerRoleSelect'),
              labelWidget: const Text('项目负责人（角色）'),
              placeholder: '选择负责此项目的角色',
              options: [
                for (final entry in (ownerItems).entries)
                  SaSelectOption<String>(value: entry.value, label: entry.key),
              ],
              value: ownerItems.containsValue(_ownerRole) ? _ownerRole : '',
              onChangedNullable: (v) {
                if (v != null) {
                  setState(() => _ownerRole = v);
                }
              },
            );
            if (constraints.maxWidth >= 540) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: nameField),
                  const SizedBox(width: 10),
                  Expanded(child: ownerField),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [nameField, const SizedBox(height: 10), ownerField],
            );
          },
        ),
        const SizedBox(height: 12),
        SaTextField(
          key: const Key('shell.projects.descriptionField'),
          controller: _descriptionController,
          labelWidget: const Text('项目说明（可选）'),
          hint: '说明项目背景、技术栈或关键词，方便自然对话自动匹配…',
          maxLines: 2,
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final githubRepoField = SaTextField(
              key: const Key('shell.projects.githubRepoField'),
              controller: _githubRepoController,
              onChanged: (_) => setState(() {}),
              labelWidget: const Text('GitHub 仓库绑定（可选）'),
              hint: '例如：owner/repo',
            );
            final linearTeamField = SaTextField(
              key: const Key('shell.projects.linearTeamKeyField'),
              controller: _linearTeamKeyController,
              onChanged: (_) => setState(() {}),
              labelWidget: const Text('Linear Team Key（可选）'),
              hint: '例如：ENG',
            );
            if (constraints.maxWidth >= 540) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: githubRepoField),
                  const SizedBox(width: 10),
                  Expanded(child: linearTeamField),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                githubRepoField,
                const SizedBox(height: 10),
                linearTeamField,
              ],
            );
          },
        ),
        const SizedBox(height: 14),
        const AppDivider(),
        const SizedBox(height: 14),
        _buildEnvSection(context),
        if (_formError != null || widget.gov.saveError != null) ...[
          const SizedBox(height: 10),
          FormErrorBanner(
            message: _formError ?? widget.gov.saveError!,
            messageKey: const Key('shell.projects.formError'),
          ),
        ],
        const SizedBox(height: 14),
        const AppDivider(),
        const SizedBox(height: 12),
        Row(
          children: [
            SaButton.custom(
              key: const Key('shell.projects.saveButton'),
              size: SaButtonSize.sm,
              mainAxisSize: MainAxisSize.min,
              leading: widget.gov.isSaving
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: SaSpinner(size: SaSpinnerSize.sm),
                    )
                  : const Icon(LucideIcons.check, size: 14),
              onPressed: widget.gov.isSaving ? null : _save,
              child: Text(widget.gov.isSaving ? '保存中…' : '保存项目'),
            ),
            const SizedBox(width: 8),
            SaButton.custom(
              key: const Key('shell.projects.cancelButton'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.sm,
              mainAxisSize: MainAxisSize.min,
              onPressed: widget.gov.isSaving ? null : _handleCancel,
              child: const Text('取消'),
            ),
          ],
        ),
      ],
    );

    if (widget.embeddedInDialog) {
      return KeyedSubtree(
        key: const Key('shell.projects.editorCard'),
        child: formContent,
      );
    }
    return SaCard(
      padding: EdgeInsets.zero,
      key: const Key('shell.projects.editorCard'),
      child: Padding(padding: const EdgeInsets.all(16), child: formContent),
    );
  }
}
