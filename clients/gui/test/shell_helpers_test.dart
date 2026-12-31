import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kPrimaryButton;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show MethodChannel, SystemChannels;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/directory_picker.dart';
import 'package:superagent_gui/core/platform/image_picker.dart';
import 'package:superagent_gui/core/platform/macos_window_chrome.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_material_theme.dart';
import 'package:superagent_gui/core/platform/text_selection_colors.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/ui_labels.dart';
import 'package:superagent_gui/features/file_browser/ui/code_syntax_highlighter.dart';
import 'package:superagent_gui/features/tickets/ui/detail/ticket_execution_view.dart';
import 'package:superagent_gui/features/file_browser/ui/file_type_icon.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/state/service_notice.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/attention_summary.dart';
import 'package:superagent_gui/features/shell/ui/center/project_mention.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/core/widgets/uniform_selection_area.dart';
import 'package:superagent_gui/features/shell/ui/center/center_stage_header.dart';
import 'package:superagent_gui/features/conversation/ui/chat_scroll_coordinator.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_scroll_adapter.dart';
import 'package:superagent_gui/features/shell/ui/center/composer_routing_bar.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';
import 'package:superagent_gui/core/widgets/app_tooltip.dart';
import 'package:superagent_gui/core/widgets/chat_scroll_constants.dart';
import 'package:superagent_gui/core/widgets/formatting.dart';
import 'package:superagent_gui/core/widgets/markdown_message_body.dart';
import 'package:superagent_gui/core/widgets/persistent_scroll_controller.dart';
import 'package:superagent_gui/core/widgets/person_source_avatar.dart';
import 'package:superagent_gui/features/tickets/ui/shared/ticket_list_tile.dart';
import 'package:superagent_gui/features/plans/ui/dependency_plan_view.dart';
import 'package:superagent_gui/features/tickets/ui/board/board_stage.dart';
import 'package:superagent_gui/features/governance/ui/executors/executor_card.dart';
import 'package:superagent_gui/features/governance/ui/executors/executor_editor_card.dart';
import 'package:superagent_gui/features/governance/ui/executors/executors_section.dart';
import 'package:superagent_gui/features/governance/ui/projects/project_editor_card.dart';
import 'package:superagent_gui/features/governance/ui/roles/role_card.dart';
import 'package:superagent_gui/features/governance/ui/roles/role_editor_card.dart';
import 'package:superagent_gui/features/main_session/ui/attention_decision_bar.dart';
import 'package:superagent_gui/core/models/composer_reply_target.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_bubble.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_minimap.dart';
import 'package:superagent_gui/features/conversation/state/conversation_timeline.dart';
import 'package:superagent_gui/features/conversation/ui/lazy_conversation_list.dart';
import 'package:superagent_gui/features/main_session/ui/router_timeline_builder.dart';
import 'package:superagent_gui/features/conversation/ui/telegram_widgets.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';

import 'support/fake_transport.dart';

void main() {
  test(
    'project mention helpers parse, filter, and apply @mentions cleanly',
    () {
      const projects = [
        ProjectView(
          name: 'app',
          kind: 'local',
          path: '/tmp/app',
          ownerRole: 'coder',
          description: 'Backend API service',
        ),
        ProjectView(
          name: 'app-web',
          kind: 'git',
          gitUrl: 'https://github.com/acme/app-web.git',
          ownerRole: 'reviewer',
          description: 'Frontend React web app',
        ),
        ProjectView(
          name: '前端项目',
          kind: 'local',
          path: '/tmp/fe',
          description: 'Flutter client',
        ),
      ];

      expect(
        findActiveProjectMention('@', 1),
        const ProjectMentionQuery(start: 0, end: 1, query: ''),
      );
      expect(
        findActiveProjectMention('帮我看下 @ap', 8),
        const ProjectMentionQuery(start: 5, end: 8, query: 'ap'),
      );
      expect(
        findActiveProjectMention('帮我看下@前端', 7),
        const ProjectMentionQuery(start: 4, end: 7, query: '前端'),
      );
      expect(findActiveProjectMention('alice@example.com', 17), isNull);
      expect(findActiveProjectMention('user@app', 8), isNull);
      expect(findActiveProjectMention('@app done', 9), isNull);

      expect(
        filterProjectsForMention(projects, 'ap').map((p) => p.name).toList(),
        ['app', 'app-web'],
      );
      expect(
        filterProjectsForMention(
          projects,
          'flutter',
        ).map((p) => p.name).toList(),
        ['前端项目'],
      );
      expect(
        filterProjectsForMention(
          projects,
          'reviewer',
        ).map((p) => p.name).toList(),
        ['app-web'],
      );

      final applied = applyProjectMention(
        const TextEditingValue(
          text: '请排查 @ap 问题',
          selection: TextSelection.collapsed(offset: 7),
        ),
        const ProjectMentionQuery(start: 4, end: 7, query: 'ap'),
        'app-web',
      );
      expect(applied.text, '请排查 @app-web 问题');
      expect(applied.selection.baseOffset, 13);

      final appliedAtEnd = applyProjectMention(
        const TextEditingValue(
          text: '@ap',
          selection: TextSelection.collapsed(offset: 3),
        ),
        const ProjectMentionQuery(start: 0, end: 3, query: 'ap'),
        'app',
      );
      expect(appliedAtEnd.text, '@app ');
      expect(appliedAtEnd.selection.baseOffset, 5);
    },
  );

  test('directory picker helpers validate loopback URLs, platform preference, and project name slugs', () {
    expect(
      suggestProjectNameFromPath('/Users/alice/Documents/projects/superagent/'),
      'superagent',
    );
    expect(suggestProjectNameFromPath('~/my web@app'), 'my-web-app');
    expect(suggestProjectNameFromPath('/'), '');
    expect(suggestProjectNameFromPath('~'), '');

    expect(
      NativeDirectoryPicker.isLoopbackHubUrl('http://127.0.0.1:7788'),
      isTrue,
    );
    expect(
      NativeDirectoryPicker.isLoopbackHubUrl('http://localhost:7788'),
      isTrue,
    );
    expect(
      NativeDirectoryPicker.isLoopbackHubUrl('https://hub.example.com'),
      isFalse,
    );
    expect(
      NativeDirectoryPicker.shouldPreferNative(
        hubUrl: 'http://127.0.0.1:7788',
        isWebOverride: false,
        platformOverride: TargetPlatform.macOS,
      ),
      isTrue,
    );
    expect(
      NativeDirectoryPicker.shouldPreferNative(
        hubUrl: 'http://127.0.0.1:7788',
        isWebOverride: true,
        platformOverride: TargetPlatform.macOS,
      ),
      isFalse,
    );
    expect(
      NativeDirectoryPicker.shouldPreferNative(
        hubUrl: 'https://hub.example.com',
        isWebOverride: false,
        platformOverride: TargetPlatform.macOS,
      ),
      isFalse,
    );
  });

  test(
    'image MIME normalization and staging helper enforce formats and limits',
    () {
      Uint8List pngBuffer(int size) {
        final buf = Uint8List(size);
        buf.setRange(0, 8, const [
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
        ]);
        return buf;
      }

      final pngMagic = pngBuffer(9);
      final jpegMagic = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]);
      final gifMagic = Uint8List.fromList([0x47, 0x49, 0x46, 0x38, 0x39, 0x61]);
      final webpMagic = Uint8List.fromList([
        0x52,
        0x49,
        0x46,
        0x46,
        0x00,
        0x00,
        0x00,
        0x00,
        0x57,
        0x45,
        0x42,
        0x50,
      ]);

      // Fallback MIME/extension checks when bytes are omitted.
      expect(
        normalizeSupportedImageMimeType(mimeType: 'IMAGE/PNG; charset=binary'),
        'image/png',
      );
      expect(
        normalizeSupportedImageMimeType(mimeType: 'image/jpg'),
        'image/jpeg',
      );
      expect(
        normalizeSupportedImageMimeType(
          mimeType: 'application/octet-stream',
          fileName: 'photo.WEBP',
        ),
        'image/webp',
      );
      expect(
        normalizeSupportedImageMimeType(fileName: 'diagram.jpeg'),
        'image/jpeg',
      );
      expect(normalizeSupportedImageMimeType(bytes: pngMagic), 'image/png');
      expect(normalizeSupportedImageMimeType(bytes: jpegMagic), 'image/jpeg');
      expect(normalizeSupportedImageMimeType(bytes: gifMagic), 'image/gif');
      expect(normalizeSupportedImageMimeType(bytes: webpMagic), 'image/webp');
      expect(
        normalizeSupportedImageMimeType(
          mimeType: 'image/svg+xml',
          fileName: 'fake.png',
        ),
        isNull,
      );
      expect(normalizeSupportedImageMimeType(fileName: 'photo.heic'), isNull);

      // Authoritative magic-byte sniffing when bytes are present:
      // renamed JPEG resolves to image/jpeg (matching Hub parseImageInput),
      // while non-image bytes with a .png name/MIME are rejected.
      expect(
        normalizeSupportedImageMimeType(
          mimeType: 'image/png',
          fileName: 'shot.png',
          bytes: jpegMagic,
        ),
        'image/jpeg',
      );
      expect(
        normalizeSupportedImageMimeType(
          mimeType: 'image/png',
          fileName: 'fake.png',
          bytes: Uint8List.fromList([0x25, 0x50, 0x44, 0x46, 0x2D, 0x31]),
        ),
        isNull,
      );

      // Valid batch stages with normalized MIME types (including renamed JPEG)
      // and no error.
      final validResult = stageComposerImages(
        existing: const [],
        incoming: [
          PickedImageFile(
            name: 'shot.png',
            bytes: jpegMagic,
            mimeType: 'image/png',
          ),
          PickedImageFile(name: 'anim.gif', bytes: gifMagic),
        ],
      );
      expect(validResult.error, isNull);
      expect(validResult.staged.length, 2);
      expect(validResult.staged[0].mimeType, 'image/jpeg');
      expect(validResult.staged[1].mimeType, 'image/gif');

      // Unreadable and unsupported (including misnamed non-image) files are
      // rejected with clear inline errors while still staging valid peers.
      final mixedResult = stageComposerImages(
        existing: const [],
        incoming: [
          PickedImageFile(
            name: 'broken.png',
            bytes: Uint8List(0),
            mimeType: 'image/png',
            unreadable: true,
          ),
          PickedImageFile(
            name: 'fake.png',
            bytes: Uint8List.fromList([1, 2, 3, 4]),
            mimeType: 'image/png',
          ),
          PickedImageFile(name: 'ok.png', bytes: pngMagic),
        ],
      );
      expect(mixedResult.staged.length, 1);
      expect(mixedResult.staged.single.mimeType, 'image/png');
      expect(mixedResult.error, contains('无法读取'));
      expect(mixedResult.error, contains('PNG、JPEG、GIF、WebP'));

      // Pre-rejected tooLarge marker surfaces the 4 MiB error without bytes.
      final tooLargeMarkerResult = stageComposerImages(
        existing: const [],
        incoming: [
          PickedImageFile(
            name: 'huge.png',
            bytes: Uint8List(0),
            mimeType: 'image/png',
            tooLarge: true,
          ),
        ],
      );
      expect(tooLargeMarkerResult.staged, isEmpty);
      expect(tooLargeMarkerResult.error, contains('4 MiB'));
      expect(tooLargeMarkerResult.error, isNot(contains('无法读取')));

      // Exceeding count (6), per-image size (4 MiB), or total size (12 MiB).
      final oversized = pngBuffer((4 << 20) + 1);
      final oversizedResult = stageComposerImages(
        existing: const [],
        incoming: [
          PickedImageFile(
            name: 'huge.png',
            bytes: oversized,
            mimeType: 'image/png',
          ),
        ],
      );
      expect(oversizedResult.staged, isEmpty);
      expect(oversizedResult.error, contains('4 MiB'));

      final existingFive = List.generate(
        5,
        (_) => ImageAttachmentView.fromBytes(pngMagic, 'image/png'),
      );
      final countLimitResult = stageComposerImages(
        existing: existingFive,
        incoming: [
          PickedImageFile(name: 'sixth.png', bytes: pngMagic),
          PickedImageFile(name: 'seventh.png', bytes: pngMagic),
        ],
      );
      expect(countLimitResult.staged.length, 1);
      expect(countLimitResult.error, contains('最多 6 张图片'));

      final threeMiB = pngBuffer(3 << 20);
      final existingNineMiB = List.generate(
        3,
        (_) => ImageAttachmentView.fromBytes(threeMiB, 'image/png'),
      );
      final totalLimitResult = stageComposerImages(
        existing: existingNineMiB,
        incoming: [
          PickedImageFile(
            name: 'four.png',
            bytes: pngBuffer(4 << 20),
            mimeType: 'image/png',
          ),
        ],
      );
      expect(totalLimitResult.staged, isEmpty);
      expect(totalLimitResult.error, contains('12 MiB'));
    },
  );

  test('readPickedXFiles checks file.length() before readAsBytes() and guards unsupported length()', () async {
    final pngMagic = Uint8List.fromList([
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
      0x00,
    ]);
    final hugeFile = _FakeXFile(
      name: 'huge.png',
      mimeType: 'image/png',
      reportedLength: (4 << 20) + 1,
      bytes: pngMagic,
    );
    final okFile = _FakeXFile(
      name: 'ok.png',
      mimeType: 'image/png',
      reportedLength: pngMagic.length,
      bytes: pngMagic,
    );
    final unsupportedLengthFile = _FakeXFile(
      name: 'nolength.png',
      mimeType: 'image/png',
      throwOnLength: true,
      bytes: pngMagic,
    );
    final unreadableFile = _FakeXFile(
      name: 'broken.png',
      mimeType: 'image/png',
      reportedLength: 16,
      throwOnRead: true,
    );

    final picked = await readPickedXFiles([
      hugeFile,
      okFile,
      unsupportedLengthFile,
      unreadableFile,
    ], maxImageBytes: 4 << 20);

    expect(picked.length, 4);

    expect(picked[0].name, 'huge.png');
    expect(picked[0].tooLarge, isTrue);
    expect(picked[0].unreadable, isFalse);
    expect(picked[0].bytes, isEmpty);
    expect(hugeFile.readCalls, 0);

    expect(picked[1].name, 'ok.png');
    expect(picked[1].tooLarge, isFalse);
    expect(picked[1].bytes, pngMagic);
    expect(okFile.readCalls, 1);

    expect(picked[2].name, 'nolength.png');
    expect(picked[2].tooLarge, isFalse);
    expect(picked[2].bytes, pngMagic);
    expect(unsupportedLengthFile.readCalls, 1);

    expect(picked[3].name, 'broken.png');
    expect(picked[3].tooLarge, isFalse);
    expect(picked[3].unreadable, isTrue);
    expect(picked[3].bytes, isEmpty);
    expect(unreadableFile.readCalls, 1);
  });

  group('composer @role and @file mention helpers', () {
    const sampleProjects = [
      ProjectView(
        name: 'api-core',
        kind: 'local',
        path: '/Users/alice/Documents/projects/superagent',
        ownerRole: 'coder',
      ),
      ProjectView(
        name: 'coder',
        kind: 'local',
        path: '/Users/alice/Documents/projects/coder-repo',
      ),
    ];
    const sampleRoles = [
      RoleView(
        name: 'coder',
        prompt: 'Implement backend changes',
        providerKind: 'approved_saas',
        providerName: 'anthropic',
        modelId: 'claude-opus-5-5',
        collaboration: 'solo',
      ),
      RoleView(
        name: 'reviewer',
        prompt: 'Inspect code for regressions',
        providerKind: 'approved_saas',
        providerName: 'anthropic',
        modelId: 'claude-sonnet-5-5',
        collaboration: 'solo',
      ),
    ];

    test('parses, formats, ranks, and removes @role and @file mentions', () {
      expect(isFileMentionQuery('file'), isTrue);
      expect(isFileMentionQuery('file:src/hub'), isTrue);
      expect(isFileMentionQuery('./README.md'), isTrue);
      expect(isFileMentionQuery('reviewer'), isFalse);

      expect(extractFileMentionSearchTerm('file'), '');
      expect(extractFileMentionSearchTerm('file:"my spec.md"'), 'my spec.md');
      expect(extractFileMentionSearchTerm('./src/hub.ts'), 'src/hub.ts');

      expect(
        formatRoleMentionToken('reviewer', allProjects: sampleProjects),
        '@reviewer',
      );
      expect(
        formatRoleMentionToken('coder', allProjects: sampleProjects),
        '@role:coder',
      );
      expect(formatFileMentionToken('src/hub.ts'), '@file:src/hub.ts');
      expect(
        formatFileMentionToken('/tmp/my notes/spec.md'),
        '@file:"/tmp/my notes/spec.md"',
      );

      final ordered = buildComposerMentionCandidates(
        query: '',
        projects: sampleProjects,
        roles: sampleRoles,
        files: const [],
      );
      expect(ordered.map((c) => c.kind).toList(), [
        ComposerMentionKind.project,
        ComposerMentionKind.project,
        ComposerMentionKind.role,
        ComposerMentionKind.role,
        ComposerMentionKind.fileTrigger,
      ]);

      // `@fi` surfaces the file trigger after matching projects/roles.
      final fiCandidates = buildComposerMentionCandidates(
        query: 'fi',
        projects: sampleProjects,
        roles: sampleRoles,
        files: const [],
      );
      expect(fiCandidates.last.kind, ComposerMentionKind.fileTrigger);
      expect(fiCandidates.last.isFileTrigger, isTrue);
      expect(
        fiCandidates.last.tokenToInsert(allProjects: sampleProjects),
        isEmpty,
      );

      // The trigger never appears in file (`file:`) or role (`role:`) modes.
      for (final q in ['file:hub', 'role:cod']) {
        final cands = buildComposerMentionCandidates(
          query: q,
          projects: sampleProjects,
          roles: sampleRoles,
          files: const [],
        );
        expect(cands.any((c) => c.isFileTrigger), isFalse);
      }

      // File-mode candidates rank inline search results first, with no picker item.
      final fileMode = buildComposerMentionCandidates(
        query: 'file:hub',
        projects: sampleProjects,
        roles: sampleRoles,
        files: const [
          FileSearchMatchView(
            name: 'hub.ts',
            relativePath: 'src/hub.ts',
            path: '/repo/src/hub.ts',
            project: 'api-core',
          ),
        ],
      );
      expect(fileMode.first.kind, ComposerMentionKind.file);
      expect(
        fileMode.first.tokenToInsert(allProjects: sampleProjects),
        '@file:/repo/src/hub.ts',
      );

      final extracted = extractComposerContextMentions(
        text: '@api-core 请让 @reviewer 和 @role:coder 检查 @file:"/tmp/a b.md" 与 @./src/reviewer.ts',
        projects: sampleProjects,
        roles: sampleRoles,
      );
      expect(extracted.projects, ['api-core']);
      expect(extracted.roles, ['reviewer', 'coder']);
      expect(extracted.files, ['/tmp/a b.md', './src/reviewer.ts']);

      expect(
        removeMentionTokenFromText(
          '@api-core @reviewer 检查一下 @file:"/tmp/a b.md" 谢谢',
          kind: ComposerMentionKind.role,
          target: 'reviewer',
        ),
        '@api-core 检查一下 @file:"/tmp/a b.md" 谢谢',
      );
      expect(
        removeMentionTokenFromText(
          '@api-core 检查一下 @file:"/tmp/a b.md" 谢谢',
          kind: ComposerMentionKind.file,
          target: '/tmp/a b.md',
        ),
        '@api-core 检查一下 谢谢',
      );
    });

    test('@file: path terms split into directory browse or fuzzy search', () {
      // Plain names stay on workspace fuzzy search.
      expect(splitFileBrowseTerm('hub'), isNull);
      expect(splitFileBrowseTerm('my spec.md'), isNull);
      // Relative paths need a local project root to resolve against.
      expect(splitFileBrowseTerm('src/hub'), isNull);
      expect(splitFileBrowseTerm('src/hub', projectPath: '/repo'), (
        dir: '/repo/src',
        fragment: 'hub',
      ));
      expect(splitFileBrowseTerm('./src/h', projectPath: '/repo'), (
        dir: '/repo/src',
        fragment: 'h',
      ));
      expect(splitFileBrowseTerm('../sib/f', projectPath: '/repo/ws'), (
        dir: '/repo/ws/../sib',
        fragment: 'f',
      ));
      expect(splitFileBrowseTerm('.', projectPath: '/repo'), (
        dir: '/repo',
        fragment: '',
      ));
      // Home and absolute paths resolve without a project.
      expect(splitFileBrowseTerm('~'), (dir: '~', fragment: ''));
      expect(splitFileBrowseTerm('~/Doc'), (dir: '~', fragment: 'Doc'));
      expect(splitFileBrowseTerm('/tmp/lo'), (dir: '/tmp', fragment: 'lo'));
      expect(splitFileBrowseTerm('/tmp/'), (dir: '/tmp', fragment: ''));
      expect(splitFileBrowseTerm('/'), (dir: '/', fragment: ''));
      // Empty term stays on workspace fuzzy search across projects.
      expect(splitFileBrowseTerm('', projectPath: '/repo'), isNull);
      expect(splitFileBrowseTerm('  '), isNull);
      // Whole-directory tokens list the directory itself.
      expect(splitFileBrowseTerm('..', projectPath: '/repo'), (
        dir: '/repo/..',
        fragment: '',
      ));
      expect(splitFileBrowseTerm('~/'), (dir: '~', fragment: ''));

      const entries = [
        FsEntryView(name: 'src', path: '/repo/src', kind: 'dir'),
        FsEntryView(name: 'README.md', path: '/repo/README.md', kind: 'file'),
        FsEntryView(
          name: 'search.dart',
          path: '/repo/search.dart',
          kind: 'file',
        ),
      ];
      expect(filterFsEntriesForMention(entries, ''), entries);
      expect(filterFsEntriesForMention(entries, 's').map((e) => e.name), [
        'src',
        'search.dart',
      ]);
      expect(filterFsEntriesForMention(entries, 'README').map((e) => e.name), [
        'README.md',
      ]);
      // Falls back to substring matching when nothing prefixes.
      expect(filterFsEntriesForMention(entries, 'read').map((e) => e.name), [
        'README.md',
      ]);

      final browse = buildComposerMentionCandidates(
        query: 'file:/repo/s',
        projects: sampleProjects,
        roles: sampleRoles,
        files: const [],
        fsEntries: const [
          FsEntryView(name: 'src', path: '/repo/src', kind: 'dir'),
          FsEntryView(
            name: 'search.dart',
            path: '/repo/search.dart',
            kind: 'file',
          ),
        ],
      );
      expect(browse.take(2).map((c) => c.kind), [
        ComposerMentionKind.fsEntry,
        ComposerMentionKind.fsEntry,
      ]);
      // Directories produce no token (composer rewrites the query to descend);
      // files insert an @file token with the absolute path.
      expect(browse.first.tokenToInsert(allProjects: sampleProjects), '');
      expect(
        browse[1].tokenToInsert(allProjects: sampleProjects),
        '@file:/repo/search.dart',
      );
    });

    test('active @file mention stays open inside quoted spaced paths', () {
      const text = 'see @file:"/tmp/my dir/" end';
      final caret = text.indexOf(' end');
      final mention = findActiveProjectMention(text, caret);
      expect(mention, isNotNull);
      expect(mention!.query, 'file:"/tmp/my dir/"');
      expect(mention.start, text.indexOf('@'));
      // Unquoted spaced path still terminates the mention at the space.
      const plain = 'see @file:/tmp/my dir/ end';
      expect(findActiveProjectMention(plain, plain.indexOf(' end')), isNull);
    });
  });

  group(
    'fileMentionLine (project-relative conversion for file quotes/mentions)',
    () {
      const projects = [
        ProjectView(name: 'api', kind: 'local', path: '/proj'),
        ProjectView(name: 'nested', kind: 'local', path: '/proj/sub'),
        ProjectView(name: 'remote', kind: 'git', path: '/git-proj'),
      ];

      test(
        'file inside the project becomes a project-scoped relative mention',
        () {
          expect(
            fileMentionLine(
              '/proj/src/hub.ts',
              projectName: 'api',
              projects: projects,
            ),
            '@api @file:src/hub.ts',
          );
        },
      );

      test('the project root itself is mentioned as `.`', () {
        expect(
          fileMentionLine('/proj', projectName: 'api', projects: projects),
          '@api @file:.',
        );
      });

      test('includeProject false drops the project token but keeps the relative path', () {
        expect(
          fileMentionLine(
            '/proj/src/hub.ts',
            projectName: 'api',
            includeProject: false,
            projects: projects,
          ),
          '@file:src/hub.ts',
        );
      });

      test('file outside the named project falls back to the absolute path without a project token', () {
        expect(
          fileMentionLine(
            '/elsewhere/x.ts',
            projectName: 'api',
            projects: projects,
          ),
          '@file:/elsewhere/x.ts',
        );
      });

      test('no project name means the absolute path and no project token', () {
        expect(
          fileMentionLine('/Users/alice/notes.md', projects: projects),
          '@file:/Users/alice/notes.md',
        );
      });

      test('a path merely sharing the project-prefix string is not inside the project', () {
        // `/project/x` starts with the characters of `/proj` but not `/proj/`,
        // so it must not become the relative path `ect/x`.
        expect(
          fileMentionLine(
            '/project/x.ts',
            projectName: 'api',
            projects: projects,
          ),
          '@file:/project/x.ts',
        );
      });

      test('non-local (git) projects never anchor relative paths', () {
        expect(
          fileMentionLine(
            '/git-proj/a.ts',
            projectName: 'remote',
            projects: projects,
          ),
          '@file:/git-proj/a.ts',
        );
      });

      test('relative paths with whitespace are quoted inside the token', () {
        expect(
          fileMentionLine(
            '/proj/my notes/spec.md',
            projectName: 'api',
            projects: projects,
          ),
          '@api @file:"my notes/spec.md"',
        );
      });

      test('empty path produces no token at all', () {
        expect(fileMentionLine('  ', projects: projects), isEmpty);
      });
    },
  );

  group('Center stage scroll coordinator & composer controller', () {
    const sampleTicket = TicketSummary(
      id: 'T-101',
      shortName: 't-101',
      title: 'Sample ticket',
      phase: TicketPhase.working,
    );

    test('ChatScrollCoordinator helpers track slot ids, ticket load, and content changes', () {
      expect(
        WorkbenchScrollAdapter.chatScrollSlotIdFor(
          const ShellLayoutState(section: NavSection.work),
          const TicketDetailState(openTicketId: 'T-101', ticket: sampleTicket),
        ),
        isNull,
      );
      expect(
        WorkbenchScrollAdapter.chatScrollSlotIdFor(
          const ShellLayoutState(section: NavSection.workbench),
          const TicketDetailState(),
        ),
        'shell.scroll.router',
      );
      expect(
        WorkbenchScrollAdapter.chatScrollSlotIdFor(
          const ShellLayoutState(section: NavSection.workbench),
          const TicketDetailState(openTicketId: 'T-101', ticket: sampleTicket),
        ),
        'shell.scroll.router',
      );

      const baseDetail = TicketDetailState(
        openTicketId: 'T-101',
        ticket: sampleTicket,
      );
      expect(
        WorkbenchScrollAdapter.ticketDataLoaded(baseDetail, baseDetail),
        isFalse,
      );
      final loadedDetail = baseDetail.copyWith(
        inputs: const [
          TicketInput(
            id: 'in-1',
            author: 'alice',
            source: 'gui',
            text: 'hi',
            at: 1,
          ),
        ],
      );
      expect(
        WorkbenchScrollAdapter.ticketDataLoaded(baseDetail, loadedDetail),
        isTrue,
      );

      const emptySession = MainSessionState();
      const emptyBoard = TicketBoardState();
      expect(
        WorkbenchScrollAdapter.chatContentChanged(
          prevDetail: const TicketDetailState(),
          nextDetail: const TicketDetailState(),
          prevSession: emptySession,
          nextSession: emptySession.copyWith(
            routerHistory: const [
              RouterChatEntry(
                requestId: 'r-1',
                text: 'ask',
                disposition: 'queued',
              ),
            ],
          ),
          prevBoard: emptyBoard,
          nextBoard: emptyBoard,
        ),
        isTrue,
      );
      expect(
        WorkbenchScrollAdapter.chatContentChanged(
          prevDetail: const TicketDetailState(),
          nextDetail: const TicketDetailState(),
          prevSession: emptySession,
          nextSession: emptySession,
          prevBoard: emptyBoard,
          nextBoard: emptyBoard.copyWith(
            activities: const {
              'T-101': [
                TicketActivity(
                  id: 1,
                  assignmentId: 'A-1',
                  kind: 'text',
                  text: 'step',
                  at: 10,
                ),
              ],
            },
          ),
        ),
        isTrue,
      );
      expect(
        WorkbenchScrollAdapter.chatContentChanged(
          prevDetail: baseDetail,
          nextDetail: loadedDetail,
          prevSession: emptySession,
          nextSession: emptySession,
          prevBoard: emptyBoard,
          nextBoard: emptyBoard,
        ),
        isFalse,
      );

      // Prepending older conversation items must NOT count as new bottom content.
      final tailSession = emptySession.copyWith(
        conversationCursor: 20,
        conversationItems: const [
          ConversationItemView(
            id: 20,
            speaker: 'router',
            author: 'router',
            text: 'latest',
            at: 2000,
          ),
        ],
      );
      final prependedOlderSession = tailSession.copyWith(
        conversationItems: [
          const ConversationItemView(
            id: 10,
            speaker: 'person',
            author: 'alice',
            text: 'older',
            at: 1000,
          ),
          ...tailSession.conversationItems,
        ],
      );
      expect(
        WorkbenchScrollAdapter.chatContentChanged(
          prevDetail: const TicketDetailState(),
          nextDetail: const TicketDetailState(),
          prevSession: tailSession,
          nextSession: prependedOlderSession,
          prevBoard: emptyBoard,
          nextBoard: emptyBoard,
        ),
        isFalse,
      );
      final appendedNewerSession = prependedOlderSession.copyWith(
        conversationCursor: 21,
        conversationItems: [
          ...prependedOlderSession.conversationItems,
          const ConversationItemView(
            id: 21,
            speaker: 'person',
            author: 'alice',
            text: 'newest',
            at: 2100,
          ),
        ],
      );
      expect(
        WorkbenchScrollAdapter.chatContentChanged(
          prevDetail: const TicketDetailState(),
          nextDetail: const TicketDetailState(),
          prevSession: prependedOlderSession,
          nextSession: appendedNewerSession,
          prevBoard: emptyBoard,
          nextBoard: emptyBoard,
        ),
        isTrue,
      );
    });

    test('computeVirtualScrollbarGeometry keeps thumb offset and extent invariant when older batches prepend', () {
      final beforePrepend = computeVirtualScrollbarGeometry(
        minScrollExtent: 0.0,
        maxScrollExtent: 2000.0,
        pixels: 50.0,
        viewportDimension: 500.0,
        remainingOlderCount: 40,
        estimatedItemExtent: 100.0,
      );
      expect(beforePrepend.scrollable, isTrue);
      expect(beforePrepend.virtualMaxExtent, 6000.0);

      // In reverse: true coordinates, loading 20 older items (100px each)
      // extends maxScrollExtent upward by 2000px while remainingOlderCount
      // decreases from 40 to 20 and pixels stays at 50.
      final afterPrepend = computeVirtualScrollbarGeometry(
        minScrollExtent: 0.0,
        maxScrollExtent: 4000.0,
        pixels: 50.0,
        viewportDimension: 500.0,
        remainingOlderCount: 20,
        estimatedItemExtent: 100.0,
      );
      expect(afterPrepend.virtualMaxExtent, 6000.0);
      expect(
        afterPrepend.thumbFractionOffset,
        closeTo(beforePrepend.thumbFractionOffset, 1e-9),
      );
      expect(
        afterPrepend.thumbExtentFraction,
        closeTo(beforePrepend.thumbExtentFraction, 1e-9),
      );
    });

    test('ConversationScrollPhysics disables carriedMomentum and caps desktop fling velocity', () {
      final macPhysics = conversationScrollPhysicsFor(TargetPlatform.macOS);
      expect(macPhysics, isA<ConversationScrollPhysics>());
      expect(macPhysics.carriedMomentum(5000.0), 0.0);
      expect(macPhysics.carriedMomentum(-8000.0), 0.0);
      expect(
        macPhysics.maxFlingVelocity,
        ChatScrollConstants.desktopMaxFlingVelocity,
      );

      final linuxPhysics = conversationScrollPhysicsFor(TargetPlatform.linux);
      expect(linuxPhysics, isA<ClampingScrollPhysics>());
    });

    testWidgets(
      'PersistentScrollController never absorbs oldPosition across slots and silently clamps out-of-range restored pixels on macOS',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        try {
          final bucket = PageStorageBucket();
          final slotA = PersistentScrollController(
            storageId: 'slot.A',
            reverseAnchored: true,
            defaultPinnedToBottom: true,
          );
          final slotB = PersistentScrollController(
            storageId: 'slot.B',
            reverseAnchored: true,
            defaultPinnedToBottom: true,
          );
          addTearDown(() {
            slotA.dispose();
            slotB.dispose();
          });

          Widget buildScrollable(
            PersistentScrollController controller,
            int itemCount,
          ) {
            return MaterialApp(
              home: PageStorage(
                bucket: bucket,
                child: Scaffold(
                  body: SizedBox(
                    height: 300,
                    child: ListView.builder(
                      key: ValueKey<Object>(controller.storageId),
                      controller: controller,
                      reverse: true,
                      physics: conversationScrollPhysicsFor(
                        TargetPlatform.macOS,
                      ),
                      itemCount: itemCount,
                      itemBuilder: (_, i) =>
                          SizedBox(height: 80, child: Text('Item $i')),
                    ),
                  ),
                ),
              ),
            );
          }

          // Scroll slot A up to offset 600 (mid-list, not pinned to bottom).
          await tester.pumpWidget(buildScrollable(slotA, 20));
          await tester.pumpAndSettle();
          slotA.jumpTo(600.0);
          await tester.pumpAndSettle();
          expect(slotA.bookmark.pixels, closeTo(600.0, 1.0));
          expect(slotA.isPinnedToBottom, isFalse);

          // Switch the same Scrollable to slot B: slot B must NOT absorb slot A's 600px offset.
          await tester.pumpWidget(buildScrollable(slotB, 20));
          await tester.pumpAndSettle();
          expect(slotB.position.pixels, closeTo(0.0, 1.0));
          expect(slotB.isPinnedToBottom, isTrue);

          // Re-mount slot A with fewer items (maxScrollExtent ~ 100 < saved 600):
          // first-frame silent clamp must keep pixels in range with zero bounce.
          await tester.pumpWidget(buildScrollable(slotA, 5));
          await tester.pump();
          expect(slotA.position.outOfRange, isFalse);
          expect(
            slotA.position.pixels,
            lessThanOrEqualTo(slotA.position.maxScrollExtent + 0.01),
          );
          await tester.pumpAndSettle();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'PersistentScrollController isolates cross-slot and post-unmount animations while preserving same-controller in-flight _updatePosition',
      (tester) async {
        final bucket = PageStorageBucket();
        var slotACreateCount = 0;
        final slotA = _CountingPersistentScrollController(
          storageId: 'slot.inflight.A',
          reverseAnchored: true,
          defaultPinnedToBottom: true,
          onCreatePosition: () => slotACreateCount++,
        );
        final slotB = PersistentScrollController(
          storageId: 'slot.inflight.B',
          reverseAnchored: true,
          defaultPinnedToBottom: true,
        );
        addTearDown(() {
          slotA.dispose();
          slotB.dispose();
        });

        Widget buildScrollable({
          required PersistentScrollController? controller,
          ScrollBehavior behavior = const MaterialScrollBehavior(),
        }) {
          return MaterialApp(
            scrollBehavior: behavior,
            home: PageStorage(
              bucket: bucket,
              child: Scaffold(
                body: controller == null
                    ? const SizedBox.shrink()
                    : SizedBox(
                        height: 300,
                        child: ListView.builder(
                          key: ValueKey<Object>(controller.storageId),
                          controller: controller,
                          reverse: true,
                          physics: const ClampingScrollPhysics(),
                          itemCount: 30,
                          itemBuilder: (_, i) =>
                              SizedBox(height: 80, child: Text('Row $i')),
                        ),
                      ),
              ),
            ),
          );
        }

        // 1. Same-controller in-flight _updatePosition preserves active animation.
        await tester.pumpWidget(buildScrollable(controller: slotA));
        await tester.pumpAndSettle();
        expect(slotACreateCount, 1);

        final animFuture = slotA.animateTo(
          600.0,
          duration: const Duration(milliseconds: 400),
          curve: Curves.linear,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(slotA.position.isScrollingNotifier.value, isTrue);
        expect(slotA.position.pixels, greaterThan(50.0));

        // Changing ScrollBehavior triggers ScrollableState.didChangeDependencies
        // -> _updatePosition (synchronous detach -> createScrollPosition).
        await tester.pumpWidget(
          buildScrollable(
            controller: slotA,
            behavior: const _AltScrollBehavior(),
          ),
        );
        expect(slotACreateCount, 2);
        await tester.pumpAndSettle();
        await animFuture;
        expect(slotA.position.pixels, closeTo(600.0, 1.0));

        // 2. Cross-slot isolation: even if a scrolling position from slotA is
        // passed as oldPosition to slotB.createScrollPosition, slotB passes
        // oldPosition: null and does not absorb slotA's offset or animation.
        slotA.animateTo(
          100.0,
          duration: const Duration(milliseconds: 400),
          curve: Curves.linear,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(slotA.position.isScrollingNotifier.value, isTrue);
        final slotAScrollingPos = slotA.position;

        final crossSlotPos = slotB.createScrollPosition(
          const ClampingScrollPhysics(),
          slotAScrollingPos.context,
          slotAScrollingPos,
        );
        addTearDown(crossSlotPos.dispose);
        expect(crossSlotPos.pixels, closeTo(0.0, 1.0));
        expect(crossSlotPos.isScrollingNotifier.value, isFalse);

        // Switching to keyed slotB also starts cleanly at 0.0 without scrolling.
        await tester.pumpWidget(buildScrollable(controller: slotB));
        await tester.pump();
        expect(slotB.position.pixels, closeTo(0.0, 1.0));
        expect(slotB.position.isScrollingNotifier.value, isFalse);
        await tester.pumpAndSettle();

        // 3. Post-unmount isolation: after unmounting while scrolling and
        // flushing microtasks, _lastDetachedPosition is cleared so neither
        // remounting nor a late createScrollPosition absorbs the old animation.
        await tester.pumpWidget(buildScrollable(controller: slotA));
        await tester.pumpAndSettle();
        slotA.animateTo(
          900.0,
          duration: const Duration(milliseconds: 400),
          curve: Curves.linear,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(slotA.position.isScrollingNotifier.value, isTrue);
        final detachedWhileScrolling = slotA.position;

        // Unmount the scrollable (simulating a tab switch) and flush microtasks.
        await tester.pumpWidget(buildScrollable(controller: null));
        await tester.pump();
        expect(slotA.hasClients, isFalse);

        // Remount slot A: must start cleanly at its recorded bookmark with no
        // carried-over scroll animation.
        await tester.pumpWidget(buildScrollable(controller: slotA));
        await tester.pump();
        expect(slotA.position, isNot(same(detachedWhileScrolling)));
        expect(slotA.position.isScrollingNotifier.value, isFalse);
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'LazyConversationList top-aligns short conversations and collapses scrollability',
      (tester) async {
        final controller = PersistentScrollController(
          storageId: 'short.slot',
          reverseAnchored: true,
          defaultPinnedToBottom: true,
        );
        ChatPaginationAnchor? anchor;
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: SizedBox(
                  height: 720,
                  child: LazyConversationList<int>(
                    listKey: const Key('test.shortList'),
                    slotId: 'short.slot',
                    scrollController: controller,
                    onUserScroll: (_) => false,
                    items: const [1],
                    sortKeyOf: (item) => item,
                    itemBuilder: (_, item, _) => SizedBox(
                      key: Key('short.item.$item'),
                      height: 60,
                      child: Text('Short item $item'),
                    ),
                    topHeader: const SizedBox(
                      key: Key('short.header'),
                      height: 40,
                      child: Text('Header'),
                    ),
                    hasMore: false,
                    loadingMore: false,
                    canTriggerLoadMore: () => false,
                    readAnchor: () => anchor,
                    writeAnchor: (next) => anchor = next,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final headerTop = tester
            .getTopLeft(find.byKey(const Key('short.header')))
            .dy;
        final itemTop = tester
            .getTopLeft(find.byKey(const Key('short.item.1')))
            .dy;
        expect(headerTop, lessThan(40.0));
        expect(itemTop, greaterThan(headerTop));
        expect(itemTop, lessThan(120.0));
        expect(
          controller.position.maxScrollExtent,
          closeTo(controller.position.minScrollExtent, 0.01),
        );
      },
    );

    test('WorkbenchComposerController manages reply target, prefill, and focus flags', () {
      final controller = WorkbenchComposerController();
      var notifications = 0;
      controller.addListener(() => notifications++);
      addTearDown(controller.dispose);

      const target = ComposerReplyTarget(
        conversationId: 2,
        ticketId: 'T-101',
        author: 'coder',
        preview: 'Done',
        defaultFork: false,
        isFork: false,
      );
      controller.selectReplyTarget(target);
      expect(notifications, 1);
      expect(controller.replyTarget?.ticketId, 'T-101');
      expect(controller.consumeFocusRequest(), isTrue);
      expect(controller.consumeFocusRequest(), isFalse);

      controller.toggleReplyMode();
      expect(notifications, 2);
      expect(controller.replyTarget?.isFork, isTrue);

      controller.clearReplyTarget(notify: false);
      expect(notifications, 2);
      expect(controller.replyTarget, isNull);

      controller.selectReplyTarget(target);
      expect(notifications, 3);
      controller.clearReplyTarget();
      expect(notifications, 4);
      expect(controller.replyTarget, isNull);

      controller.prefillAndFocus('@backend ');
      expect(notifications, 5);
      expect(controller.textController.text, '@backend ');
      expect(
        controller.textController.selection.baseOffset,
        '@backend '.length,
      );
      expect(controller.consumePrefillReset(), isTrue);
      expect(controller.consumePrefillReset(), isFalse);
      expect(controller.consumeFocusRequest(), isTrue);
      expect(controller.consumeFocusRequest(), isFalse);
    });
  });

  group('buildRouterTimelinePlan', () {
    test('marks a router-history turn plan card superseded when a newer card for the same plan exists', () {
      const tickets = [
        TicketSummary(
          id: 'T-plan-1',
          shortName: 't-plan-1',
          title: 'Planning ticket',
          role: 'coder',
          phase: TicketPhase.idle,
        ),
      ];
      const history = [
        RouterChatEntry(
          requestId: 'req-plan',
          text: 'Draft the plan',
          disposition: 'accepted',
          ticketId: 'T-plan-1',
          at: 1000,
        ),
      ];
      const conversation = [
        ConversationItemView(
          id: 1,
          speaker: 'person',
          author: 'alice',
          text: 'Draft the plan',
          ticketId: 'T-plan-1',
          at: 1000,
        ),
        ConversationItemView(
          id: 2,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-plan-1',
          status: 'ready',
          text: 'Plan submitted.',
          at: 2000,
          planCard: PlanCardMeta(
            planId: 21,
            slug: 'tracking-issues',
            title: 'Tracking Issues Plan',
            status: PlanStatus.pendingReview,
          ),
        ),
        ConversationItemView(
          id: 3,
          speaker: 'router',
          author: 'router',
          text: '计划已完成，等待验收。',
          at: 3000,
          planNotice: PlanNoticeMeta(
            planId: 21,
            slug: 'tracking-issues',
            title: 'Tracking Issues Plan',
            status: PlanStatus.pendingAcceptance,
            noticeKind: 'pending_acceptance',
            summary: '全部 2/2 个任务已执行完毕，等待验收。',
          ),
        ),
      ];

      final plan = buildRouterTimelinePlan(
        tickets: tickets,
        routerHistory: history,
        conversationItems: conversation,
        activitiesByTicket: const {},
      );

      // The role item is claimed by the router-history turn, so its plan card
      // renders inside RouterHistoryCard; the notice is the newest card.
      final historyEntry = plan.entries
          .whereType<RouterHistoryTimelineEntry>()
          .single;
      expect(historyEntry.turnRoleItems.map((r) => r.id), [2]);
      expect(historyEntry.isSupersededPlanCard, isTrue);
      final noticeEntry = plan.entries
          .whereType<ConversationTimelineEntry>()
          .firstWhere((e) => e.item.id == 3);
      expect(noticeEntry.isSupersededPlanCard, isFalse);
    });

    test('defaults latest turn of ended ticket to reopen (defaultFork=false), earlier superseded turn to fork, and excludes ended cards from activeHistory', () {
      const tickets = [
        TicketSummary(
          id: 'T-1',
          shortName: 't-1',
          title: 'Ended multi-turn',
          role: 'coder',
          phase: TicketPhase.ended,
          endedReason: 'satisfied',
        ),
      ];
      const history = [
        RouterChatEntry(
          requestId: 'req-1',
          text: 'Initial ask',
          disposition: 'accepted',
          ticketId: 'T-1',
          replyPreview: 'Turn 1 answer',
          at: 1000,
        ),
      ];
      const conversation = [
        ConversationItemView(
          id: 1,
          speaker: 'person',
          author: 'alice',
          text: 'Initial ask',
          at: 1000,
        ),
        ConversationItemView(
          id: 2,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-1',
          status: 'ready',
          text: 'Turn 1 answer',
          at: 2000,
        ),
        ConversationItemView(
          id: 3,
          speaker: 'person',
          author: 'alice',
          text: 'Follow up question',
          ticketId: 'T-1',
          at: 3000,
        ),
        ConversationItemView(
          id: 4,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-1',
          status: 'ready',
          text: 'Turn 2 final answer',
          at: 4000,
        ),
      ];

      final plan = buildRouterTimelinePlan(
        tickets: tickets,
        routerHistory: history,
        conversationItems: conversation,
        activitiesByTicket: const {},
      );

      expect(plan.activeHistory, isEmpty);
      final convEntries = plan.entries
          .whereType<ConversationTimelineEntry>()
          .toList();
      expect(convEntries.map((e) => e.item.id), [1, 2, 3, 4]);
      final turn1Role = convEntries.firstWhere((e) => e.item.id == 2);
      final turn2Role = convEntries.firstWhere((e) => e.item.id == 4);
      expect(turn1Role.defaultFork, isTrue);
      expect(turn1Role.showCloseButton, isFalse);
      expect(turn1Role.showArchiveButton, isFalse);
      expect(turn2Role.defaultFork, isFalse);
      expect(turn2Role.showCloseButton, isFalse);
      expect(turn2Role.showArchiveButton, isTrue);
    });

    test('excludes archived cards from activeHistory, hides close/archive buttons, and still defaults latest turn to reopen', () {
      const tickets = [
        TicketSummary(
          id: 'T-ARC',
          shortName: 't-arc',
          title: 'Archived multi-turn',
          role: 'coder',
          phase: TicketPhase.archived,
          endedReason: 'satisfied',
          archivedBy: 'alice',
          archivedAt: 5000,
          archivedReason: 'satisfied',
        ),
      ];
      const history = [
        RouterChatEntry(
          requestId: 'req-arc',
          text: 'Initial ask',
          disposition: 'accepted',
          ticketId: 'T-ARC',
          replyPreview: 'Turn 1 answer',
          at: 1000,
        ),
      ];
      const conversation = [
        ConversationItemView(
          id: 1,
          speaker: 'person',
          author: 'alice',
          text: 'Initial ask',
          at: 1000,
        ),
        ConversationItemView(
          id: 2,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-ARC',
          status: 'ready',
          text: 'Turn 1 answer',
          at: 2000,
        ),
        ConversationItemView(
          id: 3,
          speaker: 'person',
          author: 'alice',
          text: 'Follow up question',
          ticketId: 'T-ARC',
          at: 3000,
        ),
        ConversationItemView(
          id: 4,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-ARC',
          status: 'ready',
          text: 'Turn 2 final answer',
          at: 4000,
        ),
      ];

      final plan = buildRouterTimelinePlan(
        tickets: tickets,
        routerHistory: history,
        conversationItems: conversation,
        activitiesByTicket: const {},
      );

      expect(plan.activeHistory, isEmpty);
      final convEntries = plan.entries
          .whereType<ConversationTimelineEntry>()
          .toList();
      final turn1Role = convEntries.firstWhere((e) => e.item.id == 2);
      final turn2Role = convEntries.firstWhere((e) => e.item.id == 4);
      expect(turn1Role.defaultFork, isTrue);
      expect(turn2Role.defaultFork, isFalse);
      expect(turn2Role.showCloseButton, isFalse);
      expect(turn2Role.showArchiveButton, isFalse);
    });

    test('adopts untagged follow-up person turns and anchors close button only on the latest visible message of the ticket', () {
      const tickets = [
        TicketSummary(
          id: 'T-201',
          shortName: 't-201',
          title: 'Model comparison',
          role: 'coder',
          phase: TicketPhase.personReview,
        ),
      ];
      const history = [
        RouterChatEntry(
          requestId: 'req-201',
          text: 'Compare GPT-6.2',
          disposition: 'accepted',
          ticketId: 'T-201',
          replyPreview: 'GPT-6.2 overview summary.',
          at: 1000,
        ),
      ];
      const conversation = [
        ConversationItemView(
          id: 1,
          speaker: 'person',
          author: 'alice',
          text: 'Compare GPT-6.2',
          ticketId: 'T-201',
          at: 1000,
        ),
        ConversationItemView(
          id: 2,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-201',
          status: 'ready',
          text: 'GPT-6.2 overview summary.',
          at: 2000,
        ),
        // Untagged person follow-up (ticketId null) quoting #2.
        ConversationItemView(
          id: 3,
          speaker: 'person',
          author: 'alice',
          text: 'Also compare Gemini 4',
          at: 3000,
          replyToId: 2,
        ),
        ConversationItemView(
          id: 4,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-201',
          status: 'ready',
          text: 'Gemini 4 benchmark comparison ready.',
          at: 3500,
        ),
      ];

      final plan = buildRouterTimelinePlan(
        tickets: tickets,
        routerHistory: history,
        conversationItems: conversation,
        activitiesByTicket: const {},
      );

      final hist = plan.entries.whereType<RouterHistoryTimelineEntry>().single;
      expect(hist.isLatestTaskTurn, isFalse);
      expect(hist.supersededByLaterTurn, isTrue);

      final convEntries = plan.entries
          .whereType<ConversationTimelineEntry>()
          .toList();
      // #1 and #2 are folded into Turn 1's history card; #3 and #4 stay visible.
      expect(convEntries.map((e) => e.item.id), [3, 4]);
      final turn2Person = convEntries.firstWhere((e) => e.item.id == 3);
      final turn2Role = convEntries.firstWhere((e) => e.item.id == 4);
      expect(turn2Person.bubbleTicketId, 'T-201');
      expect(turn2Person.showCloseButton, isFalse);
      expect(turn2Role.showCloseButton, isTrue);
    });

    test('a turn keeps only what ran from the question to the reply', () {
      const all = [
        TicketActivity(
          id: 1,
          assignmentId: 'A-1',
          kind: 'tool',
          text: 'Read',
          at: 900,
        ),
        TicketActivity(
          id: 2,
          assignmentId: 'A-1',
          kind: 'tool',
          text: 'Grep',
          at: 1000,
        ),
        TicketActivity(
          id: 3,
          assignmentId: 'A-1',
          kind: 'text',
          text: 'Working on it',
          at: 1500,
        ),
        TicketActivity(
          id: 4,
          assignmentId: 'A-2',
          kind: 'tool',
          text: 'Bash',
          at: 2500,
        ),
      ];

      // The turn starts at the question and ends at the reply: the step written
      // before the ask belongs to an earlier turn, the one after the reply to a
      // later one — neither is this turn's work.
      expect(
        activitiesForTurn(
          all,
          turnStartAt: 1000,
          replyAt: 2000,
        ).map((a) => a.id),
        [2, 3],
      );
      // A turn still running has no reply yet: it keeps everything since the ask.
      expect(
        activitiesForTurn(
          all,
          turnStartAt: 1000,
          replyAt: null,
        ).map((a) => a.id),
        [2, 3, 4],
      );
    });

    test('suppresses duplicate router echoes, attaches live working card to unanswered Turn 2, and slices activities per turn', () {
      const tickets = [
        TicketSummary(
          id: 'T-201',
          shortName: 't-201',
          title: 'Model comparison',
          role: 'coder',
          phase: TicketPhase.working,
        ),
      ];
      const history = [
        RouterChatEntry(
          requestId: 'req-201',
          text: 'Compare GPT-6.2',
          disposition: 'accepted',
          ticketId: 'T-201',
          replyPreview: 'GPT-6.2 overview summary.',
          at: 1000,
        ),
      ];
      const conversation = [
        ConversationItemView(
          id: 1,
          speaker: 'person',
          author: 'alice',
          text: 'Compare GPT-6.2',
          ticketId: 'T-201',
          at: 1000,
        ),
        ConversationItemView(
          id: 2,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-201',
          status: 'ready',
          text: 'GPT-6.2 overview summary.',
          at: 2000,
        ),
        // Duplicate router echo matching ticketId should be suppressed.
        ConversationItemView(
          id: 20,
          speaker: 'router',
          author: 'router',
          ticketId: 'T-201',
          text: '已交付结果',
          at: 2100,
        ),
        ConversationItemView(
          id: 3,
          speaker: 'person',
          author: 'alice',
          text: 'Also compare Gemini 4',
          ticketId: 'T-201',
          at: 3000,
          replyToId: 2,
        ),
      ];
      const activities = {
        'T-201': [
          TicketActivity(
            id: 1,
            assignmentId: 'A-1',
            kind: 'tool',
            text: 'Read',
            at: 1500,
          ),
          TicketActivity(
            id: 2,
            assignmentId: 'A-2',
            kind: 'text',
            text: 'Checking Gemini 4 benchmarks',
            at: 3100,
          ),
        ],
      };

      final plan = buildRouterTimelinePlan(
        tickets: tickets,
        routerHistory: history,
        conversationItems: conversation,
        activitiesByTicket: activities,
      );

      final hist = plan.entries.whereType<RouterHistoryTimelineEntry>().single;
      expect(hist.activities.map((a) => a.id), [1]);

      final convEntries = plan.entries
          .whereType<ConversationTimelineEntry>()
          .toList();
      expect(convEntries.map((e) => e.item.id), [3]);
      final turn2Person = convEntries.single;
      expect(turn2Person.showWorkingReplyCard, isTrue);
      expect(turn2Person.workingCardActivities.map((a) => a.id), [2]);
    });

    test('a role bubble folds only the steps between its turn ask and its own reply', () {
      const tickets = [
        TicketSummary(
          id: 'T-301',
          shortName: 't-301',
          title: 'Range check',
          role: 'coder',
          phase: TicketPhase.personReview,
        ),
      ];
      const conversation = [
        ConversationItemView(
          id: 1,
          speaker: 'person',
          author: 'alice',
          text: 'Ask one',
          ticketId: 'T-301',
          at: 1000,
        ),
        ConversationItemView(
          id: 2,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-301',
          text: 'Reply one',
          at: 2000,
        ),
        ConversationItemView(
          id: 3,
          speaker: 'person',
          author: 'alice',
          text: 'Ask two',
          ticketId: 'T-301',
          at: 3000,
          replyToId: 2,
        ),
        ConversationItemView(
          id: 4,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-301',
          text: 'Reply two',
          at: 4000,
        ),
      ];
      const activities = {
        'T-301': [
          // Before the first ask: must never reach a card.
          TicketActivity(
            id: 1,
            assignmentId: 'A-0',
            kind: 'tool',
            text: 'Read',
            at: 500,
          ),
          TicketActivity(
            id: 2,
            assignmentId: 'A-1',
            kind: 'tool',
            text: 'Grep',
            at: 1500,
          ),
          TicketActivity(
            id: 3,
            assignmentId: 'A-2',
            kind: 'tool',
            text: 'Bash',
            at: 3500,
          ),
          // The session kept working after replying: not this turn's step.
          TicketActivity(
            id: 4,
            assignmentId: 'A-2',
            kind: 'tool',
            text: 'Write',
            at: 4500,
          ),
        ],
      };

      final plan = buildRouterTimelinePlan(
        tickets: tickets,
        routerHistory: const [],
        conversationItems: conversation,
        activitiesByTicket: activities,
      );
      final byId = {
        for (final e in plan.entries.whereType<ConversationTimelineEntry>())
          e.item.id: e,
      };
      expect(byId[2]!.roleTurnActivities.map((a) => a.id), [2]);
      expect(byId[4]!.roleTurnActivities.map((a) => a.id), [3]);
    });

    test('a role reply quotes the person message the hub says it answers, never a guessed one', () {
      const tickets = [
        TicketSummary(
          id: 'T-a',
          shortName: 't-a',
          title: 'Ticket A',
          role: 'coder',
          phase: TicketPhase.working,
        ),
        TicketSummary(
          id: 'T-b',
          shortName: 't-b',
          title: 'Ticket B',
          role: 'coder',
          phase: TicketPhase.working,
        ),
      ];
      // Ticket B's ask lands between ticket A's ask and A's reply: scanning backwards for the
      // nearest person message would quote B for A's reply.
      const conversation = [
        ConversationItemView(
          id: 1,
          speaker: 'person',
          author: 'alice',
          text: 'ask for ticket A',
          ticketId: 'T-a',
          at: 1000,
        ),
        ConversationItemView(
          id: 2,
          speaker: 'person',
          author: 'alice',
          text: 'ask for ticket B',
          ticketId: 'T-b',
          at: 2000,
        ),
        ConversationItemView(
          id: 3,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-a',
          text: 'reply for ticket A',
          at: 3000,
          originMeta: ConversationOriginMeta(
            sourceKind: 'role',
            ticketId: 'T-a',
            role: 'coder',
            answersTo: ConversationReplyRef(
              id: 1,
              author: 'alice',
              preview: 'ask for ticket A',
            ),
          ),
        ),
      ];

      final plan = buildRouterTimelinePlan(
        tickets: tickets,
        routerHistory: const [],
        conversationItems: conversation,
        activitiesByTicket: const {},
      );
      final reply = plan.entries
          .whereType<ConversationTimelineEntry>()
          .map((e) => e.item)
          .firstWhere((i) => i.id == 3);
      final quote = plan.entries
          .whereType<ConversationTimelineEntry>()
          .firstWhere((e) => e.item.id == 3)
          .quote;

      expect(quote, isNotNull);
      expect(quote!.author, 'alice');
      expect(quote.preview, 'ask for ticket A');
      expect(quote.jumpTargetId, 'conv:1');
      expect(reply.originMeta?.answersTo?.id, 1);
    });

    test('a role reply with no hub-recorded answer shows no quote', () {
      const tickets = [
        TicketSummary(
          id: 'T-a',
          shortName: 't-a',
          title: 'Ticket A',
          role: 'coder',
          phase: TicketPhase.working,
        ),
      ];
      const conversation = [
        ConversationItemView(
          id: 1,
          speaker: 'person',
          author: 'alice',
          text: 'ask for ticket A',
          ticketId: 'T-a',
          at: 1000,
        ),
        ConversationItemView(
          id: 2,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-a',
          text: 'reply for ticket A',
          at: 2000,
        ),
      ];

      final plan = buildRouterTimelinePlan(
        tickets: tickets,
        routerHistory: const [],
        conversationItems: conversation,
        activitiesByTicket: const {},
      );
      final entry = plan.entries
          .whereType<ConversationTimelineEntry>()
          .firstWhere((e) => e.item.id == 2);
      expect(entry.quote, isNull);
    });
  });

  group('Stage cards & form helpers', () {
    test(
      'validateProjectForm validates names, kinds, duplicates, and git flags',
      () {
        expect(
          validateProjectForm(
            name: '   ',
            kind: 'local',
            path: '/tmp/demo',
            gitUrl: '',
            branch: '',
            existingProjectNames: const [],
          ),
          '请填写项目名称',
        );
        expect(
          validateProjectForm(
            name: 'my app',
            kind: 'local',
            path: '/tmp/demo',
            gitUrl: '',
            branch: '',
            existingProjectNames: const [],
          ),
          '项目名称不能包含空格或 @ 符号',
        );
        expect(
          validateProjectForm(
            name: 'my@app',
            kind: 'local',
            path: '/tmp/demo',
            gitUrl: '',
            branch: '',
            existingProjectNames: const [],
          ),
          '项目名称不能包含空格或 @ 符号',
        );
        expect(
          validateProjectForm(
            name: 'demo',
            kind: 'local',
            path: '/tmp/demo',
            gitUrl: '',
            branch: '',
            existingProjectNames: const ['demo'],
          ),
          '项目名称「demo」已存在',
        );
        expect(
          validateProjectForm(
            name: 'demo',
            kind: 'local',
            path: '/tmp/demo',
            gitUrl: '',
            branch: '',
            existingProjectNames: const ['demo'],
            editingOriginalName: 'demo',
          ),
          isNull,
        );
        expect(
          validateProjectForm(
            name: 'demo',
            kind: 'local',
            path: '  ',
            gitUrl: '',
            branch: '',
            existingProjectNames: const [],
          ),
          '请填写本地目录路径',
        );
        expect(
          validateProjectForm(
            name: 'demo',
            kind: 'git',
            path: '',
            gitUrl: '  ',
            branch: '',
            existingProjectNames: const [],
          ),
          '请填写 Git 仓库地址',
        );
        expect(
          validateProjectForm(
            name: 'demo',
            kind: 'git',
            path: '',
            gitUrl: '--upload-pack=evil',
            branch: '',
            existingProjectNames: const [],
          ),
          '仓库地址或分支名称不能以 - 开头',
        );
        expect(
          validateProjectForm(
            name: 'demo',
            kind: 'git',
            path: '',
            gitUrl: 'https://github.com/org/repo.git',
            branch: '-main',
            existingProjectNames: const [],
          ),
          '仓库地址或分支名称不能以 - 开头',
        );
        expect(
          validateProjectForm(
            name: 'demo-git',
            kind: 'git',
            path: '',
            gitUrl: 'https://github.com/org/repo.git',
            branch: 'main',
            existingProjectNames: const ['demo'],
          ),
          isNull,
        );
      },
    );

    test('roleCollaborationLabel and roleProviderLabel return localized labels with fallback', () {
      expect(roleCollaborationLabel('solo'), '独立完成');
      expect(roleCollaborationLabel('delegate'), '委派协同');
      expect(roleCollaborationLabel('review'), '完成后送审');
      expect(roleCollaborationLabel('custom-mode'), 'custom-mode');

      expect(roleProviderLabel('anthropic'), 'Anthropic（Claude）');
      expect(roleProviderLabel('openai'), 'OpenAI（GPT / Codex）');
      expect(roleProviderLabel('google'), 'Google（Gemini）');
      expect(roleProviderLabel('ollama'), 'Ollama（本地模型）');
      expect(roleProviderLabel('custom-provider'), 'custom-provider');
    });

    test('validateRoleForm allows empty workers in solo mode and requires workers in delegate/review', () {
      expect(
        validateRoleForm(
          name: 'coder',
          workers: const [],
          collaboration: 'solo',
          modelId: 'claude-opus-5-5',
          existingRoleNames: const [],
        ),
        isNull,
      );
      expect(
        validateRoleForm(
          name: 'coder',
          workers: const [],
          collaboration: 'delegate',
          modelId: 'claude-opus-5-5',
          existingRoleNames: const [],
        ),
        '请至少选择一个或填写一个执行器',
      );
      expect(
        validateRoleForm(
          name: 'coder',
          workers: const [],
          collaboration: 'review',
          modelId: 'claude-opus-5-5',
          existingRoleNames: const [],
        ),
        '请至少选择一个或填写一个执行器',
      );
    });

    testWidgets(
      'RoleCard shows direct solo execution label when workers list is empty',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: RoleCard(
                  role: const RoleView(
                    name: 'coder',
                    prompt: 'Direct solo work',
                    providerKind: 'approved_saas',
                    providerName: 'anthropic',
                    modelId: 'claude-opus-5-5',
                    workers: [],
                    collaboration: 'solo',
                  ),
                  isAdmin: false,
                  onEdit: () {},
                  onDelete: () {},
                ),
              ),
            ),
          ),
        );
        expect(find.textContaining('执行方式：角色独立执行'), findsOneWidget);
      },
    );

    test('ModelCatalogView parses local flag and localGatewayModelIds deduplicates local gateway models', () {
      final catalog = ModelCatalogView.fromJson({
        'providers': [
          {
            'id': 'local-gateway',
            'local': true,
            'models': [
              {
                'id': 'gpt-5.6-sol',
                'name': 'SWE-2.1',
                'contextWindow': 1048576,
              },
              {'id': 'claude-opus-5-5', 'name': 'Opus'},
            ],
          },
          {
            'id': 'ollama',
            'local': true,
            'models': [
              {'id': 'gpt-5.6-sol', 'name': 'dup'},
              {'id': 'qwen3:32b', 'name': 'Qwen3'},
            ],
          },
          {
            'id': 'anthropic',
            'local': false,
            'models': [
              {'id': 'claude-fable-5', 'name': 'Fable'},
            ],
          },
        ],
        'defaultModel': {'provider': 'local-gateway', 'modelId': 'gpt-5.6-sol'},
      });
      expect(catalog.providers[0].local, isTrue);
      expect(catalog.providers[2].local, isFalse);
      expect(catalog.providers[0].models[0].contextWindow, 1048576);
      expect(catalog.localGatewayModelIds(), [
        'gpt-5.6-sol',
        'claude-opus-5-5',
        'qwen3:32b',
      ]);
    });

    testWidgets(
      'ExecutorEditorCard includes local gateway models and flags unrecognized saved models',
      (tester) async {
        final gov = GovernanceState(
          modelCatalog: ModelCatalogView.fromJson({
            'providers': [
              {
                'id': 'local-gateway',
                'local': true,
                'models': [
                  {'id': 'gpt-5.6-sol', 'name': 'SWE-2.1 · Devin'},
                ],
              },
              {
                'id': 'anthropic',
                'local': false,
                'models': [
                  {'id': 'claude-fable-5', 'name': 'claude-fable-5'},
                ],
              },
            ],
          }),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: SingleChildScrollView(
                  child: ExecutorEditorCard(
                    gov: gov,
                    initialProfile: const FleetProfileView(
                      id: 'claude',
                      agent: 'claude_code',
                      providerKind: 'approved_saas',
                      providerName: 'anthropic',
                      model: 'custom/coder-2.1',
                      satisfies: ['coder.high'],
                    ),
                    onCancel: () {},
                    onSave: (_, _) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.executors.modelSelect')));
        await tester.pumpAndSettle();

        expect(find.text('gpt-5.6-sol'), findsOneWidget);
        expect(find.text('custom/coder-2.1（当前配置，不在目录中）'), findsWidgets);
      },
    );
  });

  group('TicketListTile', () {
    testWidgets(
      'center-aligns the status dot with the title row when archive action is present',
      (tester) async {
        const title = 'Investigate oncall-lead assistant regression';
        const ticket = TicketSummary(
          id: 'T-101',
          shortName: 'oncall-lead-review',
          title: title,
          project: 'oncall-lead',
          role: 'devops',
          phase: TicketPhase.ended,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 320,
                    child: TicketListTile(
                      ticket: ticket,
                      density: TicketTileDensity.compact,
                      selected: false,
                      onTap: () {},
                      onArchive: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final dotCenter = tester.getCenter(
          find.byKey(const Key('shell.ticketTile.dot.ended.T-101')),
        );
        final titleCenter = tester.getCenter(find.text(title));
        final archiveCenter = tester.getCenter(
          find.byKey(const Key('shell.ticketTile.archive.T-101')),
        );
        expect((dotCenter.dy - titleCenter.dy).abs(), lessThanOrEqualTo(0.51));
        expect(
          (archiveCenter.dy - titleCenter.dy).abs(),
          lessThanOrEqualTo(0.51),
        );
      },
    );

    testWidgets('echoes the owning plan and opens it instead of the ticket', (
      tester,
    ) async {
      const plan = PlanDetailView(
        id: 7,
        slug: 'opt-single-expose',
        title: '7196813018 埋点合并：只上报一条',
        status: PlanStatus.executing,
      );
      final transport = FakeTransport(
        initialTickets: const [
          TicketSummary(
            id: 'T-201',
            shortName: 't-201',
            title: 'Merge expose events',
            project: 'app',
            role: 'coder',
            phase: TicketPhase.working,
            planId: 7,
          ),
          TicketSummary(
            id: 'T-202',
            shortName: 't-202',
            title: 'Standalone fix',
            role: 'coder',
            phase: TicketPhase.working,
          ),
        ],
      )..currentPlans = const [plan];

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      addTearDown(conn.close);
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7777',
          token: 'tok-test',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);

      final plansBloc = PlansBloc(connection: conn);
      addTearDown(plansBloc.close);
      plansBloc.add(const PlansRequested());
      await plansBloc.stream.firstWhere((s) => s.plans.isNotEmpty);

      final layout = ShellLayoutCubit();
      addTearDown(layout.close);

      var ticketTaps = 0;
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: plansBloc),
            BlocProvider.value(value: layout),
          ],
          child: MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 320,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final ticket in transport.currentTickets)
                          TicketListTile(
                            ticket: ticket,
                            selected: false,
                            onTap: () => ticketTaps++,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.ticketTile.plan.T-201')),
        findsOneWidget,
      );
      expect(find.text(plan.title), findsOneWidget);
      expect(
        find.byKey(const Key('shell.ticketTile.plan.T-202')),
        findsNothing,
      );

      // The project sits in the top editorial header above the card title,
      // while the plan chip trails the avatar + role in the footer.
      final avatarCenter = tester.getCenter(
        find.byKey(const Key('shell.ticketTile.role.T-201')),
      );
      final projectCenter = tester.getCenter(find.textContaining('#app'));
      final titleCenter = tester.getCenter(find.text('Merge expose events'));
      final chipCenter = tester.getCenter(
        find.byKey(const Key('shell.ticketTile.plan.T-201')),
      );
      expect(projectCenter.dy, lessThan(titleCenter.dy));
      expect(titleCenter.dy, lessThan(avatarCenter.dy));
      expect(chipCenter.dx, greaterThan(avatarCenter.dx));

      // With room to spare the plan chip takes it — between its icon and its
      // 120px cap — and stays inside the card's horizontal bounds.
      final tileRect = tester.getRect(
        find.byKey(const Key('shell.ticketTile.T-201')),
      );
      final chipRect = tester.getRect(
        find.byKey(const Key('shell.ticketTile.plan.T-201')),
      );
      expect(chipRect.width, greaterThan(60));
      expect(chipRect.width, lessThanOrEqualTo(120));
      expect(tileRect.right - chipRect.right, lessThanOrEqualTo(15.0));

      await tester.tap(find.byKey(const Key('shell.ticketTile.plan.T-201')));
      await tester.pumpAndSettle();

      expect(layout.state.section, NavSection.work);
      expect(layout.state.boardViewMode, 'plans');
      expect(ticketTaps, 0, reason: 'the plan chip owns the tap');
    });

    testWidgets(
      'echoes the worker that actually ran and leaves the tap to the tile',
      (tester) async {
        const ran = TicketSummary(
          id: 'T-301',
          shortName: 't-301',
          title: 'Merge expose events',
          project: 'app',
          role: 'coder',
          phase: TicketPhase.working,
          worker: TicketWorker(profile: 'codex', agent: 'codex', kind: 'work'),
        );
        const notYet = TicketSummary(
          id: 'T-302',
          shortName: 't-302',
          title: 'Standalone fix',
          role: 'coder',
          phase: TicketPhase.workingQueued,
        );
        const longName = TicketSummary(
          id: 'T-303',
          shortName: 't-303',
          title: 'Review the rollout',
          project: 'a-project-scope-name-that-never-fits-the-pane',
          role: 'coder',
          phase: TicketPhase.personReview,
          worker: TicketWorker(profile: 'scout', agent: 'pi', kind: 'review'),
        );

        var ticketTaps = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 320,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TicketListTile(
                          ticket: ran,
                          selected: false,
                          onTap: () => ticketTaps++,
                        ),
                        TicketListTile(
                          ticket: notYet,
                          selected: false,
                          onTap: () {},
                        ),
                        TicketListTile(
                          ticket: longName,
                          selected: false,
                          onTap: () {},
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.ticketTile.worker.T-301')),
          findsOneWidget,
        );
        expect(find.text('codex'), findsOneWidget);
        final workTooltip = tester.widget<AppTooltip>(
          find.descendant(
            of: find.byKey(const Key('shell.ticketTile.worker.T-301')),
            matching: find.byType(AppTooltip),
          ),
        );
        expect(workTooltip.message, '执行 $executorLabel：codex（agent：codex）');
        final reviewTooltip = tester.widget<AppTooltip>(
          find.descendant(
            of: find.byKey(const Key('shell.ticketTile.worker.T-303')),
            matching: find.byType(AppTooltip),
          ),
        );
        expect(reviewTooltip.message, '审查 $executorLabel：scout（agent：pi）');
        expect(
          find.byKey(const Key('shell.ticketTile.worker.T-302')),
          findsNothing,
          reason: 'nothing has run on it yet',
        );

        // The worker trails the role + avatar in the footer, while the project
        // sits in the top editorial meta header.
        final avatarCenter = tester.getCenter(
          find.byKey(const Key('shell.ticketTile.role.T-301')),
        );
        final workerCenter = tester.getCenter(
          find.byKey(const Key('shell.ticketTile.worker.T-301')),
        );
        final projectCenter = tester.getCenter(find.textContaining('#app'));
        final titleCenter = tester.getCenter(find.text('Merge expose events'));
        expect(projectCenter.dy, lessThan(titleCenter.dy));
        expect(workerCenter.dx, greaterThan(avatarCenter.dx));

        // A project name too long for the pane gives way in the top row; both
        // the project line and worker chip stay inside the tile.
        final longTile = tester.getRect(
          find.byKey(const Key('shell.ticketTile.T-303')),
        );
        final longProjectRect = tester.getRect(
          find.textContaining('#${longName.project!}'),
        );
        final longChip = tester.getRect(
          find.byKey(const Key('shell.ticketTile.worker.T-303')),
        );
        expect(longProjectRect.right, lessThanOrEqualTo(longTile.right));
        expect(longChip.right, lessThanOrEqualTo(longTile.right));

        await tester.tap(
          find.byKey(const Key('shell.ticketTile.worker.T-301')),
        );
        await tester.pumpAndSettle();

        expect(ticketTaps, 1, reason: 'the worker chip is display-only');
      },
    );

    testWidgets(
      'TicketExecutionView echoes the worker that actually ran the ticket',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        addTearDown(() async {
          await detail.close();
          await board.close();
          await conn.close();
        });

        const ran = TicketSummary(
          id: 'T-8d2e0392',
          shortName: 't-8d2e0392',
          title: 'planner 只读重梳 continuation 根因方案',
          project: 'plan_orchestrator',
          role: 'PlanOrchestrator',
          phase: TicketPhase.working,
          worker: TicketWorker(profile: 'planner', agent: 'pi', kind: 'work'),
        );
        const queued = TicketSummary(
          id: 'T-queued',
          shortName: 't-queued',
          title: 'Nothing has run on it yet',
          role: 'PlanOrchestrator',
          phase: TicketPhase.workingQueued,
        );

        Widget buildExecutionHost(TicketSummary ticket) => MaterialApp(
          theme: ThemeData.light().copyWith(
            extensions: const [AppVisualTokens.light],
          ),
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: Scaffold(
              body: BlocProvider.value(
                value: detail,
                child: TicketExecutionView(
                  ticket: ticket,
                  detail: const TicketDetailState(),
                  gov: const GovernanceState(),
                ),
              ),
            ),
          ),
        );

        await tester.pumpWidget(buildExecutionHost(ran));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.execution.view.T-8d2e0392')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.execution.worker.T-8d2e0392')),
          findsOneWidget,
        );
        expect(find.text('planner'), findsOneWidget);

        await tester.pumpWidget(buildExecutionHost(queued));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.execution.worker.T-queued')),
          findsNothing,
          reason: 'nothing has run on it yet',
        );
      },
    );

    testWidgets(
      'names the role beside its avatar and lets the project give way',
      (tester) async {
        const bare = TicketSummary(
          id: 'T-401',
          shortName: 't-401',
          title: 'Design a worktree manager role',
          role: 'Developer',
          phase: TicketPhase.ended,
        );
        const fits = TicketSummary(
          id: 'T-402',
          shortName: 't-402',
          title: 'Merge expose events',
          project: 'app',
          role: 'Developer',
          phase: TicketPhase.ended,
          worker: TicketWorker(profile: 'codex', agent: 'pi', kind: 'work'),
        );
        const crowded = TicketSummary(
          id: 'T-403',
          shortName: 't-403',
          title: 'Review the rollout',
          project: 'a-project-scope-name-that-never-fits-the-pane',
          role: 'Developer',
          phase: TicketPhase.personReview,
          worker: TicketWorker(profile: 'codex', agent: 'pi', kind: 'work'),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 320,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final ticket in [bare, fits, crowded])
                          TicketListTile(
                            ticket: ticket,
                            selected: false,
                            onTap: () {},
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // A role with no project and no worker still says who owns it.
        final bareRole = find.descendant(
          of: find.byKey(const Key('shell.ticketTile.T-401')),
          matching: find.text('Developer'),
        );
        expect(bareRole, findsOneWidget);
        expect(
          tester.getCenter(bareRole).dx,
          greaterThan(
            tester
                .getCenter(find.byKey(const Key('shell.ticketTile.role.T-401')))
                .dx,
          ),
        );

        // The project renders with a `#project` tag in the editorial meta header;
        // a ticket without a project has none.
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.ticketTile.T-402')),
            matching: find.textContaining('#app'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.ticketTile.T-401')),
            matching: find.textContaining('#'),
          ),
          findsNothing,
        );

        // Short `#app` fits whole without truncation on the editorial meta row.
        final fitsLine = find.textContaining('#${fits.project!}');
        expect(fitsLine, findsOneWidget);
        expect(
          tester.renderObject<RenderParagraph>(fitsLine).didExceedMaxLines,
          isFalse,
        );

        // A project too long for the pane gives way cleanly in Row 1; the role
        // and worker stay cleanly inside the footer.
        final crowdedLine = find.textContaining('#${crowded.project!}');
        expect(crowdedLine, findsOneWidget);
        expect(
          tester.renderObject<RenderParagraph>(crowdedLine).didExceedMaxLines,
          isTrue,
        );
        final crowdedTile = tester.getRect(
          find.byKey(const Key('shell.ticketTile.T-403')),
        );
        expect(
          tester.getRect(crowdedLine).right,
          lessThanOrEqualTo(crowdedTile.right),
        );
        expect(
          tester
              .getRect(find.byKey(const Key('shell.ticketTile.worker.T-403')))
              .right,
          lessThanOrEqualTo(crowdedTile.right),
        );
      },
    );

    testWidgets(
      'lets the plan name give way first when the dock is at its narrowest',
      (tester) async {
        const plan = PlanDetailView(
          id: 9,
          slug: 'm6-roles',
          title: 'M6 角色协作与交叉审查里程碑',
          status: PlanStatus.executing,
        );
        const ticket = TicketSummary(
          id: 'T-501',
          shortName: 't-501',
          title: 'Fix cumulative token tracking',
          project: 'plan_orchestrator',
          role: 'PlanOrchestrator',
          phase: TicketPhase.personReview,
          planId: 9,
          worker: TicketWorker(
            profile: 'claude-code-reviewer',
            agent: 'claude',
            kind: 'review',
          ),
        );
        final transport = FakeTransport(initialTickets: const [ticket])
          ..currentPlans = const [plan];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        addTearDown(conn.close);
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7777',
            token: 'tok-test',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        final plansBloc = PlansBloc(connection: conn);
        addTearDown(plansBloc.close);
        plansBloc.add(const PlansRequested());
        await plansBloc.stream.firstWhere((s) => s.plans.isNotEmpty);
        final layout = ShellLayoutCubit();
        addTearDown(layout.close);

        var ticketTaps = 0;
        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: plansBloc),
              BlocProvider.value(value: layout),
            ],
            child: MaterialApp(
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: Scaffold(
                  body: Center(
                    child: SizedBox(
                      // The Right Dock at its narrowest (280px) minus the 8px
                      // side padding of its ticket list.
                      width: 264,
                      child: TicketListTile(
                        ticket: ticket,
                        selected: false,
                        onTap: () => ticketTaps++,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Nothing overflows: worker chip keeps its width, the plan chip shrinks
        // down cleanly while staying inside the narrow tile bounds.
        final tileRect = tester.getRect(
          find.byKey(const Key('shell.ticketTile.T-501')),
        );
        final workerRect = tester.getRect(
          find.byKey(const Key('shell.ticketTile.worker.T-501')),
        );
        final planRect = tester.getRect(
          find.byKey(const Key('shell.ticketTile.plan.T-501')),
        );
        expect(workerRect.right, lessThanOrEqualTo(planRect.left));
        expect(planRect.right, lessThanOrEqualTo(tileRect.right));
        expect(planRect.width, lessThan(60), reason: 'the plan chip shrank');
        expect(
          tester
              .renderObject<RenderParagraph>(find.text(plan.title))
              .didExceedMaxLines,
          isTrue,
        );
        // The yielding row is a custom container render object: verify it
        // forwards paint for the role text inside the footer.
        final tileOrigin = tileRect.topLeft;
        final roleOrigin =
            tester.getRect(find.text(ticket.role!)).topLeft - tileOrigin;
        expect(
          tester.renderObject(find.byKey(const Key('shell.ticketTile.T-501'))),
          paints..something(
            (method, args) => method == #drawParagraph && args[1] == roleOrigin,
          ),
        );

        await tester.tap(find.byKey(const Key('shell.ticketTile.plan.T-501')));
        await tester.pumpAndSettle();

        expect(layout.state.section, NavSection.work);
        expect(layout.state.boardViewMode, 'plans');
        expect(ticketTaps, 0, reason: 'the plan chip owns the tap');
      },
    );

    testWidgets(
      'keeps the plan chip flush right in the footer when the row has room to spare',
      (tester) async {
        const plan = PlanDetailView(
          id: 11,
          slug: 'm6',
          title: 'M6',
          status: PlanStatus.executing,
        );
        const ticket = TicketSummary(
          id: 'T-601',
          shortName: 't-601',
          title: 'Merge expose events',
          project: 'app',
          role: 'coder',
          phase: TicketPhase.working,
          planId: 11,
        );
        final transport = FakeTransport(initialTickets: const [ticket])
          ..currentPlans = const [plan];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        addTearDown(conn.close);
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7777',
            token: 'tok-test',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        final plansBloc = PlansBloc(connection: conn);
        addTearDown(plansBloc.close);
        plansBloc.add(const PlansRequested());
        await plansBloc.stream.firstWhere((s) => s.plans.isNotEmpty);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [BlocProvider.value(value: plansBloc)],
            child: MaterialApp(
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: Scaffold(
                  body: Center(
                    child: SizedBox(
                      width: 320,
                      child: TicketListTile(
                        ticket: ticket,
                        selected: false,
                        onTap: () {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // The short plan title leaves spare room; it goes before the chip, not
        // after it, so plan chips line up cleanly at the trailing edge.
        final tileRect = tester.getRect(
          find.byKey(const Key('shell.ticketTile.T-601')),
        );
        final chipRect = tester.getRect(
          find.byKey(const Key('shell.ticketTile.plan.T-601')),
        );
        expect(tileRect.right - chipRect.right, lessThanOrEqualTo(15.0));
      },
    );

    testWidgets(
      'renders live progress, event count, quote & snooze menu at narrow 264px width without overflow',
      (tester) async {
        const plan = PlanDetailView(
          id: 12,
          slug: 'loomr-ui',
          title: 'Loomr Editorial UI Overhaul Plan',
          status: PlanStatus.executing,
        );
        const ticket = TicketSummary(
          id: 'T-701',
          shortName: 't-701',
          title: 'Virtualized asset grid scrolling perf',
          project: 'very-long-workspace-repo-name',
          role: 'FrontendDeveloper',
          phase: TicketPhase.personReview,
          planId: 12,
          worker: TicketWorker(
            profile: 'claude-code-reviewer',
            agent: 'claude',
            kind: 'review',
          ),
        );
        final activities = const [
          TicketActivity(
            id: 1,
            assignmentId: 'a1',
            kind: 'tool',
            text: 'read_file grid.dart',
            at: 1700000001000,
          ),
          TicketActivity(
            id: 2,
            assignmentId: 'a1',
            kind: 'text',
            text: 'Only visible rows render now.',
            at: 1700000002000,
          ),
        ];
        final transport = FakeTransport(initialTickets: const [ticket])
          ..currentPlans = const [plan];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        addTearDown(conn.close);
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7777',
            token: 'tok-test',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        final plansBloc = PlansBloc(connection: conn);
        addTearDown(plansBloc.close);
        plansBloc.add(const PlansRequested());
        await plansBloc.stream.firstWhere((s) => s.plans.isNotEmpty);

        var ticketTaps = 0;
        var quoteTaps = 0;
        Duration? snoozedFor;
        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [BlocProvider.value(value: plansBloc)],
            child: MaterialApp(
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: Scaffold(
                  body: Center(
                    child: SizedBox(
                      width: 264,
                      child: TicketListTile(
                        ticket: ticket,
                        activities: activities,
                        selected: false,
                        onTap: () => ticketTaps++,
                        onQuote: () => quoteTaps++,
                        onSnooze: (d) => snoozedFor = d,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Only visible rows render now.'),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.ticketTile.quote.T-701')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.ticketTile.snoozeTrigger.T-701')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.ticketTile.quote.T-701')));
        await tester.pump();
        expect(quoteTaps, 1);
        expect(ticketTaps, 0, reason: 'quote ghost action must own the tap');

        await tester.tap(
          find.byKey(const Key('shell.ticketTile.snoozeTrigger.T-701')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.ticketTile.snooze.1d.T-701')),
        );
        await tester.pumpAndSettle();
        expect(snoozedFor, const Duration(days: 1));
        expect(ticketTaps, 0, reason: 'snooze menu must own the tap');
      },
    );
  });

  group('BoardStage', () {
    testWidgets('card and list row echo the worker that ran', (tester) async {
      const ran = TicketSummary(
        id: 'T-401',
        shortName: 't-401',
        title: 'Merge expose events',
        project: 'app',
        role: 'coder',
        phase: TicketPhase.working,
        worker: TicketWorker(profile: 'codex', agent: 'codex', kind: 'work'),
      );
      const notYet = TicketSummary(
        id: 'T-402',
        shortName: 't-402',
        title: 'Standalone fix',
        role: 'coder',
        phase: TicketPhase.workingQueued,
      );
      final layout = ShellLayoutCubit();
      addTearDown(layout.close);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        BlocProvider.value(
          value: layout,
          child: MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: BoardStage(
                  board: const TicketBoardState(tickets: [ran, notYet]),
                  gov: const GovernanceState(),
                  scrollController: scroll,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell.board.card.T-401')), findsOneWidget);
      expect(find.byKey(const Key('shell.board.worker.T-401')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.board.worker.T-402')),
        findsNothing,
        reason: 'nothing has run on it yet',
      );

      layout.setBoardViewMode('list');
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.board.list.worker.T-401')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.board.list.worker.T-402')),
        findsNothing,
      );
    });
  });

  group('MarkdownMessageBody', () {
    test('system CJK theme drives app and markdown typography', () {
      final theme = buildSystemCjkTheme(dark: false);

      expect(theme.typography.display.fontFamily, systemCjkFontFamily);
      expect(theme.typography.body.fontFamily, systemCjkFontFamily);
      expect(
        theme.typography.body.fontFamilyFallback,
        orderedEquals(systemCjkFontFamilyFallback),
      );
      expect(theme.typography.body.sm.fontFamily, systemCjkFontFamily);
      expect(
        theme.typography.body.sm.fontFamilyFallback,
        orderedEquals(systemCjkFontFamilyFallback),
      );
      expect(systemCjkLightDesktopTheme.colors.brightness, Brightness.light);
      expect(systemCjkDarkDesktopTheme.colors.brightness, Brightness.dark);
      expect(textSelectionHighlight(Brightness.light), const Color(0x59539AF8));
      expect(textSelectionHighlight(Brightness.dark), const Color(0x6663A8F8));
      expect(
        buildAppMaterialTheme(theme).textSelectionTheme.cursorColor,
        const Color(0xFF539AF8),
      );
      expect(
        buildAppMaterialTheme(buildSystemCjkTheme(dark: true))
            .textSelectionTheme
            .cursorColor,
        const Color(0xFF63A8F8),
      );

      final markdownTheme = buildMarkdownThemeData(theme);
      expect(markdownTheme.h1?.fontFamily, systemCjkFontFamily);
      expect(
        markdownTheme.h1?.fontFamilyFallback,
        orderedEquals(systemCjkFontFamilyFallback),
      );
      expect(markdownTheme.h2?.fontFamily, systemCjkFontFamily);
    });

    testWidgets(
      'wraps GptMarkdown in UniformSelectionArea with shared options',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MarkdownMessageBody(
                data: 'Hello **world** https://example.com',
              ),
            ),
          ),
        );

        expect(find.byType(UniformSelectionArea), findsOneWidget);
        final markdown = tester.widget<GptMarkdown>(find.byType(GptMarkdown));
        expect(markdown.data, 'Hello **world** https://example.com');
        expect(markdown.useDollarSignsForLatex, isFalse);
        expect(markdown.autolink, isTrue);
        expect(markdown.animation, GptMarkdownAnimation.none);
      },
    );

    testWidgets('renders task-list checkboxes with Forui FCheckbox', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: const Scaffold(
              body: SizedBox(
                width: 400,
                child: MarkdownMessageBody(
                  data: '- [x] Done task\n- [ ] Open task\n',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        tester
            .widgetList<SaCheckbox>(find.byType(SaCheckbox))
            .map((checkbox) => checkbox.value),
        [true, false],
      );
      expect(find.byType(Checkbox), findsNothing);

      // Markdown renders the source, so a tap must not flip the box.
      await tester.tap(find.byType(SaCheckbox).first, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(
        tester.widgetList<SaCheckbox>(find.byType(SaCheckbox)).first.value,
        isTrue,
      );
    });

    testWidgets(
      'adapts GptMarkdownTheme and Material Theme to Forui light and dark themes',
      (tester) async {
        for (final fTheme in [
          systemCjkLightDesktopTheme,
          systemCjkDarkDesktopTheme,
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: AppTheme(
                data: fTheme,
                child: const Scaffold(
                  body: MarkdownMessageBody(data: '# Title\n\nBody text'),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final markdownCtx = tester.element(find.byType(GptMarkdown));
          final muiTheme = Theme.of(markdownCtx);
          final gptTheme = GptMarkdownTheme.of(markdownCtx);

          expect(muiTheme.brightness, fTheme.colors.brightness);
          expect(muiTheme.colorScheme.outline, fTheme.colors.border);
          expect(
            muiTheme.colorScheme.surfaceContainerHighest,
            fTheme.colors.secondary,
          );

          expect(gptTheme.h1?.fontSize, 19);
          expect(gptTheme.autoAddDividerLineAfterH1, isFalse);
          expect(gptTheme.styleSheet.blockSpacing, 10);
          expect(
            gptTheme.styleSheet.heading?.padding,
            const EdgeInsets.only(top: 8, bottom: 7),
          );
          expect(gptTheme.linkHoverColor, isNot(Colors.red));
          expect(
            gptTheme.styleSheet.list?.markerTextStyle?.fontWeight,
            FontWeight.w500,
          );
          final expectedTokens = fTheme.colors.brightness == Brightness.dark
              ? AppVisualTokens.dark
              : AppVisualTokens.light;
          expect(
            gptTheme.styleSheet.table?.borderColor,
            expectedTokens.hairline,
          );
          expect(gptTheme.styleSheet.table?.borderRadius, isNull);
          expect(
            gptTheme.styleSheet.codeBlock?.borderColor,
            expectedTokens.hairline,
          );
        }
      },
    );

    testWidgets(
      'renders rich markdown blocks cleanly in both light and dark themes',
      (tester) async {
        const sample = '''
# Heading 1

## Heading 2

Paragraph with **bold**, *italic*, `inlineCode()`, and [a link](https://example.com).

## Tight Heading
- Tight bullet

> Quoted context line

> [!NOTE]
> Alert callout stays active alongside custom blockquote builder.

1. First ordered item
2. Second ordered item

- Unordered item
- [x] Done task
- [ ] Open task

```dart
void main() => print('hi');
```

| Col A | Col B |
| :--- | ---: |
| left | 42 |

---
''';

        for (final fTheme in [
          systemCjkLightDesktopTheme,
          systemCjkDarkDesktopTheme,
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: AppTheme(
                data: fTheme,
                child: const Scaffold(
                  body: SingleChildScrollView(
                    child: MarkdownMessageBody(data: sample),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(find.byType(UniformSelectionArea), findsOneWidget);
          expect(find.text('dart'), findsOneWidget);
          expect(find.bySemanticsLabel('复制代码'), findsOneWidget);
          expect(find.byType(Table), findsOneWidget);
          expect(find.textContaining('Note'), findsOneWidget);
        }
      },
    );

    testWidgets(
      'renders a pipe table written directly under a paragraph line',
      (tester) async {
        const sample = '''
真问题 6 条（建议改）
| # | 严重度 | 问题 |
|---|---|---|
| 1 | 中危·生产 | 同 key 换新 URL |
| 2 | 中危·生产 | identity=kind\\|key 永久悬挂 |
''';

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: const Scaffold(
                body: SingleChildScrollView(
                  child: SizedBox(
                    width: 640,
                    child: MarkdownMessageBody(data: sample),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(Table), findsOneWidget);
        // The escaped pipe stays inside its cell instead of splitting it.
        expect(
          find.textContaining('identity=kind|key', findRichText: true),
          findsOneWidget,
        );
      },
    );

    testWidgets('code block lines use readable non-overlapping line spacing', (
      tester,
    ) async {
      const sample = '''```
first_line
second_line
third_line
```''';
      await tester.pumpWidget(
        MaterialApp(
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: const Scaffold(
              body: SizedBox(
                width: 620,
                child: MarkdownMessageBody(data: sample),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final paragraphs = <RenderParagraph>[
        for (final element in find.byType(RichText).evaluate())
          if ((element.renderObject! as RenderParagraph).text
              .toPlainText()
              .contains('second_line'))
            element.renderObject! as RenderParagraph,
      ];
      expect(paragraphs, hasLength(1));
      final paragraph = paragraphs.single;
      final plain = paragraph.text.toPlainText();
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: plain.length),
      );
      expect(boxes.length, greaterThanOrEqualTo(3));
      for (var i = 0; i + 1 < 3; i++) {
        final pitch = boxes[i + 1].top - boxes[i].top;
        expect(
          pitch,
          greaterThanOrEqualTo(18.0),
          reason: '13px code with 1.0 line height makes adjacent selection boxes overlap',
        );
        expect(boxes[i].bottom, lessThanOrEqualTo(boxes[i + 1].top));
      }
    });

    testWidgets(
      'inlineCodeBuilder reserves non-overlapping outer margins around CodeTextSpan',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkDarkDesktopTheme,
              child: const Scaffold(
                body: MarkdownMessageBody(data: '删除`foo`、`bar`'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final gpt = tester.widget<GptMarkdown>(find.byType(GptMarkdown));
        expect(gpt.inlineCodeBuilder, isNotNull);

        final ctx = tester.element(find.byType(GptMarkdown));
        final codeStyle = GptMarkdownTheme.of(ctx).inlineCode;
        final built = gpt.inlineCodeBuilder!(
          ctx,
          'foo',
          const TextStyle(fontSize: 14),
          codeStyle,
        );
        expect(built, isA<TextSpan>());
        final children = (built as TextSpan).children!;
        expect(children.length, 3);
        expect(children[0], isA<WidgetSpan>());
        expect(children[1], isA<CodeTextSpan>());
        expect(children[2], isA<WidgetSpan>());

        final leftBox = (children[0] as WidgetSpan).child as SizedBox;
        final rightBox = (children[2] as WidgetSpan).child as SizedBox;
        expect(leftBox.width, greaterThan(codeStyle.padding!.left));
        expect(rightBox.width, greaterThan(codeStyle.padding!.right));
      },
    );

    testWidgets(
      'imageBuilder degrades non-URL resource keys to compact fallback chip without network fetch',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkDarkDesktopTheme,
              child: const Scaffold(
                body: MarkdownMessageBody(
                  data: '见下图\n![Image](img_v3_0218m_deadbeef)',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('图片暂不可用'), findsOneWidget);
        expect(find.byIcon(LucideIcons.imageOff), findsOneWidget);
        expect(find.byType(Image), findsNothing);
      },
    );

    testWidgets(
      'imageBuilder renders base64 data URI markdown images with Image widget',
      (tester) async {
        const pngDataUrl =
            'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkDarkDesktopTheme,
              child: const Scaffold(
                body: MarkdownMessageBody(data: '![ok]($pngDataUrl)'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(Image), findsOneWidget);
        expect(find.text('图片暂不可用'), findsNothing);
      },
    );
  });

  group('personSourceIcon', () {
    test('maps each source family to a distinct glyph', () {
      expect(personSourceIcon('gui'), LucideIcons.user);
      expect(personSourceIcon('cli'), LucideIcons.terminal);
      expect(personSourceIcon('github'), LucideIcons.circleDot);
      expect(personSourceIcon('cron'), LucideIcons.clock);
      expect(personSourceIcon('internal'), LucideIcons.bot);
      expect(personSourceIcon('superagent'), LucideIcons.bot);
      expect(personSourceIcon('decision_log'), LucideIcons.bot);
      expect(personSourceIcon('webhook'), LucideIcons.webhook);
      expect(personSourceIcon(null), LucideIcons.user);
      expect(personSourceIcon('something-new'), LucideIcons.user);
    });

    test('only interactive human channels get the person accent', () {
      for (final s in <String?>[null, 'gui', 'cli']) {
        expect(personSourceIsHuman(s), isTrue, reason: s);
      }
      for (final s in ['github', 'cron', 'internal', 'superagent']) {
        expect(personSourceIsHuman(s), isFalse, reason: s);
      }
    });
  });

  group('Phase 5 UI labels & multi-session composer controller', () {
    test(
      'ui_labels normalizes Hub URLs and translates internal jargon to Chinese',
      () {
        expect(normalizeHubUrl('127.0.0.1:7788/'), 'http://127.0.0.1:7788');
        expect(
          normalizeHubUrl(' https://hub.example.com// '),
          'https://hub.example.com',
        );
        expect(normalizeHubUrl('   '), '');

        expect(feedbackLabelText('correct'), '准确');
        expect(feedbackLabelText('false_wake'), '误触发');
        expect(feedbackLabelText('missed_wake'), '漏处理');
        expect(feedbackLabelText('bad_output'), '结果不满意');
        expect(feedbackLabelText('custom'), 'custom');

        expect(decisionKindLabel('decided'), '已定论');
        expect(decisionKindLabel('wont_do'), '明确不做');

        expect(healthKindLabel('hub_paused'), '系统已暂停派发');
        expect(healthKindLabel('effect_gave_up'), '外部同步失败');
        expect(healthKindLabel('outbox_gave_up'), '消息投递失败');
        expect(healthKindLabel('assignment_silent'), '任务执行长时间无响应');
        expect(healthKindLabel('assignment_unplaced'), '缺少可用执行器');

        expect(traceEventLabel('trigger.received'), '收到请求');
        expect(traceEventLabel('eval.decided'), '完成角色分单');
        expect(traceEventLabel('assignment.ended'), '执行器运行结束');

        expect(whyOutcomeLabel('dispatched'), '已派发执行');
        expect(whyOutcomeLabel('dropped'), '已忽略未建单');
        expect(whyOutcomeLabel('eval_failed'), '分单评估失败');

        expect(formatDurationHuman(0), '0 秒');
        expect(formatDurationHuman(420), '420ms');
        expect(formatDurationHuman(1250), '1.3 秒');
        expect(formatDurationHuman(15000), '15 秒');
        expect(formatDurationHuman(125000), '2 分 5 秒');
        expect(formatDurationHuman(3600000), '1 小时');

        expect(formatTokenCount(850), '850');
        expect(formatTokenCount(4500), '4.5k');
        expect(formatTokenCount(1250000), '1.25M');
        expect(formatTimestampShort(0), '');
        expect(
          formatTimestampShort(1735689600000, dateOnly: true),
          contains('-'),
        );

        expect(mainSessionLabel, '主会话');
        expect(executorLabel, '执行器');
        expect(directExecutionLabel, '角色直接执行');
        expect(effectQueueLabel, '外部同步');
        expect(outboxQueueLabel, '消息投递');
        expect(projectOwnerUnassignedLabel, '未指定（由主会话自动分配）');

        expect(
          questionStatusLabel('answered', isAgentTargeted: true),
          '主会话已答复',
        );
        expect(questionStatusLabel('answered', isAgentTargeted: false), '已答复');
        expect(questionStatusLabel('declined', isAgentTargeted: true), '主会话拒答');
        expect(questionStatusLabel('dismissed', isAgentTargeted: false), '已关闭');
        expect(questionStatusLabel('pending', isAgentTargeted: true), '等待主会话');
        expect(questionStatusLabel('pending', isAgentTargeted: false), '待确认');
        expect(questionDefaultTitle(isAgentTargeted: true), '计划向主会话的提问');
        expect(questionDefaultTitle(isAgentTargeted: false), '需要你的确认');
        expect(questionDeclinedSummary('需人工确认'), '主会话拒答：需人工确认');
        expect(questionDeclinedSummary(null), '主会话拒答：（未给出理由）');
        expect(questionAgentPendingHint, '等待主会话回答…');

        expect(memoryScopeKindLabel('all'), '全部');
        expect(memoryScopeKindLabel('global'), '全局');
        expect(memoryScopeKindLabel('project'), '项目');
        expect(memoryScopeKindLabel('role'), '角色');
        expect(memoryScopeKindLabel('plan'), '计划');
        expect(memoryScopeKindLabel('worker'), '执行器');
        expect(memoryScopeKindLabel('legacy'), '历史定论');
        expect(memoryScopeKindLabel('custom'), 'custom');
        expect(formatMemoryScopeTag('global', 'ignored'), '全局');
        expect(
          formatMemoryScopeTag('worker', 'claude-local'),
          '执行器:claude-local',
        );
        expect(formatMemoryScopeTag('worker', '  '), '执行器');
        expect(memoryScopePriorityHint, '按作用域优先级注入会话：计划 > 项目 > 角色 > 执行器 > 全局');
        expect(memoryScopeIdHint('worker'), '输入执行器配置名，如 claude-local');
        expect(memoryScopeIdHint('project'), '输入项目名，如 acme/app');
        expect(memoryPromoteScopeIdHint, '输入项目/角色/执行器名称');

        expect(executorStreamEmptyHint, '当前工单暂无独立执行器原始运行流（角色直接执行或尚未启动执行器）。');
        expect(executorStreamWaitingHint, '等待执行器输出首条事件…');
        expect(executorLiveActivityTitle, '执行器实时动态');
        expect(executorStartingActivityHint, '执行器正在启动，等待首条工具动态…');
        expect(directExecutionRunTitle(), '角色直接执行');
        expect(directExecutionRunTitle(roleName: 'Coder'), '角色直接执行 · Coder');
        expect(
          directExecutionRunTitle(roleName: 'Coder', assignmentId: 'A-solo-99'),
          '角色直接执行 · Coder · A-solo-99',
        );
        expect(directExecutionNoLogHint, '由角色直接执行完成，无独立执行器运行留档');

        expect(observabilityQueuesTitle, '外部同步 / 消息投递队列监控');
        expect(queueKindLabel('effect'), '外部同步');
        expect(queueKindLabel('effects'), '外部同步');
        expect(queueKindLabel('outbox'), '消息投递');
        expect(queueKindLabel('other'), 'other');
        expect(queueStateLabel('pending'), '待处理');
        expect(queueStateLabel('retrying'), '重试中');
        expect(queueStateLabel('dead'), '已失败');
        expect(queueStateLabel('other'), 'other');
        expect(
          formatQueueCountsSummary(
            effectPending: 1,
            effectRetrying: 2,
            effectDead: 3,
            outboxPending: 4,
            outboxRetrying: 5,
            outboxDead: 6,
          ),
          '外部同步：待处理 1 · 重试中 2 · 已失败 3   |   消息投递：待处理 4 · 重试中 5 · 已失败 6',
        );
      },
    );

    test('WorkbenchComposerController keeps separate drafts per session and prepends prefills safely', () {
      final controller = WorkbenchComposerController();
      addTearDown(controller.dispose);

      expect(controller.currentSessionId, 'router');
      controller.textController.text = 'router draft';

      controller.switchSession('T-101');
      expect(controller.currentSessionId, 'T-101');
      expect(controller.textController.text, '');
      expect(controller.draftFor('router'), 'router draft');

      controller.textController.text = 'ticket draft';
      controller.prefillAndFocus('@app ');
      expect(controller.textController.text, '@app ticket draft');
      // Calling again with the same prefix is idempotent.
      controller.prefillAndFocus('@app ');
      expect(controller.textController.text, '@app ticket draft');

      controller.insertToken('@reviewer');
      expect(controller.textController.text, '@app ticket draft @reviewer');

      controller.switchSession('router');
      expect(controller.textController.text, 'router draft');
      expect(controller.draftFor('T-101'), '@app ticket draft @reviewer');
    });

    test('stripMarkdownForPreview cleans inline code, links, emphasis, and headings', () {
      const raw = '''
## Summary
- Fixed `5c37337` in [**lobe_shell_view.dart**](file:///tmp/x.dart)
> quoted line
''';
      expect(
        stripMarkdownForPreview(raw),
        'Summary · Fixed 5c37337 in lobe_shell_view.dart · quoted line',
      );
    });
  });

  group('ExecutorEditorCard form helpers', () {
    test(
      'validateExecutorForm validates id, agent, provider, and satisfies',
      () {
        expect(
          validateExecutorForm(
            id: '   ',
            agent: 'claude_code',
            providerName: 'anthropic',
            providerKind: 'approved_saas',
            satisfies: const ['coder.high'],
            existingIds: const [],
          ),
          '请填写执行器标识',
        );
        expect(
          validateExecutorForm(
            id: 'bad id',
            agent: 'claude_code',
            providerName: 'anthropic',
            providerKind: 'approved_saas',
            satisfies: const ['coder.high'],
            existingIds: const [],
          ),
          '执行器标识不能包含空格',
        );
        expect(
          validateExecutorForm(
            id: 'claude-opus',
            agent: 'claude_code',
            providerName: 'anthropic',
            providerKind: 'approved_saas',
            satisfies: const ['coder.high'],
            existingIds: const ['claude-opus'],
          ),
          '执行器标识「claude-opus」已存在',
        );
        expect(
          validateExecutorForm(
            id: 'claude-opus',
            agent: 'claude_code',
            providerName: 'anthropic',
            providerKind: 'approved_saas',
            satisfies: const ['coder.high'],
            existingIds: const ['claude-opus'],
            editingOriginalId: 'claude-opus',
          ),
          isNull,
        );
        expect(
          validateExecutorForm(
            id: 'codex-1',
            agent: 'codex',
            providerName: 'openai',
            providerKind: 'approved_saas',
            satisfies: const [],
            existingIds: const [],
          ),
          '请至少选择一个适用能力类',
        );
      },
    );

    test(
      'parseExecutorArgs and formatExecutorArgs round-trip quoted arguments',
      () {
        final parsed = parseExecutorArgs(
          '--permission-mode bypassPermissions --note "hello world" \'single arg\'',
        );
        expect(parsed, [
          '--permission-mode',
          'bypassPermissions',
          '--note',
          'hello world',
          'single arg',
        ]);
        final formatted = formatExecutorArgs(parsed);
        expect(parseExecutorArgs(formatted), parsed);
        expect(parseExecutorArgs('   '), isEmpty);
      },
    );

    test('validateExecutorForm rejects conflicting permissionMode / sandboxPolicy args', () {
      expect(
        validateExecutorForm(
          id: 'claude-1',
          agent: 'claude_code',
          providerName: 'anthropic',
          providerKind: 'approved_saas',
          satisfies: const ['coder.high'],
          existingIds: const [],
          permissionMode: 'acceptEdits',
          args: const ['--permission-mode', 'bypassPermissions'],
        ),
        contains('冲突'),
      );
      expect(
        validateExecutorForm(
          id: 'codex-1',
          agent: 'codex',
          providerName: 'openai',
          providerKind: 'approved_saas',
          satisfies: const ['coder.high'],
          existingIds: const [],
          sandboxPolicy: 'workspace-write',
          args: const ['-s', 'danger-full-access'],
        ),
        contains('冲突'),
      );
      expect(
        validateExecutorForm(
          id: 'claude-danger-with-mode',
          agent: 'claude_code',
          providerName: 'anthropic',
          providerKind: 'approved_saas',
          satisfies: const ['coder.high'],
          existingIds: const [],
          permissionMode: 'acceptEdits',
          args: const ['--dangerously-skip-permissions'],
        ),
        contains('--dangerously-skip-permissions'),
      );
      expect(
        validateExecutorForm(
          id: 'claude-danger-no-mode',
          agent: 'claude_code',
          providerName: 'anthropic',
          providerKind: 'approved_saas',
          satisfies: const ['coder.high'],
          existingIds: const [],
          args: const ['--dangerously-skip-permissions'],
        ),
        contains('--dangerously-skip-permissions'),
      );
      expect(
        validateExecutorForm(
          id: 'claude-ok',
          agent: 'claude_code',
          providerName: 'anthropic',
          providerKind: 'approved_saas',
          satisfies: const ['coder.high'],
          existingIds: const [],
          permissionMode: 'acceptEdits',
          args: const ['--verbose'],
        ),
        isNull,
      );
    });

    testWidgets(
      'ExecutorEditorCard defaults new claude_code to acceptEdits with empty args and gates bypassPermissions save behind isolated-sandbox confirmation',
      (tester) async {
        FleetProfileView? saved;
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: SingleChildScrollView(
                  child: ExecutorEditorCard(
                    gov: const GovernanceState(),
                    onCancel: () {},
                    onSave: (profile, _) => saved = profile,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.executors.permissionsSection')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.executors.bypassWarningBanner')),
          findsNothing,
        );

        // Fill executor ID and save directly -> defaults to acceptEdits and empty args.
        await tester.enterText(
          find.byKey(const Key('shell.executors.idField')),
          'claude-safe',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.executors.saveButton')));
        await tester.pumpAndSettle();

        expect(saved, isNotNull);
        expect(saved!.permissionMode, 'acceptEdits');
        expect(saved!.sandboxPolicy, isNull);
        expect(saved!.args, isEmpty);

        // Select bypassPermissions -> shows warning banner, checkbox, and disables Save until checked.
        saved = null;
        await tester.tap(
          find.byKey(const Key('shell.executors.permissionModeSelect')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('bypassPermissions（跳过所有审批）').last);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.executors.bypassWarningBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.executors.isolatedSandboxCheckbox')),
          findsOneWidget,
        );

        // Tapping Save before checking confirmation does not invoke onSave.
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.saveButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.executors.saveButton')));
        await tester.pumpAndSettle();
        expect(saved, isNull);

        // Check isolated-sandbox confirmation -> Save succeeds with bypassPermissions.
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.isolatedSandboxCheckbox')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.executors.isolatedSandboxCheckbox')),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.saveButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.executors.saveButton')));
        await tester.pumpAndSettle();
        expect(saved, isNotNull);
        expect(saved!.permissionMode, 'bypassPermissions');
      },
    );

    testWidgets(
      'ExecutorCard renders permissionMode/sandboxPolicy chip with warning icon for dangerous modes',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: Column(
                  children: [
                    ExecutorCard(
                      profile: const FleetProfileView(
                        id: 'claude-safe',
                        agent: 'claude_code',
                        providerKind: 'approved_saas',
                        providerName: 'anthropic',
                        permissionMode: 'acceptEdits',
                        satisfies: ['coder.high'],
                      ),
                      isAdmin: true,
                      onEdit: () {},
                      onDelete: () {},
                    ),
                    ExecutorCard(
                      profile: const FleetProfileView(
                        id: 'claude-bypass',
                        agent: 'claude_code',
                        providerKind: 'approved_saas',
                        providerName: 'anthropic',
                        permissionMode: 'bypassPermissions',
                        satisfies: ['coder.high'],
                      ),
                      isAdmin: true,
                      onEdit: () {},
                      onDelete: () {},
                    ),
                    ExecutorCard(
                      profile: const FleetProfileView(
                        id: 'codex-danger',
                        agent: 'codex',
                        providerKind: 'approved_saas',
                        providerName: 'openai',
                        sandboxPolicy: 'danger-full-access',
                        satisfies: ['coder.high'],
                      ),
                      isAdmin: true,
                      onEdit: () {},
                      onDelete: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('权限模式：acceptEdits'), findsOneWidget);
        expect(
          find.byKey(
            const Key('shell.executors.permissionWarning.claude-safe'),
          ),
          findsNothing,
        );
        expect(find.text('权限模式：bypassPermissions'), findsOneWidget);
        expect(
          find.byKey(
            const Key('shell.executors.permissionWarning.claude-bypass'),
          ),
          findsOneWidget,
        );
        expect(find.text('沙箱策略：danger-full-access'), findsOneWidget);
        expect(
          find.byKey(
            const Key('shell.executors.permissionWarning.codex-danger'),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('isAckOrServiceNotice', () {
    test(
      'recognizes attach service notices alongside ack and closed notices',
      () {
        expect(
          isAckOrServiceNotice(
            'Carrying that on as part of T-44edea99.',
            'T-44edea99',
          ),
          isTrue,
        );
        expect(
          isAckOrServiceNotice('On it — tracking as T-44edea99.', 'T-44edea99'),
          isTrue,
        );
        expect(
          isAckOrServiceNotice('T-44edea99 was closed by alice.', 'T-44edea99'),
          isTrue,
        );
        expect(
          isAckOrServiceNotice('已把 shimmer 时长做成参数', 'T-44edea99'),
          isFalse,
        );
      },
    );
  });

  group('Eta Phase 1 helpers', () {
    test('predictComposerResponder follows @role > project ownerRole > defaultRole > auto', () {
      const roles = [
        RoleView(
          name: 'coder',
          prompt: 'Code.',
          providerKind: 'approved_saas',
          providerName: 'anthropic',
          modelId: 'm1',
          workers: ['w1'],
          collaboration: 'solo',
        ),
        RoleView(
          name: 'researcher',
          prompt: 'Research.',
          providerKind: 'approved_saas',
          providerName: 'anthropic',
          modelId: 'm1',
          workers: ['w1'],
          collaboration: 'solo',
        ),
      ];
      const projects = [
        ProjectView(
          name: 'web',
          kind: 'local',
          path: '/tmp/web',
          ownerRole: 'coder',
        ),
      ];

      final explicit = predictComposerResponder(
        isTicketMode: false,
        draftText: '@researcher @web compare frameworks',
        roles: roles,
        projects: projects,
        defaultRole: 'coder',
      );
      expect(explicit.roleName, 'researcher');
      expect(explicit.projectName, 'web');
      expect(explicit.isExplicitRole, isTrue);
      expect(explicit.label, '将由 researcher 接手');

      final byOwner = predictComposerResponder(
        isTicketMode: false,
        draftText: '@web fix build',
        roles: roles,
        projects: projects,
        defaultRole: 'researcher',
      );
      expect(byOwner.roleName, 'coder');
      expect(byOwner.isExplicitRole, isFalse);
      expect(byOwner.label, '将由 coder 接手（项目默认）');

      final byDefault = predictComposerResponder(
        isTicketMode: false,
        draftText: 'general question',
        roles: roles,
        projects: projects,
        defaultRole: 'researcher',
      );
      expect(byDefault.roleName, 'researcher');
      expect(byDefault.label, '默认由 researcher 或主会话分派');

      final auto = predictComposerResponder(
        isTicketMode: false,
        draftText: 'general question',
        roles: roles,
        projects: projects,
      );
      expect(auto.roleName, isNull);
      expect(auto.label, '将由主会话自动分派');

      final ticketMode = predictComposerResponder(
        isTicketMode: true,
        openTicket: const TicketSummary(
          id: 'T-1',
          shortName: 't-1',
          role: 'coder',
          project: 'web',
          phase: TicketPhase.personAnswer,
        ),
        draftText: 'continue',
        roles: roles,
        projects: projects,
      );
      expect(ticketMode.roleName, 'coder');
      expect(ticketMode.projectName, 'web');
      expect(ticketMode.label, '跟进当前工单 · coder');
    });

    test(
      'RunAnalysisView.fromJson parses timingBreakdown, effects, and steps',
      () {
        final view = RunAnalysisView.fromJson({
          'timingBreakdown': {
            'generationMs': 2000,
            'readSearchMs': 300,
            'commandMs': 500,
            'toolMs': 200,
            'totalMs': 3000,
          },
          'effects': [
            {'kind': 'fs.read', 'target': 'a.ts', 'count': 2},
            {'kind': 'shell', 'target': 'npm test', 'failed': true, 'count': 1},
          ],
          'steps': [
            {'index': 1, 'kind': 'thinking', 'label': '思考推理'},
          ],
          'stepCount': 1,
        });
        expect(view.timingBreakdown.totalMs, 3000);
        expect(view.effects.length, 2);
        expect(view.effects[1].failed, isTrue);
        expect(view.steps.single.kind, 'thinking');
      },
    );

    test('buildRouterTimelinePlan orders unmatched entries chronologically by timestamp and matches person bubbles by triggerId first', () {
      const olderUnmatched = RouterChatEntry(
        requestId: 'req-old-429',
        triggerId: 'gui:instruct:req-old-429',
        text: 'old failed prompt from two days ago',
        disposition: 'queued',
        outcomeError: '主会话分单失败 (model_error): 429',
        at: 1000,
      );
      const midUnmatched = RouterChatEntry(
        requestId: 'req-mid-err',
        triggerId: 'gui:instruct:req-mid-err',
        text: 'mid-window failed prompt',
        disposition: 'queued',
        outcomeError: '主会话分单失败 (model_error): 500',
        at: 2500,
      );
      const freshInFlight = RouterChatEntry(
        requestId: 'req-fresh',
        triggerId: 'gui:instruct:req-fresh',
        text: 'brand new prompt',
        disposition: 'queued',
        at: 4000,
      );
      const conv = [
        ConversationItemView(
          id: 50,
          speaker: 'person',
          author: 'alice',
          text: 'newer ask 1',
          at: 2000,
        ),
        ConversationItemView(
          id: 51,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-50',
          text: 'newer reply 1',
          at: 3000,
        ),
      ];

      final plan = buildRouterTimelinePlan(
        tickets: const [],
        routerHistory: const [olderUnmatched, midUnmatched, freshInFlight],
        conversationItems: conv,
        activitiesByTicket: const {},
      );
      final order = [
        for (final e in plan.entries)
          switch (e) {
            ConversationTimelineEntry(:final item) => 'conv:${item.id}',
            RouterHistoryTimelineEntry(:final entry) => entry.requestId,
            QuietFoldTimelineEntry(:final foldId) => foldId,
          },
      ];
      expect(order, [
        'req-old-429',
        'conv:50',
        'req-mid-err',
        'conv:51',
        'req-fresh',
      ]);

      // Exact triggerId matching disambiguates duplicate prompt texts.
      const dupConv = [
        ConversationItemView(
          id: 60,
          speaker: 'person',
          author: 'alice',
          triggerId: 'gui:instruct:req-first',
          text: 'continue',
          at: 1000,
        ),
        ConversationItemView(
          id: 61,
          speaker: 'person',
          author: 'alice',
          triggerId: 'gui:instruct:req-second',
          text: 'continue',
          at: 2000,
        ),
      ];
      final claimed = <int>{};
      final matched = matchedPersonForHistoryEntry(
        const RouterChatEntry(
          requestId: 'req-second',
          triggerId: 'gui:instruct:req-second',
          text: 'continue',
          disposition: 'queued',
        ),
        dupConv,
        claimed,
      );
      expect(matched?.id, 61);
    });

    test(
      'RoleView parses and serializes leadFirstAnswer and maxLeadAnswers',
      () {
        final parsed = RoleView.fromJson({
          'name': 'coder',
          'prompt': 'Build things',
          'model': {
            'provider': {'name': 'anthropic', 'kind': 'approved_saas'},
            'modelId': 'claude-opus-5-5',
          },
          'workers': ['w-coder'],
          'collaboration': 'delegate',
          'lead_first_answer': true,
          'max_lead_answers': 3,
        });
        expect(parsed.leadFirstAnswer, isTrue);
        expect(parsed.maxLeadAnswers, 3);
        final wire = parsed.toJson();
        expect(wire['leadFirstAnswer'], isTrue);
        expect(wire['maxLeadAnswers'], 3);
      },
    );

    test('Eta Phase 2 (E5 & E6): SessionContextView, DeliverableView, and ShellLayoutCubit width/minimap state', () {
      final ctx = SessionContextView.fromJson({
        'target': 'T-55',
        'role': 'coder',
        'model': {'provider': 'anthropic', 'modelId': 'claude-sonnet-5-5'},
        'contextWindow': 200000,
        'estimatedTokens': 2400,
        'utilizationRatio': 0.012,
        'stable': {
          'totalTokens': 1800,
          'sections': [
            {'id': 'base', 'label': '协议', 'tokens': 1800, 'text': 'Rules'},
          ],
        },
        'adaptive': {
          'totalTokens': 600,
          'sections': [
            {'id': 'steps', 'label': '步骤', 'tokens': 600, 'text': 'Working'},
          ],
        },
        'cacheStats': {
          'cacheReadTokens': 1500,
          'cacheWriteTokens': 300,
          'hitRate': 0.83,
        },
      });
      expect(ctx.target, 'T-55');
      expect(ctx.stable.totalTokens, 1800);
      expect(ctx.adaptive.sections.single.id, 'steps');
      expect(ctx.cacheStats?.hitRate, 0.83);

      final deliv = DeliverableView.fromJson({
        'reportId': 9,
        'ticketId': 'T-55',
        'assignmentId': 'A-9',
        'role': 'coder',
        'status': 'ready',
        'title': 'API Spec',
        'body': '## Spec',
        'links': ['https://example.com/spec'],
        'pr': 'https://github.com/acme/repo/pull/9',
        'at': 1000,
      });
      expect(deliv.title, 'API Spec');
      expect(deliv.links.single, 'https://example.com/spec');
      expect(deliv.kind, isNull);
      expect(deliv.curated, isFalse);
      expect(deliv.artifactKey, isNull);
      expect(deliv.filePath, isNull);

      final curatedDeliv = DeliverableView.fromJson({
        'reportId': -1000001,
        'ticketId': 'T-55',
        'assignmentId': 'plan:1:artifact:diag',
        'role': 'architect',
        'status': 'ready',
        'kind': 'file',
        'curated': true,
        'artifactKey': 'diag',
        'filePath': '/repo/docs/diag.md',
        'title': 'Diagnostics',
        'body': '`/repo/docs/diag.md`',
        'links': const <String>[],
        'at': 2000,
      });
      expect(curatedDeliv.kind, 'file');
      expect(curatedDeliv.curated, isTrue);
      expect(curatedDeliv.artifactKey, 'diag');
      expect(curatedDeliv.filePath, '/repo/docs/diag.md');
      expect(deliv.files, isEmpty);
      expect(deliv.allFilePaths, isEmpty);

      final multiFileDeliv = DeliverableView.fromJson({
        'reportId': 12,
        'ticketId': 'T-56',
        'assignmentId': 'A-12',
        'role': 'coder',
        'status': 'ready',
        'filePath': '/repo/docs/diag.md',
        'files': ['/repo/docs/diag.md', '/repo/docs/extra.md'],
        'title': 'With Verified Files',
        'at': 2500,
      });
      expect(multiFileDeliv.files, [
        '/repo/docs/diag.md',
        '/repo/docs/extra.md',
      ]);
      expect(multiFileDeliv.allFilePaths, [
        '/repo/docs/diag.md',
        '/repo/docs/extra.md',
      ]);

      final planWithSteps = PlanDetailView.fromJson({
        'id': 4,
        'slug': 'step-reports-model',
        'title': 'Step Reports Model',
        'status': 'executing',
        'stepReports': [
          {
            'reportId': 88,
            'ticketId': 'T-s2',
            'assignmentId': 'A-s2',
            'role': 'coder',
            'status': 'waiting',
            'kind': 'handoff',
            'title': 'Waiting Handoff',
            'files': ['/repo/docs/handoff.md'],
            'at': 3000,
          },
        ],
      });
      expect(planWithSteps.stepReports, hasLength(1));
      expect(planWithSteps.stepReports.single.status, 'waiting');
      expect(planWithSteps.stepReports.single.kind, 'handoff');
      expect(planWithSteps.stepReports.single.files, ['/repo/docs/handoff.md']);
      final planDefault = PlanDetailView.fromJson({
        'id': 5,
        'slug': 'step-reports-empty',
        'title': 'Empty Step Reports',
        'status': 'drafting',
      });
      expect(planDefault.stepReports, isEmpty);

      final cubit = ShellLayoutCubit();
      cubit.setLeftSidebarWidth(999);
      expect(
        cubit.state.leftSidebarWidth,
        ShellLayoutState.maxLeftSidebarWidth,
      );
      cubit.setRightInspectorWidth(100);
      expect(
        cubit.state.rightInspectorWidth,
        ShellLayoutState.minRightInspectorWidth,
      );
      cubit.setConversationMinimapEnabled(true);
      expect(cubit.state.conversationMinimapEnabled, isTrue);
      cubit.close();
    });

    test('ConversationMinimap buildMinimapTurns groups prompt + reply into 1 turn per dot with k of N numbering', () {
      final jumped = <String>[];
      final turns = buildMinimapTurns(
        rawEntries: const [
          MinimapRawEntry(
            id: 'conv-1',
            targetId: 'conv:1',
            entryIndex: 0,
            isPrompt: true,
            text: 'ok，\n开始吧',
            at: 1700000000000,
          ),
          MinimapRawEntry(
            id: 'conv-2',
            targetId: 'conv:2',
            entryIndex: 1,
            isPrompt: false,
            text: 'Phase 1 已全部实现并双端验证通过。',
            at: 1700000060000,
          ),
          MinimapRawEntry(
            id: 'conv-3',
            targetId: 'conv:3',
            entryIndex: 2,
            isPrompt: true,
            text: '继续处理 Phase 2',
            at: 1700000120000,
          ),
          MinimapRawEntry(
            id: 'conv-4',
            targetId: 'conv:4',
            entryIndex: 3,
            isPrompt: false,
            text: '模型限流',
            at: 1700000180000,
            isError: true,
          ),
        ],
        totalEntries: 4,
        onJump: jumped.add,
      );

      expect(turns.length, 2);
      expect(turns[0].turnNumber, 1);
      expect(turns[0].totalTurns, 2);
      expect(turns[0].promptPreview, 'ok， 开始吧');
      expect(turns[0].replyPreview, 'Phase 1 已全部实现并双端验证通过。');
      expect(turns[0].timeLabel, isNotNull);
      expect(turns[0].isError, isFalse);

      expect(turns[1].turnNumber, 2);
      expect(turns[1].totalTurns, 2);
      expect(turns[1].promptPreview, '继续处理 Phase 2');
      expect(turns[1].replyPreview, '模型限流');
      expect(turns[1].isError, isTrue);

      turns[0].onTap();
      expect(jumped, ['conv:1']);
    });

    test('TicketDetailState.runEntries includes solo direct role.reported entries and excludes non-direct role.reported', () {
      final state = TicketDetailState(
        trace: const [
          TraceEntryView(
            seq: 1,
            at: 1000,
            kind: 'assignment.started',
            assignmentId: 'A-1',
          ),
          TraceEntryView(
            seq: 2,
            at: 2000,
            kind: 'assignment.ended',
            assignmentId: 'A-1',
            data: {'outcome': 'error'},
          ),
          TraceEntryView(
            seq: 3,
            at: 3000,
            kind: 'role.reported',
            data: {'role': 'Coder', 'status': 'ready'},
          ),
          TraceEntryView(
            seq: 4,
            at: 4000,
            kind: 'role.reported',
            assignmentId: 'A-solo-1234',
            data: {'role': 'Coder', 'status': 'ready', 'direct': true},
          ),
        ],
      );

      expect(state.runEntries.map((e) => e.seq).toList(), [1, 2, 4]);
    });
  });

  group('pasted image attachments', () {
    testWidgets(
      'conversation person bubble renders image thumbnails below the text',
      (tester) async {
        // 1x1 transparent PNG.
        const png =
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';
        const item = ConversationItemView(
          id: 42,
          speaker: 'person',
          author: 'alice',
          source: 'gui',
          text: 'look at this',
          at: 1700000000000,
          images: [
            ImageAttachmentView(data: png, mimeType: 'image/png', bytes: 67),
          ],
        );
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(body: ConversationBubble(item: item)),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('look at this'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.conversation.images.42')),
          findsOneWidget,
        );
        expect(find.byType(Image), findsWidgets);
      },
    );

    test('ImageAttachmentView round-trips json and decodes bytes', () {
      final view = ImageAttachmentView.fromBytes(
        Uint8List.fromList([1, 2, 3]),
        'image/png',
      );
      final parsed = ImageAttachmentView.fromJson(view.toJson());
      expect(parsed, view);
      expect(parsed.decodeBytes(), [1, 2, 3]);
    });

    test('Eta Phase 3 (E7): CronJobView serialization and previewCronNextRunsLocal', () {
      final job = CronJobView.fromJson({
        'job': 'weekday-report',
        'enabled': true,
        'prompt': 'Generate status report',
        'role': 'coder',
        'project': 'app',
        'ticketMode': 'long_lived',
        'cron': '0 9 * * 1-5',
        'timezone': 'UTC',
      });
      expect(job.job, 'weekday-report');
      expect(job.ticketMode, 'long_lived');
      expect(job.scheduleSummary, 'Cron: 0 9 * * 1-5');
      expect(job.toJson()['cron'], '0 9 * * 1-5');

      // Friday 2026-11-06 08:30 -> next 3 runs of "0 9 * * 1-5" are Fri, Mon, Tue 09:00.
      final now = DateTime(2026, 11, 6, 8, 30);
      final res = previewCronNextRunsLocal(job, now, count: 3);
      expect(res.error, isNull);
      expect(res.runs, [
        DateTime(2026, 11, 6, 9, 0),
        DateTime(2026, 11, 9, 9, 0),
        DateTime(2026, 11, 10, 9, 0),
      ]);

      final bad = previewCronNextRunsLocal(
        const CronJobView(job: 'bad', cron: '* * *'),
        now,
      );
      expect(bad.error, isNotNull);
      expect(bad.runs, isEmpty);
    });

    test('Eta Phase 3 (E8): LocalSkillSummaryView, SkillFileView.splitFrontmatter, and RuntimeProbeView', () {
      final skill = LocalSkillSummaryView.fromJson({
        'name': 'local/tdd',
        'version': 'sha256:abcdef123456',
        'bind': 'match',
        'when': {'capability': 'coder.high'},
        'description': 'Test-driven development skill',
        'files': ['SKILL.md', 'references/guide.md'],
      });
      expect(skill.name, 'local/tdd');
      expect(skill.bind, 'match');
      expect(skill.whenCapability, 'coder.high');
      expect(skill.files, ['SKILL.md', 'references/guide.md']);

      final split = SkillFileView.splitFrontmatter(
        '---\nname: tdd\ndescription: Red green refactor\n---\n# TDD Guide\nBody',
      );
      expect(split.frontmatter['name'], 'tdd');
      expect(split.frontmatter['description'], 'Red green refactor');
      expect(split.body.trim(), '# TDD Guide\nBody');

      final probe = RuntimeProbeView.fromJson({
        'agent': 'claude_code',
        'bin': 'claude',
        'available': true,
        'version': '2.1.0',
      });
      expect(probe.displayLabel, 'Claude Code');
      expect(probe.available, isTrue);
      expect(probe.version, '2.1.0');

      final role = RoleView.fromJson({
        'name': 'coder',
        'prompt': 'Code carefully',
        'model': {
          'provider': {'name': 'anthropic', 'kind': 'approved_saas'},
          'modelId': 'claude-opus-5-5',
        },
        'workers': ['w-coder'],
        'skills': ['local/tdd', 'local/review'],
        'collaboration': 'solo',
      });
      expect(role.skills, ['local/tdd', 'local/review']);
      expect(role.toJson()['skills'], ['local/tdd', 'local/review']);
    });

    test('Eta Phase 3 (E9): TicketSummary dependency/usage fields, formatTicketUsagePill, and computeDependencyLayers', () {
      final tA = TicketSummary.fromJson({
        'id': 'T-A',
        'shortName': 't-a',
        'title': 'Step A',
        'phase': 'ended',
        'blocks': ['T-B'],
        'usageSummary': {'totalTokens': 12500, 'costUsd': 0.042},
      });
      final tB = TicketSummary.fromJson({
        'id': 'T-B',
        'shortName': 't-b',
        'title': 'Step B',
        'phase': 'idle',
        'statusReason': 'waiting_deps',
        'dependsOn': ['T-A'],
        'blocks': ['T-C'],
      });
      final tC = TicketSummary.fromJson({
        'id': 'T-C',
        'shortName': 't-c',
        'title': 'Step C',
        'phase': 'idle',
        'statusReason': 'backlog',
        'dependsOn': ['T-B'],
      });

      expect(tA.usageSummary?.totalTokens, 12500);
      expect(formatTicketUsagePill(tA.usageSummary!), '12.5k tokens · \$0.04');
      expect(tB.isWaitingDeps, isTrue);
      expect(tB.displayPhaseLabel, '等待前置 (1)');
      expect(tC.isBacklog, isTrue);
      expect(tC.displayPhaseLabel, '积压中');

      final layers = computeDependencyLayers([tC, tA, tB]);
      expect(layers.length, 3);
      expect(layers[0].map((t) => t.id).toList(), ['T-A']);
      expect(layers[1].map((t) => t.id).toList(), ['T-B']);
      expect(layers[2].map((t) => t.id).toList(), ['T-C']);
    });
  });

  group('M1 Right Dock: monospace fonts & dock helpers', () {
    test('defaultMonoFontFamilyFor picks platform defaults', () {
      expect(
        defaultMonoFontFamilyFor(TargetPlatform.macOS, isWeb: false),
        'SF Mono',
      );
      expect(
        defaultMonoFontFamilyFor(TargetPlatform.iOS, isWeb: false),
        'SF Mono',
      );
      expect(
        defaultMonoFontFamilyFor(TargetPlatform.windows, isWeb: false),
        'Cascadia Mono',
      );
      expect(
        defaultMonoFontFamilyFor(TargetPlatform.linux, isWeb: false),
        'JetBrains Mono',
      );
      expect(
        defaultMonoFontFamilyFor(TargetPlatform.linux, isWeb: true),
        'ui-monospace',
      );
    });

    test('monoFontFallbackFor always appends CJK fallbacks', () {
      for (final platform in TargetPlatform.values) {
        final fallback = monoFontFallbackFor(platform, isWeb: false);
        expect(fallback, contains('Hiragino Sans GB'));
        expect(fallback, contains('Noto Sans CJK SC'));
        expect(
          fallback.indexOf('monospace') < fallback.indexOf('Hiragino Sans GB'),
          isTrue,
        );
      }
    });

    test('buildMonoTextStyle default and override behavior', () {
      final plain = buildMonoTextStyle(
        platform: TargetPlatform.macOS,
        isWeb: false,
      );
      expect(plain.fontFamily, 'SF Mono');
      expect(plain.fontSize, defaultMonoFontSize);
      expect(plain.fontFamilyFallback, contains('Menlo'));

      final custom = buildMonoTextStyle(
        fontFamilyOverride: '  Maple Mono NF  ',
        platform: TargetPlatform.macOS,
        isWeb: false,
      );
      expect(custom.fontFamily, 'Maple Mono NF');
      // Platform default is prepended ahead of the regular chain so a missing
      // custom font degrades to default rendering.
      expect(custom.fontFamilyFallback!.first, 'SF Mono');
      expect(custom.fontFamilyFallback, contains('Menlo'));
      expect(custom.fontFamilyFallback, contains('Hiragino Sans GB'));

      final empty = buildMonoTextStyle(
        fontFamilyOverride: '   ',
        platform: TargetPlatform.macOS,
        isWeb: false,
      );
      expect(empty.fontFamily, 'SF Mono');
    });

    test(
      'ShellLayoutCubit mono font family/size persist, clamp and reset',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final storage = ConnectionStorage(prefs);
        final cubit = ShellLayoutCubit(storage: storage);
        addTearDown(cubit.close);

        expect(cubit.state.monoFontFamily, isNull);
        expect(cubit.state.monoFontSize, defaultMonoFontSize);

        cubit.setMonoFontFamily('  JetBrains Mono  ');
        expect(cubit.state.monoFontFamily, 'JetBrains Mono');
        await Future<void>.delayed(Duration.zero);
        expect(storage.loadMonoFontFamily(), 'JetBrains Mono');

        cubit.setMonoFontFamily('   ');
        expect(cubit.state.monoFontFamily, isNull);
        await Future<void>.delayed(Duration.zero);
        expect(storage.loadMonoFontFamily(), isNull);

        cubit.setMonoFontSize(99);
        expect(cubit.state.monoFontSize, maxMonoFontSize);
        cubit.setMonoFontSize(1);
        expect(cubit.state.monoFontSize, minMonoFontSize);
        cubit.setMonoFontSize(16);
        expect(cubit.state.monoFontSize, 16);
        await Future<void>.delayed(Duration.zero);
        expect(storage.loadMonoFontSize(), 16);

        cubit.setMonoFontFamily('Menlo');
        cubit.resetMonoFont();
        expect(cubit.state.monoFontFamily, isNull);
        expect(cubit.state.monoFontSize, defaultMonoFontSize);
        await Future<void>.delayed(Duration.zero);
        expect(storage.loadMonoFontFamily(), isNull);
        expect(storage.loadMonoFontSize(), defaultMonoFontSize);

        // Restored from storage on construction.
        cubit.setMonoFontFamily('Fira Code');
        cubit.setMonoFontSize(18);
        await Future<void>.delayed(Duration.zero);
        final restored = ShellLayoutCubit(storage: storage);
        addTearDown(restored.close);
        expect(restored.state.monoFontFamily, 'Fira Code');
        expect(restored.state.monoFontSize, 18);
      },
    );

    test('ShellLayoutCubit rightInspectorWide toggle, drag reset, and 960 max width', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final cubit = ShellLayoutCubit(storage: ConnectionStorage(prefs));
      addTearDown(cubit.close);

      expect(ShellLayoutState.maxRightInspectorWidth, 960.0);
      expect(cubit.state.rightInspectorWide, isFalse);

      cubit.toggleRightInspectorWide();
      expect(cubit.state.rightInspectorWide, isTrue);
      cubit.setRightInspectorWide(false);
      expect(cubit.state.rightInspectorWide, isFalse);
      cubit.setRightInspectorWide(true);
      expect(cubit.state.rightInspectorWide, isTrue);

      // Manual drag resets wide mode.
      cubit.setRightInspectorWidth(400);
      expect(cubit.state.rightInspectorWide, isFalse);
      expect(cubit.state.rightInspectorWidth, 400.0);
    });

    test('resolveDefaultDockContext priority: ticket project > scope filter > first local > null', () {
      const projects = [
        ProjectView(name: 'alpha', kind: 'local', path: '/work/alpha'),
        ProjectView(name: 'beta', kind: 'git', gitUrl: 'https://x/beta.git'),
        ProjectView(name: 'gamma', kind: 'local', path: '/work/gamma'),
      ];

      // 1. Ticket project match wins.
      const ticket = TicketSummary(
        id: 'T-1',
        shortName: 't1',
        phase: TicketPhase.working,
        project: 'gamma',
      );
      final byTicket = resolveDefaultDockContext(
        selectedTicket: ticket,
        selectedProjectScope: 'alpha',
        projects: projects,
      );
      expect(byTicket.path, '/work/gamma');
      expect(byTicket.projectName, 'gamma');

      // 2. Scope filter match when no ticket.
      final byScope = resolveDefaultDockContext(
        selectedProjectScope: 'gamma',
        projects: projects,
      );
      expect(byScope.path, '/work/gamma');

      // 3. First local project fallback (beta is git, skipped).
      final firstLocal = resolveDefaultDockContext(projects: projects);
      expect(firstLocal.path, '/work/alpha');
      expect(firstLocal.projectName, 'alpha');

      // 4. Nothing configured.
      final empty = resolveDefaultDockContext(projects: const []);
      expect(empty.path, isNull);
      expect(empty.projectName, isNull);

      // git-only projects never match.
      final gitOnly = resolveDefaultDockContext(
        projects: const [
          ProjectView(name: 'beta', kind: 'git', gitUrl: 'https://x/b.git'),
        ],
      );
      expect(gitOnly.path, isNull);
    });

    RightPanelTab filesTab(
      String id, {
      String? rootPath,
      String? projectName,
      String? previewFilePath,
      int ordinal = 0,
    }) => RightPanelTab(
      id: id,
      kind: RightPanelTabKind.files,
      rootPath: rootPath,
      projectName: projectName,
      previewFilePath: previewFilePath,
      ordinal: ordinal,
    );

    RightPanelTab terminalTab(
      String id, {
      String? rootPath,
      String? projectName,
      String? oscTitle,
      String? customTitle,
      int ordinal = 0,
    }) => RightPanelTab(
      id: id,
      kind: RightPanelTabKind.terminal,
      rootPath: rootPath,
      projectName: projectName,
      oscTitle: oscTitle,
      customTitle: customTitle,
      ordinal: ordinal,
    );

    test('resolveRightPanelTabLabels context + simple files/terminal', () {
      final tabs = [
        RightPanelTab.context(),
        filesTab('f1', rootPath: '/work/superagent', ordinal: 1),
        terminalTab('t1', rootPath: '/work/superagent', ordinal: 1),
      ];
      final labels = resolveRightPanelTabLabels(tabs);
      expect(labels['context']!.title, '当前上下文');
      expect(labels['context']!.tooltip, contains('Token'));
      expect(labels['f1']!.title, 'superagent');
      expect(labels['t1']!.title, 'superagent');
      expect(labels['t1']!.tooltip, '终端 #1 · /work/superagent');
    });

    test(
      'resolveRightPanelTabLabels files preview uses project · file title',
      () {
        final tabs = [
          filesTab(
            'f1',
            rootPath: '/work/superagent',
            projectName: 'superagent',
            previewFilePath: '/work/superagent/lib/main.dart',
            ordinal: 1,
          ),
        ];
        final labels = resolveRightPanelTabLabels(tabs);
        expect(labels['f1']!.title, 'superagent · main.dart');
        expect(
          labels['f1']!.tooltip,
          '文件 · superagent · /work/superagent/lib/main.dart',
        );
      },
    );

    test('resolveRightPanelTabLabels files disambiguate same folder names via parent segments', () {
      final tabs = [
        filesTab('f1', rootPath: '/work/a/gui/widgets', ordinal: 1),
        filesTab('f2', rootPath: '/work/b/hub/widgets', ordinal: 2),
      ];
      final labels = resolveRightPanelTabLabels(tabs);
      expect(labels['f1']!.title, 'gui/widgets');
      expect(labels['f2']!.title, 'hub/widgets');
    });

    test(
      'resolveRightPanelTabLabels files identical paths get ordinal suffixes',
      () {
        final tabs = [
          filesTab('f1', rootPath: '/work/a/widgets', ordinal: 1),
          filesTab('f2', rootPath: '/work/a/widgets', ordinal: 2),
        ];
        final labels = resolveRightPanelTabLabels(tabs);
        expect(labels['f1']!.title, isNot(labels['f2']!.title));
        expect(labels['f1']!.title, contains('#1'));
        expect(labels['f2']!.title, contains('#2'));
      },
    );

    test('resolveRightPanelTabLabels multiple terminals numbered, custom rename locks title', () {
      final tabs = [
        terminalTab('t1', rootPath: '/work/superagent', ordinal: 1),
        terminalTab('t2', rootPath: '/work/superagent', ordinal: 2),
        terminalTab(
          't3',
          rootPath: '/work/superagent',
          customTitle: 'dev-server',
          ordinal: 3,
        ),
      ];
      var labels = resolveRightPanelTabLabels(tabs);
      expect(labels['t1']!.title, 'superagent #1');
      expect(labels['t2']!.title, 'superagent #2');
      expect(labels['t3']!.title, 'dev-server #3');

      // A single terminal keeps the bare context label.
      labels = resolveRightPanelTabLabels([
        terminalTab('t1', rootPath: '/work/superagent', ordinal: 1),
      ]);
      expect(labels['t1']!.title, 'superagent');

      // OSC title overrides the context label.
      labels = resolveRightPanelTabLabels([
        terminalTab(
          't1',
          rootPath: '/work/superagent',
          oscTitle: 'vim main.dart',
          ordinal: 1,
        ),
      ]);
      expect(labels['t1']!.title, 'vim main.dart');
      expect(labels['t1']!.tooltip, contains('vim main.dart'));

      // Two terminals with the same custom title are numbered too.
      labels = resolveRightPanelTabLabels([
        terminalTab('t1', customTitle: 'dev', ordinal: 1),
        terminalTab('t2', customTitle: 'dev', ordinal: 2),
      ]);
      expect(labels['t1']!.title, 'dev #1');
      expect(labels['t2']!.title, 'dev #2');
    });
  });

  group('code syntax highlighter', () {
    const base = TextStyle(fontSize: 13);
    const palette = CodeHighlightPalette(
      keyword: Color(0xFF7c3aed),
      string: Color(0xFF22863a),
      comment: Color(0xFF6a737d),
      number: Color(0xFFb45309),
      builtin: Color(0xFF005cc5),
    );

    test('detectCodeLanguage maps extensions', () {
      expect(detectCodeLanguage('main.dart'), 'dart');
      expect(detectCodeLanguage('hub.TS'.toLowerCase()), 'ts');
      expect(detectCodeLanguage('x.yaml'), 'yaml');
      expect(detectCodeLanguage('Makefile'), 'plain');
      expect(detectCodeLanguage('run.sh'), 'shell');
    });

    test('fileTypeIconAssetFor distinguishes languages per extension', () {
      // Every language family maps to its own themed SVG — the granularity
      // the user asked for over the previous per-category Lucide shapes.
      expect(fileTypeIconAssetFor('main.dart'), 'dart');
      expect(fileTypeIconAssetFor('hub.ts'), 'typescript');
      expect(fileTypeIconAssetFor('app.js'), 'javascript');
      expect(fileTypeIconAssetFor('widget.jsx'), 'react');
      expect(fileTypeIconAssetFor('widget.tsx'), 'react_ts');
      expect(fileTypeIconAssetFor('types.d.ts'), 'typescript-def');
      expect(fileTypeIconAssetFor('app.py'), 'python');
      expect(fileTypeIconAssetFor('lib.rs'), 'rust');
      expect(fileTypeIconAssetFor('main.go'), 'go');
      // Scripts, data, config and media each land on their own icon.
      expect(fileTypeIconAssetFor('run.sh'), 'console');
      expect(fileTypeIconAssetFor('deploy.ps1'), 'powershell');
      expect(fileTypeIconAssetFor('pubspec.yaml'), 'yaml');
      expect(fileTypeIconAssetFor('data.json'), 'json');
      expect(fileTypeIconAssetFor('notes.ipynb'), 'jupyter');
      expect(fileTypeIconAssetFor('Cargo.toml'), 'toml');
      expect(fileTypeIconAssetFor('README.md'), 'markdown');
      expect(fileTypeIconAssetFor('logo.png'), 'image');
      expect(fileTypeIconAssetFor('icon.svg'), 'svg');
      expect(fileTypeIconAssetFor('rows.csv'), 'table');
      expect(fileTypeIconAssetFor('hub.db'), 'database');
      expect(fileTypeIconAssetFor('release.zip'), 'zip');
      expect(fileTypeIconAssetFor('a.out.exe'), 'exe');
      expect(fileTypeIconAssetFor('deploy.pem'), 'key');
      expect(fileTypeIconAssetFor('cert.crt'), 'certificate');
      expect(fileTypeIconAssetFor('fix.patch'), 'diff');
      // Well-known names win over misleading or missing extensions.
      expect(fileTypeIconAssetFor('package-lock.json'), 'lock');
      expect(fileTypeIconAssetFor('pnpm-lock.yaml'), 'lock');
      expect(fileTypeIconAssetFor('bun.lockb'), 'lock');
      expect(fileTypeIconAssetFor('Dockerfile'), 'docker');
      expect(fileTypeIconAssetFor('docker-compose.yaml'), 'docker');
      expect(fileTypeIconAssetFor('Makefile'), 'makefile');
      expect(fileTypeIconAssetFor('LICENSE'), 'license');
      expect(fileTypeIconAssetFor('LICENSE.md'), 'license');
      expect(fileTypeIconAssetFor('go.mod'), 'go-mod');
      expect(fileTypeIconAssetFor('.gitignore'), 'git');
      // Hidden dotfiles read as config; unknown types and bare names stay
      // unmapped so the widget falls back to the Lucide glyphs.
      expect(fileTypeIconAssetFor('.env'), 'settings');
      expect(fileTypeIconAssetFor('.editorconfig'), 'settings');
      expect(fileTypeIconAssetFor('CHANGELOG'), isNull);
      expect(fileTypeIconAssetFor('data.xyz'), isNull);
      expect(fileTypeIconAssetFor('schema.proto'), isNull);
      // Case-insensitive.
      expect(fileTypeIconAssetFor('PHOTO.JPG'), 'image');
    });

    test('fileTypeIconFor lucide fallback covers what the SVG set does not', () {
      // Languages without a themed icon still read as code, not generic files.
      expect(fileTypeIconFor('schema.proto'), LucideIcons.fileCode2);
      expect(fileTypeIconFor('main.zig'), LucideIcons.fileCode2);
      expect(fileTypeIconFor('app.scala'), LucideIcons.fileCode2);
      // Hidden dotfiles read as config; unknown and extensionless stay generic.
      expect(fileTypeIconFor('.env'), LucideIcons.fileCog);
      expect(fileTypeIconFor('.gitignore'), LucideIcons.fileCog);
      expect(fileTypeIconFor('CHANGELOG'), LucideIcons.file);
      expect(fileTypeIconFor('data.xyz'), LucideIcons.file);
    });

    test('keywords, strings, comments and numbers get distinct colors', () {
      final spans = highlightCodeLine(
        'final x = "hi" // note 42',
        language: 'dart',
        baseStyle: base,
        palette: palette,
      );
      final keywordSpan = spans.firstWhere((s) => s.text == 'final');
      expect(keywordSpan.style!.color, palette.keyword);
      final stringSpan = spans.firstWhere(
        (s) => (s.text ?? '').contains('"hi"'),
      );
      expect(stringSpan.style!.color, palette.string);
      final commentSpan = spans.firstWhere(
        (s) => (s.text ?? '').contains('// note 42'),
      );
      expect(commentSpan.style!.color, palette.comment);
      // comment consumes rest of line, so no separate number span after it.
      final numLine = highlightCodeLine(
        'const n = 42;',
        language: 'ts',
        baseStyle: base,
        palette: palette,
      );
      final numSpan = numLine.firstWhere((s) => s.text == '42');
      expect(numSpan.style!.color, palette.number);
      // plain identifiers keep base style color (null here).
      final identLine = highlightCodeLine(
        'hello world',
        language: 'dart',
        baseStyle: base,
        palette: palette,
      );
      expect(identLine.every((s) => s.style!.color == null), isTrue);
    });

    test('python hash comments and shell keywords', () {
      final spans = highlightCodeLine(
        'x = 1 # trailing',
        language: 'python',
        baseStyle: base,
        palette: palette,
      );
      final commentSpan = spans.firstWhere(
        (s) => (s.text ?? '').startsWith('#'),
      );
      expect(commentSpan.style!.color, palette.comment);
      final shellSpans = highlightCodeLine(
        'echo done',
        language: 'shell',
        baseStyle: base,
        palette: palette,
      );
      expect(
        shellSpans.firstWhere((s) => s.text == 'echo').style!.color,
        palette.keyword,
      );
    });

    test('yaml keys colored, comments respected', () {
      final spans = highlightCodeLine(
        'name: value # note',
        language: 'yaml',
        baseStyle: base,
        palette: palette,
      );
      expect(spans.first.style!.color, palette.keyword);
      expect(spans.first.text, 'name');
      final commentSpan = spans.firstWhere(
        (s) => (s.text ?? '').contains('# note'),
      );
      expect(commentSpan.style!.color, palette.comment);
      final pureComment = highlightCodeLine(
        '# just a comment',
        language: 'yaml',
        baseStyle: base,
        palette: palette,
      );
      expect(pureComment.single.style!.color, palette.comment);
    });

    test('escaped quotes do not terminate strings early', () {
      final spans = highlightCodeLine(
        'final s = "a\\"b" + rest',
        language: 'dart',
        baseStyle: base,
        palette: palette,
      );
      final stringSpan = spans.firstWhere(
        (s) => (s.text ?? '').startsWith('"a'),
      );
      expect(stringSpan.text, '"a\\"b"');
    });

    test('formatFileSize human readable', () {
      expect(formatFileSize(512), '512 B');
      expect(formatFileSize(2048), '2.0 KB');
      expect(formatFileSize(3 * 1024 * 1024), '3.0 MB');
    });
  });

  test('handled_direct outcome is non-error with Chinese label', () {
    const snap = TicketUpdatesSnapshot(
      messages: [],
      cursor: 0,
      settled: true,
      outcome: 'handled_direct',
      reason: 'control_plane',
    );
    expect(formatOutcomeError(snap), isNull);
    expect(whyOutcomeLabel('handled_direct'), '主会话直接回复');
  });

  test('unsettled unknown/accepted outcomes are non-error while rejections format error', () {
    expect(
      formatOutcomeError(
        const TicketUpdatesSnapshot(outcome: 'unknown', settled: false),
      ),
      isNull,
    );
    expect(
      formatOutcomeError(
        const TicketUpdatesSnapshot(outcome: 'accepted', settled: false),
      ),
      isNull,
    );
    expect(
      formatOutcomeError(
        const TicketUpdatesSnapshot(
          outcome: 'not_admitted',
          reason: 'not_allowlisted',
          settled: true,
        ),
      ),
      '请求未被接纳（当前账号暂无执行任务权限）',
    );
    expect(
      formatOutcomeError(
        const TicketUpdatesSnapshot(
          outcome: 'eval_failed',
          reason: 'no_decision',
          settled: true,
        ),
      ),
      '主会话分单失败（未得出分单决策）',
    );
    expect(
      formatOutcomeError(
        const TicketUpdatesSnapshot(
          outcome: 'eval_failed',
          reason: 'model_error',
          detail: '429 quota exceeded',
          settled: true,
        ),
      ),
      '主会话分单失败（模型服务异常）：429 quota exceeded',
    );
    expect(
      formatOutcomeError(
        const TicketUpdatesSnapshot(
          outcome: 'filtered',
          reason: 'not_addressed',
          settled: true,
        ),
      ),
      '请求已被过滤（未提及机器人）',
    );
    expect(
      formatOutcomeError(
        const TicketUpdatesSnapshot(
          outcome: 'custom_outcome',
          reason: 'custom_reason',
          settled: true,
        ),
      ),
      '请求未被接纳：custom_outcome（custom_reason）',
    );
  });

  test(
    'ConversationItemView parses uiLinks and UiActionLink converts to event',
    () {
      final item = ConversationItemView.fromJson({
        'id': 42,
        'speaker': 'router',
        'author': 'router',
        'text': '已打开文件',
        'at': 1000,
        'uiLinks': [
          {
            'kind': 'open_file',
            'label': 'src/hub/hub.ts:50-60',
            'payload': {
              'path': '/repo/src/hub/hub.ts',
              'project': 'superagent',
              'startLine': 50,
              'endLine': 60,
            },
          },
        ],
      });
      expect(item.uiLinks, hasLength(1));
      expect(item.uiLinks.first.kind, 'open_file');
      expect(item.uiLinks.first.label, 'src/hub/hub.ts:50-60');
      final ev = item.uiLinks.first.toEvent(actionId: 'a-1');
      expect(ev.actionId, 'a-1');
      expect(ev.payload['startLine'], 50);
    },
  );

  test('RightDockCubit.openFilePreview reuses existing tab and increments openSeq for line highlights', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final conn = ConnectionBloc(storage: ConnectionStorage(prefs));
    final dock = RightDockCubit(connection: conn);

    final first = dock.openFilePreview(
      path: '/repo/src/hub/hub.ts',
      projectName: 'superagent',
      rootPath: '/repo',
      startLine: 10,
      endLine: 20,
    );
    expect(first, isNotNull);
    expect(first!.highlightStartLine, 10);
    expect(first.highlightEndLine, 20);
    expect(first.openSeq, 1);
    expect(dock.state.tabs.length, 1);

    final second = dock.openFilePreview(
      path: '/repo/src/hub/hub.ts',
      projectName: 'superagent',
      rootPath: '/repo',
      startLine: 50,
      endLine: 60,
    );
    expect(second!.id, first.id);
    expect(second.highlightStartLine, 50);
    expect(second.highlightEndLine, 60);
    expect(second.openSeq, 2);
    expect(dock.state.tabs.length, 1);

    await dock.close();
    await conn.close();
  });

  test('ConversationItemView parses proposalCard and actionReceipts', () {
    final item = ConversationItemView.fromJson({
      'id': 88,
      'speaker': 'router',
      'author': 'router',
      'text': '已生成提案',
      'at': 2000,
      'proposalCard': {
        'proposalId': 'prop_abc123',
        'domain': 'roles',
        'action': 'upsert',
        'riskLevel': 'L2',
        'status': 'pending',
        'summary': '更新角色 @coder',
        'diff': {
          'items': [
            {'field': 'model', 'before': 'sonnet', 'after': 'opus'},
            {'field': 'prompt', 'snippet': '+ Read AGENTS.md first.'},
          ],
          'warnings': ['后续新工单生效'],
        },
        'createdAt': 1000,
        'expiresAt': 601000,
      },
      'actionReceipts': [
        {
          'domain': 'projects',
          'action': 'upsert',
          'target': 'billing',
          'summary': '已新增项目 billing',
          'navSection': 'projects',
        },
      ],
    });
    expect(item.allProposalCards, hasLength(1));
    expect(item.allProposalCards.first.proposalId, 'prop_abc123');
    expect(item.allProposalCards.first.sourceTicketId, isNull);
    expect(item.allProposalCards.first.diff.items, hasLength(2));
    expect(item.allProposalCards.first.diff.warnings, ['后续新工单生效']);
    expect(item.actionReceipts, hasLength(1));
    expect(item.actionReceipts.first.navSection, 'projects');

    // Top-level sourceTicketId and fallback from diff.sourceTicketId both parse.
    final fromTop = ControlProposalCardMeta.fromJson({
      'proposalId': 'prop_src_1',
      'domain': 'roles',
      'action': 'upsert',
      'riskLevel': 'L2',
      'status': 'pending',
      'summary': '更新角色 @coder',
      'sourceTicketId': 'T-wf-1',
    });
    expect(fromTop.sourceTicketId, 'T-wf-1');
    expect(fromTop.copyWith(status: 'applied').sourceTicketId, 'T-wf-1');

    final fromDiff = ControlProposalCardMeta.fromJson({
      'proposalId': 'prop_src_2',
      'domain': 'roles',
      'action': 'upsert',
      'riskLevel': 'L2',
      'status': 'pending',
      'summary': '更新角色 @coder',
      'diff': {'items': [], 'sourceTicketId': 'T-wf-2'},
    });
    expect(fromDiff.sourceTicketId, 'T-wf-2');
  });

  test('RightDockCubit.openTerminalTab sets pendingCommand and reuses matching cwd tab', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final conn = ConnectionBloc(storage: ConnectionStorage(prefs));
    final dock = RightDockCubit(connection: conn);

    final first = dock.openTerminalTab(
      cwd: '/repo/billing',
      projectName: 'billing',
      runCommand: 'npm test',
    );
    expect(first, isNotNull);
    expect(first!.pendingCommand, 'npm test');
    expect(first.pendingCommandSeq, 1);

    final second = dock.openTerminalTab(
      cwd: '/repo/billing',
      projectName: 'billing',
      runCommand: 'npm run build',
    );
    expect(second!.id, first.id);
    expect(second.pendingCommand, 'npm run build');
    expect(second.pendingCommandSeq, 2);

    await dock.close();
    await conn.close();
  });

  // --- Batch 2 visual overhaul regression tests (DESIGN.md tokens & layout) ---

  group('AppVisualTokens', () {
    test('light and dark palettes expose the DESIGN.md surfaces', () {
      expect(AppVisualTokens.light.sidebar, const Color(0xFFF9F9F8));
      expect(AppVisualTokens.light.canvas, const Color(0xFFFFFFFF));
      expect(AppVisualTokens.dark.canvas, const Color(0xFF0D0D0D));
      expect(AppVisualTokens.dark.userBubble, const Color(0xFF1C1C1F));
      expect(AppVisualTokens.light.userBubble, const Color(0xFFF4F4F5));
      expect(AppVisualTokens.light.actionBg, const Color(0xFF18181B));
      expect(AppVisualTokens.dark.actionBg, const Color(0xFFFFFFFF));
      expect(AppVisualTokens.light.hairline, const Color(0xFFE4E4E7));
      expect(AppVisualTokens.dark.hairline, const Color(0xFF27272A));
      expect(AppVisualTokens.readingMaxWidth, 768.0);
      expect(AppVisualTokens.headerHeight, 52.0);
      expect(AppVisualTokens.macOsTrafficLightsInset, 76.0);
    });

    test('lerp interpolates surface colors between light and dark', () {
      final mid = AppVisualTokens.light.lerp(AppVisualTokens.dark, 0.5);
      expect(
        mid.canvas,
        Color.lerp(const Color(0xFFFFFFFF), const Color(0xFF0D0D0D), 0.5),
      );
      expect(
        mid.userBubble,
        Color.lerp(const Color(0xFFF4F4F5), const Color(0xFF1C1C1F), 0.5),
      );
      final atZero = AppVisualTokens.light.lerp(AppVisualTokens.dark, 0);
      expect(atZero.canvas, const Color(0xFFFFFFFF));
    });

    testWidgets(
      'context.visualTokens falls back safely without a mounted extension',
      (tester) async {
        late AppVisualTokens resolved;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                resolved = context.visualTokens;
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        // Default light MaterialApp brightness falls back to the light palette.
        expect(resolved.canvas, const Color(0xFFFFFFFF));
        expect(resolved.sidebar, const Color(0xFFF9F9F8));
      },
    );
  });

  group('ShellLayoutCubit right inspector default & persistence', () {
    test('rightInspectorOpen defaults to collapsed', () {
      final cubit = ShellLayoutCubit();
      addTearDown(cubit.close);
      expect(cubit.state.rightInspectorOpen, isFalse);
      expect(cubit.state.leftSidebarWidth, 240.0);
      expect(cubit.state.rightInspectorWidth, 320.0);
    });

    test(
      'rightInspectorOpen persists across restarts via ConnectionStorage',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final storage = ConnectionStorage(prefs);

        final first = ShellLayoutCubit(storage: storage);
        addTearDown(first.close);
        expect(first.state.rightInspectorOpen, isFalse);
        first.openInspector();
        expect(first.state.rightInspectorOpen, isTrue);
        await first.close();

        final restored = ShellLayoutCubit(storage: storage);
        expect(restored.state.rightInspectorOpen, isTrue);
        await restored.close();

        final prefs2 = await SharedPreferences.getInstance();
        final storage2 = ConnectionStorage(prefs2);
        await storage2.saveRightInspectorOpen(false);
        final collapsed = ShellLayoutCubit(storage: storage2);
        addTearDown(collapsed.close);
        expect(collapsed.state.rightInspectorOpen, isFalse);
      },
    );
  });

  group('MacOsWindowDragArea & CenterStageHeader clicks', () {
    testWidgets(
      'header buttons remain clickable under macOS chrome while empty space drags and double-taps zoom',
      (tester) async {
        debugMacOsDesktopChromeOverride = true;
        addTearDown(() => debugMacOsDesktopChromeOverride = null);

        const dragChannel = MethodChannel('superagent/window_drag');
        final dragCalls = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(dragChannel, (call) async {
              dragCalls.add(call.method);
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(dragChannel, null);
        });

        final layoutCubit = ShellLayoutCubit();
        addTearDown(layoutCubit.close);

        await tester.binding.setSurfaceSize(const Size(1200, 120));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          BlocProvider<ShellLayoutCubit>.value(
            value: layoutCubit,
            child: MaterialApp(
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: Scaffold(
                  body: BlocBuilder<ShellLayoutCubit, ShellLayoutState>(
                    builder: (context, layout) => CenterStageHeader(
                      layout: layout,
                      conn: const HubConnectionState(),
                      gov: const GovernanceState(),
                      insights: const InsightsState(),
                      board: const TicketBoardState(),
                      sizeClass: WindowSizeClass.expanded,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        expect(layoutCubit.state.mainSessionNeedsAttentionOnly, isFalse);
        expect(layoutCubit.state.rightInspectorOpen, isFalse);

        // Clicking the filter pills and right-inspector toggle must update
        // ShellLayoutCubit and must not trigger window_drag.
        await tester.tap(
          find.byKey(const Key('shell.header.filterNeedsAttention')),
        );
        await tester.pump();
        expect(layoutCubit.state.mainSessionNeedsAttentionOnly, isTrue);
        expect(dragCalls, isEmpty);

        await tester.tap(find.byKey(const Key('shell.header.filterAll')));
        await tester.pump();
        expect(layoutCubit.state.mainSessionNeedsAttentionOnly, isFalse);
        expect(dragCalls, isEmpty);

        await tester.tap(
          find.byKey(const Key('shell.toggleRightInspectorButton')),
        );
        await tester.pump();
        expect(layoutCubit.state.rightInspectorOpen, isTrue);
        expect(dragCalls, isEmpty);

        // Dragging and double-tapping empty header space still invoke
        // superagent/window_drag.
        final headerRect = tester.getRect(
          find.byKey(const Key('shell.centerStageHeader')),
        );
        final emptyPoint = Offset(headerRect.center.dx, headerRect.center.dy);

        await tester.dragFrom(emptyPoint, const Offset(30, 0));
        await tester.pump();
        expect(dragCalls, contains('startDrag'));

        dragCalls.clear();
        await tester.tapAt(emptyPoint);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(emptyPoint);
        await tester.pumpAndSettle();
        expect(dragCalls, contains('toggleZoom'));
      },
    );

    testWidgets(
      'two-finger trackpad pan/scroll on header does not invoke startDrag',
      (tester) async {
        debugMacOsDesktopChromeOverride = true;
        addTearDown(() => debugMacOsDesktopChromeOverride = null);

        const dragChannel = MethodChannel('superagent/window_drag');
        final dragCalls = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(dragChannel, (call) async {
              dragCalls.add(call.method);
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(dragChannel, null);
        });

        final layoutCubit = ShellLayoutCubit();
        addTearDown(layoutCubit.close);

        await tester.binding.setSurfaceSize(const Size(1200, 120));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          BlocProvider<ShellLayoutCubit>.value(
            value: layoutCubit,
            child: MaterialApp(
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: Scaffold(
                  body: BlocBuilder<ShellLayoutCubit, ShellLayoutState>(
                    builder: (context, layout) => CenterStageHeader(
                      layout: layout,
                      conn: const HubConnectionState(),
                      gov: const GovernanceState(),
                      insights: const InsightsState(),
                      board: const TicketBoardState(),
                      sizeClass: WindowSizeClass.expanded,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        final headerRect = tester.getRect(
          find.byKey(const Key('shell.centerStageHeader')),
        );
        final emptyPoint = headerRect.center;

        final trackpad = await tester.startGesture(
          emptyPoint,
          kind: PointerDeviceKind.trackpad,
        );
        await trackpad.moveBy(const Offset(30, 0));
        await tester.pump();
        await trackpad.moveBy(const Offset(0, 30));
        await tester.pump();
        await trackpad.up();
        await tester.pump();
        expect(dragCalls, isEmpty);

        final mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryButton,
        );
        await mouse.down(emptyPoint);
        await mouse.moveBy(const Offset(30, 0));
        await tester.pump();
        await mouse.up();
        await mouse.removePointer();
        await tester.pumpAndSettle();
        expect(dragCalls, contains('startDrag'));
      },
    );
  });

  group('Handback approval phase labels & AttentionDecisionBar', () {
    test('TicketSummary.displayPhaseLabel formats handback_routing and pending_approval', () {
      const routing = TicketSummary(
        id: 'T-hb-1',
        shortName: 'hb-1',
        phase: TicketPhase.working,
        statusReason: 'handback_routing',
      );
      const pendingApproval = TicketSummary(
        id: 'T-hb-2',
        shortName: 'hb-2',
        phase: TicketPhase.personReview,
        statusReason: 'pending_approval',
      );
      const normalReview = TicketSummary(
        id: 'T-hb-3',
        shortName: 'hb-3',
        phase: TicketPhase.personReview,
      );

      expect(routing.isHandbackRouting, isTrue);
      expect(routing.displayPhaseLabel, '生成审批中');
      expect(pendingApproval.isPendingApproval, isTrue);
      expect(pendingApproval.displayPhaseLabel, '待审批');
      expect(normalReview.isPendingApproval, isFalse);
      expect(normalReview.displayPhaseLabel, '待验收');
    });

    testWidgets('AttentionDecisionBar shows pending approval guidance', (
      tester,
    ) async {
      const pendingApproval = TicketSummary(
        id: 'T-hb-2',
        shortName: 'hb-2',
        phase: TicketPhase.personReview,
        statusReason: 'pending_approval',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [AppVisualTokens.light]),
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: const Scaffold(
              body: AttentionDecisionBar(ticket: pendingApproval),
            ),
          ),
        ),
      );

      expect(
        find.textContaining('待审批：请在主会话确认卡片中审批变更提案（确认后工单将自动结束）'),
        findsOneWidget,
      );
      final openProposalBtn = tester.widget<SaButton>(
        find.byKey(const Key('shell.attentionOpenProposalButton')),
      );
      final closeBtn = tester.widget<SaButton>(
        find.byKey(const Key('shell.attentionApproveButton')),
      );
      final archiveBtn = tester.widget<SaButton>(
        find.byKey(const Key('shell.attentionArchiveButton')),
      );
      expect(openProposalBtn.variant, SaButtonVariant.primary);
      expect(closeBtn.variant, SaButtonVariant.outline);
      expect(archiveBtn.variant, SaButtonVariant.outline);
      expect(find.text('前往主会话审批'), findsOneWidget);
      expect(find.text('直接结束'), findsOneWidget);
      expect(find.text('归档'), findsOneWidget);
      expect(find.text('验收通过并结束'), findsNothing);

      // Tapping without MainSessionBloc/ShellLayoutCubit providers stays safe.
      await tester.tap(
        find.byKey(const Key('shell.attentionOpenProposalButton')),
      );
      await tester.pumpAndSettle();
    });

    testWidgets(
      'AttentionDecisionBar jumps to matching pending proposal message and falls back to workbench when unloaded',
      (tester) async {
        const pendingApproval = TicketSummary(
          id: 'T-hb-2',
          shortName: 'hb-2',
          phase: TicketPhase.personReview,
          statusReason: 'pending_approval',
        );
        final fakeWithProposal = FakeTransport(
          initialConversation: const [
            ConversationItemView(
              id: 41,
              speaker: 'router',
              author: 'router',
              text: 'older approved proposal',
              at: 1000,
              proposalCard: ControlProposalCardMeta(
                proposalId: 'Prop-old',
                domain: 'projects',
                action: 'update',
                riskLevel: 'L2',
                status: 'approved',
                summary: 'Old approved change',
                sourceTicketId: 'T-hb-2',
              ),
            ),
            ConversationItemView(
              id: 42,
              speaker: 'router',
              author: 'router',
              text: 'active pending proposal',
              at: 2000,
              proposalCard: ControlProposalCardMeta(
                proposalId: 'Prop-active',
                domain: 'projects',
                action: 'update',
                riskLevel: 'L2',
                status: 'pending',
                summary: 'Update gateway rate limit',
                sourceTicketId: 'T-hb-2',
              ),
            ),
          ],
        );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) =>
              fakeWithProposal,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        final layoutCubit = ShellLayoutCubit();
        addTearDown(() {
          mainSession.close();
          detail.close();
          board.close();
          layoutCubit.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));
        expect(mainSession.state.conversationItems.length, 2);

        layoutCubit.openWork();
        expect(layoutCubit.state.section, NavSection.work);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: mainSession),
              BlocProvider.value(value: layoutCubit),
            ],
            child: MaterialApp(
              theme: ThemeData(extensions: const [AppVisualTokens.light]),
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: const Scaffold(
                  body: AttentionDecisionBar(ticket: pendingApproval),
                ),
              ),
            ),
          ),
        );

        await tester.tap(
          find.byKey(const Key('shell.attentionOpenProposalButton')),
        );
        await tester.pumpAndSettle();

        expect(layoutCubit.state.section, NavSection.workbench);
        expect(layoutCubit.state.pendingMainSessionJump?.targetId, 'conv:42');

        // When no pending proposal matches the ticket, fall back to workbench.
        const unmatchedTicket = TicketSummary(
          id: 'T-hb-unloaded',
          shortName: 'hb-unloaded',
          phase: TicketPhase.personReview,
          statusReason: 'pending_approval',
        );
        layoutCubit.openWork();
        expect(layoutCubit.state.section, NavSection.work);
        expect(layoutCubit.state.pendingMainSessionJump, isNull);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: mainSession),
              BlocProvider.value(value: layoutCubit),
            ],
            child: MaterialApp(
              theme: ThemeData(extensions: const [AppVisualTokens.light]),
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: const Scaffold(
                  body: AttentionDecisionBar(ticket: unmatchedTicket),
                ),
              ),
            ),
          ),
        );

        await tester.tap(
          find.byKey(const Key('shell.attentionOpenProposalButton')),
        );
        await tester.pumpAndSettle();

        expect(layoutCubit.state.section, NavSection.workbench);
        expect(layoutCubit.state.pendingMainSessionJump, isNull);
      },
    );

    testWidgets(
      'AttentionDecisionBar preserves primary approve button for normal personReview tickets',
      (tester) async {
        const normalReview = TicketSummary(
          id: 'T-hb-3',
          shortName: 'hb-3',
          phase: TicketPhase.personReview,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: const Scaffold(
                body: AttentionDecisionBar(ticket: normalReview),
              ),
            ),
          ),
        );

        expect(
          find.byKey(const Key('shell.attentionOpenProposalButton')),
          findsNothing,
        );
        final approveBtn = tester.widget<SaButton>(
          find.byKey(const Key('shell.attentionApproveButton')),
        );
        expect(approveBtn.variant, SaButtonVariant.primary);
        expect(find.text('验收通过并结束'), findsOneWidget);
        expect(find.text('归档'), findsOneWidget);
      },
    );

    testWidgets(
      'AttentionDecisionBar requires confirmation before dispatching close or archive on pending-approval tickets',
      (tester) async {
        const pendingApproval = TicketSummary(
          id: 'T-hb-guard',
          shortName: 'hb-guard',
          phase: TicketPhase.personReview,
          statusReason: 'pending_approval',
        );
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        addTearDown(() {
          detail.close();
          board.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
            ],
            child: MaterialApp(
              theme: ThemeData(extensions: const [AppVisualTokens.light]),
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: const Scaffold(
                  body: AttentionDecisionBar(ticket: pendingApproval),
                ),
              ),
            ),
          ),
        );

        // Close button requires confirmation.
        await tester.tap(find.byKey(const Key('shell.attentionApproveButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(fake.calls, isNot(contains('close:T-hb-guard')));

        await tester.tap(find.byKey(const Key('shell.attentionApproveButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('close:T-hb-guard'));

        // Archive button requires confirmation.
        await tester.tap(find.byKey(const Key('shell.attentionArchiveButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(fake.calls, isNot(contains('archive:T-hb-guard')));

        await tester.tap(find.byKey(const Key('shell.attentionArchiveButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('archive:T-hb-guard'));
      },
    );
  });

  group('Board UI formatting & card anatomy', () {
    test('formatCompactElapsed formats relative durations cleanly', () {
      final now = DateTime.utc(2026, 12, 9, 12, 0, 0);
      expect(formatCompactElapsed(null, now: now), isNull);
      expect(formatCompactElapsed(0, now: now), isNull);
      expect(
        formatCompactElapsed(
          now.subtract(const Duration(seconds: 30)).millisecondsSinceEpoch,
          now: now,
        ),
        '<1m',
      );
      expect(
        formatCompactElapsed(
          now.subtract(const Duration(minutes: 14)).millisecondsSinceEpoch,
          now: now,
        ),
        '14m',
      );
      expect(
        formatCompactElapsed(
          now.subtract(const Duration(hours: 3)).millisecondsSinceEpoch,
          now: now,
        ),
        '3h',
      );
      expect(
        formatCompactElapsed(
          now.subtract(const Duration(days: 5)).millisecondsSinceEpoch,
          now: now,
        ),
        '5d',
      );
    });

    test(
      'parseFollowedLinkRef extracts GitHub PR, GitLab MR, and Issue refs',
      () {
        expect(
          parseFollowedLinkRef(
            const FollowedLink(
              url: 'https://github.com/acme/billing/pull/481',
              closed: false,
            ),
          ),
          (ref: '#481', stateLabel: 'open', isPr: true),
        );
        expect(
          parseFollowedLinkRef(
            const FollowedLink(
              url: 'https://github.com/acme/billing/pull/476/files',
              closed: true,
            ),
          ),
          (ref: '#476', stateLabel: 'closed', isPr: true),
        );
        expect(
          parseFollowedLinkRef(
            const FollowedLink(
              url: 'https://gitlab.example.com/acme/app/-/merge_requests/42',
              closed: false,
            ),
          ),
          (ref: '!42', stateLabel: 'open', isPr: true),
        );
        expect(
          parseFollowedLinkRef(
            const FollowedLink(
              url: 'https://github.com/acme/billing/issues/99',
              closed: false,
            ),
          ),
          (ref: '#99', stateLabel: 'open', isPr: false),
        );
        expect(
          parseFollowedLinkRef(
            const FollowedLink(url: 'https://example.com/docs', closed: false),
          ),
          isNull,
        );
      },
    );

    testWidgets(
      'BoardStage renders structured cards with PR ref, live activity, alert status, and elapsed time in dark & light themes',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        final connBloc = ConnectionBloc(storage: storage);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final scrollController = ScrollController();
        addTearDown(() {
          scrollController.dispose();
          boardCubit.close();
          connBloc.close();
          layoutCubit.close();
        });

        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final boardState = TicketBoardState(
          tickets: [
            TicketSummary(
              id: 'T-w1',
              shortName: 'metering-api',
              title: 'Meter API calls per workspace',
              project: 'billing-service',
              role: 'coder',
              phase: TicketPhase.working,
              updatedAt: nowMs - const Duration(minutes: 2).inMilliseconds,
            ),
            TicketSummary(
              id: 'T-p1',
              shortName: 'checkout-flake',
              title: 'Fix the flaky checkout test',
              project: 'billing-service',
              role: 'reviewer',
              phase: TicketPhase.personFailed,
              statusDetail: 'CI failed · e2e (chrome)',
              follows: const [
                FollowedLink(
                  url: 'https://github.com/acme/billing/pull/479',
                  closed: false,
                ),
              ],
              updatedAt: nowMs - const Duration(minutes: 9).inMilliseconds,
            ),
            TicketSummary(
              id: 'T-e1',
              shortName: 'drop-legacy-plans',
              title: 'Drop the legacy plans table',
              project: 'billing-service',
              role: 'coder',
              phase: TicketPhase.ended,
              endedReason: 'ready',
              follows: const [
                FollowedLink(
                  url: 'https://github.com/acme/billing/pull/476',
                  closed: false,
                ),
              ],
              updatedAt: nowMs - const Duration(minutes: 22).inMilliseconds,
            ),
          ],
          activities: {
            'T-w1': [
              TicketActivity(
                id: 1,
                assignmentId: 'A-1',
                kind: 'text',
                text: 'Editing metering.go',
                at: nowMs - const Duration(minutes: 1).inMilliseconds,
              ),
            ],
          },
        );
        const govState = GovernanceState(
          roles: [
            RoleView(
              name: 'coder',
              avatar: '🧑‍💻',
              collaboration: 'solo',
              prompt: 'Code.',
              providerName: 'anthropic',
              providerKind: 'approved_saas',
              modelId: 'm1',
            ),
            RoleView(
              name: 'reviewer',
              avatar: '🔍',
              collaboration: 'review',
              prompt: 'Review.',
              providerName: 'anthropic',
              providerKind: 'approved_saas',
              modelId: 'm1',
            ),
          ],
        );

        for (final isDark in [true, false]) {
          await tester.pumpWidget(
            MultiBlocProvider(
              providers: [
                BlocProvider.value(value: layoutCubit),
                BlocProvider.value(value: connBloc),
                BlocProvider.value(value: boardCubit),
              ],
              child: MaterialApp(
                theme: ThemeData(
                  brightness: isDark ? Brightness.dark : Brightness.light,
                  extensions: [
                    isDark ? AppVisualTokens.dark : AppVisualTokens.light,
                  ],
                ),
                home: AppTheme(
                  data: buildSystemCjkTheme(dark: isDark),
                  child: Scaffold(
                    body: SizedBox(
                      width: 1280,
                      height: 760,
                      child: BoardStage(
                        board: boardState,
                        gov: govState,
                        scrollController: scrollController,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);
          expect(find.text('Editing metering.go'), findsOneWidget);
          expect(find.text('CI failed · e2e (chrome)'), findsOneWidget);
          expect(find.text('#479'), findsOneWidget);
          expect(find.text('#476'), findsOneWidget);
          expect(find.text('已完成'), findsOneWidget);
          expect(find.text('1m'), findsOneWidget);
          expect(find.text('9m'), findsOneWidget);
          expect(find.text('22m'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );
  });

  group('Attention summary, compact TicketListTile, and Quiet timeline folding', () {
    test('computeAttentionSummary deduplicates, skips snoozed/superseded/agent/archived items, and computes hidden counts', () {
      const now = 1700000000000;
      final tickets = [
        const TicketSummary(
          id: 'T-1',
          shortName: 't1',
          project: 'app',
          phase: TicketPhase.personReview,
        ),
        const TicketSummary(
          id: 'T-2',
          shortName: 't2',
          project: 'app',
          phase: TicketPhase.personAnswer,
          snoozedUntil: now + 3600000,
        ),
        const TicketSummary(
          id: 'T-3',
          shortName: 't3',
          project: 'app',
          phase: TicketPhase.ended,
        ),
        const TicketSummary(
          id: 'T-4',
          shortName: 't4',
          project: 'web',
          phase: TicketPhase.personBlocked,
        ),
        const TicketSummary(
          id: 'T-work',
          shortName: 'twork',
          project: 'web',
          phase: TicketPhase.working,
        ),
      ];
      final plans = [
        const PlanSummary(
          id: 10,
          slug: 'p10',
          title: 'Plan 10',
          status: PlanStatus.pendingReview,
          project: 'app',
        ),
        const PlanSummary(
          id: 11,
          slug: 'p11',
          title: 'Plan 11',
          status: PlanStatus.needsAttention,
          project: 'web',
          snoozedUntil: now + 3600000,
        ),
        const PlanSummary(
          id: 12,
          slug: 'p12',
          title: 'Plan 12',
          status: PlanStatus.archived,
          project: 'app',
        ),
      ];
      final conversation = [
        const ConversationItemView(
          id: 1,
          speaker: 'router',
          author: 'router',
          text: 'q1',
          at: now,
          questionCard: QuestionCardMeta(
            questionId: 'Q-1',
            callerKind: 'router',
            ticketId: 'T-1',
            questions: [QuestionItemMeta(id: 'q', prompt: 'Pick')],
          ),
        ),
        const ConversationItemView(
          id: 2,
          speaker: 'router',
          author: 'router',
          text: 'q1-dup',
          at: now + 1,
          questionCard: QuestionCardMeta(
            questionId: 'Q-1',
            callerKind: 'router',
            ticketId: 'T-1',
            questions: [QuestionItemMeta(id: 'q', prompt: 'Pick')],
          ),
        ),
        const ConversationItemView(
          id: 3,
          speaker: 'router',
          author: 'router',
          text: 'q-agent',
          at: now + 2,
          questionCard: QuestionCardMeta(
            questionId: 'Q-agent',
            callerKind: 'plan',
            targetKind: 'router',
            planId: 10,
            questions: [QuestionItemMeta(id: 'q', prompt: 'Router only')],
          ),
        ),
        const ConversationItemView(
          id: 4,
          speaker: 'router',
          author: 'router',
          text: 'q-snoozed',
          at: now + 3,
          questionCard: QuestionCardMeta(
            questionId: 'Q-snoozed',
            callerKind: 'router',
            ticketId: 'T-1',
            snoozedUntil: now + 60000,
            questions: [QuestionItemMeta(id: 'q', prompt: 'Later')],
          ),
        ),
        const ConversationItemView(
          id: 5,
          speaker: 'router',
          author: 'router',
          text: 'proposal-on-person-ticket',
          at: now + 4,
          proposalCard: ControlProposalCardMeta(
            proposalId: 'Prop-1',
            domain: 'projects',
            action: 'add',
            riskLevel: 'L1',
            status: 'pending',
            summary: 'Add project',
            sourceTicketId: 'T-4',
          ),
        ),
        const ConversationItemView(
          id: 6,
          speaker: 'role',
          author: 'coder',
          text: 'stale archived plan card',
          at: now + 5,
          planCard: PlanCardMeta(
            planId: 12,
            slug: 'p12',
            title: 'Plan 12',
            status: PlanStatus.pendingReview,
            version: 1,
            stepCount: 1,
            roles: ['coder'],
            project: 'app',
          ),
        ),
        const ConversationItemView(
          id: 7,
          speaker: 'router',
          author: 'router',
          text: 'standalone router question',
          at: now + 6,
          questionCard: QuestionCardMeta(
            questionId: 'Q-standalone',
            callerKind: 'router',
            questions: [QuestionItemMeta(id: 'q', prompt: 'Standalone?')],
          ),
        ),
        const ConversationItemView(
          id: 8,
          speaker: 'router',
          author: 'router',
          text: 'proposal on working ticket',
          at: now + 7,
          proposalCard: ControlProposalCardMeta(
            proposalId: 'Prop-work',
            domain: 'roles',
            action: 'update',
            riskLevel: 'L2',
            status: 'pending',
            summary: 'Update role',
            sourceTicketId: 'T-work',
          ),
        ),
        const ConversationItemView(
          id: 9,
          speaker: 'router',
          author: 'router',
          text: 'stale question on ended ticket',
          at: now + 8,
          questionCard: QuestionCardMeta(
            questionId: 'Q-ended',
            callerKind: 'role',
            ticketId: 'T-3',
            questions: [QuestionItemMeta(id: 'q', prompt: 'Old')],
          ),
        ),
      ];

      final summary = computeAttentionSummary(
        tickets: tickets,
        plans: plans,
        conversationItems: conversation,
        pendingPlanHumanQuestionCounts: const {10: 1, 12: 2},
        nowMs: now,
      );

      // Unique active attention keys:
      // plan:10 (app), ticket:T-1 (app), ticket:T-4 (web),
      // question:Q-standalone (no project), proposal:Prop-work (web).
      // Deduplicated away: question:Q-1 (covered by ticket:T-1),
      // proposal:Prop-1 (covered by ticket:T-4),
      // plan_question:10:0 (covered by plan:10), Q-ended (T-3 ended).
      expect(summary.totalCount, 5);
      expect(summary.countForProject('app'), 2);
      expect(summary.countForProject('web'), 2);
      expect(summary.hiddenInOtherProjects('app'), 2);
      expect(summary.hiddenInOtherProjects('web'), 2);
      expect(summary.hiddenInOtherProjects(null), 0);

      final filteredTickets = [tickets.first];
      expect(
        hiddenAttentionBySearch(
          tickets,
          filteredTickets,
          allPlans: plans,
          filteredPlans: [plans.first],
          projectScope: 'app',
          nowMs: now,
        ),
        0, // T-2 is snoozed, T-3 ended, T-4 is in web, Plan 10 visible
      );
      expect(
        hiddenAttentionBySearch(
          tickets,
          const [],
          allPlans: plans,
          filteredPlans: const [],
          projectScope: 'app',
          nowMs: now,
        ),
        2, // T-1 + Plan 10 hidden by search
      );
    });

    test('computeAttentionSummary deduplicates planningTicketId on active and snoozed plans and counts executing plans with human questions once', () {
      const now = 1700000000000;
      final tickets = [
        const TicketSummary(
          id: 'T-legacy-12',
          shortName: 'cleanup',
          project: 'plan_orchestrator',
          phase: TicketPhase.personAnswer,
        ),
        const TicketSummary(
          id: 'T-legacy-15',
          shortName: 'snoozed-draft',
          project: 'plan_orchestrator',
          phase: TicketPhase.personAnswer,
        ),
        const TicketSummary(
          id: 'T-normal',
          shortName: 'normal',
          project: 'oncall-lead',
          phase: TicketPhase.personReview,
        ),
      ];
      final plans = [
        const PlanSummary(
          id: 12,
          slug: 'release-slot-1',
          title: 'Plan 12',
          status: PlanStatus.pendingAcceptance,
          project: 'plan_orchestrator',
          planningTicketId: 'T-legacy-12',
        ),
        const PlanSummary(
          id: 15,
          slug: 'snoozed-plan',
          title: 'Plan 15',
          status: PlanStatus.pendingReview,
          project: 'plan_orchestrator',
          planningTicketId: 'T-legacy-15',
          snoozedUntil: now + 3600000,
        ),
        const PlanSummary(
          id: 20,
          slug: 'exec-with-q',
          title: 'Plan 20',
          status: PlanStatus.executing,
          project: 'oncall-lead',
        ),
      ];
      final conversation = [
        const ConversationItemView(
          id: 1,
          speaker: 'role',
          author: 'planner',
          text: 'q1',
          at: now,
          questionCard: QuestionCardMeta(
            questionId: 'Q-p20-1',
            callerKind: 'plan',
            planId: 20,
            questions: [QuestionItemMeta(id: 'q', prompt: 'Option?')],
          ),
        ),
        const ConversationItemView(
          id: 2,
          speaker: 'role',
          author: 'planner',
          text: 'q2',
          at: now + 1,
          questionCard: QuestionCardMeta(
            questionId: 'Q-p20-2',
            callerKind: 'plan',
            planId: 20,
            questions: [QuestionItemMeta(id: 'q', prompt: 'Another?')],
          ),
        ),
      ];

      final summary = computeAttentionSummary(
        tickets: tickets,
        plans: plans,
        conversationItems: conversation,
        pendingPlanHumanQuestionCounts: const {20: 2},
        nowMs: now,
      );

      // Unique active attention items:
      // plan:12 (covers T-legacy-12), ticket:T-normal, plan:20 (covers both Q-p20-*).
      // Plan 15 is snoozed and still covers T-legacy-15 so it does not resurrect.
      expect(summary.totalCount, 3);
      expect(summary.countForProject('plan_orchestrator'), 1);
      expect(summary.countForProject('oncall-lead'), 2);
      expect(
        hiddenAttentionBySearch(
          tickets,
          const [],
          allPlans: plans,
          filteredPlans: const [],
          pendingPlanHumanQuestionCounts: const {20: 2},
          conversationItems: conversation,
          projectScope: 'plan_orchestrator',
          nowMs: now,
        ),
        1, // Only plan:12 (T-legacy-12 is covered by plan:12, T-legacy-15 by snoozed plan:15)
      );
    });

    test('foldQuietTimelineEntries folds >= 2 consecutive quiet entries, leaves single quiet entry unfolded, and expands by foldId', () {
      ConversationTimelineEntry makeConv(
        int id, {
        required String speaker,
        required ConversationOrigin origin,
        String? status,
        TaskCardMeta? taskCard,
        PlanCardMeta? planCard,
        bool superseded = false,
        QuestionCardMeta? question,
      }) {
        final item = ConversationItemView(
          id: id,
          speaker: speaker,
          author: speaker,
          origin: origin,
          status: status,
          text: 'msg-$id',
          at: 1000 + id,
          taskCard: taskCard,
          planCard: planCard,
          questionCard: question,
        );
        return ConversationTimelineEntry(
          sortId: id,
          tieSeq: 0,
          item: item,
          speakerName: speaker,
          replyTicketId: null,
          bubbleTicketId: null,
          matchedTicket: null,
          quote: null,
          claimedRole: null,
          defaultFork: false,
          showWorkingReplyCard: false,
          workingCardActivities: const [],
          showCloseButton: false,
          showArchiveButton: false,
          roleTurnActivities: const [],
          roleProgressLive: false,
          isSupersededPlanCard: superseded,
        );
      }

      final p1 = makeConv(
        1,
        speaker: 'person',
        origin: ConversationOrigin.direct,
      );
      final q2 = makeConv(
        2,
        speaker: 'role',
        origin: ConversationOrigin.childReport,
      );
      final q3 = makeConv(
        3,
        speaker: 'router',
        origin: ConversationOrigin.system,
        status: 'ready',
      );
      final d4 = makeConv(
        4,
        speaker: 'router',
        origin: ConversationOrigin.direct,
      );
      final single5 = makeConv(
        5,
        speaker: 'role',
        origin: ConversationOrigin.childReport,
      );
      final attn6 = makeConv(
        6,
        speaker: 'router',
        origin: ConversationOrigin.direct,
        question: const QuestionCardMeta(
          questionId: 'Q-6',
          callerKind: 'router',
          questions: [QuestionItemMeta(id: 'q', prompt: 'Need input')],
        ),
      );
      final sup7 = makeConv(
        7,
        speaker: 'role',
        origin: ConversationOrigin.forwarded,
        superseded: true,
        planCard: const PlanCardMeta(
          planId: 1,
          slug: 'p1',
          title: 'Plan 1',
          status: PlanStatus.pendingReview,
          version: 1,
          stepCount: 1,
          roles: ['coder'],
        ),
      );
      final fin8 = makeConv(
        8,
        speaker: 'role',
        origin: ConversationOrigin.forwarded,
        status: 'ready',
        taskCard: const TaskCardMeta(
          ticketId: 'T-8',
          title: 'Done task',
          phase: TicketPhase.ended,
          event: 'ready',
          summary: 'Finished',
        ),
      );

      final entries = [p1, q2, q3, d4, single5, attn6, sup7, fin8];
      bool needsAttention(RouterTimelineEntry e) =>
          e is ConversationTimelineEntry && e.item.id == 6;

      final folded = foldQuietTimelineEntries(
        entries,
        needsAttention: needsAttention,
      );
      expect(folded.length, 6);
      expect(folded[0], same(p1));
      expect(folded[1], isA<QuietFoldTimelineEntry>());
      final collapsed1 = folded[1] as QuietFoldTimelineEntry;
      expect(collapsed1.foldId, 'fold:2:3');
      expect(collapsed1.kind, QuietFoldKind.collapsed);
      expect(collapsed1.isCollapsed, isTrue);
      expect(collapsed1.isExpanded, isFalse);
      expect(collapsed1.entries.length, 2);
      expect(folded[2], same(d4));
      // Single quiet item (id 5) stays unfolded!
      expect(folded[3], same(single5));
      expect(folded[4], same(attn6));
      expect(folded[5], isA<QuietFoldTimelineEntry>());
      final collapsed2 = folded[5] as QuietFoldTimelineEntry;
      expect(collapsed2.foldId, 'fold:7:8');
      expect(collapsed2.kind, QuietFoldKind.collapsed);

      final expandedIds = <String>{'fold:2:3'};
      final expanded = foldQuietTimelineEntries(
        entries,
        needsAttention: needsAttention,
        expandedFoldIds: expandedIds,
      );
      expect(expanded.length, 9);
      expect(expanded[0], same(p1));
      final header = expanded[1] as QuietFoldTimelineEntry;
      expect(header.foldId, 'fold:2:3');
      expect(header.kind, QuietFoldKind.expandedHeader);
      expect(header.isExpanded, isTrue);
      expect(header.isCollapsed, isFalse);
      expect(header.entries.length, 2);
      expect(expanded[2], same(q2));
      expect(expanded[3], same(q3));
      final footer = expanded[4] as QuietFoldTimelineEntry;
      expect(footer.foldId, 'fold:2:3');
      expect(footer.kind, QuietFoldKind.expandedFooter);
      expect(footer.isExpanded, isTrue);
      expect(footer.isCollapsed, isFalse);
      expect(footer.entries.length, 2);
      expect(expanded[5], same(d4));
      expect(expanded[6], same(single5));
      expect(expanded[7], same(attn6));
      final trailingCollapsed = expanded[8] as QuietFoldTimelineEntry;
      expect(trailingCollapsed.foldId, 'fold:7:8');
      expect(trailingCollapsed.kind, QuietFoldKind.collapsed);

      // Removing the fold id collapses the group back cleanly.
      expandedIds.remove('fold:2:3');
      final reFolded = foldQuietTimelineEntries(
        entries,
        needsAttention: needsAttention,
        expandedFoldIds: expandedIds,
      );
      expect(reFolded.length, 6);
      expect(reFolded[1], isA<QuietFoldTimelineEntry>());
      expect(
        (reFolded[1] as QuietFoldTimelineEntry).kind,
        QuietFoldKind.collapsed,
      );

      // routerTimelineSortKey stays strictly increasing (no height-cache collisions).
      for (final list in [folded, expanded]) {
        final keys = list.map(routerTimelineSortKey).toList();
        expect(keys.toSet().length, keys.length);
        for (var i = 1; i < keys.length; i++) {
          expect(keys[i], greaterThan(keys[i - 1]));
        }
      }
    });

    test('Quiet folding never collapses forwarded replies to person messages while still folding autonomous background completions', () {
      const guiTicket = TicketSummary(
        id: 'T-db943440',
        shortName: 'db943440',
        title: 'Pricing inquiry',
        source: 'gui',
        role: 'Developer',
        phase: TicketPhase.ended,
      );
      const cliTicket = TicketSummary(
        id: 'T-cli-1',
        shortName: 'cli-1',
        title: 'CLI task',
        source: 'cli',
        role: 'Developer',
        phase: TicketPhase.ended,
      );
      const cronTicket1 = TicketSummary(
        id: 'T-cron-1',
        shortName: 'cron-1',
        title: 'Nightly sync 1',
        source: 'cron',
        role: 'ops',
        phase: TicketPhase.ended,
      );
      const cronTicket2 = TicketSummary(
        id: 'T-cron-2',
        shortName: 'cron-2',
        title: 'Nightly sync 2',
        source: 'cron',
        role: 'ops',
        phase: TicketPhase.ended,
      );
      const githubStepTicket1 = TicketSummary(
        id: 'T-gh-step-1',
        shortName: 'gh-step-1',
        title: 'Plan step 1',
        source: 'github',
        role: 'coder',
        phase: TicketPhase.ended,
        planId: 7,
        planStepId: 71,
      );
      const internalStepTicket2 = TicketSummary(
        id: 'T-int-step-2',
        shortName: 'int-step-2',
        title: 'Plan step 2',
        source: 'internal',
        role: 'coder',
        phase: TicketPhase.ended,
        planId: 7,
        planStepId: 72,
      );

      // 1. End-to-end buildRouterTimelinePlan -> foldQuietTimelineEntries:
      //    user asks in Main Session, role replies twice (once to Main
      //    Session message 10, once to in-ticket follow-up 99).
      final plan = buildRouterTimelinePlan(
        tickets: const [guiTicket],
        routerHistory: const [],
        conversationItems: const [
          ConversationItemView(
            id: 10,
            speaker: 'person',
            author: 'alice',
            ticketId: 'T-db943440',
            origin: ConversationOrigin.direct,
            text: 'Do flash models under 0.1 incur extra fee?',
            at: 1000,
          ),
          ConversationItemView(
            id: 11,
            speaker: 'role',
            author: 'Developer',
            role: 'Developer',
            ticketId: 'T-db943440',
            origin: ConversationOrigin.forwarded,
            originMeta: ConversationOriginMeta(
              sourceKind: 'role',
              ticketId: 'T-db943440',
              role: 'Developer',
              answersTo: ConversationReplyRef(
                id: 10,
                author: 'alice',
                preview: 'Do flash models under 0.1 incur extra fee?',
              ),
            ),
            status: 'ready',
            taskCard: TaskCardMeta(
              ticketId: 'T-db943440',
              title: 'Pricing inquiry',
              role: 'Developer',
              phase: TicketPhase.ended,
              event: 'ready',
              summary: 'No extra fee below 0.10.',
            ),
            text: 'No extra fee below 0.10.',
            at: 2000,
          ),
          ConversationItemView(
            id: 12,
            speaker: 'role',
            author: 'Developer',
            role: 'Developer',
            ticketId: 'T-db943440',
            origin: ConversationOrigin.forwarded,
            originMeta: ConversationOriginMeta(
              sourceKind: 'role',
              ticketId: 'T-db943440',
              role: 'Developer',
              answersTo: ConversationReplyRef(
                id: 99,
                author: 'alice',
                preview: 'What about exactly 0.10?',
              ),
            ),
            status: 'ready',
            taskCard: TaskCardMeta(
              ticketId: 'T-db943440',
              title: 'Pricing inquiry',
              role: 'Developer',
              phase: TicketPhase.ended,
              event: 'ready',
              summary: 'At exactly 0.10 the fee applies.',
            ),
            text: 'At exactly 0.10 the fee applies.',
            at: 3000,
          ),
        ],
        activitiesByTicket: const {},
      );
      final rendered = foldQuietTimelineEntries(
        plan.entries,
        needsAttention: (_) => false,
      );
      expect(rendered.whereType<QuietFoldTimelineEntry>(), isEmpty);
      expect(rendered.length, 3);
      expect(
        rendered
            .whereType<ConversationTimelineEntry>()
            .map((e) => e.item.id)
            .toList(),
        [10, 11, 12],
      );

      ConversationTimelineEntry makeForwarded(
        int id, {
        TicketSummary? ticket,
        ConversationReplyRef? answersTo,
        String? stepKey,
        bool hasPersonTurnOnTicket = false,
        bool isSupersededPlanCard = false,
        PlanCardMeta? planCard,
      }) {
        final item = ConversationItemView(
          id: id,
          speaker: 'role',
          author: ticket?.role ?? 'Developer',
          role: ticket?.role ?? 'Developer',
          ticketId: ticket?.id,
          origin: ConversationOrigin.forwarded,
          originMeta: ConversationOriginMeta(
            sourceKind: planCard != null ? 'plan' : 'role',
            ticketId: ticket?.id,
            role: ticket?.role ?? 'Developer',
            stepKey: stepKey,
            answersTo: answersTo,
          ),
          status: 'ready',
          taskCard: planCard == null
              ? TaskCardMeta(
                  ticketId: ticket?.id ?? 'T-$id',
                  title: ticket?.title ?? 'Task $id',
                  role: ticket?.role ?? 'Developer',
                  phase: ticket?.phase ?? TicketPhase.ended,
                  event: 'ready',
                  stepKey: stepKey,
                  summary: 'Summary $id',
                )
              : null,
          planCard: planCard,
          text: 'Summary $id',
          at: 1000 + id,
        );
        return ConversationTimelineEntry(
          sortId: id,
          tieSeq: 0,
          item: item,
          speakerName: ticket?.role ?? 'Developer',
          replyTicketId: ticket?.id,
          bubbleTicketId: ticket?.id,
          matchedTicket: ticket,
          quote: null,
          claimedRole: null,
          defaultFork: false,
          showWorkingReplyCard: false,
          workingCardActivities: const [],
          showCloseButton: false,
          showArchiveButton: false,
          roleTurnActivities: const [],
          roleProgressLive: false,
          isSupersededPlanCard: isSupersededPlanCard,
          hasPersonTurnOnTicket: hasPersonTurnOnTicket,
        );
      }

      // 2. Legacy human-initiated ticket replies without answersTo stay visible.
      expect(
        isQuietCollapsibleTimelineEntry(
          makeForwarded(20, ticket: guiTicket),
          needsAttention: false,
        ),
        isFalse,
      );
      expect(
        isQuietCollapsibleTimelineEntry(
          makeForwarded(21, ticket: cliTicket),
          needsAttention: false,
        ),
        isFalse,
      );
      expect(
        isQuietCollapsibleTimelineEntry(
          makeForwarded(22, ticket: null, hasPersonTurnOnTicket: true),
          needsAttention: false,
        ),
        isFalse,
      );

      // 3. Plan step reply WITH answersTo stays visible (person asked on step).
      expect(
        isQuietCollapsibleTimelineEntry(
          makeForwarded(
            23,
            ticket: internalStepTicket2,
            stepKey: 'S2',
            answersTo: const ConversationReplyRef(
              id: 500,
              author: 'alice',
              preview: 'Please verify edge case',
            ),
          ),
          needsAttention: false,
        ),
        isFalse,
      );

      // 4. Autonomous cron & github/internal plan-step completions without answersTo fold.
      final cronFolded = foldQuietTimelineEntries([
        makeForwarded(30, ticket: cronTicket1),
        makeForwarded(31, ticket: cronTicket2),
      ], needsAttention: (_) => false);
      expect(cronFolded.length, 1);
      expect(cronFolded.single, isA<QuietFoldTimelineEntry>());

      final autoStepFolded = foldQuietTimelineEntries([
        makeForwarded(40, ticket: githubStepTicket1, stepKey: 'S1'),
        makeForwarded(41, ticket: internalStepTicket2, stepKey: 'S2'),
      ], needsAttention: (_) => false);
      expect(autoStepFolded.length, 1);
      expect(autoStepFolded.single, isA<QuietFoldTimelineEntry>());

      // 5. Superseded historical PlanCard still collapses even with gui source & answersTo.
      expect(
        isQuietCollapsibleTimelineEntry(
          makeForwarded(
            50,
            ticket: guiTicket,
            answersTo: const ConversationReplyRef(
              id: 10,
              author: 'alice',
              preview: 'Draft plan',
            ),
            isSupersededPlanCard: true,
            planCard: const PlanCardMeta(
              planId: 9,
              slug: 'p9',
              title: 'Plan 9',
              status: PlanStatus.pendingReview,
              version: 1,
              stepCount: 2,
              roles: ['Developer'],
            ),
          ),
          needsAttention: false,
        ),
        isTrue,
      );
    });

    testWidgets(
      'TicketListTile compact density renders <= 44px height while preserving keys and snooze/unsnooze callbacks',
      (tester) async {
        Duration? snoozedFor;
        var unsnoozed = false;
        const ticket = TicketSummary(
          id: 'T-dens-1',
          shortName: 'dens-1',
          title: 'Density check ticket',
          project: 'app',
          role: 'coder',
          phase: TicketPhase.personReview,
          snoozedUntil: 4102444800000,
        );
        const fullTicket = TicketSummary(
          id: 'T-dens-2',
          shortName: 'dens-2',
          title: 'Full attention ticket',
          project: 'app',
          role: 'coder',
          phase: TicketPhase.personReview,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 320,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TicketListTile(
                          ticket: fullTicket,
                          density: TicketTileDensity.full,
                          selected: false,
                          onSnooze: (d) => snoozedFor = d,
                          onTap: () {},
                        ),
                        TicketListTile(
                          ticket: ticket,
                          density: TicketTileDensity.compact,
                          selected: false,
                          onUnsnooze: () => unsnoozed = true,
                          onTap: () {},
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final fullRect = tester.getRect(
          find.byKey(const Key('shell.ticketTile.T-dens-2')),
        );
        final compactRect = tester.getRect(
          find.byKey(const Key('shell.ticketTile.T-dens-1')),
        );
        expect(compactRect.height, lessThanOrEqualTo(44.0));
        expect(compactRect.height, lessThan(fullRect.height));
        expect(
          find.byKey(const Key('shell.ticketTile.dot.person.T-dens-2')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.ticketTile.dot.person.T-dens-1')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.ticketTile.snoozeTrigger.T-dens-2')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.ticketTile.snooze.4h.T-dens-2')),
        );
        await tester.pumpAndSettle();
        expect(snoozedFor, const Duration(hours: 4));

        await tester.tap(
          find.byKey(const Key('shell.ticketTile.unsnooze.T-dens-1')),
        );
        await tester.pump();
        expect(unsnoozed, isTrue);
      },
    );
  });

  group(
    'RuntimeProbeView & DebugDoctorCheck models and ExecutorsSection auth UI',
    () {
      test('RuntimeProbeView.fromJson parses authStatus, authDetail, helpers, and Equatable props', () {
        final claude = RuntimeProbeView.fromJson(const {
          'agent': 'claude_code',
          'bin': 'claude',
          'available': true,
          'version': ' 1.2.3 ',
          'authStatus': ' authenticated ',
          'authDetail': ' logged in as alice ',
        });
        expect(claude.isAuthenticated, isTrue);
        expect(claude.isUnauthenticated, isFalse);
        expect(claude.isAuthUnknown, isFalse);
        expect(claude.authStatus, 'authenticated');
        expect(claude.authDetail, 'logged in as alice');
        expect(claude.loginCommand, 'claude auth login');

        final codex = RuntimeProbeView.fromJson(const {
          'agent': 'codex',
          'bin': 'codex',
          'available': true,
          'version': '0.42.0',
          'authStatus': 'unauthenticated',
          'authDetail': 'Not logged in',
        });
        expect(codex.isAuthenticated, isFalse);
        expect(codex.isUnauthenticated, isTrue);
        expect(codex.loginCommand, 'codex login');
        expect(codex.loginGuidance, contains('codex login'));

        final pi = RuntimeProbeView.fromJson(const {
          'agent': 'pi',
          'bin': 'pi',
          'available': true,
          'version': '0.9.5',
          'authStatus': 'unknown',
          'authDetail': '   ',
        });
        expect(pi.isAuthUnknown, isTrue);
        expect(pi.authDetail, isNull);
        expect(pi.loginCommand, isNull);
        expect(pi.loginGuidance, contains('~/.pi/agent/models.json'));

        final legacy = RuntimeProbeView.fromJson(const {
          'agent': 'claude_code',
          'bin': 'claude',
          'available': true,
          'version': '1.2.3',
        });
        expect(legacy.authStatus, isNull);
        expect(legacy.authDetail, isNull);
        expect(legacy, isNot(equals(claude)));
      });

      test(
        'DebugDoctorCheck.fromJson parses hint, details, and Equatable props',
        () {
          final check = DebugDoctorCheck.fromJson(const {
            'id': 'runtime_clis',
            'severity': 'warn',
            'summary': 'Agent CLI auth required',
            'hint': ' codex: run `codex login` (or set OPENAI_API_KEY) ',
            'details': {
              'runtimes': [
                {
                  'agent': 'codex',
                  'available': true,
                  'authStatus': 'unauthenticated',
                },
              ],
            },
          });
          expect(
            check.hint,
            'codex: run `codex login` (or set OPENAI_API_KEY)',
          );
          expect(check.details, isNotNull);
          expect(check.details!['runtimes'], isA<List<dynamic>>());

          final withoutHint = DebugDoctorCheck.fromJson(const {
            'id': 'runtime_clis',
            'severity': 'warn',
            'summary': 'Agent CLI auth required',
            'hint': '   ',
            'details': <String, dynamic>{},
          });
          expect(withoutHint.hint, isNull);
          expect(withoutHint.details, isNull);
          expect(withoutHint, isNot(equals(check)));
        },
      );

      testWidgets(
        'ExecutorsSection renders auth badges, warning authDetail, neutral unknown state, and copies login commands',
        (tester) async {
          String? copiedText;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, (call) async {
                if (call.method == 'Clipboard.setData') {
                  final args = call.arguments as Map<dynamic, dynamic>;
                  copiedText = args['text'] as String?;
                }
                return null;
              });
          addTearDown(() {
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(SystemChannels.platform, null);
          });

          final transport = FakeTransport(
            user: const HubUser(login: 'alice', admin: true),
          );
          final connBloc = ConnectionBloc(
            clientFactory: ({required baseUrl, required token}) => transport,
          );
          final govBloc = GovernanceBloc(connection: connBloc);
          addTearDown(() async {
            await govBloc.close();
            await connBloc.close();
          });

          const connState = HubConnectionState(
            phase: HubConnectionPhase.connected,
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok',
            user: HubUser(login: 'alice', admin: true),
          );
          const govState = GovernanceState(
            hasLoaded: true,
            runtimeProbes: [
              RuntimeProbeView(
                agent: 'claude_code',
                bin: 'claude',
                available: true,
                version: '1.2.3',
                authStatus: 'authenticated',
              ),
              RuntimeProbeView(
                agent: 'codex',
                bin: 'codex',
                available: true,
                version: '0.42.0',
                authStatus: 'unauthenticated',
                authDetail: '需要登录 CLI 后才能执行任务',
              ),
              RuntimeProbeView(
                agent: 'pi',
                bin: 'pi',
                available: true,
                version: '0.9.5',
                authStatus: 'unknown',
              ),
              RuntimeProbeView(
                agent: 'custom_missing',
                bin: 'custom',
                available: false,
              ),
            ],
          );

          await tester.pumpWidget(
            BlocProvider<GovernanceBloc>.value(
              value: govBloc,
              child: MaterialApp(
                theme: ThemeData(extensions: const [AppVisualTokens.light]),
                builder: (context, child) =>
                    AppTheme(data: systemCjkLightDesktopTheme, child: child!),
                home: const Scaffold(
                  body: SingleChildScrollView(
                    child: ExecutorsSection(conn: connState, gov: govState),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Authenticated claude_code shows 已登录 badge and one-click enable.
          expect(
            find.byKey(
              const Key('shell.executors.runtime.claude_code.authBadge'),
            ),
            findsOneWidget,
          );
          expect(find.text('已登录'), findsOneWidget);
          expect(
            find.byKey(const Key('shell.executors.quickCreate.claude_code')),
            findsOneWidget,
          );

          // Unauthenticated codex shows 未登录 badge, authDetail, copyable codex login, and hides quickCreate.
          expect(
            find.byKey(const Key('shell.executors.runtime.codex.authBadge')),
            findsOneWidget,
          );
          expect(find.text('未登录'), findsOneWidget);
          expect(
            find.byKey(const Key('shell.executors.runtime.codex.authDetail')),
            findsOneWidget,
          );
          expect(find.text('需要登录 CLI 后才能执行任务'), findsOneWidget);
          expect(
            find.byKey(const Key('shell.executors.quickCreate.codex')),
            findsNothing,
          );

          await tester.tap(
            find.byKey(const Key('shell.executors.runtime.codex.copyLogin')),
          );
          await tester.pumpAndSettle();
          expect(copiedText, 'codex login');

          // Unknown authStatus (pi) displays neutral indicator without error badge and keeps quickCreate.
          expect(
            find.byKey(const Key('shell.executors.runtime.pi.authBadge')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('shell.executors.quickCreate.pi')),
            findsOneWidget,
          );

          // Missing CLI displays muted label.
          expect(find.text('custom_missing 未检测到'), findsOneWidget);
        },
      );

      testWidgets(
        'ExecutorsSection renders unauthenticated pi without RenderFlex overflow and copies ~/.pi/agent/models.json',
        (tester) async {
          String? copiedText;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, (call) async {
                if (call.method == 'Clipboard.setData') {
                  final args = call.arguments as Map<dynamic, dynamic>;
                  copiedText = args['text'] as String?;
                }
                return null;
              });
          addTearDown(() {
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(SystemChannels.platform, null);
          });

          final transport = FakeTransport(
            user: const HubUser(login: 'alice', admin: true),
          );
          final connBloc = ConnectionBloc(
            clientFactory: ({required baseUrl, required token}) => transport,
          );
          final govBloc = GovernanceBloc(connection: connBloc);
          addTearDown(() async {
            await govBloc.close();
            await connBloc.close();
          });

          const connState = HubConnectionState(
            phase: HubConnectionPhase.connected,
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok',
            user: HubUser(login: 'alice', admin: true),
          );
          const govState = GovernanceState(
            hasLoaded: true,
            runtimeProbeAttempted: true,
            runtimeProbes: [
              RuntimeProbeView(
                agent: 'pi',
                bin: 'pi',
                available: true,
                version: '0.9.5',
                authStatus: 'unauthenticated',
                authDetail: 'No provider credentials found',
              ),
            ],
          );

          tester.view.physicalSize = const Size(360, 720);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          await tester.pumpWidget(
            BlocProvider<GovernanceBloc>.value(
              value: govBloc,
              child: MaterialApp(
                theme: ThemeData(extensions: const [AppVisualTokens.light]),
                builder: (context, child) =>
                    AppTheme(data: systemCjkLightDesktopTheme, child: child!),
                home: const Scaffold(
                  body: SingleChildScrollView(
                    child: ExecutorsSection(conn: connState, gov: govState),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('shell.executors.runtime.pi.authBadge')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('shell.executors.runtime.pi.loginGuidance')),
            findsOneWidget,
          );
          final copyBtn = find.byKey(
            const Key('shell.executors.runtime.pi.copyLogin'),
          );
          expect(copyBtn, findsOneWidget);
          expect(
            find.descendant(
              of: copyBtn,
              matching: find.text('~/.pi/agent/models.json'),
            ),
            findsOneWidget,
          );

          await tester.tap(copyBtn);
          await tester.pumpAndSettle();
          expect(copiedText, '~/.pi/agent/models.json');
        },
      );
    },
  );
}

class _FakeXFile extends XFile {
  final String _fileName;
  final int? reportedLength;
  final Uint8List? bytes;
  final bool throwOnLength;
  final bool throwOnRead;
  int readCalls = 0;

  _FakeXFile({
    required String name,
    super.mimeType,
    this.reportedLength,
    this.bytes,
    this.throwOnLength = false,
    this.throwOnRead = false,
  }) : _fileName = name,
       super('/tmp/$name', name: name);

  @override
  String get name => _fileName;

  @override
  Future<int> length() async {
    if (throwOnLength) {
      throw UnsupportedError('length not supported');
    }
    return reportedLength ?? bytes?.length ?? 0;
  }

  @override
  Future<Uint8List> readAsBytes() async {
    readCalls += 1;
    if (throwOnRead) {
      throw StateError('unreadable file');
    }
    return bytes ?? Uint8List(0);
  }
}

class _CountingPersistentScrollController extends PersistentScrollController {
  _CountingPersistentScrollController({
    required super.storageId,
    super.reverseAnchored,
    super.defaultPinnedToBottom,
    required this.onCreatePosition,
  });

  final VoidCallback onCreatePosition;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    onCreatePosition();
    return super.createScrollPosition(physics, context, oldPosition);
  }
}

class _AltScrollBehavior extends MaterialScrollBehavior {
  const _AltScrollBehavior();

  @override
  bool shouldNotify(covariant ScrollBehavior oldDelegate) => true;
}
