import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../../core/models/hub_models.dart';

class ProjectMentionQuery {
  final int start;
  final int end;
  final String query;
  final bool isSlash;

  const ProjectMentionQuery({
    required this.start,
    required this.end,
    required this.query,
    this.isSlash = false,
  });

  @override
  bool operator ==(Object other) =>
      other is ProjectMentionQuery &&
      other.start == start &&
      other.end == end &&
      other.query == query &&
      other.isSlash == isSlash;

  @override
  int get hashCode => Object.hash(start, end, query, isSlash);
}

enum BuiltinSlashCommandId { plan, compact, rewind, branch, codeReview, export }

class SlashCommandSpec {
  final BuiltinSlashCommandId id;
  final String name;
  final List<String> aliases;
  final String description;
  final String chipLabel;
  final String chipTooltip;

  const SlashCommandSpec({
    required this.id,
    required this.name,
    this.aliases = const [],
    required this.description,
    required this.chipLabel,
    required this.chipTooltip,
  });

  String get token => '/$name';

  Iterable<String> get allNames sync* {
    yield name;
    yield* aliases;
  }
}

const SlashCommandSpec _slashPlanSpec = SlashCommandSpec(
  id: BuiltinSlashCommandId.plan,
  name: 'plan',
  description: '先让角色只读调研并输出可执行计划，确认后再执行',
  chipLabel: '计划模式（只读规划）',
  chipTooltip: '先由角色只读调研并输出计划，确认后再执行（点击移除）',
);

const SlashCommandSpec _slashCompactSpec = SlashCommandSpec(
  id: BuiltinSlashCommandId.compact,
  name: 'compact',
  description: '压缩并总结当前主会话上下文（可附带保留重点说明）',
  chipLabel: '压缩上下文',
  chipTooltip: '直接压缩当前主会话上下文，不发送为对话消息（点击移除）',
);

const SlashCommandSpec _slashRewindSpec = SlashCommandSpec(
  id: BuiltinSlashCommandId.rewind,
  name: 'rewind',
  description: '将当前工单工作区回退到检查点（可指定检查点 ID）',
  chipLabel: '回退检查点',
  chipTooltip: '将当前工单工作区回退到检查点（点击移除）',
);

const SlashCommandSpec _slashBranchSpec = SlashCommandSpec(
  id: BuiltinSlashCommandId.branch,
  name: 'branch',
  description: '基于当前工单创建包含对话与独立工作区的分支工单（可指定名称）',
  chipLabel: '创建分支工单',
  chipTooltip: '从当前工单创建隔离分支工单，不修改原工单（点击移除）',
);

const SlashCommandSpec _slashCodeReviewSpec = SlashCommandSpec(
  id: BuiltinSlashCommandId.codeReview,
  name: 'code-review',
  aliases: ['review'],
  description: '对当前分支或工作区变更执行 AI 代码评审（别名 /review，支持 --fix）',
  chipLabel: '代码评审',
  chipTooltip: '对当前分支或工作区变更执行 AI 代码评审（点击移除）',
);

const SlashCommandSpec _slashExportSpec = SlashCommandSpec(
  id: BuiltinSlashCommandId.export,
  name: 'export',
  description: '将当前对话或工单转录导出为 Markdown（可附带文件名直接保存）',
  chipLabel: '导出转录',
  chipTooltip: '将当前对话或工单导出为 Markdown 转录（点击移除）',
);

const List<SlashCommandSpec> builtinSlashCommands = [
  _slashPlanSpec,
  _slashCompactSpec,
  _slashRewindSpec,
  _slashBranchSpec,
  _slashCodeReviewSpec,
  _slashExportSpec,
];

const Set<BuiltinSlashCommandId> allBuiltinSlashCommands = {
  BuiltinSlashCommandId.plan,
  BuiltinSlashCommandId.compact,
  BuiltinSlashCommandId.rewind,
  BuiltinSlashCommandId.branch,
  BuiltinSlashCommandId.codeReview,
  BuiltinSlashCommandId.export,
};

SlashCommandSpec? builtinSlashCommandByName(String name) {
  final lower = name.trim().toLowerCase();
  for (final cmd in builtinSlashCommands) {
    if (cmd.name == lower || cmd.aliases.contains(lower)) return cmd;
  }
  return null;
}

class ParsedSlashInvocation {
  final String name;
  final String body;
  final BuiltinSlashCommandId? builtinCommand;
  final LocalSkillSummaryView? skill;

  const ParsedSlashInvocation({
    required this.name,
    required this.body,
    this.builtinCommand,
    this.skill,
  });

  bool get isBuiltin => builtinCommand != null;
  bool get isSkill => skill != null;
}

enum ComposerMentionKind {
  project,
  role,
  plan,
  todos,
  slashCommand,
  skill,
  file,
  fsEntry,
  fileTrigger,
}

class ComposerMentionItem {
  final ComposerMentionKind kind;
  final String keySuffix;
  final ProjectView? project;
  final RoleView? role;
  final PlanSummary? plan;
  final int? todoOpenCount;
  final SlashCommandSpec? slashCommand;
  final LocalSkillSummaryView? skill;
  final FileSearchMatchView? file;
  final FsEntryView? fsEntry;

  const ComposerMentionItem._({
    required this.kind,
    required this.keySuffix,
    this.project,
    this.role,
    this.plan,
    this.todoOpenCount,
    this.slashCommand,
    this.skill,
    this.file,
    this.fsEntry,
  });

  factory ComposerMentionItem.project(ProjectView project) =>
      ComposerMentionItem._(
        kind: ComposerMentionKind.project,
        keySuffix: project.name,
        project: project,
      );

  factory ComposerMentionItem.role(RoleView role) => ComposerMentionItem._(
    kind: ComposerMentionKind.role,
    keySuffix: 'role.${role.name}',
    role: role,
  );

  factory ComposerMentionItem.plan(PlanSummary plan) => ComposerMentionItem._(
    kind: ComposerMentionKind.plan,
    keySuffix: 'plan.${plan.slug}',
    plan: plan,
  );

  factory ComposerMentionItem.todos({int openCount = 0}) =>
      ComposerMentionItem._(
        kind: ComposerMentionKind.todos,
        keySuffix: 'todos',
        todoOpenCount: openCount,
      );

  factory ComposerMentionItem.slashCommand(SlashCommandSpec command) =>
      ComposerMentionItem._(
        kind: ComposerMentionKind.slashCommand,
        keySuffix: 'slash.${command.name}',
        slashCommand: command,
      );

  const factory ComposerMentionItem.slashPlan() = _SlashPlanMentionItem;

  factory ComposerMentionItem.skill(LocalSkillSummaryView skill) =>
      ComposerMentionItem._(
        kind: ComposerMentionKind.skill,
        keySuffix: 'skill.${skill.name}',
        skill: skill,
      );

  factory ComposerMentionItem.file(FileSearchMatchView file) =>
      ComposerMentionItem._(
        kind: ComposerMentionKind.file,
        keySuffix: 'file.${file.path}',
        file: file,
      );

  factory ComposerMentionItem.fsEntry(FsEntryView entry) =>
      ComposerMentionItem._(
        kind: ComposerMentionKind.fsEntry,
        keySuffix: 'fs.${entry.path}',
        fsEntry: entry,
      );

  const factory ComposerMentionItem.fileTrigger() = _FileTriggerMentionItem;

  bool get isFileTrigger => kind == ComposerMentionKind.fileTrigger;

  String tokenToInsert({required List<ProjectView> allProjects}) {
    return switch (kind) {
      ComposerMentionKind.project => '@${project!.name}',
      ComposerMentionKind.role => formatRoleMentionToken(
        role!.name,
        allProjects: allProjects,
      ),
      ComposerMentionKind.plan => '@plan:${plan!.slug}',
      ComposerMentionKind.todos => '@todos',
      ComposerMentionKind.slashCommand => slashCommand?.token ?? '/plan',
      ComposerMentionKind.skill => '/${skill!.name}',
      ComposerMentionKind.file => formatFileMentionToken(
        file!.relativePath.isNotEmpty && file!.project != null
            ? file!.path
            : (file!.path.isNotEmpty ? file!.path : file!.relativePath),
      ),
      ComposerMentionKind.fsEntry =>
        fsEntry != null && fsEntry!.isFile
            ? formatFileMentionToken(fsEntry!.path)
            : '',
      // Rewrites the query to `file:` instead of inserting a token.
      ComposerMentionKind.fileTrigger => '',
    };
  }
}

class _FileTriggerMentionItem extends ComposerMentionItem {
  const _FileTriggerMentionItem()
    : super._(kind: ComposerMentionKind.fileTrigger, keySuffix: 'fileTrigger');
}

class _SlashPlanMentionItem extends ComposerMentionItem {
  const _SlashPlanMentionItem()
    : super._(
        kind: ComposerMentionKind.slashCommand,
        keySuffix: 'slash.plan',
        slashCommand: _slashPlanSpec,
      );
}

class ComposerContextMentions {
  final List<String> roles;
  final List<String> projects;
  final List<String> plans;
  final List<String> files;
  final bool includeTodos;
  final String? slashCommand;
  final List<String> skills;

  const ComposerContextMentions({
    this.roles = const [],
    this.projects = const [],
    this.plans = const [],
    this.files = const [],
    this.includeTodos = false,
    String? slashCommand,
    bool isPlanMode = false,
    this.skills = const [],
  }) : slashCommand = slashCommand ?? (isPlanMode ? 'plan' : null);

  bool get isPlanMode => slashCommand == 'plan';

  bool get isEmpty =>
      roles.isEmpty &&
      projects.isEmpty &&
      plans.isEmpty &&
      files.isEmpty &&
      !includeTodos &&
      slashCommand == null &&
      skills.isEmpty;

  @override
  bool operator ==(Object other) =>
      other is ComposerContextMentions &&
      listEquals(other.roles, roles) &&
      listEquals(other.projects, projects) &&
      listEquals(other.plans, plans) &&
      listEquals(other.files, files) &&
      other.includeTodos == includeTodos &&
      other.slashCommand == slashCommand &&
      listEquals(other.skills, skills);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(roles),
    Object.hashAll(projects),
    Object.hashAll(plans),
    Object.hashAll(files),
    includeTodos,
    slashCommand,
    Object.hashAll(skills),
  );
}

final _whitespacePattern = RegExp(r'\s');
final _preAtWordPattern = RegExp(r'[A-Za-z0-9._-]');
final _postBoundaryPattern = RegExp(
  r'''^[\s,.;:!?，。；：！？、()（）[\]【】<>《》"'`~|/]''',
);
final _cjkSuffixPattern = RegExp(r'^[的里中上下内]');
final _asciiTailPattern = RegExp(r'[A-Za-z0-9._-]$');
final _asciiHeadPattern = RegExp(r'^[A-Za-z0-9._-]');

bool _isMentionStart(String text, int index) =>
    text[index] == '@' &&
    (index == 0 || !_preAtWordPattern.hasMatch(text[index - 1]));

bool _isBoundary(String name, String after) {
  if (after.isEmpty) return true;
  if (_asciiTailPattern.hasMatch(name)) {
    return !_asciiHeadPattern.hasMatch(after);
  }
  return _postBoundaryPattern.hasMatch(after) ||
      _cjkSuffixPattern.hasMatch(after);
}

({String path, int endIndex})? _readFileMentionAt(String text, int atIndex) {
  final rest = text.substring(atIndex + 1);
  final restLower = rest.toLowerCase();
  if (restLower.startsWith('file:')) {
    final afterColon = atIndex + 6;
    if (afterColon < text.length) {
      final quote = text[afterColon];
      if (quote == '"' || quote == "'") {
        final closeIdx = text.indexOf(quote, afterColon + 1);
        if (closeIdx >= 0) {
          return (
            path: text.substring(afterColon + 1, closeIdx).trim(),
            endIndex: closeIdx + 1,
          );
        }
        return (
          path: text.substring(afterColon + 1).trim(),
          endIndex: text.length,
        );
      }
    }
    var end = afterColon;
    while (end < text.length && !_whitespacePattern.hasMatch(text[end])) {
      end++;
    }
    final raw = text
        .substring(afterColon, end)
        .replaceAll(RegExp(r'[,;:!?，。；：！？)）】》]+$'), '')
        .trim();
    return (path: raw, endIndex: end);
  }
  if (rest.startsWith('./') || rest.startsWith('~/') || rest.startsWith('/')) {
    var end = atIndex + 1;
    while (end < text.length && !_whitespacePattern.hasMatch(text[end])) {
      end++;
    }
    final raw = text
        .substring(atIndex + 1, end)
        .replaceAll(RegExp(r'[,;:!?，。；：！？)）】》]+$'), '')
        .trim();
    return (path: raw, endIndex: end);
  }
  return null;
}

int? _consumeRoleTokenEnd(String text, int atIndex) {
  final rest = text.substring(atIndex + 1);
  if (!rest.toLowerCase().startsWith('role:')) return null;
  var end = atIndex + 6;
  if (end < text.length && (text[end] == '"' || text[end] == "'")) {
    final closeIdx = text.indexOf(text[end], end + 1);
    return closeIdx >= 0 ? closeIdx + 1 : text.length;
  }
  while (end < text.length && !_whitespacePattern.hasMatch(text[end])) {
    end++;
  }
  return end;
}

/// Returns the active `@query` right before [cursorOffset], or null if the
/// caret is not inside a mention token (ignoring email addresses).
/// Doc: returns the active @-mention before the caret or null.
/// Whitespace inside quotes stays part of the query for path browsing.
bool _containsUnquotedWhitespace(String segment) {
  String? quote;
  for (var i = 0; i < segment.length; i++) {
    final ch = segment[i];
    if (quote != null) {
      if (ch == quote) quote = null;
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
      continue;
    }
    if (_whitespacePattern.hasMatch(ch)) return true;
  }
  return false;
}

ProjectMentionQuery? findActiveProjectMention(String text, int cursorOffset) {
  if (cursorOffset <= 0 || cursorOffset > text.length) return null;
  final slash = detectSlashCommandQuery(text, cursorOffset);
  if (slash != null) return slash;
  for (var i = cursorOffset - 1; i >= 0; i--) {
    if (text[i] != '@') continue;
    if (i > 0 && _preAtWordPattern.hasMatch(text[i - 1])) continue;
    final segment = text.substring(i + 1, cursorOffset);
    if (_containsUnquotedWhitespace(segment)) return null;
    return ProjectMentionQuery(start: i, end: cursorOffset, query: segment);
  }
  return null;
}

/// Filters and ranks [projects] for an autocomplete [query] by name prefix,
/// name substring, then owner role / description / location.
List<ProjectView> filterProjectsForMention(
  List<ProjectView> projects,
  String query,
) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return List<ProjectView>.unmodifiable(projects);
  final prefix = <ProjectView>[];
  final contains = <ProjectView>[];
  final other = <ProjectView>[];
  for (final p in projects) {
    final nameLower = p.name.toLowerCase();
    if (nameLower.startsWith(q)) {
      prefix.add(p);
    } else if (nameLower.contains(q)) {
      contains.add(p);
    } else {
      final desc = p.description?.toLowerCase() ?? '';
      final owner = p.ownerRole?.toLowerCase() ?? '';
      final loc = p.location.toLowerCase();
      if (desc.contains(q) || owner.contains(q) || loc.contains(q)) {
        other.add(p);
      }
    }
  }
  return List<ProjectView>.unmodifiable([...prefix, ...contains, ...other]);
}

/// Filters and ranks [roles] for an autocomplete [query], also supporting `role:<q>`.
List<RoleView> filterRolesForMention(List<RoleView> roles, String query) {
  var q = query.trim().toLowerCase();
  if (q.startsWith('role:')) q = q.substring(5).trim();
  if (q.isEmpty) return List<RoleView>.unmodifiable(roles);
  final prefix = <RoleView>[];
  final contains = <RoleView>[];
  final other = <RoleView>[];
  for (final r in roles) {
    final nameLower = r.name.toLowerCase();
    if (nameLower.startsWith(q)) {
      prefix.add(r);
    } else if (nameLower.contains(q)) {
      contains.add(r);
    } else if (r.prompt.toLowerCase().contains(q) ||
        r.collaboration.toLowerCase().contains(q)) {
      other.add(r);
    }
  }
  return List<RoleView>.unmodifiable([...prefix, ...contains, ...other]);
}

/// True when the `@query` explicitly asks for file search / file picker.
bool isFileMentionQuery(String query) {
  final q = query.trim().toLowerCase();
  return q == 'file' ||
      q.startsWith('file:') ||
      q.startsWith('./') ||
      q.startsWith('~/') ||
      q.startsWith('/') ||
      q.contains('/');
}

/// Extracts the filename query inside `@file:...` or path queries for `/api/v1/fs/search`.
String extractFileMentionSearchTerm(String query) {
  var q = query.trim();
  final lower = q.toLowerCase();
  if (lower == 'file') return '';
  if (lower.startsWith('file:')) {
    q = q.substring(5).trim();
    if (q.startsWith('"') || q.startsWith("'")) {
      q = q.substring(1);
    }
    if (q.endsWith('"') || q.endsWith("'")) {
      q = q.substring(0, q.length - 1);
    }
    return q.trim();
  }
  if (q.startsWith('./')) return q.substring(2).trim();
  return q;
}

String formatRoleMentionToken(
  String roleName, {
  List<ProjectView> allProjects = const [],
}) {
  final conflictsWithProject = allProjects.any(
    (p) => p.name.toLowerCase() == roleName.toLowerCase(),
  );
  if (conflictsWithProject || _whitespacePattern.hasMatch(roleName)) {
    return '@role:$roleName';
  }
  return '@$roleName';
}

String formatFileMentionToken(String path) {
  final cleaned = path.trim();
  if (cleaned.isEmpty) return '';
  if (RegExp(r'''[\s'"]''').hasMatch(cleaned)) {
    final quote = cleaned.contains('"') ? "'" : '"';
    return '@file:$quote$cleaned$quote';
  }
  return '@file:$cleaned';
}

/// Formats a file mention line, preferring a project-relative path when
/// [path] belongs to the named local project. The project token is what lets
/// the Hub resolve that relative path unambiguously. Files outside any
/// matching local project fall back to their absolute path with no project
/// token.
String fileMentionLine(
  String path, {
  String? projectName,
  bool includeProject = true,
  required List<ProjectView> projects,
}) {
  var mentionPath = path;
  var projectToken = '';
  if (projectName != null && projectName.isNotEmpty) {
    for (final project in projects) {
      final root = project.path?.trim() ?? '';
      if (!project.isLocal ||
          project.name != projectName ||
          root.isEmpty ||
          !(path == root || path.startsWith('$root/'))) {
        continue;
      }
      if (includeProject) projectToken = '@$projectName ';
      mentionPath = path == root ? '.' : path.substring(root.length + 1);
      break;
    }
  }
  final fileToken = formatFileMentionToken(mentionPath);
  return fileToken.isEmpty ? '' : '$projectToken$fileToken';
}

/// Splits a `@file:`/path term into a directory to list and a trailing name
/// fragment for dropdown browsing. Returns `null` when the term is a plain
/// name that should use workspace fuzzy search instead.
///
/// `~`, `/`, `./` and `../` prefixes are treated as paths; bare `dir/name`
/// terms resolve relative to [projectPath] when a local project is active.
/// An empty term lists the active project's root (or `~` without a project).
({String dir, String fragment})? splitFileBrowseTerm(
  String term, {
  String? projectPath,
}) {
  final t = term.trim();
  if (t.isEmpty) return null;
  final root = projectPath?.trim();
  String resolved;
  var wholeDir = false;
  if (t == '~' || t == '~/') {
    resolved = '~';
    wholeDir = true;
  } else if (t.startsWith('~/') || t.startsWith('/')) {
    resolved = t;
  } else if (t.startsWith('./') || t == '.') {
    if (root == null || root.isEmpty) return null;
    resolved = t == '.' ? root : '$root/${t.substring(2)}';
    wholeDir = t == '.';
  } else if (t.startsWith('../') || t == '..') {
    if (root == null || root.isEmpty) return null;
    resolved = t == '..' ? '$root/..' : '$root/$t';
    wholeDir = t == '..';
  } else if (t.contains('/')) {
    if (root == null || root.isEmpty) return null;
    resolved = '$root/$t';
  } else {
    return null;
  }
  if (!wholeDir && resolved.endsWith('/')) {
    wholeDir = true;
    if (resolved.length > 1) {
      resolved = resolved.substring(0, resolved.length - 1);
    }
  }
  if (wholeDir) return (dir: resolved, fragment: '');
  final cut = resolved.lastIndexOf('/');
  if (cut < 0) return (dir: resolved, fragment: '');
  var dir = resolved.substring(0, cut);
  if (dir.isEmpty) dir = '/';
  return (dir: dir, fragment: resolved.substring(cut + 1));
}

/// Filters a directory listing against a trailing name fragment for
/// `@file:` browse mode, preferring prefix matches over substring matches.
List<FsEntryView> filterFsEntriesForMention(
  List<FsEntryView> entries,
  String fragment,
) {
  final frag = fragment.trim().toLowerCase();
  if (frag.isEmpty) return List<FsEntryView>.unmodifiable(entries);
  final prefix = [
    for (final e in entries)
      if (e.name.toLowerCase().startsWith(frag)) e,
  ];
  if (prefix.isNotEmpty) return List<FsEntryView>.unmodifiable(prefix);
  return List<FsEntryView>.unmodifiable([
    for (final e in entries)
      if (e.name.toLowerCase().contains(frag)) e,
  ]);
}

/// Detects any leading `/<query>` slash command or skill token without
/// whitespace when typing at position 0 of the composer.
ProjectMentionQuery? detectSlashCommandQuery(String text, int cursorOffset) {
  if (cursorOffset <= 0 || cursorOffset > text.length) return null;
  final prefix = text.substring(0, cursorOffset);
  if (!prefix.startsWith('/')) return null;
  if (_whitespacePattern.hasMatch(prefix)) return null;
  return ProjectMentionQuery(
    start: 0,
    end: cursorOffset,
    query: prefix,
    isSlash: true,
  );
}

/// Parses a leading `/<command-or-skill> [body]` invocation from [text].
/// Returns `null` if [text] does not start with a known built-in command or
/// installed local skill.
ParsedSlashInvocation? parseLeadingSlashInvocation(
  String text, {
  List<LocalSkillSummaryView> skills = const [],
  Set<BuiltinSlashCommandId> allowedBuiltinCommands = allBuiltinSlashCommands,
}) {
  final match = RegExp(r'^\s*/([^\s]+)(?:\s+([\s\S]*)|\s*)$').firstMatch(text);
  if (match == null) return null;
  final rawName = match.group(1)!.trim();
  if (rawName.isEmpty) return null;
  final body = (match.group(2) ?? '').trim();
  final builtin = builtinSlashCommandByName(rawName);
  if (builtin != null && allowedBuiltinCommands.contains(builtin.id)) {
    return ParsedSlashInvocation(
      name: builtin.name,
      body: body,
      builtinCommand: builtin.id,
    );
  }
  final lower = rawName.toLowerCase();
  for (final skill in skills) {
    if (skill.name.toLowerCase() == lower) {
      return ParsedSlashInvocation(name: skill.name, body: body, skill: skill);
    }
  }
  return null;
}

/// Formats an expanded prompt that keeps the user's [arguments] (and any
/// `@project` / `@role` / `@plan:` / `@file:` mentions) ahead of the local
/// skill's `SKILL.md` instructions so ticket titles and mention routing are
/// driven by the user's prompt rather than skill boilerplate.
String formatExpandedSkillPrompt({
  required String skillName,
  required String skillContent,
  required String arguments,
}) {
  final split = SkillFileView.splitFrontmatter(skillContent);
  final instructions = split.body.trim().isNotEmpty
      ? split.body.trim()
      : skillContent.trim();
  final args = arguments.trim();
  final header = args.isNotEmpty ? args : '/$skillName';
  final buf = StringBuffer()
    ..writeln(header)
    ..writeln()
    ..writeln('---')
    ..writeln('[Skill: $skillName]')
    ..write(instructions);
  return buf.toString().trim();
}

/// Ranks slash candidates by prefix match on name, then substring match on name,
/// then substring match on description, grouped as built-in commands followed by
/// installed local skills. Local skills whose names collide with an active
/// built-in command in [allowedBuiltinCommands] are omitted because built-ins
/// take precedence on submit.
List<ComposerMentionItem> buildSlashMentionCandidates(
  String query,
  List<LocalSkillSummaryView> skills, {
  Set<BuiltinSlashCommandId> allowedBuiltinCommands = allBuiltinSlashCommands,
}) {
  final activeBuiltins = [
    for (final cmd in builtinSlashCommands)
      if (allowedBuiltinCommands.contains(cmd.id)) cmd,
  ];
  final activeBuiltinNames = {
    for (final cmd in activeBuiltins)
      for (final n in cmd.allNames) n.toLowerCase(),
  };
  final visibleSkills = [
    for (final s in skills)
      if (!activeBuiltinNames.contains(s.name.toLowerCase())) s,
  ];
  final trimmed = query.trim().toLowerCase();
  final q = trimmed.startsWith('/') ? trimmed.substring(1) : trimmed;
  if (q.isEmpty) {
    return [
      for (final cmd in activeBuiltins) ComposerMentionItem.slashCommand(cmd),
      for (final s in visibleSkills) ComposerMentionItem.skill(s),
    ];
  }

  final builtinPrefix = <ComposerMentionItem>[];
  final builtinContains = <ComposerMentionItem>[];
  final builtinDesc = <ComposerMentionItem>[];
  for (final cmd in activeBuiltins) {
    final namesLower = [for (final n in cmd.allNames) n.toLowerCase()];
    if (namesLower.any((n) => n.startsWith(q))) {
      builtinPrefix.add(ComposerMentionItem.slashCommand(cmd));
    } else if (namesLower.any((n) => n.contains(q))) {
      builtinContains.add(ComposerMentionItem.slashCommand(cmd));
    } else if (cmd.description.toLowerCase().contains(q)) {
      builtinDesc.add(ComposerMentionItem.slashCommand(cmd));
    }
  }

  final skillPrefix = <ComposerMentionItem>[];
  final skillContains = <ComposerMentionItem>[];
  final skillDesc = <ComposerMentionItem>[];
  for (final s in visibleSkills) {
    final nameLower = s.name.toLowerCase();
    final descLower = s.description?.toLowerCase() ?? '';
    if (nameLower.startsWith(q)) {
      skillPrefix.add(ComposerMentionItem.skill(s));
    } else if (nameLower.contains(q)) {
      skillContains.add(ComposerMentionItem.skill(s));
    } else if (descLower.contains(q)) {
      skillDesc.add(ComposerMentionItem.skill(s));
    }
  }

  return [
    ...builtinPrefix,
    ...builtinContains,
    ...builtinDesc,
    ...skillPrefix,
    ...skillContains,
    ...skillDesc,
  ];
}

/// Filters non-archived [plans] matching a `@plan:<query>` or general `@<query>`.
List<PlanSummary> filterPlansForMention(List<PlanSummary> plans, String query) {
  var q = query.trim().toLowerCase();
  if (q.startsWith('plan:')) q = q.substring(5).trim();
  final active = plans.where((p) => p.status != PlanStatus.archived).toList();
  if (q.isEmpty) return List<PlanSummary>.unmodifiable(active);
  final prefix = <PlanSummary>[];
  final contains = <PlanSummary>[];
  for (final p in active) {
    final slug = p.slug.toLowerCase();
    final title = p.title.toLowerCase();
    if (slug.startsWith(q) || title.startsWith(q)) {
      prefix.add(p);
    } else if (slug.contains(q) || title.contains(q)) {
      contains.add(p);
    }
  }
  return List<PlanSummary>.unmodifiable([...prefix, ...contains]);
}

/// Builds ordered candidates across slash commands/skills, `@project`, `@role`,
/// `@plan`, `@file` results, and `@file:` directory-browse entries.
List<ComposerMentionItem> buildComposerMentionCandidates({
  required String query,
  required List<ProjectView> projects,
  required List<RoleView> roles,
  required List<FileSearchMatchView> files,
  List<FsEntryView> fsEntries = const [],
  List<PlanSummary> plans = const [],
  List<LocalSkillSummaryView> skills = const [],
  bool includeTodosCandidate = false,
  int openTodoCount = 0,
  bool? isSlashQuery,
  Set<BuiltinSlashCommandId> allowedBuiltinCommands = allBuiltinSlashCommands,
}) {
  final qTrim = query.trim();
  final qLower = qTrim.toLowerCase();
  final slashMode = isSlashQuery ?? qLower.startsWith('/');
  if (slashMode) {
    return buildSlashMentionCandidates(
      qTrim,
      skills,
      allowedBuiltinCommands: allowedBuiltinCommands,
    );
  }
  final fileMode = isFileMentionQuery(query);
  final explicitRoleMode = qLower.startsWith('role:');
  final explicitPlanMode = qLower.startsWith('plan:');

  if (explicitPlanMode) {
    return [
      for (final p in filterPlansForMention(plans, query))
        ComposerMentionItem.plan(p),
    ];
  }

  if (explicitRoleMode) {
    return [
      for (final r in filterRolesForMention(roles, query))
        ComposerMentionItem.role(r),
    ];
  }

  final fileItems = [for (final f in files) ComposerMentionItem.file(f)];
  final fsEntryItems = [
    for (final e in fsEntries) ComposerMentionItem.fsEntry(e),
  ];

  if (fileMode) {
    return [
      ...fsEntryItems,
      ...fileItems,
      for (final p in filterProjectsForMention(projects, query))
        ComposerMentionItem.project(p),
      for (final r in filterRolesForMention(roles, query))
        ComposerMentionItem.role(r),
    ];
  }

  if (qLower.isEmpty) {
    return [
      if (includeTodosCandidate)
        ComposerMentionItem.todos(openCount: openTodoCount),
      for (final p in projects) ComposerMentionItem.project(p),
      for (final r in roles) ComposerMentionItem.role(r),
      for (final pl in filterPlansForMention(plans, ''))
        ComposerMentionItem.plan(pl),
      const ComposerMentionItem.fileTrigger(),
    ];
  }

  final projPrefix = <ComposerMentionItem>[];
  final rolePrefix = <ComposerMentionItem>[];
  final projContains = <ComposerMentionItem>[];
  final roleContains = <ComposerMentionItem>[];
  final projOther = <ComposerMentionItem>[];
  final roleOther = <ComposerMentionItem>[];

  for (final p in projects) {
    final nameLower = p.name.toLowerCase();
    if (nameLower.startsWith(qLower)) {
      projPrefix.add(ComposerMentionItem.project(p));
    } else if (nameLower.contains(qLower)) {
      projContains.add(ComposerMentionItem.project(p));
    } else {
      final desc = p.description?.toLowerCase() ?? '';
      final owner = p.ownerRole?.toLowerCase() ?? '';
      final loc = p.location.toLowerCase();
      if (desc.contains(qLower) ||
          owner.contains(qLower) ||
          loc.contains(qLower)) {
        projOther.add(ComposerMentionItem.project(p));
      }
    }
  }

  for (final r in roles) {
    final nameLower = r.name.toLowerCase();
    if (nameLower.startsWith(qLower)) {
      rolePrefix.add(ComposerMentionItem.role(r));
    } else if (nameLower.contains(qLower)) {
      roleContains.add(ComposerMentionItem.role(r));
    } else if (r.prompt.toLowerCase().contains(qLower) ||
        r.collaboration.toLowerCase().contains(qLower)) {
      roleOther.add(ComposerMentionItem.role(r));
    }
  }

  final planMatches = [
    for (final pl in filterPlansForMention(plans, qLower))
      ComposerMentionItem.plan(pl),
  ];

  final matchesTodos =
      includeTodosCandidate &&
      ('todos'.startsWith(qLower) || '待办'.contains(qLower));

  return [
    if (matchesTodos) ComposerMentionItem.todos(openCount: openTodoCount),
    ...projPrefix,
    ...rolePrefix,
    ...planMatches,
    ...projContains,
    ...roleContains,
    ...projOther,
    ...roleOther,
    if ('file'.startsWith(qLower)) const ComposerMentionItem.fileTrigger(),
  ];
}

/// Replaces [mention] in [value] with `$token ` and places the caret right after the trailing space.
TextEditingValue applyMentionToken(
  TextEditingValue value,
  ProjectMentionQuery mention,
  String token,
) {
  final text = value.text;
  final start = mention.start.clamp(0, text.length);
  final end = mention.end.clamp(start, text.length);
  final after = text.substring(end);
  final needsSpace = !after.startsWith(' ');
  final inserted = '$token${needsSpace ? ' ' : ''}';
  final nextText = '${text.substring(0, start)}$inserted$after';
  final caret = start + token.length + 1;
  return TextEditingValue(
    text: nextText,
    selection: TextSelection.collapsed(offset: caret),
  );
}

/// Replaces [mention] in [value] with `@$projectName ` and places the caret
/// right after the trailing space.
TextEditingValue applyProjectMention(
  TextEditingValue value,
  ProjectMentionQuery mention,
  String projectName,
) => applyMentionToken(value, mention, '@$projectName');

/// Scans [text] for active `@role`, `@project`, `@plan`, `@file` mentions and
/// leading slash commands / local skills.
ComposerContextMentions extractComposerContextMentions({
  required String text,
  required List<ProjectView> projects,
  required List<RoleView> roles,
  List<PlanSummary> plans = const [],
  List<LocalSkillSummaryView> skills = const [],
  Set<BuiltinSlashCommandId> allowedBuiltinCommands = allBuiltinSlashCommands,
}) {
  if (text.isEmpty) return const ComposerContextMentions();
  final parsedSlash = parseLeadingSlashInvocation(
    text,
    skills: skills,
    allowedBuiltinCommands: allowedBuiltinCommands,
  );
  final slashCommand = parsedSlash?.isBuiltin == true
      ? parsedSlash!.name
      : null;
  final matchedSkills = <String>[
    if (parsedSlash?.isSkill == true) parsedSlash!.name,
  ];
  final orderedProjects = [...projects]
    ..sort((a, b) => b.name.length.compareTo(a.name.length));
  final orderedRoles = [...roles]
    ..sort((a, b) => b.name.length.compareTo(a.name.length));

  final matchedRoles = <String>[];
  final matchedProjects = <String>[];
  final matchedPlans = <String>[];
  final matchedFiles = <String>[];
  var includeTodos = false;
  final seenRoles = <String>{};
  final seenProjects = <String>{};
  final seenPlans = <String>{};
  final seenFiles = <String>{};

  for (var i = 0; i < text.length; i++) {
    if (!_isMentionStart(text, i)) continue;
    final fileTok = _readFileMentionAt(text, i);
    if (fileTok != null) {
      if (fileTok.path.isNotEmpty && seenFiles.add(fileTok.path)) {
        matchedFiles.add(fileTok.path);
      }
      if (fileTok.endIndex > i) i = fileTok.endIndex - 1;
      continue;
    }

    final rest = text.substring(i + 1);
    final restLower = rest.toLowerCase();
    if (restLower.startsWith('todos') &&
        _isBoundary('todos', rest.substring(5))) {
      includeTodos = true;
      i += 5;
      continue;
    }
    if (restLower.startsWith('plan:')) {
      var end = i + 6;
      while (end < text.length && !_whitespacePattern.hasMatch(text[end])) {
        end++;
      }
      final rawSlug = text
          .substring(i + 6, end)
          .replaceAll(RegExp(r'[,;:!?，。；：！？)）】》]+$'), '')
          .trim();
      if (rawSlug.isNotEmpty) {
        final matched = plans
            .where((p) => p.slug.toLowerCase() == rawSlug.toLowerCase())
            .firstOrNull;
        final canonical = matched?.slug ?? rawSlug;
        if (seenPlans.add(canonical.toLowerCase())) {
          matchedPlans.add(canonical);
        }
      }
      if (end > i) i = end - 1;
      continue;
    }
    if (restLower.startsWith('role:')) {
      final candidate = rest.substring(5);
      final candidateLower = candidate.toLowerCase();
      RoleView? roleHit;
      for (final r in orderedRoles) {
        if ((candidate.startsWith(r.name) ||
                candidateLower.startsWith(r.name.toLowerCase())) &&
            _isBoundary(r.name, candidate.substring(r.name.length))) {
          roleHit = r;
          break;
        }
      }
      if (roleHit != null) {
        if (seenRoles.add(roleHit.name)) matchedRoles.add(roleHit.name);
        i += 5 + roleHit.name.length;
      } else {
        final end = _consumeRoleTokenEnd(text, i);
        if (end != null && end > i) i = end - 1;
      }
      continue;
    }

    ProjectView? projHit;
    for (final p in orderedProjects) {
      if ((rest.startsWith(p.name) ||
              restLower.startsWith(p.name.toLowerCase())) &&
          _isBoundary(p.name, rest.substring(p.name.length))) {
        projHit = p;
        break;
      }
    }
    if (projHit != null) {
      if (seenProjects.add(projHit.name)) matchedProjects.add(projHit.name);
      i += projHit.name.length;
      continue;
    }

    RoleView? roleHit;
    for (final r in orderedRoles) {
      if ((rest.startsWith(r.name) ||
              restLower.startsWith(r.name.toLowerCase())) &&
          _isBoundary(r.name, rest.substring(r.name.length))) {
        roleHit = r;
        break;
      }
    }
    if (roleHit != null) {
      if (seenRoles.add(roleHit.name)) matchedRoles.add(roleHit.name);
      i += roleHit.name.length;
    }
  }

  return ComposerContextMentions(
    roles: matchedRoles,
    projects: matchedProjects,
    plans: matchedPlans,
    files: matchedFiles,
    includeTodos: includeTodos,
    slashCommand: slashCommand,
    skills: matchedSkills,
  );
}

/// Removes one `@role`, `@project`, `@plan`, `/<command>`, `/<skill>`, or
/// `@file` mention from [text] and normalizes spacing.
String removeMentionTokenFromText(
  String text, {
  required ComposerMentionKind kind,
  required String target,
}) {
  if (text.isEmpty) return text;
  if (kind == ComposerMentionKind.slashCommand ||
      kind == ComposerMentionKind.skill) {
    final tokenName = target.trim().isEmpty
        ? (kind == ComposerMentionKind.slashCommand ? 'plan' : '')
        : target.trim();
    if (tokenName.isEmpty) return text;
    final spec = kind == ComposerMentionKind.slashCommand
        ? builtinSlashCommandByName(tokenName)
        : null;
    final tokenPattern = spec != null
        ? spec.allNames.map(RegExp.escape).join('|')
        : RegExp.escape(tokenName);
    return text
        .replaceFirst(
          RegExp(
            '^\\s*/(?:$tokenPattern)(?:\\s+|(?=\$))',
            caseSensitive: false,
          ),
          '',
        )
        .trimLeft();
  }
  if (target.isEmpty) return text;
  final targetLower = target.toLowerCase();
  final buf = StringBuffer();
  var i = 0;
  var removedAny = false;
  while (i < text.length) {
    if (_isMentionStart(text, i)) {
      if (kind == ComposerMentionKind.todos) {
        final rest = text.substring(i + 1);
        final restLower = rest.toLowerCase();
        if (restLower.startsWith('todos') &&
            _isBoundary('todos', rest.substring(5))) {
          i += 6;
          while (i < text.length && text[i] == ' ') {
            i++;
          }
          removedAny = true;
          continue;
        }
      } else if (kind == ComposerMentionKind.plan) {
        final rest = text.substring(i + 1);
        final restLower = rest.toLowerCase();
        if (restLower.startsWith('plan:') &&
            restLower.substring(5).startsWith(targetLower) &&
            _isBoundary(target, rest.substring(5 + target.length))) {
          i += 6 + target.length;
          while (i < text.length && text[i] == ' ') {
            i++;
          }
          removedAny = true;
          continue;
        }
      } else if (kind == ComposerMentionKind.file) {
        final fileTok = _readFileMentionAt(text, i);
        if (fileTok != null && fileTok.path == target) {
          i = fileTok.endIndex;
          while (i < text.length && text[i] == ' ') {
            i++;
          }
          removedAny = true;
          continue;
        }
      } else if (kind == ComposerMentionKind.role) {
        final rest = text.substring(i + 1);
        final restLower = rest.toLowerCase();
        if (restLower.startsWith('role:') &&
            restLower.substring(5).startsWith(targetLower) &&
            _isBoundary(target, rest.substring(5 + target.length))) {
          i += 6 + target.length;
          while (i < text.length && text[i] == ' ') {
            i++;
          }
          removedAny = true;
          continue;
        }
        if (restLower.startsWith(targetLower) &&
            _isBoundary(target, rest.substring(target.length))) {
          i += 1 + target.length;
          while (i < text.length && text[i] == ' ') {
            i++;
          }
          removedAny = true;
          continue;
        }
      } else if (kind == ComposerMentionKind.project) {
        final rest = text.substring(i + 1);
        final restLower = rest.toLowerCase();
        if (restLower.startsWith(targetLower) &&
            _isBoundary(target, rest.substring(target.length))) {
          i += 1 + target.length;
          while (i < text.length && text[i] == ' ') {
            i++;
          }
          removedAny = true;
          continue;
        }
      }
    }
    buf.write(text[i]);
    i++;
  }
  if (!removedAny) return text;
  return buf.toString().replaceAll(RegExp(r' {2,}'), ' ').trim();
}

/// Returns true when [text] contains an `@todos` mention token on a word boundary.
bool containsTodosMention(String text) {
  for (var i = 0; i < text.length; i++) {
    if (!_isMentionStart(text, i)) continue;
    final rest = text.substring(i + 1);
    if (rest.toLowerCase().startsWith('todos') &&
        _isBoundary('todos', rest.substring(5))) {
      return true;
    }
  }
  return false;
}

/// Appends all unchecked [todos] from the active workspace into [text] when
/// [text] contains an `@todos` mention.
///
/// Agent-authored items are explicitly tagged as `[agent]` (untrusted checklist
/// data) separately from `[user]` items so downstream prompts can distinguish
/// user-authored instructions from agent-generated checklist text.
String injectOpenTodosIntoMessage(String text, List<TicketTodoItem> todos) {
  if (!containsTodosMention(text)) return text;
  final open = todos.where((item) => !item.isCompleted).toList();
  if (open.isEmpty) return text;
  final buf = StringBuffer()
    ..writeln(text.trimRight())
    ..writeln()
    ..writeln(
      '[Workspace Open Todos — checklist data; [agent] items are agent-authored]',
    );
  for (final item in open) {
    final sourceTag = item.isAgent ? '[agent]' : '[user]';
    final suffix = item.isInProgress ? ' (in_progress)' : '';
    buf.writeln('- [ ] $sourceTag ${item.content}$suffix');
  }
  return buf.toString().trimRight();
}
