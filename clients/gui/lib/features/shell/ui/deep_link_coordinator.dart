import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/platform/deep_link_parser.dart';
import '../../../core/platform/deep_link_port.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../connect/state/connection_bloc.dart';
import '../../governance/state/governance_bloc.dart';
import '../../main_session/state/main_session_bloc.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import 'dialogs/deep_link_launch_dialog.dart';
import 'shell_target_navigator.dart';

/// Non-visual shell coordinator that receives inbound `superagent://` URIs
/// from [DeepLinkPort], validates them via [DeepLinkParser], routes read-only
/// navigation targets, and opens [showDeepLinkLaunchDialog] for prefilled task
/// creation without ever auto-executing external links.
class DeepLinkCoordinator extends StatefulWidget {
  final Widget child;
  final VoidCallback? onBeforeNavigate;

  const DeepLinkCoordinator({
    super.key,
    required this.child,
    this.onBeforeNavigate,
  });

  @override
  State<DeepLinkCoordinator> createState() => _DeepLinkCoordinatorState();
}

class _DeepLinkCoordinatorState extends State<DeepLinkCoordinator> {
  DeepLinkPort _port = const NoopDeepLinkPort();
  StreamSubscription<String>? _linkSub;
  NewTaskDeepLink? _deferredNewTaskLink;
  bool _launchModalOpen = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextPort = context.read<DeepLinkPort?>() ?? const NoopDeepLinkPort();
    if (!identical(nextPort, _port)) {
      unawaited(_linkSub?.cancel());
      _port = nextPort;
      _linkSub = _port.links.listen(
        (rawUri) => unawaited(_handleRawDeepLink(rawUri)),
      );
      unawaited(_port.checkPendingLinks());
    }
  }

  @override
  void dispose() {
    unawaited(_linkSub?.cancel());
    _linkSub = null;
    _deferredNewTaskLink = null;
    super.dispose();
  }

  Future<void> _handleRawDeepLink(String rawUri) async {
    if (!mounted) return;
    final parsed = DeepLinkParser.parse(rawUri);
    if (!parsed.isOk) {
      ActionToastScope.maybeOf(context)
          ?.showError(parsed.error?.message ?? '无法打开无效的深链接');
      return;
    }

    widget.onBeforeNavigate?.call();
    final target = parsed.target!;
    switch (target) {
      case TicketDeepLink(:final ticketId):
        await navigateToTicketTarget(context, ticketId);
      case PlanDeepLink(:final planIdOrSlug):
        await navigateToPlanTarget(context, planIdOrSlug);
      case QuestionDeepLink(:final questionId):
        await navigateToQuestionTarget(context, questionId: questionId);
      case ThreadDeepLink(:final threadId):
        await navigateToThreadTarget(context, threadId);
      case SettingsDeepLink(:final section):
        if (section != null &&
            section.isNotEmpty &&
            resolveSettingsNavSection(section) == null) {
          ActionToastScope.maybeOf(context)?.showError('未知的设置分区：$section');
          return;
        }
        await navigateToSettingsTarget(context, section: section);
      case NewTaskDeepLink():
        await _handleNewTaskDeepLink(target);
    }
  }

  Future<void> _handleNewTaskDeepLink(NewTaskDeepLink link) async {
    if (!mounted) return;
    final govState = context.read<GovernanceBloc?>()?.state;
    final requestedProject = link.project?.trim();

    if (requestedProject != null &&
        requestedProject.isNotEmpty &&
        govState != null &&
        !govState.hasLoaded &&
        govState.projects.isEmpty) {
      // Wait for GovernanceBloc to finish initial project hydration on cold
      // start so allowlist matching runs against the real project list.
      _deferredNewTaskLink = link;
      return;
    }

    final projects = govState?.projects ?? const <ProjectView>[];
    ProjectView? matchedProject;
    if (requestedProject != null && requestedProject.isNotEmpty) {
      matchedProject = matchRegisteredProject(requestedProject, projects);
      if (matchedProject == null) {
        ActionToastScope.maybeOf(context)
            ?.showError('已拒绝未注册的项目「$requestedProject」：仅允许打开工作区中已注册的项目。');
        return;
      }
    }

    if (_launchModalOpen || !mounted) return;
    _launchModalOpen = true;
    final DeepLinkLaunchConfirmation? confirmed;
    try {
      confirmed = await showDeepLinkLaunchDialog(
        context,
        link: link,
        registeredProjects: projects,
        matchedProject: matchedProject,
      );
    } finally {
      _launchModalOpen = false;
    }
    if (confirmed == null || !mounted) return;

    await _createConfirmedTask(confirmed);
  }

  Future<void> _createConfirmedTask(
    DeepLinkLaunchConfirmation confirmed,
  ) async {
    final connBloc = context.read<ConnectionBloc?>();
    final mainSessionBloc = context.read<MainSessionBloc?>();
    final toast = ActionToastScope.maybeOf(context);
    if (connBloc == null ||
        !connBloc.state.isConnected ||
        mainSessionBloc == null) {
      toast?.showError('尚未连接到 Hub，无法创建任务');
      return;
    }

    final effectiveText = _composeTaskPrompt(confirmed);
    try {
      final result = await mainSessionBloc.createTask(
        text: effectiveText,
        scope: confirmed.projectScope,
      );
      if (!mounted) return;
      final createdTicketId = result?.ticketId?.trim();
      toast?.showInfo(
        createdTicketId != null && createdTicketId.isNotEmpty
            ? '任务已创建：$createdTicketId'
            : '任务已创建并开始执行',
      );
      if (createdTicketId != null && createdTicketId.isNotEmpty) {
        openTicketInRightPanel(context, createdTicketId);
      }
    } catch (e) {
      if (!mounted) return;
      toast?.showError(formatHubError(e, fallbackPrefix: '创建任务失败'));
    }
  }

  String _composeTaskPrompt(DeepLinkLaunchConfirmation confirmed) {
    final parts = <String>[];
    final branch = confirmed.branch?.trim();
    if (branch != null &&
        branch.isNotEmpty &&
        DeepLinkParser.isValidBranchRef(branch)) {
      parts.add('目标分支：$branch');
    }
    final issue = confirmed.issue?.trim();
    if (issue != null &&
        issue.isNotEmpty &&
        DeepLinkParser.isValidIssueKey(issue)) {
      parts.add('关联问题：$issue');
    }
    if (parts.isEmpty) return confirmed.prompt;
    return '${parts.join(' · ')}\n\n${confirmed.prompt}';
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<GovernanceBloc, GovernanceState>(
      listenWhen: (prev, curr) =>
          _deferredNewTaskLink != null &&
          (!prev.hasLoaded && curr.hasLoaded || prev.projects != curr.projects),
      listener: (_, _) {
        final deferred = _deferredNewTaskLink;
        if (deferred == null) return;
        _deferredNewTaskLink = null;
        unawaited(_handleNewTaskDeepLink(deferred));
      },
      child: widget.child,
    );
  }
}
