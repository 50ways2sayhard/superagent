import 'dart:async';

class SuperAgentApiException implements Exception {
  final int status;
  final String message;
  final Map<String, dynamic>? details;

  const SuperAgentApiException(this.status, this.message, [this.details]);

  @override
  String toString() => 'SuperAgentApiException($status): $message';
}

/// Formats Hub/network exceptions into concise, user-facing Chinese messages.
String formatHubError(Object error, {String? fallbackPrefix}) {
  if (error is SuperAgentApiException) {
    if (error.status == 401) {
      return '登录凭证已失效 (401)，请重新连接 Hub';
    }
    if (error.status == 403) {
      final code = error.details?['code']?.toString();
      switch (code) {
        case 'SENSITIVE_FILE_BLOCKED':
          return '安全策略限制：该文件包含敏感凭据或受保护配置，非管理员无法访问';
        case 'CUSTOM_PATH_FORBIDDEN':
          return '权限不足：仅管理员可访问已注册项目目录之外的路径';
        case 'PERMISSION_DENIED':
          return '权限不足：无法读取目标路径，请检查系统文件权限';
        default:
          final trimmed = error.message.trim();
          if (trimmed.isNotEmpty && trimmed.toLowerCase() != 'forbidden') {
            return trimmed;
          }
          return '无权访问该资源 (403)，请联系管理员或检查权限设置';
      }
    }
    if (error.status == 408 ||
        error.message.toLowerCase().contains('timed out')) {
      return '请求超时，Hub 暂未响应，请稍后重试';
    }
    if (error.status == 503 && error.message.startsWith('network error:')) {
      return '无法连接到 Hub，请检查服务是否正在运行';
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
