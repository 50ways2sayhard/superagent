import 'dart:async';

class SuperAgentApiException implements Exception {
  final int status;
  final String message;
  final Map<String, dynamic>? details;

  const SuperAgentApiException(this.status, this.message, [this.details]);

  @override
  String toString() => 'SuperAgentApiException($status): $message';
}

final _cjkPattern = RegExp(r'[\u4e00-\u9fff]');

/// Formats Hub/network exceptions into concise, user-facing Chinese messages.
String formatHubError(Object error, {String? fallbackPrefix}) {
  if (error is SuperAgentApiException) {
    final code = error.details?['code']?.toString().trim();
    final trimmed = error.message.trim();
    final lower = trimmed.toLowerCase();

    switch (code) {
      case 'WS_DISCONNECTED':
        return '实时连接已断开，系统正在尝试重连，请稍后重试';
      case 'WS_NOT_CONNECTED':
        return '尚未建立实时连接，请等待重连完成或检查 Hub 连接状态';
      case 'INVALID_JSON_RESPONSE':
        return 'Hub 返回了无法解析的响应，请稍后重试或检查 Hub 服务状态';
      case 'TICKET_ALREADY_OPEN':
        return '该工单仍处于进行中，无需重新打开，请直接在对话中补充回复';
      case 'TICKET_ALREADY_ENDED':
        return '该工单已结束，如需继续处理请先重新打开工单';
      case 'TICKET_BUSY':
        return '该工单正在执行或排队中，请等待当前运行完成后再重试';
      case 'INPUT_ALREADY_BOUND':
        return '该排队消息已被当前轮次读取，已刷新排队列表';
      case 'NO_PENDING_INPUTS':
        return '当前没有待发送的排队消息，已刷新排队列表';
      case 'CONFIRMATION_REQUIRED':
        return '服务命令或环境变量尚未确认或已变更，请确认后再运行';
    }

    if (error.status == 401) {
      return '登录凭证已失效 (401)，请重新连接 Hub';
    }
    if (error.status == 403) {
      switch (code) {
        case 'SENSITIVE_FILE_BLOCKED':
          return '安全策略限制：该文件包含敏感凭据或受保护配置，非管理员无法访问';
        case 'CUSTOM_PATH_FORBIDDEN':
          return '权限不足：仅管理员可访问已注册项目目录之外的路径';
        case 'PERMISSION_DENIED':
          return '权限不足：无法读取目标路径，请检查系统文件权限';
        default:
          if (trimmed.isNotEmpty && lower != 'forbidden') {
            return trimmed;
          }
          return '无权访问该资源 (403)，请联系管理员或检查权限设置';
      }
    }
    if (error.status == 408 || lower.contains('timed out')) {
      return '请求超时，Hub 暂未响应，请稍后重试';
    }
    if (error.status == 409) {
      if (lower.contains('still open') && lower.contains('superagent reply')) {
        return '该工单仍处于进行中，无需重新打开，请直接在对话中补充回复';
      }
      if (lower == 'that ticket has already ended') {
        return '该工单已结束，如需继续处理请先重新打开工单';
      }
      if (lower == 'that ticket is already running or queued') {
        return '该工单正在执行或排队中，请等待当前运行完成后再重试';
      }
      if (trimmed.isEmpty || lower == 'conflict' || lower == 'http 409') {
        return '操作冲突 (409)，当前状态不允许该操作，请刷新状态后重试';
      }
      if (_cjkPattern.hasMatch(trimmed)) {
        return trimmed;
      }
      return '操作冲突 (409)：$trimmed，请刷新状态后重试';
    }
    if (error.status == 502) {
      if (lower == 'invalid json response') {
        return 'Hub 返回了无法解析的响应，请稍后重试或检查 Hub 服务状态';
      }
      if (trimmed.isEmpty || lower == 'bad gateway' || lower == 'http 502') {
        return '网关或 Hub 响应异常 (502)，请稍后重试并检查服务状态';
      }
      return 'Hub 响应异常 (502)：$trimmed，请稍后重试';
    }
    if (error.status == 503) {
      if (lower == 'websocket disconnected') {
        return '实时连接已断开，系统正在尝试重连，请稍后重试';
      }
      if (lower == 'websocket not connected') {
        return '尚未建立实时连接，请等待重连完成或检查 Hub 连接状态';
      }
      if (error.message.startsWith('network error:')) {
        return '无法连接到 Hub，请检查服务是否正在运行';
      }
      if (trimmed.isEmpty ||
          lower == 'service unavailable' ||
          lower == 'http 503') {
        return 'Hub 服务暂不可用 (503)，请确认服务正在运行后重试';
      }
      return 'Hub 服务暂不可用 (503)：$trimmed，请稍后重试';
    }
    return error.message;
  }
  final raw = error.toString();
  if (raw.contains('SocketException') ||
      raw.contains('ClientException') ||
      raw.contains('Connection refused') ||
      raw.contains('Failed host lookup')) {
    return '无法连接到 Hub，请检查服务是否正在运行';
  }
  if (error is TimeoutException || raw.contains('TimeoutException')) {
    return '网络请求超时，请稍后重试';
  }
  return fallbackPrefix != null ? '$fallbackPrefix：$raw' : raw;
}
