import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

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

enum _ProjectSourceMode { local, github, git }

/// Validates project editor fields and returns a localized error message, or `null` when valid.
String? validateProjectForm({
  required String name,
  required String kind,
  required String path,
  required String gitUrl,
  required String branch,
  required Iterable<String> existingProjectNames,
  String? editingOriginalName,
  String previewUrl = '',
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
  final cleanPreviewUrl = previewUrl.trim();
  if (cleanPreviewUrl.isNotEmpty) {
    final parsed = Uri.tryParse(cleanPreviewUrl);
    final scheme = parsed?.scheme.toLowerCase();
    if (parsed == null ||
        (scheme != 'http' && scheme != 'https') ||
        parsed.host.trim().isEmpty) {
      return '预览地址必须为有效的 http(s):// URL';
    }
  }
  return null;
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
  final _previewCommandController = TextEditingController();
  final _previewUrlController = TextEditingController();
  final _githubSearchController = TextEditingController();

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
      _previewCommandController.text = project.previewCommand ?? '';
      _previewUrlController.text = project.previewUrl ?? '';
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

  bool get _isDirty {
    final p = widget.initialProject;
    if (p == null) {
      return (_kind == 'local' && _isolation != 'worktree') ||
          _nameController.text.trim().isNotEmpty ||
          _pathController.text.trim().isNotEmpty ||
          _gitUrlController.text.trim().isNotEmpty ||
          _branchController.text.trim().isNotEmpty ||
          _descriptionController.text.trim().isNotEmpty ||
          _previewCommandController.text.trim().isNotEmpty ||
          _previewUrlController.text.trim().isNotEmpty ||
          _ownerRole.isNotEmpty;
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
        _previewCommandController.text.trim() != (p.previewCommand ?? '') ||
        _previewUrlController.text.trim() != (p.previewUrl ?? '');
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
    _previewCommandController.dispose();
    _previewUrlController.dispose();
    _githubSearchController.dispose();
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
    final error = validateProjectForm(
      name: _nameController.text,
      kind: _kind,
      path: _pathController.text,
      gitUrl: _gitUrlController.text,
      branch: _branchController.text,
      existingProjectNames: widget.gov.projects.map((p) => p.name),
      editingOriginalName: _editingOriginalName,
      previewUrl: _previewUrlController.text,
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
    final previewCommand = _previewCommandController.text.trim();
    final previewUrl = _previewUrlController.text.trim();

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
      previewCommand: previewCommand.isNotEmpty ? previewCommand : null,
      previewUrl: previewUrl.isNotEmpty ? previewUrl : null,
    );
    setState(() => _formError = null);
    widget.onSave(project, _editingOriginalName);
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
                  ? FLucideIcons.folderPlus
                  : FLucideIcons.pencil,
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
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.xs,
              onPress: widget.gov.isSaving ? null : _handleCancel,
              child: const Icon(FLucideIcons.x, size: 15),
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
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              FButton(
                key: const Key('shell.projects.kind.local'),
                variant: _sourceMode == _ProjectSourceMode.local
                    ? FButtonVariant.primary
                    : FButtonVariant.ghost,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                prefix: const Icon(FLucideIcons.folder, size: 14),
                onPress: () => _selectSourceMode(_ProjectSourceMode.local),
                child: const Text('本地目录'),
              ),
              FButton(
                key: const Key('shell.projects.kind.github'),
                variant: _sourceMode == _ProjectSourceMode.github
                    ? FButtonVariant.primary
                    : FButtonVariant.ghost,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                prefix: const Icon(FLucideIcons.folderGit2, size: 14),
                onPress: () => _selectSourceMode(_ProjectSourceMode.github),
                child: const Text('GitHub 仓库'),
              ),
              FButton(
                key: const Key('shell.projects.kind.git'),
                variant: _sourceMode == _ProjectSourceMode.git
                    ? FButtonVariant.primary
                    : FButtonVariant.ghost,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                prefix: const Icon(FLucideIcons.gitBranch, size: 14),
                onPress: () => _selectSourceMode(_ProjectSourceMode.git),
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
                  child: FTextField(
                    key: const Key('shell.projects.pathField'),
                    control: FTextFieldControl.managed(
                      controller: _pathController,
                      onChange: (value) {
                        final raw = value.text.trim();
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
                    ),
                    hint: '例如：~/Documents/projects/my-app 或 /abs/path（粘贴 Git 地址可自动切换）',
                    clearable: (v) => v.text.isNotEmpty,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FButton(
                key: const Key('shell.projects.pickDirButton'),
                variant: FButtonVariant.outline,
                size: FButtonSizeVariant.md,
                mainAxisSize: MainAxisSize.min,
                prefix: const Icon(FLucideIcons.folderOpen, size: 15),
                onPress: _pickingDir ? null : _pickDirectory,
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
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FButton(
                  key: const Key('shell.projects.isolation.worktree'),
                  variant: _isolation == 'worktree'
                      ? FButtonVariant.primary
                      : FButtonVariant.ghost,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  prefix: const Icon(FLucideIcons.gitBranch, size: 14),
                  onPress: () => setState(() {
                    _isolation = 'worktree';
                    _formError = null;
                  }),
                  child: const Text('Worktree 隔离'),
                ),
                const SizedBox(width: 4),
                FButton(
                  key: const Key('shell.projects.isolation.direct'),
                  variant: _isolation == 'direct'
                      ? FButtonVariant.primary
                      : FButtonVariant.ghost,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  prefix: const Icon(FLucideIcons.folder, size: 14),
                  onPress: () => setState(() {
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
              final gitUrlField = FTextField(
                key: const Key('shell.projects.gitUrlField'),
                control: FTextFieldControl.managed(
                  controller: _gitUrlController,
                  onChange: (value) {
                    if (_settingGitUrlProgrammatically) return;
                    final raw = value.text.trim();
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
                ),
                label: const Text('Git 仓库地址'),
                hint: '例如：https://github.com/org/repo.git',
              );
              final branchField = FTextField(
                key: const Key('shell.projects.branchField'),
                control: FTextFieldControl.managed(
                  controller: _branchController,
                ),
                label: const Text('分支（可选）'),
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
            final nameField = FTextField(
              key: const Key('shell.projects.nameField'),
              control: FTextFieldControl.managed(
                controller: _nameController,
                onChange: (value) => setState(() {
                  if (!_settingNameProgrammatically) {
                    _nameManuallyEdited = value.text.trim().isNotEmpty;
                  }
                  if (_formError != null) _formError = null;
                }),
              ),
              label: const Text('项目名称'),
              hint: '例如：superagent / app-web',
              description: liveName.isNotEmpty
                  ? Text('在对话中输入 @$liveName 即可关联')
                  : null,
            );
            final ownerField = FSelect<String>(
              key: const Key('shell.projects.ownerRoleSelect'),
              label: const Text('项目负责人（角色）'),
              hint: '选择负责此项目的角色',
              items: ownerItems,
              control: FSelectControl.lifted(
                value: ownerItems.containsValue(_ownerRole) ? _ownerRole : '',
                onChange: (v) {
                  if (v != null) {
                    setState(() => _ownerRole = v);
                  }
                },
              ),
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
        FTextField(
          key: const Key('shell.projects.descriptionField'),
          control: FTextFieldControl.managed(
            controller: _descriptionController,
          ),
          label: const Text('项目说明（可选）'),
          hint: '说明项目背景、技术栈或关键词，方便自然对话自动匹配…',
          maxLines: 2,
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final previewCmdField = FTextField(
              key: const Key('shell.projects.previewCommandField'),
              control: FTextFieldControl.managed(
                controller: _previewCommandController,
                onChange: (_) {
                  if (_formError != null) setState(() => _formError = null);
                },
              ),
              label: const Text('预览启动命令（可选）'),
              hint: '例如：npm run dev',
            );
            final previewUrlField = FTextField(
              key: const Key('shell.projects.previewUrlField'),
              control: FTextFieldControl.managed(
                controller: _previewUrlController,
                onChange: (_) {
                  if (_formError != null) setState(() => _formError = null);
                },
              ),
              label: const Text('预览地址（可选）'),
              hint: '例如：http://localhost:3000',
            );
            if (constraints.maxWidth >= 540) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: previewCmdField),
                  const SizedBox(width: 10),
                  Expanded(child: previewUrlField),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                previewCmdField,
                const SizedBox(height: 10),
                previewUrlField,
              ],
            );
          },
        ),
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
            FButton(
              key: const Key('shell.projects.saveButton'),
              size: FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              prefix: widget.gov.isSaving
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: FCircularProgress(
                        size: FCircularProgressSizeVariant.xs,
                      ),
                    )
                  : const Icon(FLucideIcons.check, size: 14),
              onPress: widget.gov.isSaving ? null : _save,
              child: Text(widget.gov.isSaving ? '保存中…' : '保存项目'),
            ),
            const SizedBox(width: 8),
            FButton(
              key: const Key('shell.projects.cancelButton'),
              variant: FButtonVariant.outline,
              size: FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: widget.gov.isSaving ? null : _handleCancel,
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
    return FCard(
      key: const Key('shell.projects.editorCard'),
      child: Padding(padding: const EdgeInsets.all(16), child: formContent),
    );
  }
}
